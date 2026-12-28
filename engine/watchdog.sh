#!/usr/bin/env bash
#
# watchdog.sh — проверка и восстановление zapret-engine.
#
# Запускается systemd-таймером (zapret-watchdog.timer) от root.
# Проверяет: active-состояние сервиса, процесс nfqws, nft-таблицу и
# доступность YouTube. При сбое перезапускает движок (не более 3 попыток
# в час), при повторной ошибке пробует откат на last-good через zapretctl.
#
set -uo pipefail

BASE_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
ROOT=$(dirname -- "$BASE_DIR")
CONF="$ROOT/config"
ENGINE_SERVICE=zapret-engine.service
STATE_DIR="$BASE_DIR/state"
LOCK="$STATE_DIR/tune.lock"
ATTEMPTS="$STATE_DIR/watchdog.attempts"
FAILS="$STATE_DIR/watchdog.fails"
LAST_OK="$STATE_DIR/watchdog.last-ok"
UA='Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 Chrome/126.0 Safari/537.36'

log(){ printf '[%s] watchdog: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  log "ошибка: нужен root"
  exit 1
fi
mkdir -p "$STATE_DIR"

conf_mode(){
  awk -F= '$1=="MODE"{v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$CONF" 2>/dev/null
}
conf_key(){
  awk -F= -v k="$2" '$1==k {v=substr($0,index($0,"=")+1); gsub(/^[ \t"]+|[ \t"]+$/,"",v); print v; exit}' "$1" 2>/dev/null
}

MODE=$(conf_mode)
case "$MODE" in
  zapret|warp-proxy) ;;
  *) exit 0 ;;
esac

# tune останавливает/запускает тестовые стратегии — не мешаем ему
if [[ -f "$LOCK" ]]; then
  pid=$(cat "$LOCK" 2>/dev/null || true)
  if [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null; then
    log "tune выполняется (pid $pid) — проверка отложена"
    exit 0
  fi
  rm -f "$LOCK"
fi

# При активном VPN или незавершённой VPN-паузе управление берёт vpn-guard:
# watchdog не должен перезапускать zapret поверх VPN.
if [[ -f "$BASE_DIR/vpn-guard.sh" ]]; then
  bash "$BASE_DIR/vpn-guard.sh" sync >/dev/null 2>&1 || true
  if [[ -f "$STATE_DIR/vpn-pause.env" ]]; then
    exit 0
  fi
fi

core_ok(){
  systemctl is-active --quiet "$ENGINE_SERVICE" 2>/dev/null &&
    pgrep -x nfqws >/dev/null 2>&1 &&
    nft list table inet zapretunix >/dev/null 2>&1
}

network_ok(){
  local code
  code=$(curl -sS -m 8 -o /dev/null -w '%{http_code}' -A "$UA" https://www.youtube.com/ 2>/dev/null || true)
  [[ "${code:-000}" =~ ^(2|3) ]]
}

clear_fail(){
  rm -f "$FAILS"
}

mark_ok(){
  date +%s >"$LAST_OK" 2>/dev/null || true
  clear_fail
}

check_all(){
  core_ok || return 1
  network_ok || return 1
  return 0
}

if check_all; then
  mark_ok
  exit 0
fi

fail_count=0
[[ -f "$FAILS" ]] && fail_count=$(cat "$FAILS" 2>/dev/null || echo 0)
[[ "$fail_count" =~ ^[0-9]+$ ]] || fail_count=0
fail_count=$((fail_count + 1))
echo "$fail_count" >"$FAILS"

core_failed=0
core_ok || core_failed=1

# Сетевой сбой мог быть кратковременным: для него ждём 2 подряд,
# сбой сервиса/nfqws/nft восстанавливаем сразу.
if (( core_failed == 0 && fail_count < 2 )); then
  log "сеть недоступна (попытка $fail_count/2) — ждём следующей проверки"
  exit 1
fi

now=$(date +%s)
touch "$ATTEMPTS" 2>/dev/null || true
awk -v now="$now" '$1 ~ /^[0-9]+$/ && $1 >= now-3600 {print $1}' "$ATTEMPTS" >"${ATTEMPTS}.tmp" 2>/dev/null || true
mv -f "${ATTEMPTS}.tmp" "$ATTEMPTS" 2>/dev/null || true
attempts=$(wc -l <"$ATTEMPTS" 2>/dev/null || echo 0)
attempts=${attempts//[^0-9]/}
if (( attempts >= 3 )); then
  log "ошибка: лимит 3 рестарта в час исчерпан (core_failed=$core_failed)"
  exit 1
fi
echo "$now" >>"$ATTEMPTS"

log "сбой (core_failed=$core_failed, fail_count=$fail_count) — перезапускаю $ENGINE_SERVICE"
systemctl restart "$ENGINE_SERVICE" >/dev/null 2>&1 || true
sleep 3

if check_all; then
  log "сервис восстановлен перезапуском"
  mark_ok
  exit 0
fi

# Откат на последнюю рабочую конфигурацию, если она отличается от текущей
if [[ -f "$STATE_DIR/last-good.conf" ]]; then
  cur_strategy=$(conf_key "$BASE_DIR/conf.env" strategy)
  cur_iface=$(conf_key "$BASE_DIR/conf.env" interface)
  good_strategy=$(conf_key "$STATE_DIR/last-good.conf" ZAPRET_STRATEGY)
  good_iface=$(conf_key "$STATE_DIR/last-good.conf" ZAPRET_INTERFACE)
  if [[ -n "$good_strategy" && ( "$good_strategy" != "$cur_strategy" || "${good_iface:-any}" != "${cur_iface:-any}" ) ]]; then
    log "пробую откат на last-good (strategy=$good_strategy, iface=${good_iface:-any})"
    if "$ROOT/zapretctl" rollback --quiet; then
      sleep 2
      if check_all; then
        log "сервис восстановлен откатом"
        mark_ok
        exit 0
      fi
    fi
    log "откат не помог"
  fi
fi

log "ошибка: сервис не восстановлен"
exit 1
