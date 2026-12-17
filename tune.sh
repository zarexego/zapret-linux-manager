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

MODE=zapret
ZAPRET_DIR="$ROOT/engine"
ZAPRET_SERVICE=zapret-engine.service
ZAPRET_STRATEGY=general_alt11.bat
ZAPRET_INTERFACE=any
ENGINE_UNIT=/etc/systemd/system/zapret-engine.service
LEGACY_SERVICE=zapret_discord_youtube.service

# shellcheck disable=SC1090
[[ -f "$CONF" ]] && source "$CONF"

if [[ -t 1 ]]; then R=$'\e[31m'; G=$'\e[32m'; Y=$'\e[33m'; B=$'\e[36m'; D=$'\e[2m'; N=$'\e[0m'; else R=; G=; Y=; B=; D=; N=; fi
msg(){ printf '%s\n' "$*"; }
ok(){ printf '%s✔%s %s\n' "$G" "$N" "$*"; }
warn(){ printf '%s!%s %s\n' "$Y" "$N" "$*"; }
err(){ printf '%s✘%s %s\n' "$R" "$N" "$*"; }
hdr(){ printf '%s== %s ==%s\n' "$B" "$*" "$N"; }
die(){ err "$*"; exit 1; }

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
  local tmp; tmp=$(mktemp)
  local extra=()
  [[ "$proto" == quic ]] && extra+=(--http3)
  local out rc code size time speed ok=0
  out=$(curl -sS -L --connect-timeout 5 --max-time 12 -A 'Mozilla/5.0 (X11; Linux x86_64)' \
        "${extra[@]}" -o "$tmp" \
        -w '%{http_code}|%{size_download}|%{time_total}|%{speed_download}' "$url" 2>/dev/null)
  rc=$?
  IFS='|' read -r code size time speed <<<"${out:-}"
  code=${code:-000}; size=${size:-0}; time=${time:-0}; speed=${speed:-0}
  if [[ "$rc" -eq 0 || "$code" != 000 ]]; then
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

# --- стратегии -------------------------------------------------------------
list_strategies(){
  local d="$ZAPRET_DIR/zapret-latest"
  [[ -d "$d" ]] || die "нет каталога стратегий: $d"
  local prio=(general_alt11.bat general_alt10.bat general_alt12.bat general_nix1.bat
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

# --- очистка тестового движка ---------------------------------------------
TESTING=0; RESTORE_START=no; RUN_PID=""; CLEANED=0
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
  fi
}
trap cleanup EXIT
trap 'cleanup; exit 130' INT TERM

apply_strategy(){
  local s=$1
  cat >"$ZAPRET_DIR/conf.env" <<EOF
interface=$ZAPRET_INTERFACE
gamefiltertcp=false
gamefilterudp=false
strategy=$s
firewall_backend=auto
EOF
  sed -i "s|^ZAPRET_STRATEGY=.*|ZAPRET_STRATEGY=$s|" "$CONF" 2>/dev/null || true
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
  hdr "Проверка текущей сети (профиль: $PROFILE)"
  probe_all
  print_probe_table
}

cmd_run(){
  need_root
  [[ -f "$ENGINE_UNIT" ]] || die "нет $ENGINE_UNIT — сначала миграция: sudo ./zapretctl boot enable"
  load_services "$PROFILE"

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
        ZAPRET_STRATEGY="$best"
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
