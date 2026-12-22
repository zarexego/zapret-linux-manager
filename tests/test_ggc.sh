#!/usr/bin/env bash
# GGC: объединение списков, фильтрация CIDR и сохранение автосписка при сбое.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
repo="$TMP/repo"
make_sandbox_repo "$repo"

ggc="$repo/engine/ggc.sh"
user="$repo/engine/user-lists/ipset-ggc-user.txt"
auto="$repo/engine/user-lists/ipset-ggc-auto.txt"
runtime="$repo/engine/zapret-latest/lists/ipset-ggc.txt"
mock="$TMP/mock"
mkdir -p "$mock"
export MOCK="$mock"

cat >"$user" <<'EOF'
# user list
198.51.100.0/24
203.0.113.0/24
198.51.100.0/24
999.1.1.1/24
not-a-cidr
EOF
cat >"$auto" <<'EOF'
203.0.113.0/24
EOF

write_mock "$mock/curl" '#!/usr/bin/env bash
[[ -f "$MOCK/curl-ok" ]] || exit 1
out=""
while (($#)); do
  case "$1" in
    -o) out=$2; shift 2 ;;
    *) shift ;;
  esac
done
if [[ -n "$out" ]]; then
  printf "%s\n" "<html>rr1---sn-abc.googlevideo.com</html>" >"$out"
fi
exit 0'
write_mock "$mock/getent" '#!/usr/bin/env bash
if [[ "${1:-}" == ahostsv4 ]]; then
  printf "203.0.113.77 STREAM %s\n" "${2:-}"
  exit 0
fi
exit 2'

export PATH="$mock:$PATH"

out=$(bash "$ggc" sync)
mapfile -t lines <"$runtime"
assert_eq "${#lines[@]}" "2" "sync: количество уникальных CIDR"
assert_eq "${lines[0]}" "198.51.100.0/24" "sync: первый CIDR"
assert_eq "${lines[1]}" "203.0.113.0/24" "sync: второй CIDR"
pass "sync объединяет и фильтрует CIDR"

out=$(bash "$ggc" update)
assert_eq "$(cat "$auto")" "203.0.113.0/24" "update fail: автосписок сохраняется"
assert_contains "$out" "оставляю прежний автосписок" "update fail: предупреждение"
mapfile -t lines <"$runtime"
assert_eq "${#lines[@]}" "2" "update fail: runtime не потерян"
pass "update сохраняет прежний автосписок при недоступном YouTube"

touch "$mock/curl-ok"
out=$(bash "$ggc" update)
assert_contains "$out" "обновлено: 1 GGC-подсетей" "update ok: итог"
assert_file_contains "$auto" "# generated " "update ok: заголовок автосписка"
assert_file_line "$auto" "203.0.113.0/24" "update ok: новая подсеть в auto"
assert_file_line "$runtime" "203.0.113.0/24" "update ok: runtime обновлён"
assert_file_line "$runtime" "198.51.100.0/24" "update ok: ручной список сохранён"
pass "update генерирует автосписок и runtime"

printf 'GGC-тесты пройдены.\n'
