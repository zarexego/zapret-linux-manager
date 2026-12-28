#!/usr/bin/env bash
# engine/watchdog.sh: сеть 1/2, восстановление, откат и лимит рестартов.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"
sandbox_reexec "$@"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
repo="$TMP/repo"
make_sandbox_repo "$repo"
mock="$TMP/mock"
mkdir -p "$mock"
export MOCK="$mock"

watchdog="$repo/engine/watchdog.sh"
state="$repo/engine/state"
mkdir -p "$repo/engine"
cat >"$repo/config" <<'EOF'
MODE=zapret
EOF
cat >"$repo/engine/conf.env" <<'EOF'
interface=any
gamefiltertcp=false
gamefilterudp=false
strategy=general_alt11.bat
firewall_backend=auto
EOF

write_mock "$mock/systemctl" '#!/usr/bin/env bash
cmd=${1:-}; shift || true
svc=${!#:-}
case "$cmd" in
  is-active)
    if [[ "$svc" == zapret-engine.service && -f "$MOCK/core.active" ]]; then
      [[ " $* " == *" --quiet "* ]] || echo active
      exit 0
    fi
    [[ " $* " == *" --quiet "* ]] || echo inactive
    exit 3 ;;
  restart)
    printf "%s\n" "$svc" >>"$MOCK/restarts.log"
    if [[ -f "$MOCK/restart-heals" ]]; then touch "$MOCK/core.active"; fi
    exit 0 ;;
  *) exit 0 ;;
esac'
write_mock "$mock/pgrep" '#!/usr/bin/env bash
if [[ "${1:-}" == "-x" && "${2:-}" == "nfqws" && -f "$MOCK/core.active" ]]; then
  echo 123
  exit 0
fi
exit 1'
write_mock "$mock/nft" '#!/usr/bin/env bash
[[ "${1:-}" == "list" && -f "$MOCK/core.active" ]] && exit 0
exit 1'
write_mock "$mock/ip" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/curl" '#!/usr/bin/env bash
if [[ -f "$MOCK/network.ok" ]]; then printf "200"; else printf "000"; fi
exit 0'
write_mock "$mock/sleep" '#!/usr/bin/env bash
exit 0'
write_mock "$repo/zapretctl" '#!/usr/bin/env bash
[[ "${1:-}" == "rollback" ]] || exit 1
touch "$MOCK/rollback-called"
touch "$MOCK/core.active"
exit 0'

export PATH="$mock:$PATH"

reset_state(){
  rm -rf "$state"
  mkdir -p "$state"
  rm -f "$mock/restarts.log" "$mock/rollback-called" "$mock/restart-heals" \
        "$mock/core.active" "$mock/network.ok"
}
run_wd(){
  set +e
  out=$(bash "$watchdog" 2>&1)
  rc=$?
  set -e
}

# 1. Сетевой сбой: первая проверка ждёт, вторая перезапускает (без лечения).
reset_state
touch "$mock/core.active"
run_wd
assert_eq "$rc" "1" "network 1/2: код возврата"
assert_contains "$out" "сеть недоступна (попытка 1/2)" "network 1/2: лог"
assert_eq "$(cat "$state/watchdog.fails")" "1" "network 1/2: fails"
[[ ! -f "$mock/restarts.log" ]] || fail "network 1/2: не должно быть restart"
pass "сетевой сбой 1/2 откладывает рестарт"

run_wd
assert_eq "$rc" "1" "network 2/2: код возврата"
assert_contains "$out" "fail_count=2" "network 2/2: лог"
assert_eq "$(wc -l <"$mock/restarts.log")" "1" "network 2/2: один restart"
assert_eq "$(wc -l <"$state/watchdog.attempts")" "1" "network 2/2: попытка учтена"
pass "сетевой сбой 2/2 перезапускает сервис"

# 2. Сбой core восстанавливается сразу.
reset_state
touch "$mock/network.ok" "$mock/restart-heals"
run_wd
assert_eq "$rc" "0" "core heal: код возврата"
assert_contains "$out" "сервис восстановлен перезапуском" "core heal: лог"
assert_eq "$(wc -l <"$mock/restarts.log")" "1" "core heal: один restart"
assert_eq "$(wc -l <"$state/watchdog.attempts")" "1" "core heal: попытка учтена"
[[ ! -f "$state/watchdog.fails" ]] || fail "core heal: fails должен очищаться"
[[ -f "$state/watchdog.last-ok" ]] || fail "core heal: last-ok не записан"
pass "сбой core перезапускается с первой проверки"

# 3. Если рестарт не помог — откат на last-good.
reset_state
touch "$mock/network.ok"
cat >"$state/last-good.conf" <<'EOF'
MODE=zapret
ZAPRET_STRATEGY=general_alt11.bat
ZAPRET_INTERFACE=any
GAMEFILTER_TCP=false
GAMEFILTER_UDP=false
WARP_MODE=proxy
EOF
cat >"$repo/engine/conf.env" <<'EOF'
interface=any
gamefiltertcp=false
gamefilterudp=false
strategy=general_alt2.bat
firewall_backend=auto
EOF
run_wd
assert_eq "$rc" "0" "rollback: код возврата"
assert_contains "$out" "сервис восстановлен откатом" "rollback: лог"
[[ -f "$mock/rollback-called" ]] || fail "rollback: zapretctl rollback не вызван"
[[ -f "$state/watchdog.last-ok" ]] || fail "rollback: last-ok не записан"
pass "watchdog откатывается на last-good при неэффективном рестарте"

# 4. Лимит 3 рестарта в час.
reset_state
touch "$mock/network.ok"
now=$(date +%s)
printf '%s\n%s\n%s\n' "$now" "$now" "$now" >"$state/watchdog.attempts"
run_wd
assert_eq "$rc" "1" "limit: код возврата"
assert_contains "$out" "лимит 3 рестарта в час исчерпан" "limit: лог"
[[ ! -f "$mock/restarts.log" ]] || fail "limit: restart не должен вызываться"
assert_eq "$(wc -l <"$state/watchdog.attempts")" "3" "limit: история сохранена"
pass "лимит 3 рестарта в час соблюдается"

printf 'Watchdog-тесты пройдены.\n'
