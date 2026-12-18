#!/usr/bin/env bash
#
# ggc.sh — собирает IP-диапазоны YouTube GGC для nfqws.
#
#   sync    объединить статический и автоматический списки в runtime-файл
#   update  получить актуальные GGC-хосты из YouTube и пересобрать список
#   show    показать статический, автоматический и runtime-списки
#
# Статический список: engine/user-lists/ipset-ggc-user.txt
# Доп. хосты:         engine/user-lists/ggc-hosts.txt
# Автосписок:         engine/user-lists/ipset-ggc-auto.txt (генерируется)
# Runtime для nfqws:  engine/zapret-latest/lists/ipset-ggc.txt
#
set -euo pipefail

BASE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
USER_FILE="$BASE_DIR/user-lists/ipset-ggc-user.txt"
AUTO_FILE="$BASE_DIR/user-lists/ipset-ggc-auto.txt"
HOSTS_FILE="$BASE_DIR/user-lists/ggc-hosts.txt"
RUNTIME_FILE="$BASE_DIR/zapret-latest/lists/ipset-ggc.txt"
VIDEO_ID=${ZAPRET_GGC_VIDEO_ID:-jNQXAC9IVRw}
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36'

log(){ printf '[ggc] %s\n' "$*"; }
err(){ printf '[ggc] ошибка: %s\n' "$*" >&2; }

valid_cidr(){
  local s=$1
  [[ "$s" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]{1,2})?$ ]] || return 1
  awk -F'[./]' '
    NF >= 4 {
      for (i=1; i<=4; i++) if ($i < 0 || $i > 255) exit 1
      if (NF == 5 && ($5 < 0 || $5 > 32)) exit 1
      exit 0
    }
    { exit 1 }
  ' <<<"$s"
}

ipv4_to_24(){
  awk -F. 'NF >= 4 { printf "%s.%s.%s.0/24\n", $1, $2, $3 }'
}

clean_file(){
  local file=$1 line
  [[ -f "$file" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    line=${line%%#*}
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -n "$line" ]] || continue
    valid_cidr "$line" || continue
    printf '%s\n' "$line"
  done <"$file"
  return 0
}

sync_runtime(){
  local tmp
  mkdir -p "$(dirname "$RUNTIME_FILE")"
  tmp=$(mktemp "${RUNTIME_FILE}.XXXXXX")
  {
    clean_file "$USER_FILE"
    clean_file "$AUTO_FILE"
  } | sort -u >"$tmp"
  if [[ -s "$tmp" ]]; then
    chmod 0644 "$tmp"
    mv -f "$tmp" "$RUNTIME_FILE"
  else
    rm -f "$tmp" "$RUNTIME_FILE"
  fi
}

collect_hosts(){
  local html=$1
  {
    grep -oE '[A-Za-z0-9.-]+\.googlevideo\.com' "$html" 2>/dev/null || true
    if [[ -f "$HOSTS_FILE" ]]; then
      while IFS= read -r h || [[ -n "$h" ]]; do
        h=${h%$'\r'}
        h=${h%%#*}
        h="${h#"${h%%[![:space:]]*}"}"
        h="${h%"${h##*[![:space:]]}"}"
        if [[ -n "$h" ]]; then
          printf '%s\n' "$h"
        fi
      done <"$HOSTS_FILE"
    fi
  } | grep -E '^[A-Za-z0-9.-]+\.googlevideo\.com$' | sort -u || true
  return 0
}

update_list(){
  command -v curl >/dev/null 2>&1 || { err "нужен curl"; return 1; }
  command -v getent >/dev/null 2>&1 || { err "нужен getent"; return 1; }

  local tmpd html hosts ips n
  tmpd=$(mktemp -d)
  # shellcheck disable=SC2064
  trap "rm -rf '$tmpd'" RETURN
  html="$tmpd/watch.html"
  hosts="$tmpd/hosts.txt"
  ips="$tmpd/ips.txt"

  log "запрашиваю YouTube (video=$VIDEO_ID)..."
  if ! curl -fsSL --connect-timeout 5 --max-time 20 \
      -A "$UA" -H 'Accept-Language: en-US,en;q=0.9' \
      "https://www.youtube.com/watch?v=$VIDEO_ID&hl=en" -o "$html"; then
    : >"$html"
    log "предупреждение: страница YouTube недоступна, проверяю сохранённые хосты"
  fi

  collect_hosts "$html" >"$hosts"
  if [[ ! -s "$hosts" ]]; then
    if [[ -s "$AUTO_FILE" ]]; then
      log "предупреждение: GGC-хосты не найдены; оставляю прежний автосписок"
      sync_runtime
      return 0
    fi
    err "не найдено GGC-хостов (страница YouTube недоступна или изменилась)"
    return 1
  fi

  : >"$ips"
  local h
  while IFS= read -r h; do
    [[ -n "$h" ]] || continue
    getent ahostsv4 "$h" 2>/dev/null | awk '{print $1}' >>"$ips" || true
  done <"$hosts"
  grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}$' "$ips" | sort -u | ipv4_to_24 | sort -u >"$tmpd/ggc.txt" || true

  if [[ ! -s "$tmpd/ggc.txt" ]]; then
    if [[ -s "$AUTO_FILE" ]]; then
      err "не удалось определить новые GGC-адреса; оставляю прежний автосписок"
      sync_runtime
      return 0
    fi
    err "не удалось определить GGC-адреса"
    return 1
  fi

  {
    printf '# generated %s; video=%s; hosts=%s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "$VIDEO_ID" "$(wc -l <"$hosts")"
    cat "$tmpd/ggc.txt"
  } >"$tmpd/auto.new"
  mv -f "$tmpd/auto.new" "$AUTO_FILE"
  sync_runtime
  n=$(wc -l <"$tmpd/ggc.txt")
  log "обновлено: $n GGC-подсетей (/24), runtime: $RUNTIME_FILE"
}

show_list(){
  local f label n
  for f in "$USER_FILE" "$AUTO_FILE" "$RUNTIME_FILE"; do
    label=${f#"$BASE_DIR/"}
    if [[ -f "$f" ]]; then
      n=$(grep -vcE '^[[:space:]]*(#|$)' "$f" 2>/dev/null || true)
      printf '  %-46s %s записей\n' "$label" "${n:-0}"
      grep -vE '^[[:space:]]*(#|$)' "$f" 2>/dev/null | sed 's/^/    /' || true
    else
      printf '  %-46s отсутствует\n' "$label"
    fi
  done
}

case "${1:-show}" in
  sync)   sync_runtime ;;
  update) update_list ;;
  show|status) show_list ;;
  -h|--help|help)
    cat <<EOF
ggc.sh — список YouTube GGC для nfqws

  sync     собрать runtime-файл из ipset-ggc-user.txt и ipset-ggc-auto.txt
  update   обновить автосписок по хостам YouTube и выполнить sync
  show     показать статический, авто- и runtime-списки

Переменные:
  ZAPRET_GGC_VIDEO_ID   видео для обнаружения GGC (по умолчанию $VIDEO_ID)

Файлы:
  $USER_FILE
  $HOSTS_FILE
  $AUTO_FILE
  $RUNTIME_FILE
EOF
    ;;
  *) err "неизвестная команда: $1"; exit 2 ;;
esac
