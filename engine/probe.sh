#!/usr/bin/env bash
# probe.sh — общий слой сетевых проб и JSON-вывода для zapretctl diagnose.
# Подключается через source; не запускает внешние команды сам по себе.
# shellcheck shell=bash
# shellcheck disable=SC2034

PROBE_UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/126.0 Safari/537.36'
PROBE_CONNECT_TIMEOUT=${ZAPRET_PROBE_CONNECT_TIMEOUT:-5}
PROBE_MAX_TIME=${ZAPRET_PROBE_MAX_TIME:-12}

PROBE_CHECKS_JSON=()
PROBE_CHECK_NAMES=()
PROBE_CHECK_STATUSES=()
PROBE_CHECK_EVIDENCES=()

PROBE_PATH_CURRENT=skip
PROBE_PATH_WARP=skip
PROBE_DNS_POISON=0
PROBE_DNS_MISMATCH=0
PROBE_DNS_FAIL=0
PROBE_VERDICT=UNKNOWN
PROBE_CONFIDENCE=low
PROBE_ACTION=unknown
PROBE_REASON=""
PROBE_SERVICE=""
PROBE_WARP_ENABLED=1
PROBE_TIMESTAMP=""

probe_one_line() {
  local s=$1
  s=${s//$'\n'/ }
  s=${s//$'\r'/}
  printf '%s' "$s"
}

json_escape() {
  local s
  s=$(probe_one_line "$1")
  s=${s//\\/\\\\}
  s=${s//\"/\\\"}
  printf '%s' "$s"
}

probe_reset() {
  PROBE_CHECKS_JSON=()
  PROBE_CHECK_NAMES=()
  PROBE_CHECK_STATUSES=()
  PROBE_CHECK_EVIDENCES=()
  PROBE_PATH_CURRENT=skip
  PROBE_PATH_WARP=skip
  PROBE_DNS_POISON=0
  PROBE_DNS_MISMATCH=0
  PROBE_DNS_FAIL=0
  PROBE_VERDICT=UNKNOWN
  PROBE_CONFIDENCE=low
  PROBE_ACTION=unknown
  PROBE_REASON=""
  PROBE_TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || true)
}

probe_set_path() {
  case "$1" in
    current) PROBE_PATH_CURRENT=$2 ;;
    warp_proxy) PROBE_PATH_WARP=$2 ;;
    *) return 1 ;;
  esac
}

probe_add_check() {
  local name=$1 status=$2 evidence=${3:-}
  local en es ee
  en=$(json_escape "$name")
  es=$(json_escape "$status")
  ee=$(json_escape "$evidence")
  PROBE_CHECK_NAMES+=("$name")
  PROBE_CHECK_STATUSES+=("$status")
  PROBE_CHECK_EVIDENCES+=("$evidence")
  PROBE_CHECKS_JSON+=("$(printf '{"name":"%s","status":"%s","evidence":"%s"}' "$en" "$es" "$ee")")
}

probe_finish() {
  PROBE_VERDICT=$1
  PROBE_CONFIDENCE=$2
  PROBE_ACTION=$3
  PROBE_REASON=${4:-}
}

probe_verdict_exit() {
  case "$PROBE_VERDICT" in
    OK) return 0 ;;
    QUIC_BLOCK|TCP_DPI) return 1 ;;
    DNS_POISON|BAD_GGC|CDN_BLOCK|WARP_OK) return 2 ;;
    *) return 3 ;;
  esac
}

# Разбор результата probe_http_to_file: P_CODE|P_SIZE|P_TIME|P_IP|P_RC.
probe_res_fields() {
  IFS='|' read -r P_CODE P_SIZE P_TIME P_IP P_RC <<<"$1"
  P_CODE=${P_CODE:-000}
  P_SIZE=${P_SIZE:-0}
  P_TIME=${P_TIME:-0}
  P_IP=${P_IP:-}
  P_RC=${P_RC:-1}
}

probe_http_ok() {
  (( ${P_RC:-1} == 0 )) && [[ "${P_CODE:-000}" =~ ^[1-9][0-9][0-9]$ ]]
}

probe_body_contains() {
  local body=$1 pat=$2
  [[ -s "$body" ]] && grep -qiE -- "$pat" "$body" 2>/dev/null
}

probe_http3_supported() {
  command -v curl >/dev/null 2>&1 || return 1
  curl --version 2>/dev/null | grep -qiE 'HTTP3|ngtcp2|nghttp3'
}

probe_warp_available() {
  [[ "${PROBE_WARP_ENABLED:-0}" == 1 ]] || return 1
  command -v systemctl >/dev/null 2>&1 || return 1
  command -v warp-cli >/dev/null 2>&1 || return 1
  systemctl is-active --quiet warp-svc.service 2>/dev/null || return 1
  warp-cli --accept-tos status 2>/dev/null | grep -qi 'Connected'
}

# Выполняет curl и пишет тело в $2; печатает code|size|time|ip|rc.
probe_http_to_file() {
  local url=$1 body=$2
  shift 2
  local out rc code size time ip
  out=$(curl -sS -L --connect-timeout "$PROBE_CONNECT_TIMEOUT" --max-time "$PROBE_MAX_TIME" \
        -A "$PROBE_UA" "$@" -o "$body" \
        -w '%{http_code}|%{size_download}|%{time_total}|%{remote_ip}' "$url" 2>/dev/null)
  rc=$?
  IFS='|' read -r code size time ip <<<"${out:-}"
  printf '%s|%s|%s|%s|%s\n' "${code:-000}" "${size:-0}" "${time:-0}" "${ip:-}" "$rc"
}

probe_quic_to_file() {
  local url=$1 body=$2
  shift 2
  local out rc code size time ip
  out=$(curl -sS -L --http3-only --connect-timeout "$PROBE_CONNECT_TIMEOUT" \
        --max-time "$PROBE_MAX_TIME" -A "$PROBE_UA" "$@" -o "$body" \
        -w '%{http_code}|%{size_download}|%{time_total}|%{remote_ip}' "$url" 2>/dev/null)
  rc=$?
  IFS='|' read -r code size time ip <<<"${out:-}"
  printf '%s|%s|%s|%s|%s\n' "${code:-000}" "${size:-0}" "${time:-0}" "${ip:-}" "$rc"
}

probe_warp_http_to_file() {
  local url=$1 body=$2
  shift 2
  local port=${WARP_PROXY_PORT:-40000}
  probe_http_to_file "$url" "$body" --socks5-hostname "127.0.0.1:$port" "$@"
}

probe_dns_system() {
  getent ahostsv4 "$1" 2>/dev/null | awk 'NR==1{print $1}'
}

probe_dns_doh() {
  local host=$1 body res out=""
  body=$(mktemp)
  res=$(probe_http_to_file "https://cloudflare-dns.com/dns-query?name=$host&type=A" "$body" \
        -H 'accept: application/dns-json')
  probe_res_fields "$res"
  if probe_http_ok; then
    out=$(grep -oE '"data"[[:space:]]*:[[:space:]]*"[0-9.]+"' "$body" 2>/dev/null | head -n1 | \
          grep -oE '[0-9]+(\.[0-9]+){3}' | head -n1)
  fi
  rm -f "$body"
  printf '%s' "${out:-}"
}

probe_check_dns() {
  local host=$1 label=$2 sys doh blocked
  blocked=${DNS_BLOCKED_IP:-78.29.1.40}
  sys=$(probe_dns_system "$host")
  doh=$(probe_dns_doh "$host")
  if [[ -z "$sys" ]]; then
    probe_add_check "$label" fail "system resolver returned no IPv4 for $host"
    PROBE_DNS_FAIL=1
    return 1
  fi
  if [[ "$sys" == "$blocked" ]]; then
    probe_add_check "$label" fail "system DNS returns blocked IP $sys for $host"
    PROBE_DNS_POISON=1
    return 1
  fi
  if [[ -n "$doh" && "$sys" != "$doh" ]]; then
    probe_add_check "$label" warn "answers differ: system=$sys doh=$doh ($host)"
    PROBE_DNS_MISMATCH=1
    return 0
  fi
  probe_add_check "$label" ok "system=$sys doh=${doh:-n/a} ($host)"
  return 0
}

probe_emit_json() {
  local i last
  printf '{\n'
  printf '  "schema": 1,\n'
  printf '  "service": "%s",\n' "$(json_escape "$PROBE_SERVICE")"
  printf '  "timestamp": "%s",\n' "$(json_escape "$PROBE_TIMESTAMP")"
  printf '  "paths": {\n'
  printf '    "current": "%s",\n' "$(json_escape "$PROBE_PATH_CURRENT")"
  printf '    "warp_proxy": "%s"\n' "$(json_escape "$PROBE_PATH_WARP")"
  printf '  },\n'
  printf '  "checks": [\n'
  last=$((${#PROBE_CHECKS_JSON[@]} - 1))
  for ((i = 0; i <= last; i++)); do
    printf '    %s' "${PROBE_CHECKS_JSON[$i]}"
    ((i < last)) && printf ','
    printf '\n'
  done
  printf '  ],\n'
  printf '  "verdict": "%s",\n' "$(json_escape "$PROBE_VERDICT")"
  printf '  "confidence": "%s",\n' "$(json_escape "$PROBE_CONFIDENCE")"
  printf '  "recommendation": {\n'
  printf '    "action": "%s",\n' "$(json_escape "$PROBE_ACTION")"
  printf '    "reason": "%s"\n' "$(json_escape "$PROBE_REASON")"
  printf '  }\n'
  printf '}\n'
}

probe_emit_human() {
  local i mark
  hdr "diagnose: $PROBE_SERVICE"
  for ((i = 0; i < ${#PROBE_CHECK_NAMES[@]}; i++)); do
    case "${PROBE_CHECK_STATUSES[$i]}" in
      ok) mark='[ok]  ' ;;
      fail) mark='[fail]' ;;
      warn) mark='[warn]' ;;
      skip) mark='[skip]' ;;
      *) mark='[?]   ' ;;
    esac
    printf '  %s %-18s %s\n' "$mark" "${PROBE_CHECK_NAMES[$i]}" "${PROBE_CHECK_EVIDENCES[$i]}"
  done
  printf '  пути: current=%s warp_proxy=%s\n' "$PROBE_PATH_CURRENT" "$PROBE_PATH_WARP"
  printf '  вердикт: %s (confidence=%s)\n' "$PROBE_VERDICT" "$PROBE_CONFIDENCE"
  printf '  рекомендация: %s — %s\n' "$PROBE_ACTION" "$PROBE_REASON"
}

probe_save_state() {
  local dir=$1 json_tmp env_tmp
  [[ -n "$dir" ]] || return 0
  if ! mkdir -p "$dir" 2>/dev/null; then
    printf '! не удалось создать каталог состояния: %s\n' "$dir" >&2
    return 0
  fi
  json_tmp=$(mktemp 2>/dev/null) || return 0
  env_tmp=$(mktemp 2>/dev/null) || { rm -f "$json_tmp"; return 0; }
  probe_emit_json >"$json_tmp"
  {
    printf 'SERVICE=%s\n' "$PROBE_SERVICE"
    printf 'VERDICT=%s\n' "$PROBE_VERDICT"
    printf 'CONFIDENCE=%s\n' "$PROBE_CONFIDENCE"
    printf 'ACTION=%s\n' "$PROBE_ACTION"
    printf 'REASON=%s\n' "$(probe_one_line "$PROBE_REASON")"
    printf 'TIMESTAMP=%s\n' "$PROBE_TIMESTAMP"
    printf 'PATH_CURRENT=%s\n' "$PROBE_PATH_CURRENT"
    printf 'PATH_WARP=%s\n' "$PROBE_PATH_WARP"
  } >"$env_tmp"
  if mv -f "$json_tmp" "$dir/diagnose-$PROBE_SERVICE.json" 2>/dev/null && \
     mv -f "$env_tmp" "$dir/diagnose-$PROBE_SERVICE.env" 2>/dev/null; then
    cp -f "$dir/diagnose-$PROBE_SERVICE.json" "$dir/diagnose-latest.json" 2>/dev/null || true
    cp -f "$dir/diagnose-$PROBE_SERVICE.env" "$dir/diagnose-latest.env" 2>/dev/null || true
  else
    rm -f "$json_tmp" "$env_tmp"
  fi
}
