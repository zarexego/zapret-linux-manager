#!/usr/bin/env bash
# tune.sh: --apply, откат при неудачном рестарте и сохранение Game Filter.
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

write_mock "$mock/curl" '#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
  echo "curl 8.8.0 HTTP3"
  exit 0
fi
out=""; fmt=""; url=""
while (($#)); do
  case "$1" in
    -o) out=$2; shift 2 ;;
    -w) fmt=$2; shift 2 ;;
    -A|-H|--connect-timeout|--max-time) shift 2 ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
if [[ "$url" == *youtube.com/watch* && -n "$out" ]]; then
  printf "%s\n" "{\"serverAbrStreamingUrl\":\"https://rr1---sn-test.googlevideo.com/videoplayback?x=1\\u0026y=2\"}" >"$out"
elif [[ -n "$out" ]]; then
  printf "ok youtube discord instagram\n" >"$out"
fi
[[ -n "$fmt" ]] && echo "200|100000|0.050|2000"
exit 0'
write_mock "$mock/ip" '#!/usr/bin/env bash
exit 0'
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
  stop)
    if [[ "$svc" == zapret-engine.service ]]; then
      rm -f "$MOCK/zapret.active" "$MOCK/nfqws.running"
    fi
    exit 0 ;;
  start|restart)
    if [[ "$svc" == zapret-engine.service ]]; then
      strat=$(awk -F= "\$1==\"strategy\"{print \$2}" "$TEST_ROOT/engine/conf.env" 2>/dev/null || true)
      fail=""
      [[ -f "$MOCK/fail-strategy" ]] && fail=$(cat "$MOCK/fail-strategy")
      if [[ -n "$fail" && "$strat" == "$fail" ]]; then
        rm -f "$MOCK/zapret.active" "$MOCK/nfqws.running"
      else
        touch "$MOCK/zapret.active" "$MOCK/nfqws.running"
      fi
    fi
    exit 0 ;;
  *) exit 0 ;;
esac'
write_mock "$mock/pgrep" '#!/usr/bin/env bash
if [[ "${1:-}" == "-x" && "${2:-}" == "nfqws" && -f "$MOCK/nfqws.running" ]]; then
  echo 123
  exit 0
fi
exit 1'
write_mock "$mock/pkill" '#!/usr/bin/env bash
rm -f "$MOCK/nfqws.running"
exit 0'
write_mock "$mock/sleep" '#!/usr/bin/env bash
exec /bin/sleep 0.1'

# Лёгкая заглушка движка: стратегия всегда «запускается» на этапе пробы.
write_mock "$repo/engine/service.sh" '#!/usr/bin/env bash
case "${1:-}" in
  run)
    strat=""
    while (($#)); do
      case "$1" in
        -s) strat=$2; shift 2 ;;
        *) shift ;;
      esac
    done
    printf "%s\n" "$strat" >>"$MOCK/runs.log"
    touch "$MOCK/nfqws.running"
    exit 0 ;;
  kill|stop)
    rm -f "$MOCK/nfqws.running"
    exit 0 ;;
  *) exit 0 ;;
esac'

cat >"$repo/config" <<'EOF'
MODE=zapret
ZAPRET_DIR=${ROOT}/engine
ZAPRET_SERVICE=zapret-engine.service
ZAPRET_STRATEGY=general_alt11.bat
ZAPRET_INTERFACE=any
GAMEFILTER_TCP=true
GAMEFILTER_UDP=false
WARP_MODE=proxy
WARP_PROXY_PORT=40000
DOT_RESOLVERS="1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com"
DNS_BLOCKED_IP=78.29.1.40
EOF
cat >"$repo/engine/conf.env" <<'EOF'
interface=any
gamefiltertcp=true
gamefilterudp=false
strategy=general_alt11.bat
firewall_backend=auto
EOF
printf 'general_alt11.bat\n' >"$repo/engine/zapret-latest/lists/ipset-ggc.txt"
start_unit="$TMP/zapret-engine.service"
: >"$start_unit"
export ZAPRET_ENGINE_UNIT="$start_unit"
export PATH="$mock:$PATH"

run_tune(){
  set +e
  out=$(bash "$repo/tune.sh" run --profile default --strategies general_alt2.bat \
        --wait 0.1 --parallel 6 --apply 2>&1)
  rc=$?
  set -e
}

conf="$repo/engine/conf.env"
lastgood="$repo/engine/state/last-good.conf"

# Первый прогон: проба успешна, но применение general_alt2.bat не поднимается.
touch "$mock/zapret.active" "$mock/nfqws.running"
printf 'general_alt2.bat\n' >"$mock/fail-strategy"
run_tune
assert_eq "$rc" "0" "tune rollback: код возврата"
assert_contains "$out" "лучшая стратегия: general_alt2.bat" "tune rollback: выбор стратегии"
assert_contains "$out" "откат выполнен" "tune rollback: сообщение об откате"
assert_file_line "$repo/config" "ZAPRET_STRATEGY=general_alt11.bat" "tune rollback: config восстановлен"
assert_file_line "$repo/config" "GAMEFILTER_TCP=true" "tune rollback: config TCP"
assert_file_line "$repo/config" "GAMEFILTER_UDP=false" "tune rollback: config UDP"
assert_file_line "$conf" "strategy=general_alt11.bat" "tune rollback: conf.env strategy"
assert_file_line "$conf" "gamefiltertcp=true" "tune rollback: conf.env TCP"
assert_file_line "$lastgood" "GAMEFILTER_TCP=true" "tune rollback: last-good TCP"
assert_file_line "$lastgood" "GAMEFILTER_UDP=false" "tune rollback: last-good UDP"
[[ -f "$mock/zapret.active" && -f "$mock/nfqws.running" ]] || fail "tune rollback: сервис не восстановлен"
pass "tune --apply откатывает неудачное применение, сохраняя Game Filter"

# Второй прогон: применение проходит, last-good обновляется с полями Game Filter.
rm -f "$mock/fail-strategy"
touch "$mock/zapret.active" "$mock/nfqws.running"
run_tune
assert_eq "$rc" "0" "tune apply: код возврата"
assert_contains "$out" "применено: strategy=general_alt2.bat" "tune apply: лог"
assert_file_line "$repo/config" "ZAPRET_STRATEGY=general_alt2.bat" "tune apply: config strategy"
assert_file_line "$repo/config" "GAMEFILTER_TCP=true" "tune apply: config TCP"
assert_file_line "$conf" "strategy=general_alt2.bat" "tune apply: conf.env strategy"
assert_file_line "$conf" "gamefiltertcp=true" "tune apply: conf.env TCP"
assert_file_line "$lastgood" "ZAPRET_STRATEGY=general_alt2.bat" "tune apply: last-good strategy"
assert_file_line "$lastgood" "GAMEFILTER_TCP=true" "tune apply: last-good TCP"
assert_file_line "$lastgood" "GAMEFILTER_UDP=false" "tune apply: last-good UDP"
pass "tune --apply обновляет конфиг и last-good с Game Filter"

printf 'Tune-тесты пройдены.\n'
