#!/usr/bin/env bash
# VPN auto-pause: Happ/Xray TUN, WireGuard/ZT detection, пауза, возобновление.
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

write_mock "$mock/ip" '#!/usr/bin/env bash
if [[ " $* " == *" route show "* ]]; then
  if [[ -f "$MOCK/vpn.active" ]]; then
    iface=$(cat "$MOCK/vpn.iface" 2>/dev/null || echo tun0)
    echo "default via 10.0.0.1 dev $iface metric 10"
  else
    echo "default via 192.168.0.1 dev eth0 metric 100"
  fi
fi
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
  restart|start)
    if [[ "$svc" == zapret-engine.service ]]; then
      touch "$MOCK/zapret.active" "$MOCK/nfqws.running"
    fi
    exit 0 ;;
  daemon-reload|enable|disable|is-enabled) exit 0 ;;
  *) exit 0 ;;
esac'
write_mock "$mock/pgrep" '#!/usr/bin/env bash
if [[ "${1:-}" == "-x" && "${2:-}" == "nfqws" && -f "$MOCK/nfqws.running" ]]; then
  echo 123
  exit 0
fi
exit 1'
write_mock "$mock/curl" '#!/usr/bin/env bash
[[ "${1:-}" == "--version" ]] && { echo "curl 8.8.0 HTTP3"; exit 0; }
exit 1'
write_mock "$mock/getent" '#!/usr/bin/env bash
exit 2'
write_mock "$mock/warp-cli" '#!/usr/bin/env bash
exit 1'
write_mock "$mock/install" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/sleep" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/journalctl" '#!/usr/bin/env bash
exit 0'

export PATH="$mock:$PATH"

cat >"$repo/config" <<'EOF'
MODE=zapret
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
VPN_AUTOPAUSE=true
EOF

guard="$repo/engine/vpn-guard.sh"
watchdog="$repo/engine/watchdog.sh"
marker="$repo/engine/state/vpn-pause.env"

run_guard(){
  set +e
  out=$(bash "$guard" "$@" 2>&1)
  rc=$?
  set -e
}
run_ctl(){
  set +e
  out=$(bash "$repo/zapretctl" "$@" 2>&1)
  rc=$?
  set -e
}
vpn_on(){
  touch "$mock/vpn.active"
}
vpn_off(){
  rm -f "$mock/vpn.active"
}

# 1. Без VPN zapret запускается как обычно.
run_ctl start zapret
assert_eq "$rc" "0" "start zapret: код возврата"
[[ -f "$mock/zapret.active" ]] || fail "start zapret: сервис не активен"
[[ ! -f "$marker" ]] || fail "start zapret: неожиданный VPN-маркер"
pass "без VPN zapret запускается штатно"

# 2. Детект Happ/ZT и WireGuard по default-маршруту через VPN-интерфейс.
vpn_off
run_guard detect
assert_eq "$rc" "1" "detect: без VPN rc"
vpn_on
printf 'wg0\n' >"$mock/vpn.iface"
run_guard detect
assert_eq "$rc" "0" "detect wg0: rc"
assert_eq "$out" "wg0" "detect wg0: интерфейс"
printf 'ztpp6mfwyb\n' >"$mock/vpn.iface"
run_guard detect
assert_eq "$out" "ztpp6mfwyb" "detect zt/happ: интерфейс"
pass "VPN-интерфейсы tun/wg/zt определяются по default-маршруту"

# 3. При появлении VPN активный zapret ставится на паузу.
printf 'tun0\n' >"$mock/vpn.iface"
vpn_on
run_guard sync
assert_eq "$rc" "0" "vpn pause: rc"
[[ ! -f "$mock/zapret.active" && ! -f "$mock/nfqws.running" ]] || fail "vpn pause: zapret не остановлен"
assert_file_contains "$marker" "VPN=tun0" "vpn pause: VPN в маркере"
assert_file_line "$repo/config" "MODE=zapret" "vpn pause: MODE сохранён"
run_ctl status
assert_contains "$out" "на автопаузе" "vpn pause: status"
assert_contains "$out" "VPN: активен (tun0)" "vpn pause: статус VPN"
run_ctl route status
assert_contains "$out" "paused by VPN" "vpn pause: route status"
pass "при активном VPN zapret останавливается и сохраняет желаемый MODE"

# 4. Если zapret перезапустили поверх VPN, guard снова его останавливает.
touch "$mock/zapret.active" "$mock/nfqws.running"
run_guard sync
[[ ! -f "$mock/zapret.active" ]] || fail "vpn re-pause: zapret остался активен"
pass "повторный запуск поверх VPN снова переводится на паузу"

# 5. Watchdog не перезапускает zapret при VPN-паузе.
set +e
bash "$watchdog" >/dev/null 2>&1
wd_rc=$?
set -e
assert_eq "$wd_rc" "0" "watchdog vpn: rc"
[[ -f "$marker" ]] || fail "watchdog vpn: маркер паузы пропал"
[[ ! -f "$mock/zapret.active" ]] || fail "watchdog vpn: zapret запущен поверх VPN"
pass "watchdog уважает VPN-паузу"

# 6. После VPN возобновление требует двух чистых проверок (гистерезис).
vpn_off
run_guard sync
assert_eq "$rc" "0" "vpn resume 1/2: rc"
assert_file_contains "$marker" "CLEAR_COUNT=1" "vpn resume 1/2: счётчик"
[[ ! -f "$mock/zapret.active" ]] || fail "vpn resume 1/2: zapret запущен слишком рано"
run_guard sync
assert_eq "$rc" "0" "vpn resume 2/2: rc"
[[ ! -f "$marker" ]] || fail "vpn resume 2/2: маркер не удалён"
[[ -f "$mock/zapret.active" && -f "$mock/nfqws.running" ]] || fail "vpn resume 2/2: zapret не возобновлён"
assert_file_line "$repo/config" "MODE=zapret" "vpn resume 2/2: MODE сохранён"
pass "после отключения VPN zapret возобновляется после двух чистых проверок"

# 7. start zapret при активном VPN сразу создаёт паузу, не запуская движок.
vpn_on
run_ctl start zapret
assert_eq "$rc" "0" "start under vpn: rc"
assert_contains "$out" "zapret на паузе" "start under vpn: сообщение"
[[ -f "$marker" ]] || fail "start under vpn: нет маркера"
[[ ! -f "$mock/zapret.active" ]] || fail "start under vpn: zapret запущен"
pass "start zapret при VPN сразу уходит в автопаузу"

# 8. VPN_AUTOPAUSE=false отключает автопаузу.
vpn_off
run_guard sync
run_guard sync
[[ -f "$mock/zapret.active" && ! -f "$marker" ]] || fail "подготовка disable: zapret не активен"
sed -i 's/^VPN_AUTOPAUSE=.*/VPN_AUTOPAUSE=false/' "$repo/config"
vpn_on
run_guard sync
assert_eq "$rc" "0" "autopause off: rc"
[[ -f "$mock/zapret.active" ]] || fail "autopause off: zapret не должен останавливаться"
[[ ! -f "$marker" ]] || fail "autopause off: не должно быть маркера"
pass "VPN_AUTOPAUSE=false отключает автопаузу"

# 9. Явный stop снимает VPN-маркер и фиксирует MODE=off.
sed -i 's/^VPN_AUTOPAUSE=.*/VPN_AUTOPAUSE=true/' "$repo/config"
run_guard sync
[[ -f "$marker" && ! -f "$mock/zapret.active" ]] || fail "stop: подготовка паузы не удалась"
run_ctl stop
assert_eq "$rc" "0" "stop из VPN-паузы: rc"
[[ ! -f "$marker" ]] || fail "stop из VPN-паузы: маркер не удалён"
assert_file_line "$repo/config" "MODE=off" "stop из VPN-паузы: MODE=off"
pass "явный stop снимает VPN-паузу и не возобновляет zapret"

printf 'VPN-тесты пройдены.\n'
