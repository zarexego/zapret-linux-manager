#!/usr/bin/env bash
# zapret-linux-manager engine launcher (MIT)
# Starts nfqws with a .bat strategy and manages the nftables queue rules.
set -u
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:${PATH:-}"

BASE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
CONF_FILE=${ZAPRET_ENGINE_CONF:-"$BASE_DIR/conf.env"}
NFQWS_PATH="$BASE_DIR/nfqws"
REPO_DIR="$BASE_DIR/zapret-latest"
CUSTOM_STRATEGIES_DIR="$BASE_DIR/custom-strategies"
USER_LISTS_DIR="$BASE_DIR/user-lists"
GGC_SCRIPT="$BASE_DIR/ggc.sh"

NFT_TABLE="zapretunix"
NFT_CHAIN="post"
NFT_CHAIN_PRE="pre"
NFT_QUEUE_NUM=220
NFT_MARK="0x40000000"
NFT_RULE_COMMENT="Added by zapret script"

GAME_FILTER_PORTS="1024-65535"
GAME_FILTER_OFF_PORTS="12"

INTERFACE="any"
GAMEFILTERTCP="false"
GAMEFILTERUDP="false"
STRATEGY="general_alt11.bat"
FIREWALL_BACKEND="auto"

TCP_PORTS=""
UDP_PORTS=""
NFQWS_ARGS=()

log() { printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
die() { printf 'zapret-engine: ошибка: %s\n' "$*" >&2; exit 1; }

need_root() {
  [[ "${EUID:-$(id -u)}" -eq 0 ]] || die "требуются права root (sudo)"
}

trim_ws() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}

set_defaults() {
  INTERFACE="any"
  GAMEFILTERTCP="false"
  GAMEFILTERUDP="false"
  STRATEGY="general_alt11.bat"
  FIREWALL_BACKEND="auto"
}

load_conf() {
  local file=$1 line key val
  [[ -f "$file" ]] || die "файл конфигурации не найден: $file"
  set_defaults
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    [[ "$line" =~ ^[[:space:]]*($|#) ]] && continue
    [[ "$line" =~ ^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$ ]] || continue
    key=${BASH_REMATCH[1],,}
    val=${BASH_REMATCH[2]}
    val=$(trim_ws "$val")
    if [[ ${#val} -ge 2 ]]; then
      if [[ "${val:0:1}" == '"' && "${val: -1}" == '"' ]] ||
         [[ "${val:0:1}" == "'" && "${val: -1}" == "'" ]]; then
        val=${val:1:${#val}-2}
      fi
    fi
    case "$key" in
      interface)        INTERFACE=$val ;;
      gamefiltertcp)    GAMEFILTERTCP=$val ;;
      gamefilterudp)    GAMEFILTERUDP=$val ;;
      strategy)         STRATEGY=$val ;;
      firewall_backend) FIREWALL_BACKEND=$val ;;
    esac
  done < "$file"
}

validate_strategy_name() {
  local s=$1
  [[ -n "$s" && "$s" == *.bat && "$s" != */* && "$s" != *\\* && "$s" != .* ]] ||
    die "некорректное имя стратегии: '$s'"
}

validate_config() {
  [[ "$GAMEFILTERTCP" == "true" || "$GAMEFILTERTCP" == "false" ]] ||
    die "gamefiltertcp должен быть true/false"
  [[ "$GAMEFILTERUDP" == "true" || "$GAMEFILTERUDP" == "false" ]] ||
    die "gamefilterudp должен быть true/false"
  [[ "$INTERFACE" == "any" || "$INTERFACE" =~ ^[A-Za-z0-9_.:-]+$ ]] ||
    die "некорректный interface: '$INTERFACE'"
  case "$FIREWALL_BACKEND" in
    auto|nftables) ;;
    *) die "поддерживается только nftables (firewall_backend=$FIREWALL_BACKEND)" ;;
  esac
  validate_strategy_name "$STRATEGY"
}

strategy_path() {
  local s=$1
  validate_strategy_name "$s"
  if [[ -f "$CUSTOM_STRATEGIES_DIR/$s" ]]; then
    printf '%s/%s' "$CUSTOM_STRATEGIES_DIR" "$s"
  elif [[ -f "$REPO_DIR/$s" ]]; then
    printf '%s/%s' "$REPO_DIR" "$s"
  else
    die "стратегия не найдена: $s"
  fi
}

sync_user_lists() {
  local f src dst
  [[ -d "$USER_LISTS_DIR" && -d "$REPO_DIR/lists" ]] || return 0
  for f in list-general-user.txt list-exclude-user.txt ipset-exclude-user.txt; do
    src="$USER_LISTS_DIR/$f"
    dst="$REPO_DIR/lists/$f"
    [[ -f "$src" ]] && cp -f -- "$src" "$dst"
  done
  if [[ -f "$GGC_SCRIPT" ]]; then
    bash "$GGC_SCRIPT" sync >/dev/null 2>&1 || true
  fi
}

# Replace %GameFilter% placeholders like the original wrapper did.
apply_gamefilter_vars() {
  local content=$1
  local use_gf=0 use_tcp=0 use_udp=0
  if [[ "$GAMEFILTERTCP" == "true" || "$GAMEFILTERUDP" == "true" ]]; then use_gf=1; fi
  [[ "$GAMEFILTERTCP" == "true" ]] && use_tcp=1
  [[ "$GAMEFILTERUDP" == "true" ]] && use_udp=1

  if (( use_gf )); then
    content=${content//%GameFilter%/$GAME_FILTER_PORTS}
    if (( use_tcp )); then
      content=${content//%GameFilterTCP%/$GAME_FILTER_PORTS}
    else
      content=${content//%GameFilterTCP%/$GAME_FILTER_OFF_PORTS}
    fi
    if (( use_udp )); then
      content=${content//%GameFilterUDP%/$GAME_FILTER_PORTS}
    else
      content=${content//%GameFilterUDP%/$GAME_FILTER_OFF_PORTS}
    fi
  else
    content=${content//,%GameFilter%/}
    content=${content//%GameFilter%,/}
    content=${content//,%GameFilterTCP%/}
    content=${content//%GameFilterTCP%,/}
    content=${content//,%GameFilterUDP%/}
    content=${content//%GameFilterUDP%,/}
  fi
  printf '%s' "$content"
}

# Join the winws.exe line with its caret-continued lines.
read_winws_line() {
  local file=$1 line joined="" collecting=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    if (( collecting == 0 )); then
      [[ "$line" == *winws.exe* ]] || continue
      collecting=1
    fi
    line=$(trim_ws "$line")
    if [[ "$line" == *"^" ]]; then
      joined+="${line%^} "
    else
      joined+="$line"
      break
    fi
  done < "$file"
  printf '%s' "$joined"
}

tokenize_args() {
  local s=$1 c n=${#1} i cur="" in_token=0 quote=0
  for ((i = 0; i < n; i++)); do
    c=${s:i:1}
    if (( quote )); then
      if [[ "$c" == '"' ]]; then
        quote=0
      elif [[ "$c" == '\' ]] && (( i + 1 < n )); then
        i=$((i + 1))
        cur+=${s:i:1}
      else
        cur+=$c
      fi
    else
      case "$c" in
        '"')
          quote=1
          in_token=1
          ;;
        ' ' | $'\t')
          if (( in_token )); then
            printf '%s\n' "$cur"
            cur=""
            in_token=0
          fi
          ;;
        '\')
          if (( i + 1 < n )); then
            i=$((i + 1))
            cur+=${s:i:1}
            in_token=1
          fi
          ;;
        *)
          cur+=$c
          in_token=1
          ;;
      esac
    fi
  done
  if (( in_token )); then printf '%s\n' "$cur"; fi
}

parse_strategy_file() {
  local file=$1 content rule_part sentinel="__ZAPRET_END__"
  local -a tokens=()
  local -a group=()
  local tok i inject_ggc=0
  [[ -s "$REPO_DIR/lists/ipset-ggc.txt" ]] && inject_ggc=1

  TCP_PORTS=""
  UDP_PORTS=""
  NFQWS_ARGS=()

  content=$(read_winws_line "$file")
  [[ -n "$content" ]] || die "в стратегии не найдена строка запуска winws.exe: $file"
  content=${content//%BIN%/bin/}
  content=${content//%LISTS%/lists/}
  content=$(apply_gamefilter_vars "$content")

  if [[ "$content" =~ --wf-tcp=([0-9][0-9,-]*) ]]; then
    TCP_PORTS=${BASH_REMATCH[1]}
  else
    die "в стратегии не найден --wf-tcp: $file"
  fi
  if [[ "$content" =~ --wf-udp=([0-9][0-9,-]*) ]]; then
    UDP_PORTS=${BASH_REMATCH[1]}
  else
    die "в стратегии не найден --wf-udp: $file"
  fi
  [[ "$TCP_PORTS" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] ||
    die "некорректные TCP-порты '$TCP_PORTS' в $file"
  [[ "$UDP_PORTS" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]] ||
    die "некорректные UDP-порты '$UDP_PORTS' в $file"

  if [[ ! "$content" =~ (--filter-(tcp|udp)=.*)$ ]]; then
    die "в стратегии не найдены правила --filter-tcp/udp: $file"
  fi
  rule_part=${BASH_REMATCH[1]}
  rule_part=${rule_part//=\^!/=!}

  mapfile -t tokens < <(tokenize_args "$rule_part")
  tokens+=("$sentinel")

  for tok in "${tokens[@]}"; do
    if [[ "$tok" == "--new" || "$tok" == "$sentinel" ]]; then
      if (( ${#group[@]} > 0 )); then
        if [[ "${group[0]}" =~ ^--filter-(tcp|udp)=[0-9][0-9,-]*$ ]]; then
          (( ${#NFQWS_ARGS[@]} > 0 )) && NFQWS_ARGS+=("--new")
          NFQWS_ARGS+=("${group[@]}")
        fi
        group=()
      fi
    else
      group+=("$tok")
      if (( inject_ggc )) && [[ "$tok" == "--ipset=lists/ipset-all.txt" ]]; then
        group+=("--ipset=lists/ipset-ggc.txt")
      fi
    fi
  done

  (( ${#NFQWS_ARGS[@]} > 0 )) || die "в стратегии не найдено активных правил: $file"
  NFQWS_ARGS+=("--new")
}

firewall_script() {
  local oif="" iif=""
  if [[ "$INTERFACE" != "any" ]]; then
    oif="oifname \"$INTERFACE\""
    iif="iifname \"$INTERFACE\""
  fi

  printf 'add table inet %s\n' "$NFT_TABLE"
  printf 'add chain inet %s %s { type filter hook postrouting priority mangle; }\n' "$NFT_TABLE" "$NFT_CHAIN"
  printf 'add chain inet %s %s { type filter hook prerouting priority filter; }\n' "$NFT_TABLE" "$NFT_CHAIN_PRE"

  if [[ -n "$TCP_PORTS" ]]; then
    printf 'add rule inet %s %s %smeta mark and %s == 0 tcp dport { %s } ct original packets 1-6 queue num %s bypass comment "%s"\n' \
      "$NFT_TABLE" "$NFT_CHAIN" "${oif:+$oif }" "$NFT_MARK" "$TCP_PORTS" "$NFT_QUEUE_NUM" "$NFT_RULE_COMMENT"
    printf 'add rule inet %s %s %stcp sport { %s } ct reply packets 1-3 queue num %s bypass comment "%s"\n' \
      "$NFT_TABLE" "$NFT_CHAIN_PRE" "${iif:+$iif }" "$TCP_PORTS" "$NFT_QUEUE_NUM" "$NFT_RULE_COMMENT"
  fi
  if [[ -n "$UDP_PORTS" ]]; then
    printf 'add rule inet %s %s %smeta mark and %s == 0 udp dport { %s } ct original packets 1-6 queue num %s bypass comment "%s"\n' \
      "$NFT_TABLE" "$NFT_CHAIN" "${oif:+$oif }" "$NFT_MARK" "$UDP_PORTS" "$NFT_QUEUE_NUM" "$NFT_RULE_COMMENT"
  fi
}

firewall_clear() {
  command -v nft >/dev/null 2>&1 || return 0
  nft delete table inet "$NFT_TABLE" 2>/dev/null || true
}

firewall_setup() {
  command -v nft >/dev/null 2>&1 || die "nft не установлен"
  nft delete table inet "$NFT_TABLE" 2>/dev/null || true
  if ! firewall_script | nft -f -; then
    die "не удалось настроить nftables"
  fi
}

stop_nfqws() {
  pkill -x nfqws 2>/dev/null || true
  local i
  for i in $(seq 1 25); do
    pgrep -x nfqws >/dev/null 2>&1 || return 0
    sleep 0.1
  done
  pkill -KILL -x nfqws 2>/dev/null || true
  sleep 0.2
}

start_nfqws() {
  if [[ ! -x "$NFQWS_PATH" ]]; then
    log "ошибка: не найден исполняемый nfqws: $NFQWS_PATH"
    return 1
  fi
  if [[ ! -d "$REPO_DIR" ]]; then
    log "ошибка: не найден каталог стратегий: $REPO_DIR"
    return 1
  fi
  stop_nfqws
  (
    cd "$REPO_DIR" || exit 1
    "$NFQWS_PATH" --daemon \
      --dpi-desync-fwmark="$NFT_MARK" \
      --qnum="$NFT_QUEUE_NUM" \
      "${NFQWS_ARGS[@]}"
  ) || { log "ошибка: не удалось запустить nfqws"; return 1; }
  sleep 0.3
  if ! pgrep -x nfqws >/dev/null 2>&1; then
    log "ошибка: nfqws не запустился"
    return 1
  fi
}

run_zapret() {
  local path
  sync_user_lists
  path=$(strategy_path "$STRATEGY") || exit 1
  parse_strategy_file "$path"
  log "стратегия: $STRATEGY, интерфейс: $INTERFACE"
  firewall_setup
  if ! start_nfqws; then
    log "ошибка запуска nfqws — очищаю правила nftables"
    firewall_clear
    return 1
  fi
  log "Настройка успешно завершена"
}

stop_zapret() {
  log "Остановка nfqws..."
  stop_nfqws
  log "Очистка правил файрвола..."
  firewall_clear
  log "Очистка завершена."
}

WAIT_CHILD=""
wait_forever() {
  trap 'stop_zapret; [[ -n "${WAIT_CHILD:-}" ]] && kill "$WAIT_CHILD" 2>/dev/null; exit 0' TERM INT
  sleep infinity &
  WAIT_CHILD=$!
  wait "$WAIT_CHILD"
}

run_daemon() {
  need_root
  load_conf "$CONF_FILE"
  validate_config
  run_zapret || exit 1
  log "zapret запущен. Нажмите Ctrl+C для завершения..."
  wait_forever
}

run_usage() {
  cat <<'EOF'
Usage: service.sh <command> [options]

Commands:
  daemon                          Load conf.env and run in foreground (systemd)
  kill | stop                     Stop nfqws and clear nftables table
  run -s NAME [-i IFACE] [-fb auto] [-gt] [-gu]
  run -c FILE [-i IFACE] [-fb auto] [-gt] [-gu]
  -h, --help                      Show this help

Supported firewall backend: auto, nftables (nftables only).
EOF
}

cmd_run() {
  local use_config="" use_strategy="" use_interface="" use_backend=""
  local use_gft="" use_gfu=""

  while [[ $# -gt 0 ]]; do
    case "$1" in
      -c|--config)
        [[ $# -ge 2 ]] || die "для $1 нужен аргумент"
        use_config=$2; shift 2 ;;
      -s|--strategy)
        [[ $# -ge 2 ]] || die "для $1 нужен аргумент"
        use_strategy=$2; shift 2 ;;
      -i|--interface)
        [[ $# -ge 2 ]] || die "для $1 нужен аргумент"
        use_interface=$2; shift 2 ;;
      -fb|--firewall-backend)
        [[ $# -ge 2 ]] || die "для $1 нужен аргумент"
        use_backend=$2; shift 2 ;;
      -gt|--gamefiltertcp)
        use_gft="true"; shift ;;
      -gu|--gamefilterudp)
        use_gfu="true"; shift ;;
      -h|--help)
        run_usage; return 0 ;;
      *)
        die "неизвестный аргумент run: $1" ;;
    esac
  done

  set_defaults
  if [[ -n "$use_config" ]]; then
    load_conf "$use_config"
  fi
  [[ -n "$use_strategy" ]] && STRATEGY=$use_strategy
  [[ -n "$use_interface" ]] && INTERFACE=$use_interface
  [[ -n "$use_backend" ]] && FIREWALL_BACKEND=$use_backend
  [[ -n "$use_gft" ]] && GAMEFILTERTCP=$use_gft
  [[ -n "$use_gfu" ]] && GAMEFILTERUDP=$use_gfu
  [[ -n "$use_config" || -n "$use_strategy" ]] || die "укажите --strategy или --config"
  validate_config

  need_root
  run_zapret || exit 1
  log "zapret запущен. Нажмите Ctrl+C для завершения..."
  wait_forever
}

main() {
  case "${1:-}" in
    daemon)
      run_daemon ;;
    kill|stop)
      need_root
      stop_zapret ;;
    run)
      shift
      cmd_run "$@" ;;
    -h|--help|help|"")
      run_usage ;;
    *)
      run_usage >&2
      exit 2 ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
