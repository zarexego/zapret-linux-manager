#!/usr/bin/env bash
# PAC для Telegram Web: генерация, домены, fallback DIRECT, идемпотентность, автоподъём WARP.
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
    if [[ "$svc" == warp-svc.service && -f "$MOCK/warp.active" ]]; then
      [[ " $* " == *" --quiet "* ]] || echo active
      exit 0
    fi
    [[ " $* " == *" --quiet "* ]] || echo inactive
    exit 3 ;;
  start)
    [[ "$svc" == warp-svc.service ]] && { touch "$MOCK/warp.active"; }
    exit 0 ;;
  stop)
    [[ "$svc" == warp-svc.service ]] && rm -f "$MOCK/warp.active"
    exit 0 ;;
  *) exit 0 ;;
esac'
write_mock "$mock/warp-cli" '#!/usr/bin/env bash
case "${1:-}" in
  --accept-tos)
    shift
    case "${1:-}" in
      status) echo "Status update: ${MOCK_STATUS:-Disconnected}"; exit 0 ;;
      registration) exit 0 ;;
      mode) exit 0 ;;
      proxy) exit 0 ;;
      connect) echo Connected >"$MOCK/warp.conn"; exit 0 ;;
      disconnect) rm -f "$MOCK/warp.conn"; exit 0 ;;
    esac ;;
  registration) exit 0 ;;
  status) echo "Status update: ${MOCK_STATUS:-Disconnected}"; exit 0 ;;
esac
exit 0'
write_mock "$mock/ss" '#!/usr/bin/env bash
[[ -f "$MOCK/socks.lstn" ]] && echo "LISTEN 0 128 127.0.0.1:40000 0.0.0.0:*"
exit 0'
write_mock "$mock/sleep" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/journalctl" '#!/usr/bin/env bash
exit 0'
write_mock "$mock/getent" '#!/usr/bin/env bash
exit 2'
write_mock "$mock/install" '#!/usr/bin/env bash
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
ctl="$repo/zapretctl"
pac="$repo/engine/state/tg-web.pac"

run_ctl(){
  set +e
  out=$(bash "$ctl" "$@" 2>&1)
  rc=$?
  set -e
}

# 1. status без файла и без WARP.
run_ctl pac status
assert_eq "$rc" "0" "pac status (пусто): rc"
assert_contains "$out" "PAC: не сгенерирован" "pac status: нет файла"
assert_contains "$out" "WARP: не подключён" "pac status: WARP выкл"
assert_contains "$out" "не слушает" "pac status: SOCKS5 выкл"
pass "pac status отражает отсутствие PAC и WARP"

# 2. path печатает путь.
run_ctl pac path
assert_eq "$out" "$pac" "pac path: путь"
pass "pac path печатает путь PAC"

# 3. on поднимает WARP, генерирует PAC, идемпотентен.
touch "$MOCK/socks.lstn"
run_ctl pac on
assert_eq "$rc" "0" "pac on: rc"
[[ -f "$pac" ]] || fail "pac on: файл не создан"
[[ -f "$MOCK/warp.active" ]] || fail "pac on: warp-svc не запущен"
assert_file_contains "$pac" "function FindProxyForURL(url, host)" "pac on: заголовок функции"
for d in telegram.org t.me telegram.me telesco.pe; do
  assert_file_contains "$pac" "dnsDomainIs(host, \".$d\")" "pac on: домен $d"
done
assert_file_contains "$pac" "SOCKS5 127.0.0.1:40000; DIRECT" "pac on: SOCKS5 порт"
assert_file_line "$pac" '  return "DIRECT";' "pac on: fallback DIRECT"
assert_contains "$out" "PAC готов" "pac on: сообщение"
pass "pac on поднимает WARP и генерирует PAC с нужными доменами"

# 4. Идемпотентность: повторный on не перезаписывает файл.
mtime_before=$(stat -c %Y "$pac" 2>/dev/null || stat -f %m "$pac")
sleep 1
run_ctl pac on
assert_eq "$rc" "0" "pac on повтор: rc"
mtime_after=$(stat -c %Y "$pac" 2>/dev/null || stat -f %m "$pac")
assert_eq "$mtime_after" "$mtime_before" "pac on: идемпотентность (mtime)"
pass "pac on идемпотентен (файл не переписывается)"

# 5. status после on.
run_ctl pac status
assert_contains "$out" "PAC: $pac" "pac status после on: файл"
assert_contains "$out" "SOCKS5: 127.0.0.1:40000 слушает" "pac status после on: SOCKS5"
pass "pac status подтверждает готовый PAC и слушающий SOCKS5"

# 6. off удаляет файл.
run_ctl pac off
assert_eq "$rc" "0" "pac off: rc"
[[ ! -f "$pac" ]] || fail "pac off: файл не удалён"
pass "pac off удаляет PAC"

printf 'PAC-тесты пройдены.\n'
