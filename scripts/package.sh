#!/usr/bin/env bash
# Сборка воспроизводимого tar.gz в dist/ с SHA-256.
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$ROOT"

VERSION=${VERSION:-$(git describe --tags --always 2>/dev/null || echo dev)}
VERSION=${VERSION//\//-}
NAME="zapret-linux-manager-$VERSION"
OUT="$ROOT/dist"

STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/$NAME" "$OUT"

tar -C "$ROOT" \
  --exclude='./.git' \
  --exclude='./dist' \
  --exclude='./results' \
  --exclude='./config' \
  --exclude='./engine/state' \
  --exclude='./engine/conf.env' \
  --exclude='./engine/user-lists/ipset-ggc-auto.txt' \
  --exclude='./engine/zapret-latest/lists/ipset-ggc.txt' \
  --exclude='./engine/zapret-latest/.service' \
  --exclude='*.log' --exclude='*.bak' --exclude='*.bak.*' --exclude='*.backup' \
  -cf - . | tar -C "$STAGE/$NAME" --no-same-owner -xf -

tar -C "$STAGE" --sort=name --mtime='@0' --owner=0 --group=0 --numeric-owner \
  -cf - "$NAME" | gzip -n >"$OUT/$NAME.tar.gz"
(cd "$OUT" && sha256sum "$NAME.tar.gz" >"$NAME.tar.gz.sha256")

listing="$STAGE/listing.txt"
tar -tzf "$OUT/$NAME.tar.gz" >"$listing"
for f in zapretctl tune.sh install.sh engine/nfqws engine/service.sh engine/probe.sh engine/report.sh engine/vpn-guard.sh engine/services.d/youtube.sh engine/services.d/steam.sh engine/services.d/dns.sh README.md LICENSE; do
  grep -qxF "$NAME/$f" "$listing" || { echo "package: нет $f" >&2; exit 1; }
done
if grep -qE "^$NAME/(config$|results/|engine/state/|engine/conf\.env$|engine/user-lists/ipset-ggc-auto\.txt$|engine/zapret-latest/lists/ipset-ggc\.txt$)" "$listing"; then
  echo "package: в архив попали runtime/личные файлы" >&2
  exit 1
fi

printf 'Собрано: %s\n' "$OUT/$NAME.tar.gz"
printf 'SHA-256: %s\n' "$OUT/$NAME.tar.gz.sha256"
