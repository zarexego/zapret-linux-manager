#!/usr/bin/env bash
#
# vpn-guard.sh — автопауза zapret при активном стороннем VPN/TUN.
#
# Обнаруживает VPN по default/split-default маршрутам через tun/tap/wg
# интерфейсы (Happ/Xray, WireGuard, OpenVPN, Tailscale, ZeroTier и др.).
# При активном VPN останавливает только zapret-engine (с сохранением
# желаемого MODE), а после отключения VPN возобновляет его через zapretctl.
set -uo pipefail

BASE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(dirname -- "$BASE_DIR")
CONF="${ZAPRETCTL_CONF:-$ROOT/config}"

conf_value(){
  local file=$1 key=$2 def=${3:-} line k v
  if [[ ! -f "$file" ]]; then
    printf '%s' "$def"
    return 0
  fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    [[ "$line" =~ ^[[:space:]]*($|#) ]] && continue
    [[ "$line" == *=* ]] || continue
    k=${line%%=*}; v=${line#*=}
    k=${k#"${k%%[![:space:]]*}"}; k=${k%"${k##*[![:space:]]}"}
    v=${v#"${v%%[![:space:]]*}"}; v=${v%"${v##*[![:space:]]}"}
    if [[ ${#v} -ge 2 && "${v:0:1}" == '"' && "${v: -1}" == '"' ]]; then
      v=${v:1:${#v}-2}
    fi
    if [[ "$k" == "$key" ]]; then
      printf '%s' "$v"
      return 0
    fi
  done <"$file"
  printf '%s' "$def"
}

ZAPRET_DIR_RAW=$(conf_value "$CONF" ZAPRET_DIR "$ROOT/engine")
ZAPRET_DIR=${ZAPRET_DIR_RAW//\$\{ROOT\}/$ROOT}
STATE_DIR="$ZAPRET_DIR/state"
MARKER="$STATE_DIR/vpn-pause.env"
SERVICE=$(conf_value "$CONF" ZAPRET_SERVICE zapret-engine.service)
AUTOPAUSE=$(conf_value "$CONF" VPN_AUTOPAUSE true)

log(){ printf '[%s] vpn-guard: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

is_vpn_iface(){
  local iface=$1
  [[ -e "/sys/class/net/$iface/tun_flags" ]] && return 0
  case "$iface" in
    wg*|awg*|tun*|utun*|tap*|ppp*|pptp*|l2tp*|ipsec*|xfrm*|vti*|tailscale*|\
    happ*|xray*|sing-box*|singbox*|mihomo*|clash*|vpn*|mullvad*|proton*|\
    nordlynx*|openvpn*|zt*|warp*|CloudflareWARP*|gpd*|nebula*)
      return 0 ;;
  esac
  if command -v ip >/dev/null 2>&1 &&
      grep -qE 'wireguard|openvpn|tun type|tap' <<<"$(ip -d link show dev "$iface" 2>/dev/null)"; then
    return 0
  fi
  return 1
}

vpn_ifaces(){
  command -v ip >/dev/null 2>&1 || return 0
  {
    ip -o -4 route show table all 2>/dev/null || true
    ip -o -6 route show table all 2>/dev/null || true
  } | awk '
    $1=="default" || $1=="0.0.0.0/1" || $1=="128.0.0.0/1" ||
    $1=="::/1" || $1=="8000::/1" {
      for (i=2; i<NF; i++) if ($i=="dev") { print $(i+1); break }
    }'
}

detect_vpns(){
  local iface seen=" " found=0 out=""
  while IFS= read -r iface; do
    [[ -n "$iface" ]] || continue
    [[ "$seen" == *" $iface "* ]] && continue
    seen+="$iface "
    if is_vpn_iface "$iface"; then
      if (( found )); then out+=" "; fi
      out+=$iface
      found=1
    fi
  done < <(vpn_ifaces)
  (( found )) || return 1
  printf '%s' "$out"
}

ensure_state(){ mkdir -p "$STATE_DIR" 2>/dev/null || true; }

marker_get(){
  local key=$1
  [[ -f "$MARKER" ]] || return 1
  awk -F= -v k="$key" '
    $1==k { v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit }
  ' "$MARKER" 2>/dev/null
}

write_marker(){
  local vpn=$1 since=$2 clears=$3
  ensure_state
  printf 'VPN=%s\nSINCE=%s\nCLEAR_COUNT=%s\n' "$vpn" "$since" "$clears" >"$MARKER"
}

engine_active(){
  systemctl is-active --quiet "$SERVICE" 2>/dev/null && return 0
  pgrep -x nfqws >/dev/null 2>&1
}

wait_engine_stopped(){
  local _
  for _ in $(seq 1 30); do
    engine_active || return 0
    sleep 0.1
  done
  return 1
}

pause_for_vpn(){
  local vpn=$1 was=0 old_vpn="" since stopped=1
  ensure_state
  if [[ -f "$MARKER" ]]; then
    was=1
    old_vpn=$(marker_get VPN 2>/dev/null || true)
    since=$(marker_get SINCE 2>/dev/null || true)
  fi
  [[ -n "${since:-}" ]] || since=$(date +%s)

  if (( ! was )) || [[ "$old_vpn" != "$vpn" ]]; then
    log "обнаружен VPN ($vpn): zapret переводится на паузу"
  fi
  write_marker "$vpn" "$since" 0

  if engine_active; then
    systemctl stop "$SERVICE" >/dev/null 2>&1 || true
    if wait_engine_stopped; then
      log "zapret остановлен на время VPN ($vpn)"
    else
      stopped=0
      log "zapret ещё останавливается для VPN ($vpn), guard повторит проверку"
    fi
  fi
  (( stopped )) || return 1
}

resume_after_vpn(){
  local mode clears since vpn out
  mode=$(conf_value "$CONF" MODE zapret)
  case "$mode" in
    zapret|warp-proxy) ;;
    *)
      rm -f "$MARKER"
      log "VPN отключён: пауза снята (MODE=$mode, запуск zapret не требуется)"
      return 0 ;;
  esac

  clears=$(marker_get CLEAR_COUNT 2>/dev/null || true)
  [[ "$clears" =~ ^[0-9]+$ ]] || clears=0
  clears=$((clears + 1))
  since=$(marker_get SINCE 2>/dev/null || true)
  [[ -n "$since" ]] || since=$(date +%s)
  vpn=$(marker_get VPN 2>/dev/null || true)
  if (( clears < 2 )); then
    write_marker "$vpn" "$since" "$clears"
    log "VPN не обнаружен ($clears/2) — zapret пока на паузе"
    return 0
  fi

  if out=$("$ROOT/zapretctl" restart 2>&1); then
    if [[ -f "$MARKER" ]]; then
      log "VPN появился во время возобновления — zapret снова на паузе"
      return 0
    fi
    log "VPN отключён: zapret возобновлён (MODE=$mode)"
    return 0
  fi
  write_marker "$vpn" "$since" 0
  log "VPN отключён, но zapret не возобновился: ${out##*$'\n'}"
  return 1
}

sync_vpn(){
  local vpns
  if vpns=$(detect_vpns); then
    if [[ "$AUTOPAUSE" == true ]]; then
      if [[ -f "$MARKER" ]] || engine_active; then
        pause_for_vpn "$vpns"
      fi
    fi
    return 0
  fi
  if [[ -f "$MARKER" ]]; then
    resume_after_vpn
    return $?
  fi
  return 0
}

usage(){
  cat <<'EOF'
Usage: vpn-guard.sh <command>

Commands:
  detect            напечатать активные VPN-интерфейсы (rc 0) или rc 1
  sync              автопауза/возобновление zapret по текущему VPN
  pause [IFACES]    принудительно поставить zapret на паузу
EOF
}

case "${1:-sync}" in
  detect)
    vpns=$(detect_vpns) || exit 1
    printf '%s\n' "$vpns"
    ;;
  sync)
    sync_vpn
    ;;
  pause)
    vpn=${2:-}
    [[ -n "$vpn" ]] || vpn=$(detect_vpns) || exit 1
    pause_for_vpn "$vpn"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
