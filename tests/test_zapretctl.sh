#!/usr/bin/env bash
# zapretctl: Game Filter, сохранение last-good, откат стратегии и GGC update.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
sandbox_reexec "$@"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
repo="$TMP/repo"
make_sandbox_repo "$repo"
mock="$TMP/mock"
mkdir -p "$mock" "$repo/engine/state"
export MOCK="$mock"
export TEST_ROOT="$repo"

write_mock "$mock/systemctl" '#!/usr/bin/env bash
cmd=${1:-}; shift || true
svc=${!#:-}
case "$cmd" in
  is-active)
    if [[ "$svc" == zapret-engine.service && -f "$MOCK/zapret.active" ]]; then
      [[ " $* " == *" --quiet "* ]] || echo active
      exit 0
    fi
    [[ " $* " == *" --quiet "* ]] || echo inactive
    exit 3 ;;
  restart|start)
    if [[ "$svc" == zapret-engine.service ]]; then
      strat=$(awk -F= "\$1==\"strategy\"{print \$2}" "$TEST_ROOT/engine/conf.env" 2>/dev/null || true)
      fail=""
      [[ -f "$MOCK/fail-strategy" ]] && fail=$(cat "$MOCK/fail-strategy")
      if [[ -n "$fail" && "$strat" == "$fail" ]]; then
        rm -f "$MOCK/zapret.active"
      else
        touch "$MOCK/zapret.active"
      fi
    fi
    exit 0 ;;
  stop)
    [[ "$svc" == zapret-engine.service ]] && rm -f "$MOCK/zapret.active"
    exit 0 ;;
  daemon-reload|enable|disable|is-enabled) exit 0 ;;
  *) exit 0 ;;
esac'
write_mock "$mock/pgrep" '#!/usr/bin/env bash
if [[ "${1:-}" == "-x" && "${2:-}" == "nfqws" ]]; then
  [[ -f "$MOCK/zapret.active" ]] || exit 1
  echo 123
  exit 0
fi
exit 1'
write_mock "$mock/curl" '#!/usr/bin/env bash
exit 1'
write_mock "$mock/ip" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/install" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/sleep" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/journalctl" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/warp-cli" '#!/usr/bin/env bash
exit 1'
write_mock "$mock/getent" '#!/usr/bin/env bash
exit 2'

export PATH="$mock:$PATH"

cat >"$repo/config" <<'EOF'
MODE=off
ZAPRET_DIR=${ROOT}/engine
ZAPRET_SERVICE=zapret-engine.service
ZAPRET_STRATEGY=general_alt11.bat
ZAPRET_INTERFACE=any
GAMEFILTER_TCP=false
GAMEFILTER_UDP=false
WARP_MODE=proxy
WARP_PROXY_PORT=40000
DOT_RESOLVERS="1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com"
DNS_BLOCKED_IP=78.29.1.40
EOF
ctl="$repo/zapretctl"
conf="$repo/engine/conf.env"
lastgood="$repo/engine/state/last-good.conf"
auto="$repo/engine/user-lists/ipset-ggc-auto.txt"
runtime="$repo/engine/zapret-latest/lists/ipset-ggc.txt"

run_ctl(){
  set +e
  out=$(bash "$ctl" "$@" 2>&1)
  rc=$?
  set -e
}

run_ctl start zapret
assert_eq "$rc" "0" "start zapret"
assert_file_line "$repo/config" "MODE=zapret" "start: config MODE"
assert_file_line "$conf" "gamefiltertcp=false" "start: conf.env tcp"
assert_file_line "$conf" "gamefilterudp=false" "start: conf.env udp"
assert_file_line "$lastgood" "GAMEFILTER_TCP=false" "start: last-good TCP"
assert_file_line "$lastgood" "GAMEFILTER_UDP=false" "start: last-good UDP"
[[ -f "$mock/zapret.active" ]] || fail "start: сервис не активен"
pass "start сохраняет конфиг и last-good с полями Game Filter"

run_ctl gamefilter tcp
assert_eq "$rc" "0" "gamefilter tcp"
assert_file_line "$repo/config" "GAMEFILTER_TCP=true" "gamefilter tcp: config"
assert_file_line "$repo/config" "GAMEFILTER_UDP=false" "gamefilter tcp: config UDP"
assert_file_line "$conf" "gamefiltertcp=true" "gamefilter tcp: conf.env"
assert_file_line "$conf" "gamefilterudp=false" "gamefilter tcp: conf.env UDP"
assert_file_line "$lastgood" "GAMEFILTER_TCP=true" "gamefilter tcp: last-good TCP"
assert_file_line "$lastgood" "GAMEFILTER_UDP=false" "gamefilter tcp: last-good UDP"
pass "gamefilter tcp применяется и пишется в last-good"

run_ctl gamefilter all
assert_eq "$rc" "0" "gamefilter all"
assert_file_line "$conf" "gamefiltertcp=true" "gamefilter all: conf.env tcp"
assert_file_line "$conf" "gamefilterudp=true" "gamefilter all: conf.env udp"
assert_file_line "$lastgood" "GAMEFILTER_TCP=true" "gamefilter all: last-good tcp"
assert_file_line "$lastgood" "GAMEFILTER_UDP=true" "gamefilter all: last-good udp"
pass "gamefilter all включает оба протокола"

run_ctl status
assert_contains "$out" "gamefilter=all (TCP=true, UDP=true)" "status: отображение Game Filter"

printf '%s\n' "general_alt2.bat" >"$mock/fail-strategy"
run_ctl strategy set general_alt2.bat
assert_eq "$rc" "1" "strategy fail: код возврата при откате"
assert_contains "$out" "возвращаю general_alt11.bat" "strategy fail: лог отката"
assert_file_line "$repo/config" "ZAPRET_STRATEGY=general_alt11.bat" "strategy fail: стратегия восстановлена"
assert_file_line "$repo/config" "GAMEFILTER_TCP=true" "strategy fail: Game Filter TCP сохранён"
assert_file_line "$repo/config" "GAMEFILTER_UDP=true" "strategy fail: Game Filter UDP сохранён"
assert_file_line "$conf" "strategy=general_alt11.bat" "strategy fail: conf.env восстановлен"
assert_file_line "$conf" "gamefiltertcp=true" "strategy fail: conf.env Game Filter TCP сохранён"
[[ -f "$mock/zapret.active" ]] || fail "strategy fail: сервис не восстановлен"
pass "неудачная стратегия откатывает конфиг, сохраняя Game Filter"

run_ctl strategy list
assert_eq "$rc" "0" "strategy list"
assert_contains "$out" "general_alt11.bat" "strategy list: состав"
assert_not_contains "$out" "service.bat" "strategy list: service.bat исключён"

printf '203.0.113.0/24\n' >"$auto"
printf '203.0.113.0/24\n' >"$runtime"
run_ctl ggc update
assert_eq "$rc" "0" "ggc update fallback"
assert_eq "$(cat "$auto")" "203.0.113.0/24" "ggc update: auto сохранён"
assert_file_line "$runtime" "203.0.113.0/24" "ggc update: runtime сохранён"
assert_file_line "$conf" "gamefiltertcp=true" "ggc update: Game Filter не сброшен"
pass "ggc update сохраняет прежний автосписок и перезапускает сервис"

# Регистрация WARP идемпотентна: повторный register не падает с "Old registration".
write_mock "$mock/warp-cli" '#!/usr/bin/env bash
case " ${*:-} " in
  *" registration show "*) exit 0 ;;
  *" registration delete "*) rm -f "$MOCK/reg.present"; exit 0 ;;
  *" registration new "*)
    if [[ -f "$MOCK/reg.present" ]]; then
      echo "Error: Old registration is still around." >&2
      exit 1
    fi
    touch "$MOCK/reg.present"
    exit 0 ;;
esac
exit 0'
touch "$MOCK/reg.present"

run_ctl warp register
assert_eq "$rc" "0" "warp register (уже есть): rc"
assert_contains "$out" "уже зарегистрирован" "warp register (уже есть): сообщение"
assert_not_contains "$out" "Old registration" "warp register (уже есть): без ошибки warp-cli"
pass "warp register идемпотентен при существующей регистрации"

run_ctl warp register --force
assert_eq "$rc" "0" "warp register --force: rc"
[[ -f "$MOCK/reg.present" ]] || fail "warp register --force: регистрация не восстановлена"
assert_contains "$out" "WARP зарегистрирован" "warp register --force: сообщение"
pass "warp register --force перерегистрирует WARP"

run_ctl warp status
assert_eq "$rc" "0" "warp status: rc"
assert_contains "$out" "WARP по шагам" "warp status: заголовок шагов"
assert_contains "$out" "1/4" "warp status: шаг сервиса"
assert_contains "$out" "2/4" "warp status: шаг регистрации"
assert_contains "$out" "4/4" "warp status: шаг соединения"
pass "warp status показывает шаги сервис/регистрация/режим/соединение"

printf 'zapretctl-тесты пройдены.\n'
