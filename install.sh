#!/usr/bin/env bash
# Установка zapret-linux-manager: проверка зависимостей, конфиг, автозапуск.
set -euo pipefail
cd "$(dirname "$0")"
ROOT=$(pwd)

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  exec sudo -- "$0" "$@"
fi

echo "== zapret-linux-manager: установка ($ROOT) =="

missing=()
for c in bash curl nft ip pgrep systemctl awk getent; do
  command -v "$c" >/dev/null 2>&1 || missing+=("$c")
done
if ((${#missing[@]})); then
  echo "Не найдены обязательные зависимости: ${missing[*]}" >&2
  exit 1
fi
command -v resolvectl >/dev/null 2>&1 || echo "! resolvectl не найден — DoT (zapretctl dns) будет недоступен"
command -v warp-cli  >/dev/null 2>&1 || echo "! warp-cli не найден — режимы WARP опциональны и будут недоступны"

for f in zapretctl tune.sh engine/nfqws engine/service.sh engine/ggc.sh engine/watchdog.sh \
         engine/probe.sh engine/report.sh engine/vpn-guard.sh engine/services.d/youtube.sh \
         engine/services.d/steam.sh engine/services.d/dns.sh \
         engine/zapret-latest/lists/ipset-all.txt engine/user-lists/list-general-user.txt \
         engine/user-lists/ipset-ggc-user.txt; do
  if [[ ! -e "$ROOT/$f" ]]; then
    echo "Повреждён релиз: нет $f" >&2
    exit 1
  fi
done

chmod +x "$ROOT/zapretctl" "$ROOT/tune.sh" "$ROOT/engine/nfqws" "$ROOT/engine/service.sh" \
         "$ROOT/engine/ggc.sh" "$ROOT/engine/watchdog.sh" "$ROOT/engine/vpn-guard.sh"
if [[ ! -f "$ROOT/config" ]]; then
  cp -a "$ROOT/config.example" "$ROOT/config"
  echo "создан config из config.example"
fi

echo
"$ROOT/zapretctl" doctor || true

echo
"$ROOT/zapretctl" boot enable

echo
"$ROOT/zapretctl" status
