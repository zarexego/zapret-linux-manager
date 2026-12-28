#!/usr/bin/env bash
# Диагностика, advise, route и report на фикстурах без сети.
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

cat >"$mock/curl" <<'EOF'
#!/usr/bin/env bash
out=""; fmt=""; url=""; route=current; quic=0; range=0
if [[ "${1:-}" == "--version" ]]; then
  echo "curl 8.8.0 HTTP3"
  exit 0
fi
while (($#)); do
  case "$1" in
    -o) out=$2; shift 2 ;;
    -w) fmt=$2; shift 2 ;;
    -A|-H|--connect-timeout|--max-time) shift 2 ;;
    -r) range=1; shift 2 ;;
    --socks5-hostname) route=warp; shift 2 ;;
    --http3-only) quic=1; shift ;;
    -*) shift ;;
    *) url=$1; shift ;;
  esac
done
mode=$(cat "$MOCK/curl.mode" 2>/dev/null || echo ok)
if [[ "$url" == *cloudflare-dns.com/dns-query* ]]; then
  data=203.0.113.10
  case "$url" in
    *name=www.youtube.com*) data=142.250.1.1; [[ "$mode" == dns_mismatch ]] && data=142.250.1.2 ;;
    *name=www.instagram.com*) data=157.240.1.1 ;;
    *name=steamcommunity.com*) data=23.1.1.1 ;;
  esac
  [[ -n "$out" ]] && printf '{"Status":0,"Answer":[{"data":"%s"}]}\n' "$data" >"$out"
  printf '200|100|0.010|1.1.1.1\n'
  exit 0
fi
emit() {
  local code=$1 size=$2 ip=$3 body=${4:-}
  [[ -n "$out" ]] && printf '%s' "$body" >"$out"
  printf '%s|%s|0.010|%s\n' "$code" "$size" "$ip"
  exit 0
}
fail_emit() {
  [[ -n "$out" ]] && : >"$out"
  printf '000|0|0|\n'
  exit 7
}
yt_body='{"serverAbrStreamingUrl":"https://rr1---sn-test.googlevideo.com/videoplayback?x=1\u0026y=2"}'
case "$url" in
  *youtube.com/watch*)
    if [[ "$route" == warp ]]; then
      case "$mode" in
        page_quic_skip) ;;
      esac
      emit 200 1200 10.10.0.1 "$yt_body"
    fi
    case "$mode" in
      badggc|quic_block|no_ggc)
        if [[ "$mode" == no_ggc ]]; then emit 200 1000 10.0.0.1 "youtube page"; fi
        emit 200 1200 10.0.0.1 "$yt_body" ;;
      steam_cdn|dns_poison) emit 200 1200 10.0.0.1 "$yt_body" ;;
      page_fail) fail_emit ;;
      *) emit 200 1200 10.0.0.1 "$yt_body" ;;
    esac
    ;;
  *googlevideo.com/videoplayback*)
    if [[ "$url" != https://rr1---sn-test.googlevideo.com/videoplayback* ]]; then fail_emit; fi
    if [[ "$route" == warp ]]; then emit 206 1024 10.10.0.2 "video"; fi
    case "$mode" in
      badggc) fail_emit ;;
      quic_block) if (( quic )); then fail_emit; else emit 206 1024 10.0.0.2 "video"; fi ;;
      *) emit 206 1024 10.0.0.2 "video" ;;
    esac
    ;;
  *steamcommunity.com/workshop*)
    if [[ "$route" == warp ]]; then emit 200 2000 10.10.0.3 "steamcommunity workshop steam"; fi
    case "$mode" in
      page_fail) fail_emit ;;
      *) emit 200 2000 10.0.0.3 "steamcommunity workshop steam" ;;
    esac
    ;;
  *api.steampowered.com/ISteamWebAPIUtil*)
    if [[ "$route" == warp ]]; then emit 200 300 10.10.0.4 '{"servertime":1,"steam":"ok"}'; fi
    case "$mode" in
      steam_cdn) fail_emit ;;
      *) emit 200 300 10.0.0.4 '{"servertime":1,"steam":"ok"}' ;;
    esac
    ;;
  *cdn.akamai.steamstatic.com*)
    if [[ "$route" == warp ]]; then emit 200 5000 10.10.0.5 "jpegdata"; fi
    case "$mode" in
      steam_cdn) fail_emit ;;
      page_fail) fail_emit ;;
      *) emit 200 5000 10.0.0.5 "jpegdata" ;;
    esac
    ;;
  *) emit 200 100 10.0.0.9 "ok" ;;
esac
EOF
chmod +x "$mock/curl"

write_mock "$mock/ip" '#!/usr/bin/env bash
exit 0'
cat >"$mock/getent" <<'EOF'
#!/usr/bin/env bash
mode=$(cat "$MOCK/curl.mode" 2>/dev/null || echo ok)
ip=203.0.113.10
case "$*" in
  *www.youtube.com*) ip=142.250.1.1 ;;
  *www.instagram.com*) ip=157.240.1.1 ;;
  *steamcommunity.com*) ip=23.1.1.1 ;;
esac
if [[ "$mode" == dns_poison ]]; then
  case "$*" in
    *www.youtube.com*|*www.instagram.com*) ip=78.29.1.40 ;;
  esac
fi
printf '%s STREAM test\n' "$ip"
EOF
chmod +x "$mock/getent"

cat >"$mock/systemctl" <<'EOF'
#!/usr/bin/env bash
cmd=${1:-}; shift || true
svc=${!#:-}
case "$cmd" in
  is-active)
    if [[ "$svc" == warp-svc.service && -f "$MOCK/warp.active" ]]; then
      [[ " $* " == *" --quiet "* ]] || echo active
      exit 0
    fi
    if [[ "$svc" == zapret-engine.service && -f "$MOCK/zapret.active" ]]; then
      [[ " $* " == *" --quiet "* ]] || echo active
      exit 0
    fi
    [[ " $* " == *" --quiet "* ]] || echo inactive
    exit 3 ;;
  start)
    [[ "$svc" == warp-svc.service ]] && touch "$MOCK/warp.active"
    exit 0 ;;
  restart)
    if [[ "$svc" == zapret-engine.service ]]; then
      cur=$(awk -F= '$1=="MODE"{print $2}' "$TEST_ROOT/config" 2>/dev/null || true)
      if [[ -f "$MOCK/fail-mode" && "$cur" == "$(cat "$MOCK/fail-mode")" ]]; then
        rm -f "$MOCK/zapret.active" "$MOCK/nfqws.running"
        exit 1
      fi
      touch "$MOCK/zapret.active" "$MOCK/nfqws.running"
    fi
    exit 0 ;;
  stop)
    if [[ "$svc" == zapret-engine.service ]]; then rm -f "$MOCK/zapret.active" "$MOCK/nfqws.running"; fi
    if [[ "$svc" == warp-svc.service ]]; then rm -f "$MOCK/warp.active"; fi
    exit 0 ;;
  daemon-reload|enable|disable|is-enabled) exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$mock/systemctl"
cat >"$mock/warp-cli" <<'EOF'
#!/usr/bin/env bash
args="$*"
case "$args" in
  *status*) if [[ -f "$MOCK/warp.active" ]]; then echo "Status update: Connected"; exit 0; fi; exit 0 ;;
  *registration*) exit 0 ;;
  *) exit 0 ;;
esac
EOF
chmod +x "$mock/warp-cli"
cat >"$mock/pgrep" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "-x" && "${2:-}" == "nfqws" && -f "$MOCK/nfqws.running" ]] && { echo 123; exit 0; }
exit 1
EOF
chmod +x "$mock/pgrep"
cat >"$mock/pkill" <<'EOF'
#!/usr/bin/env bash
rm -f "$MOCK/nfqws.running"
exit 0
EOF
chmod +x "$mock/pkill"
cat >"$mock/sleep" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$mock/sleep"
cat >"$mock/journalctl" <<'EOF'
#!/usr/bin/env bash
echo "journal line"
exit 0
EOF
chmod +x "$mock/journalctl"
cat >"$mock/install" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$mock/install"

export PATH="$mock:$PATH"
touch "$mock/warp.active"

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
EOF
ctl="$repo/zapretctl"
conf="$repo/config"

run_ctl(){
  set +e
  out=$(bash "$ctl" "$@" 2>&1)
  rc=$?
  set -e
}
assert_json(){
  if command -v python3 >/dev/null 2>&1; then
    printf '%s' "$1" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["schema"]==1; assert "verdict" in d and "recommendation" in d' || fail "невалидный JSON"
  fi
}

# Готовим last-good и активный zapret для проверки route apply.
run_ctl start zapret
assert_eq "$rc" "0" "start zapret"
[[ -f "$repo/engine/state/last-good.conf" ]] || fail "нет last-good после start"

printf 'badggc\n' >"$mock/curl.mode"
run_ctl diagnose youtube --json --no-warp
assert_eq "$rc" "2" "diagnose badggc: код возврата"
assert_json "$out"
assert_contains "$out" '"checks": [' "diagnose badggc: список проверок"
assert_contains "$out" '"name":"dns"' "diagnose badggc: DNS-проверка"
assert_contains "$out" '"verdict": "BAD_GGC"' "diagnose badggc: вердикт"
assert_contains "$out" '"action": "warp_proxy_pac"' "diagnose badggc: рекомендация"
assert_contains "$out" '"warp_proxy": "skip"' "diagnose --no-warp: путь WARP пропущен"
pass "diagnose youtube (--json --no-warp) классифицирует плохой GGC и рекомендует PAC/WARP"

run_ctl diagnose youtube --json
assert_eq "$rc" "2" "diagnose badggc + WARP: код возврата"
assert_json "$out"
assert_contains "$out" '"verdict": "BAD_GGC"' "diagnose badggc + WARP: вердикт"
assert_contains "$out" '"warp_proxy": "ok"' "diagnose badggc + WARP: путь WARP работает"
assert_contains "$out" 'warp_ggc' "diagnose badggc + WARP: проверка WARP GGC"
[[ -f "$repo/engine/state/diagnose-youtube.json" ]] || fail "не сохранено состояние diagnose youtube"
assert_file_line "$repo/engine/state/diagnose-latest.env" "SERVICE=youtube" "diagnose: latest env"
pass "diagnose youtube с WARP подтверждает BAD_GGC по двум путям и сохраняет состояние"

run_ctl advise --json
assert_eq "$rc" "0" "advise --json: код возврата"
assert_json "$out"
assert_contains "$out" '"service": "youtube"' "advise --json: сервис"
assert_contains "$out" '"action": "warp_proxy_pac"' "advise --json: действие"
pass "advise --json читает последнюю диагностику"

cp "$conf" "$TMP/config.before-plan"
run_ctl route plan --profile auto --service youtube
assert_eq "$rc" "0" "route plan auto: код возврата"
assert_contains "$out" "warp-proxy" "route plan auto: цель"
assert_contains "$out" "MODE: zapret -> warp-proxy" "route plan auto: изменение MODE"
cmp -s "$conf" "$TMP/config.before-plan" || fail "route plan изменил config"
pass "route plan --profile auto показывает план и ничего не меняет"

run_ctl route apply --profile auto --service youtube < /dev/null
assert_eq "$rc" "1" "route apply без --yes: код возврата"
assert_contains "$out" "требуется подтверждение --yes" "route apply без --yes: сообщение"
cmp -s "$conf" "$TMP/config.before-plan" || fail "route apply без --yes изменил config"
pass "route apply без --yes в non-TTY требует подтверждение и не меняет систему"

printf 'warp-proxy\n' >"$mock/fail-mode"
run_ctl route apply --profile auto --service youtube --yes
assert_eq "$rc" "1" "route apply rollback: код возврата"
assert_contains "$out" "откат выполнен" "route apply rollback: сообщение отката"
assert_file_line "$conf" "MODE=zapret" "route apply rollback: MODE восстановлен"
assert_file_line "$conf" "WARP_MODE=proxy" "route apply rollback: WARP_MODE восстановлен"
pass "route apply откатывается на last-good при ошибке применения"

rm -f "$mock/fail-mode"
run_ctl route apply --profile auto --service youtube --yes
assert_eq "$rc" "0" "route apply auto: код возврата"
assert_file_line "$conf" "MODE=warp-proxy" "route apply auto: MODE"
assert_file_line "$conf" "WARP_MODE=proxy" "route apply auto: WARP_MODE"
assert_file_line "$repo/engine/state/last-good.conf" "MODE=warp-proxy" "route apply auto: last-good"
pass "route apply --profile auto применяет warp-proxy и обновляет last-good"

run_ctl route plan --profile auto --service youtube
assert_eq "$rc" "0" "route plan auto после применения: код возврата"
assert_contains "$out" "изменения не требуются" "route plan auto после применения: noop"
pass "route plan auto не предлагает повторно применять уже активный профиль"

printf 'steam_cdn\n' >"$mock/curl.mode"
run_ctl diagnose steam --json
assert_eq "$rc" "2" "diagnose steam CDN: код возврата"
assert_json "$out"
assert_contains "$out" '"verdict": "CDN_BLOCK"' "diagnose steam CDN: вердикт"
assert_contains "$out" '"action": "warp_proxy"' "diagnose steam CDN: рекомендация"
assert_contains "$out" '"current": "fail"' "diagnose steam CDN: текущий путь fail"
assert_contains "$out" '"warp_proxy": "ok"' "diagnose steam CDN: путь WARP ok"
pass "diagnose steam отличает рабочий HTML от сломанных API/CDN"

printf 'dns_poison\n' >"$mock/curl.mode"
run_ctl diagnose dns --json
assert_eq "$rc" "2" "diagnose dns poison: код возврата"
assert_json "$out"
assert_contains "$out" '"verdict": "DNS_POISON"' "diagnose dns poison: вердикт"
assert_contains "$out" '"action": "dns_on"' "diagnose dns poison: рекомендация"
pass "diagnose dns обнаруживает подмену IP и рекомендует DoT/DoH"

printf 'dns_mismatch\n' >"$mock/curl.mode"
run_ctl diagnose dns --json
assert_eq "$rc" "0" "diagnose dns mismatch: код возврата"
assert_contains "$out" '"verdict": "OK"' "diagnose dns mismatch: не считает балансировку подменой"
assert_contains "$out" '"status":"warn"' "diagnose dns mismatch: предупреждение о расхождении"
pass "diagnose dns не путает разные публичные A-записи с подменой DNS"

printf 'no_ggc\n' >"$mock/curl.mode"
run_ctl diagnose youtube --no-warp
assert_eq "$rc" "3" "diagnose unknown: код возврата"
assert_contains "$out" 'вердикт: UNKNOWN' "diagnose unknown: вердикт"
assert_contains "$out" 'рекомендация: unknown' "diagnose unknown: рекомендация"
pass "diagnose возвращает UNKNOWN и код 3 при недостатке данных"

printf 'badggc\n' >"$mock/curl.mode"
run_ctl diagnose youtube --no-warp
assert_eq "$rc" "2" "подготовка report: diagnose"
printf '\nWARP_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz1234567890\nNOTE=https://example.com/?token=supersecret123\nCookie: session=abcdef\nMAC_TEST=AA:BB:CC:DD:EE:FF\nPUBLIC_IP=8.8.8.8\n' >>"$conf"
report="$TMP/report.tar.gz"
run_ctl report --output "$report" --no-logs
assert_eq "$rc" "0" "report: код возврата"
[[ -f "$report" ]] || fail "report: файл не создан"
extract="$TMP/report-out"
mkdir -p "$extract"
tar -xzf "$report" -C "$extract"
[[ -f "$extract/summary.txt" ]] || fail "report: нет summary.txt"
[[ -f "$extract/config.sanitized" ]] || fail "report: нет конфига"
grep -RInE 'ghp_abcdefghijklmnopqrstuvwxyz1234567890|supersecret123|abcdef|AA:BB:CC:DD:EE:FF|8\.8\.8\.8|78\.29\.1\.40' "$extract" && fail "report: найдены секреты/IP/MAC"
grep -qE '\[REDACTED\]|\[IP\]|\[MAC\]' "$extract/config.sanitized" || fail "report: санитайзер не сработал"
run_ctl report --output "$report" --no-logs
assert_eq "$rc" "1" "report: отказ перезаписывать файл"
assert_contains "$out" "уже существует" "report: сообщение о существующем файле"
pass "report создаёт архив без секретов, IP и MAC и не перезаписывает файл"

printf 'Diagnose-тесты пройдены.\n'
