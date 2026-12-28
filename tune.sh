#!/usr/bin/env bash
#
# tune.sh — многопрофильный подбор стратегий zapret.
# Тестирует каждую стратегию (.bat) против каталога сервисов (services.list):
# YouTube (в т.ч. CDN/QUIC), Discord, Instagram, X, Telegram, ChatGPT и др.
#
# Использование:
#   tune.sh list
#   tune.sh probe [--profile P]                 проверить текущую сеть (без root)
#   tune.sh run   [--profile P] [--strategies a,b] [--limit N] [--apply] [--wait SEC] [--parallel N]
#
# Профили: default | youtube | discord | social | media | ai | misc | all
#
set -uo pipefail

ORIG_ARGS=("$@")
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
ROOT="$(cd "$(dirname "$SELF")" && pwd)"
CONF="${ZAPRETCTL_CONF:-$ROOT/config}"
SERVICES_FILE="$ROOT/services.list"
RESULTS_DIR="$ROOT/results"

ZAPRET_DIR="$ROOT/engine"
ZAPRET_SERVICE=zapret-engine.service
ZAPRET_INTERFACE=any
ENGINE_UNIT="${ZAPRET_ENGINE_UNIT:-/etc/systemd/system/zapret-engine.service}"

# shellcheck disable=SC1090
[[ -f "$CONF" ]] && source "$CONF"
GAMEFILTER_TCP="${GAMEFILTER_TCP:-false}"
GAMEFILTER_UDP="${GAMEFILTER_UDP:-false}"

CURL_HTTP3=0
if grep -qiE 'HTTP3|ngtcp2|nghttp3' <<<"$(curl --version 2>/dev/null)"; then CURL_HTTP3=1; fi
YT_PROBE_VIDEO_ID="${ZAPRET_GGC_VIDEO_ID:-jNQXAC9IVRw}"
UA_BROWSER='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/126.0 Safari/537.36'
STATE_DIR="$ROOT/engine/state"
TUNE_LOCK="$STATE_DIR/tune.lock"
GGC_CACHE="$STATE_DIR/yt-probe.url"

if [[ -t 1 ]]; then R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; D=$'\e[2m'; N=$'\e[0m'; else R=; G=; Y=; B=; D=; N=; fi
msg(){ printf '%s\n' "$*"; }
ok(){ printf '%s✔%s %s\n' "$G" "$N" "$*"; }
warn(){ printf '%s!%s %s\n' "$Y" "$N" "$*"; }
err(){ printf '%s✘%s %s\n' "$R" "$N" "$*"; }
hdr(){ printf '%s== %s ==%s\n' "$B" "$*" "$N"; }
die(){ err "$*"; exit 1; }

case "$GAMEFILTER_TCP" in true|false) ;; *) die "config: GAMEFILTER_TCP должен быть true/false" ;; esac
case "$GAMEFILTER_UDP" in true|false) ;; *) die "config: GAMEFILTER_UDP должен быть true/false" ;; esac

need_root(){ [[ ${EUID:-$(id -u)} -eq 0 ]] || exec sudo -- "$SELF" "${ORIG_ARGS[@]}"; }

# --- параметры -------------------------------------------------------------
PROFILE=default
STRATEGIES_ARG=""
LIMIT=0
APPLY=0
WAIT=2
PARALLEL=6
ACTION="run"

# --- сервисы (параллельные массивы) ---------------------------------------
S_ID=(); S_NAME=(); S_URL=(); S_PROTO=(); S_OKC=(); S_MIN=(); S_KW=(); S_W=(); S_GRP=()

load_services(){
  local profile="$1"
  S_ID=(); S_NAME=(); S_URL=(); S_PROTO=(); S_OKC=(); S_MIN=(); S_KW=(); S_W=(); S_GRP=()
  [[ -f "$SERVICES_FILE" ]] || die "нет каталога сервисов: $SERVICES_FILE"
  local id name url proto okc minb kw w grp
  while IFS='|' read -r id name url proto okc minb kw w grp; do
    [[ -z "$id" || "$id" == \#* ]] && continue
    if [[ -n "$profile" && "$profile" != all ]]; then
      [[ ",$grp," == *",$profile,"* ]] || continue
    fi
    S_ID+=("$id"); S_NAME+=("$name"); S_URL+=("$url"); S_PROTO+=("${proto:-tcp}")
    S_OKC+=("${okc:-any}"); S_MIN+=("${minb:-0}"); S_KW+=("${kw:-}"); S_W+=("${w:-1}"); S_GRP+=("$grp")
  done < "$SERVICES_FILE"
  ((${#S_ID[@]})) || die "для профиля '$profile' нет сервисов"
}

# --- проверка одного сервиса ----------------------------------------------
# печатает: code|size|time|speed|ok
probe_one(){
  local i=$1 url="${S_URL[$1]}" proto="${S_PROTO[$1]}"
  local extra=() tmp; tmp=$(mktemp)
  local is_sabr=0
  case "$proto" in
    quic)
      if (( CURL_HTTP3 == 0 )); then
        rm -f "$tmp"; printf '000|0|0|0|0\n'; return
      fi
      extra+=(--http3-only)
      ;;
    quic_sabr)
      if (( CURL_HTTP3 == 0 )); then
        rm -f "$tmp"; printf '000|0|0|0|0\n'; return
      fi
      extra+=(--http3-only -H 'Range: bytes=0-65535')
      is_sabr=1
      ;;
  esac
  local out rc code size time speed ok=0
  out=$(curl -sS -L --connect-timeout 5 --max-time 12 -A "$UA_BROWSER" \
        "${extra[@]}" -o "$tmp" \
        -w '%{http_code}|%{size_download}|%{time_total}|%{speed_download}' "$url" 2>/dev/null)
  rc=$?
  IFS='|' read -r code size time speed <<<"${out:-}"
  code=${code:-000}; size=${size:-0}; time=${time:-0}; speed=${speed:-0}
  if (( is_sabr )); then
    # SABR endpoint may answer 400/403 without a valid player session; any
    # HTTP response over QUIC proves the GGC path is alive and not DPI-dropped.
    if [[ "$rc" -eq 0 && "$code" != 000 && "$code" -ge 100 ]]; then ok=1; fi
  elif [[ "$rc" -eq 0 || "$code" != 000 ]]; then
    if [[ "${S_OKC[$i]}" == any ]]; then
      [[ "$code" != 000 && "$code" -ge 100 ]] && ok=1
    else
      local c
      for c in ${S_OKC[$i]//,/ }; do [[ "$code" == "$c" ]] && { ok=1; break; }; done
    fi
    if (( ok )) && [[ "${S_MIN[$i]}" -gt 0 ]]; then
      (( ${size%.*} >= S_MIN[i] )) || ok=0
    fi
    if (( ok )) && [[ -n "${S_KW[$i]}" ]]; then
      grep -qi -- "${S_KW[$i]}" "$tmp" 2>/dev/null || ok=0
    fi
  fi
  rm -f "$tmp"
  printf '%s|%s|%s|%s|%s\n' "$code" "$size" "$time" "$speed" "$ok"
}

RES_OK=(); RES_CODE=(); RES_TIME=(); PROBE_SCORE=0; PROBE_OKN=0; PROBE_TIME=0
probe_all(){
  local n=${#S_ID[@]} i tmpd
  local -a pids=()
  tmpd=$(mktemp -d)
  for ((i=0;i<n;i++)); do
    ( probe_one "$i" > "$tmpd/$i" ) &
    pids+=($!)
    if (( (i+1) % PARALLEL == 0 )); then
      wait "${pids[@]}" 2>/dev/null; pids=()
    fi
  done
  ((${#pids[@]})) && wait "${pids[@]}" 2>/dev/null
  RES_OK=(); RES_CODE=(); RES_TIME=(); PROBE_SCORE=0; PROBE_OKN=0; PROBE_TIME=0
  local code size time speed ok
  for ((i=0;i<n;i++)); do
    if ! IFS='|' read -r code size time speed ok < "$tmpd/$i" 2>/dev/null; then
      code=000; time=0; ok=0
    fi
    RES_CODE[$i]=$code; RES_OK[$i]=$ok; RES_TIME[$i]=$time
    PROBE_TIME=$(awk -v a="$PROBE_TIME" -v b="$time" 'BEGIN{printf "%.3f", a+b}')
    if [[ "$ok" == 1 ]]; then ((PROBE_SCORE+=S_W[i])); ((PROBE_OKN++)); fi
  done
  rm -rf "$tmpd"
}

print_probe_table(){
  local i
  printf '  %-16s %-28s %-6s %-5s %s\n' "ID" "Сервис" "Код" "OK" "Время"
  for ((i=0;i<${#S_ID[@]};i++)); do
    local mark; [[ "${RES_OK[$i]}" == 1 ]] && mark="${G}✔${N}" || mark="${R}✘${N}"
    printf '  %-16s %-28s %-6s %b   %ss\n' "${S_ID[$i]}" "${S_NAME[$i]}" "${RES_CODE[$i]}" "$mark" "${RES_TIME[$i]}"
  done
  printf '  %sитог: score=%d, ok=%d/%d, время=%.1fs%s\n' "$D" "$PROBE_SCORE" "$PROBE_OKN" "${#S_ID[@]}" "$PROBE_TIME" "$N"
}

# --- динамическая проверка GGC через YouTube SABR/QUIC ---------------------
GGC_PROBE_URL=""
prepare_ggc_probe(){
  GGC_PROBE_URL=""
  (( CURL_HTTP3 == 1 )) || return 0
  local id has_yt=0
  for id in "${S_ID[@]}"; do [[ "$id" == yt_main ]] && has_yt=1; done
  (( has_yt )) || return 0
  local html url="" cached=""
  html=$(mktemp)
  if curl -fsSL --connect-timeout 5 --max-time 20 \
      -A "$UA_BROWSER" -H 'Accept-Language: en-US,en;q=0.9' \
      "https://www.youtube.com/watch?v=$YT_PROBE_VIDEO_ID&hl=en" -o "$html" 2>/dev/null; then
    url=$(grep -o '"serverAbrStreamingUrl":"[^"]*"' "$html" 2>/dev/null | head -n1 | \
        sed 's/^"serverAbrStreamingUrl":"//; s/"$//; s/\\u0026/\&/g; s/\\u003d/=/g; s/\\u0025/%/g; s/\\\//\//g')
  fi
  rm -f "$html"
  if [[ "$url" =~ ^https://[A-Za-z0-9.-]+\.googlevideo\.com/videoplayback\? ]]; then
    GGC_PROBE_URL=$url
    if mkdir -p "$STATE_DIR" 2>/dev/null && printf '%s\n' "$url" >"$GGC_CACHE" 2>/dev/null; then :; fi
    return 0
  fi
  if [[ -s "$GGC_CACHE" ]]; then
    cached=$(head -n1 "$GGC_CACHE" 2>/dev/null || true)
    if [[ "$cached" =~ ^https://[A-Za-z0-9.-]+\.googlevideo\.com/videoplayback\? ]]; then
      GGC_PROBE_URL=$cached
    fi
  fi
}

append_ggc_service(){
  [[ -n "$GGC_PROBE_URL" ]] || return 0
  local id has_yt=0
  for id in "${S_ID[@]}"; do [[ "$id" == yt_main ]] && has_yt=1; done
  (( has_yt )) || return 0
  for id in "${S_ID[@]}"; do [[ "$id" == yt_ggc_sabr ]] && return 0; done
  S_ID+=("yt_ggc_sabr")
  S_NAME+=("YouTube GGC QUIC (SABR)")
  S_URL+=("$GGC_PROBE_URL")
  S_PROTO+=("quic_sabr")
  S_OKC+=("any")
  S_MIN+=("0")
  S_KW+=("")
  S_W+=("8")
  S_GRP+=("youtube,default")
}

# --- стратегии -------------------------------------------------------------
list_strategies(){
  local d="$ZAPRET_DIR/zapret-latest"
  [[ -d "$d" ]] || die "нет каталога стратегий: $d"
  local prio=(general_alt11.bat general_alt10.bat general_alt12.bat
              general_alt4.bat general_alt8.bat general_simple_fake.bat
              general_fake_tls_auto.bat general.bat)
  local seen=" " s
  for s in "${prio[@]}"; do
    [[ -f "$d/$s" ]] || continue
    printf '%s\n' "$s"; seen+="$s "
  done
  while IFS= read -r s; do
    [[ -z "$s" || "$s" == service.bat ]] && continue
    [[ "$seen" == *" $s "* ]] && continue
    printf '%s\n' "$s"
  done < <(cd "$d" && ls -1 *.bat 2>/dev/null)
}

# --- lock / состояние -------------------------------------------------------
LOCK_HELD=0
tune_lock_acquire(){
  mkdir -p "$STATE_DIR"
  if [[ -f "$TUNE_LOCK" ]]; then
    local old; old=$(cat "$TUNE_LOCK" 2>/dev/null || true)
    if [[ "$old" =~ ^[0-9]+$ ]] && kill -0 "$old" 2>/dev/null; then
      die "tune уже выполняется (pid $old); watchdog приостановлен"
    fi
    rm -f "$TUNE_LOCK"
  fi
  if ( set -o noclobber; printf '%s\n' "$$" >"$TUNE_LOCK" ) 2>/dev/null; then
    LOCK_HELD=1
    return 0
  fi
  die "не удалось захватить lock: $TUNE_LOCK"
}
tune_lock_release(){
  if [[ "$LOCK_HELD" == 1 ]]; then
    rm -f "$TUNE_LOCK"
    LOCK_HELD=0
  fi
}

service_up(){
  systemctl is-active --quiet "$ZAPRET_SERVICE" 2>/dev/null && pgrep -x nfqws >/dev/null 2>&1
}

tune_save_last_good(){
  mkdir -p "$STATE_DIR"
  local mode strat iface wmode gtcp gudp
  mode=$(awk -F= '$1=="MODE"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null)
  strat=$(awk -F= '$1=="ZAPRET_STRATEGY"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null)
  iface=$(awk -F= '$1=="ZAPRET_INTERFACE"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null)
  wmode=$(awk -F= '$1=="WARP_MODE"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null)
  gtcp=$(awk -F= '$1=="GAMEFILTER_TCP"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null)
  gudp=$(awk -F= '$1=="GAMEFILTER_UDP"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null)
  [[ -n "$mode" ]] || mode=zapret
  [[ -n "$strat" ]] || strat=general_alt11.bat
  [[ -n "$iface" ]] || iface=any
  [[ -n "$wmode" ]] || wmode=proxy
  case "$gtcp" in true|false) ;; *) gtcp=false ;; esac
  case "$gudp" in true|false) ;; *) gudp=false ;; esac
  printf 'MODE=%s\nZAPRET_STRATEGY=%s\nZAPRET_INTERFACE=%s\nGAMEFILTER_TCP=%s\nGAMEFILTER_UDP=%s\nWARP_MODE=%s\n' \
    "$mode" "$strat" "$iface" "$gtcp" "$gudp" "$wmode" >"$STATE_DIR/last-good.conf" 2>/dev/null || true
}

# --- очистка тестового движка ---------------------------------------------
TESTING=0; RESTORE_START=no; RUN_PID=""; CLEANED=0
APPLIED=0; PREV_SAVED=0; PREV_ENV=""; PREV_CONF=""
cleanup(){
  [[ "$CLEANED" == 1 ]] && return
  CLEANED=1
  if [[ -n "${RUN_PID:-}" ]]; then
    kill -TERM "$RUN_PID" 2>/dev/null
    wait "$RUN_PID" 2>/dev/null
  fi
  if [[ "$TESTING" == 1 ]]; then
    bash "$ZAPRET_DIR/service.sh" kill >/dev/null 2>&1 || true
    pkill -x nfqws 2>/dev/null || true
  fi
  if [[ "$RESTORE_START" == yes ]]; then
    systemctl start "$ZAPRET_SERVICE" >/dev/null 2>&1 || true
    sleep 2
    if [[ "$APPLIED" == 1 && "$PREV_SAVED" == 1 ]] && ! service_up; then
      warn "стратегия не поднялась — откат на предыдущую конфигурацию"
      [[ -s "$PREV_ENV" ]] && cp -f "$PREV_ENV" "$ZAPRET_DIR/conf.env"
      [[ -s "$PREV_CONF" ]] && cp -f "$PREV_CONF" "$CONF"
      systemctl restart "$ZAPRET_SERVICE" >/dev/null 2>&1 || true
      sleep 2
      if service_up; then warn "откат выполнен"; tune_save_last_good; else err "откат не поднялся"; fi
    elif service_up; then
      tune_save_last_good
    fi
  fi
  [[ -n "${PREV_ENV:-}" ]] && rm -f "$PREV_ENV"
  [[ -n "${PREV_CONF:-}" ]] && rm -f "$PREV_CONF"
  tune_lock_release
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

apply_strategy(){
  local s=$1
  if [[ "$PREV_SAVED" == 0 ]]; then
    PREV_ENV=$(mktemp); PREV_CONF=$(mktemp)
    cp -f "$ZAPRET_DIR/conf.env" "$PREV_ENV" 2>/dev/null || true
    cp -f "$CONF" "$PREV_CONF" 2>/dev/null || true
    PREV_SAVED=1
  fi
  cat >"$ZAPRET_DIR/conf.env" <<EOF
interface=$ZAPRET_INTERFACE
gamefiltertcp=$GAMEFILTER_TCP
gamefilterudp=$GAMEFILTER_UDP
strategy=$s
firewall_backend=auto
EOF
  sed -i "s|^ZAPRET_STRATEGY=.*|ZAPRET_STRATEGY=$s|" "$CONF" 2>/dev/null || true
  APPLIED=1
}

# --- действия --------------------------------------------------------------
cmd_list(){
  load_services all
  hdr "Сервисы (${#S_ID[@]})"
  local i
  for ((i=0;i<${#S_ID[@]};i++)); do
    printf '  %-16s %-30s %-5s w=%-2s [%s]\n' "${S_ID[$i]}" "${S_NAME[$i]}" "${S_PROTO[$i]}" "${S_W[$i]}" "${S_GRP[$i]}"
  done
  hdr "Стратегии"
  list_strategies | sed 's/^/  /'
}

cmd_probe(){
  load_services "$PROFILE"
  prepare_ggc_probe
  append_ggc_service
  if (( CURL_HTTP3 == 0 )); then
    warn "curl без HTTP/3 — QUIC-пробы (yt_quic, yt_ggc_sabr) пропущены"
  fi
  hdr "Проверка текущей сети (профиль: $PROFILE)"
  probe_all
  print_probe_table
}

cmd_run(){
  need_root
  [[ -f "$ENGINE_UNIT" ]] || die "нет $ENGINE_UNIT — сначала миграция: sudo ./zapretctl boot enable"
  tune_lock_acquire
  load_services "$PROFILE"
  prepare_ggc_probe
  append_ggc_service
  if (( CURL_HTTP3 == 0 )); then
    warn "curl без HTTP/3 — QUIC/GGC-пробы пропущены"
  fi

  local -a strategies=()
  if [[ -n "$STRATEGIES_ARG" ]]; then
    IFS=',' read -ra strategies <<<"$STRATEGIES_ARG"
  else
    mapfile -t strategies < <(list_strategies)
  fi
  (( LIMIT > 0 )) && strategies=("${strategies[@]:0:LIMIT}")
  ((${#strategies[@]})) || die "нет стратегий для теста"

  mkdir -p "$RESULTS_DIR"
  local stamp; stamp=$(date +%Y%m%d-%H%M%S)
  local tsv="$RESULTS_DIR/tune-$stamp.tsv"

  hdr "tune: ${#strategies[@]} стратегий × ${#S_ID[@]} сервисов (профиль: $PROFILE)"
  msg "  профиль=$PROFILE  ожидание=${WAIT}s  параллельно=$PARALLEL"

  local pre; pre=$(systemctl is-active --quiet "$ZAPRET_SERVICE" && echo yes || echo no)
  [[ "$pre" == yes ]] && RESTORE_START=yes
  TESTING=1
  systemctl stop "$ZAPRET_SERVICE" >/dev/null 2>&1 || true
  bash "$ZAPRET_DIR/service.sh" kill >/dev/null 2>&1 || true
  pkill -x nfqws 2>/dev/null || true
  sleep 1

  { printf 'strategy\tscore\tok\ttime'; for id in "${S_ID[@]}"; do printf '\t%s' "$id"; done; printf '\n'; } > "$tsv"

  local -a SUMMARY=()
  local -a MATRIX=()
  local idx=0 s
  for s in "${strategies[@]}"; do
    ((idx++))
    bash "$ZAPRET_DIR/service.sh" run -s "$s" -i any -fb auto >/dev/null 2>&1 &
    RUN_PID=$!
    sleep "$WAIT"
    if ! pgrep -x nfqws >/dev/null; then
      printf '  [%2d/%d] %-34s %sдвижок не стартовал%s\n' "$idx" "${#strategies[@]}" "$s" "$R" "$N"
      kill -TERM "$RUN_PID" 2>/dev/null; wait "$RUN_PID" 2>/dev/null
      bash "$ZAPRET_DIR/service.sh" kill >/dev/null 2>&1 || true
      RUN_PID=""
      continue
    fi
    probe_all
    kill -TERM "$RUN_PID" 2>/dev/null; wait "$RUN_PID" 2>/dev/null; RUN_PID=""
    bash "$ZAPRET_DIR/service.sh" kill >/dev/null 2>&1 || true
    pkill -x nfqws 2>/dev/null || true
    sleep 0.3

    local i passlist="" faillist="" marks=""
    for ((i=0;i<${#S_ID[@]};i++)); do
      if [[ "${RES_OK[$i]}" == 1 ]]; then passlist+="${S_ID[$i]} "; else faillist+="${S_ID[$i]} "; fi
      marks+="${RES_OK[$i]}"
    done
    printf '  [%2d/%d] %-32s score=%-3d ok=%d/%-2d %5.1fs\n' \
      "$idx" "${#strategies[@]}" "$s" "$PROBE_SCORE" "$PROBE_OKN" "${#S_ID[@]}" "$PROBE_TIME"
    (( PROBE_OKN > 0 )) && printf '        %s✔%s %s\n' "$G" "$N" "${passlist% }"
    (( PROBE_OKN < ${#S_ID[@]} )) && printf '        %s✘%s %s\n' "$R" "$N" "${faillist% }"
    MATRIX+=("$(printf '%d\t%s\t%s' "$PROBE_SCORE" "$s" "$marks")")

    { printf '%s\t%d\t%d\t%.3f' "$s" "$PROBE_SCORE" "$PROBE_OKN" "$PROBE_TIME"
      for ((i=0;i<${#S_ID[@]};i++)); do printf '\t%s:%s' "${S_ID[$i]}" "${RES_OK[$i]}"; done
      printf '\n'; } >> "$tsv"

    SUMMARY+=("$(printf '%d\t%d\t%.3f\t%s' "$PROBE_SCORE" "$PROBE_OKN" "$PROBE_TIME" "$s")")
  done

  msg ""
  hdr "Топ стратегий"
  printf '%s\n' "${SUMMARY[@]}" | sort -t$'\t' -k1,1nr -k2,2nr -k3,3n | head -n 7 | \
    awk -F'\t' '{printf "  score=%-3d ok=%-2d %6.1fs  %s\n", $1,$2,$3,$4}'

  if (( ${#MATRIX[@]} > 0 && ${#S_ID[@]} <= 8 )); then
    msg ""
    hdr "Матрица (✓ = сервис работает)"
    printf '  %-28s %5s  ' "Стратегия" "score"
    for id in "${S_ID[@]}"; do printf '%-10s' "${id:0:9}"; done
    printf '\n'
    printf '%s\n' "${MATRIX[@]}" | sort -t$'\t' -k1,1nr | while IFS=$'\t' read -r sc nm mk; do
      printf '  %-28s %5s  ' "$nm" "$sc"
      for ((j=0;j<${#mk};j++)); do
        if [[ "${mk:j:1}" == 1 ]]; then printf '%s✓%s         ' "$G" "$N"; else printf '%s·%s         ' "$D" "$N"; fi
      done
      printf '\n'
    done
  elif (( ${#MATRIX[@]} > 0 )); then
    msg ""
    msg "  (много сервисов — подробная матрица в $tsv)"
  fi

  local best bestscore
  bestscore=$(printf '%s\n' "${SUMMARY[@]}" | sort -t$'\t' -k1,1nr -k2,2nr -k3,3n | head -n1 | cut -f1)
  best=$(printf '%s\n' "${SUMMARY[@]}" | sort -t$'\t' -k1,1nr -k2,2nr -k3,3n | head -n1 | cut -f4)

  msg ""
  msg "  результаты: $tsv"
  if [[ -n "$best" ]]; then
    ok "лучшая стратегия: $best (score=$bestscore)"
    if [[ "$APPLY" == 1 ]]; then
      if [[ "${bestscore:-0}" -gt 0 ]]; then
        apply_strategy "$best"
        ok "применено: strategy=$best"
        RESTORE_START=yes
      else
        warn "score=0 — ничего не применяю"
        [[ "$pre" == yes ]] && RESTORE_START=yes
      fi
    else
      msg "  применить: sudo ./zapretctl strategy set $best"
      [[ "$pre" == yes ]] && RESTORE_START=yes
    fi
  fi
  msg "  восстановление сервиса: $RESTORE_START"
}

parse_args(){
  [[ $# -ge 1 ]] && { ACTION=$1; shift; }
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --profile) PROFILE=$2; shift 2 ;;
      --strategies) STRATEGIES_ARG=$2; shift 2 ;;
      --limit) LIMIT=$2; shift 2 ;;
      --wait) WAIT=$2; shift 2 ;;
      --parallel) PARALLEL=$2; shift 2 ;;
      --apply) APPLY=1; shift ;;
      -h|--help) ACTION=help; shift ;;
      *) err "неизвестный аргумент: $1"; ACTION=help; break ;;
    esac
  done
}

usage(){
  cat <<EOF
tune.sh — подбор стратегий zapret по каталогу сервисов

  list                                  показать сервисы и стратегии
  probe [--profile P]                   проверить текущую сеть (без root)
  run   [опции]                         прогнать матрицу стратегий (root)

Опции run:
  --profile P        default|youtube|discord|social|media|ai|misc|blocked|all (по умолч. default)
  --strategies a,b   только указанные стратегии
  --limit N          первые N стратегий
  --wait SEC         пауза после старта стратегии (по умолч. 2)
  --parallel N       параллельных проверок (по умолч. 6)
  --apply            применить лучшую стратегию и перезапустить сервис

Каталог сервисов: $SERVICES_FILE   Результаты: $RESULTS_DIR/

QUIC/GGC-пробы идут через curl --http3-only; для YouTube добавляется проба
yt_ggc_sabr по serverAbrStreamingUrl (кэш: $GGC_CACHE, переменная
ZAPRET_GGC_VIDEO_ID). На время run берётся $TUNE_LOCK; при неудачном --apply
предыдущие conf.env/config восстанавливаются, успешный запуск обновляет
$STATE_DIR/last-good.conf.
EOF
}

parse_args "$@"
case "$ACTION" in
  list) cmd_list ;;
  probe) cmd_probe ;;
  run) cmd_run ;;
  help) usage ;;
  *) usage; exit 1 ;;
esac
