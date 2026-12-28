#!/usr/bin/env bash
# Удаление системных интеграций zapret-linux-manager.
# Файлы проекта не удаляются — каталог можно убрать вручную.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
ROOT=$(pwd)

if [[ ${EUID:-$(id -u)} -ne 0 ]]; then
  exec sudo -- "$0" "$@"
fi

echo "== zapret-linux-manager: удаление =="

"$ROOT/zapretctl" stop || true
"$ROOT/zapretctl" boot disable || true

if [[ -f /etc/NetworkManager/dispatcher.d/90-zapret-dot || -f /etc/zapret-linux-manager/dns-dot.on ]]; then
  "$ROOT/zapretctl" dns off || true
fi
rm -rf /etc/zapret-linux-manager
rm -f /etc/systemd/system/warp-proxy-autoconnect.service \
      /etc/systemd/system/zapretctl.service \
      /etc/systemd/system/zapret-engine.service \
      /etc/systemd/system/zapret-watchdog.service \
      /etc/systemd/system/zapret-watchdog.timer \
      /etc/systemd/system/zapret-vpn-guard.service \
      /etc/systemd/system/zapret-vpn-guard.timer

# Удаляем только управляемую запись proton из /etc/hosts (если есть)
if grep -qF '# zapret-linux-manager proton (managed)' /etc/hosts 2>/dev/null; then
  tmp=$(mktemp)
  awk '
    /# zapret-linux-manager proton \(managed\)/ { next }
    $0 ~ /^(185\.70\.42\.45|185\.70\.42\.36|63\.181\.206\.14)[[:space:]]+(proton\.me|account\.proton\.me|protonmail\.com)$/ { next }
    { print }
  ' /etc/hosts >"$tmp" && cat "$tmp" > /etc/hosts
  rm -f "$tmp"
fi

systemctl daemon-reload 2>/dev/null || true
resolvectl flush-caches 2>/dev/null || true

echo "Системные интеграции удалены. Файлы проекта остались в $ROOT."
