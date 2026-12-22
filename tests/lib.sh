#!/usr/bin/env bash
# Общие помощники sandbox-тестов.

TEST_SRC_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)

pass(){ printf '  ok: %s\n' "$*"; }
fail(){ printf '  FAIL: %s\n' "$*" >&2; exit 1; }

assert_eq(){
  [[ "$1" == "$2" ]] || fail "${3:-assert_eq}: ожидалось [$2], получено [$1]"
}
assert_contains(){
  [[ "$1" == *"$2"* ]] || fail "${3:-assert_contains}: [$1] не содержит [$2]"
}
assert_not_contains(){
  [[ "$1" != *"$2"* ]] || fail "${3:-assert_not_contains}: [$1] содержит [$2]"
}
assert_file_line(){
  local file=$1 line=$2 msg=${3:-assert_file_line}
  [[ -f "$file" ]] || fail "$msg: нет файла $file"
  grep -qxF -- "$line" "$file" || fail "$msg: в $file нет строки [$line]"
}
assert_file_contains(){
  local file=$1 pat=$2 msg=${3:-assert_file_contains}
  [[ -f "$file" ]] || fail "$msg: нет файла $file"
  grep -qF -- "$pat" "$file" || fail "$msg: в $file нет [$pat]"
}
assert_no_file_line(){
  local file=$1 line=$2 msg=${3:-assert_no_file_line}
  [[ ! -f "$file" ]] || ! grep -qxF -- "$line" "$file" || fail "$msg: в $file есть лишняя строка [$line]"
}

# Копия проекта для изолированного прогона (без .git, config, результатов).
make_sandbox_repo(){
  local dest=$1
  rm -rf "$dest"
  mkdir -p "$dest"
  tar -C "$TEST_SRC_ROOT" \
    --exclude='./.git' --exclude='./results' --exclude='./dist' --exclude='./config' \
    --exclude='./engine/state' --exclude='./engine/conf.env' \
    --exclude='./engine/user-lists/ipset-ggc-auto.txt' \
    --exclude='./engine/zapret-latest/lists/ipset-ggc.txt' \
    --exclude='./engine/zapret-latest/.service' \
    -cf - . | tar -C "$dest" --no-same-owner -xf -
}

# Root-тесты запускаются в user namespace (локально) либо сразу от root (CI).
sandbox_reexec(){
  if [[ ${EUID:-$(id -u)} -eq 0 ]]; then
    return 0
  fi
  if command -v unshare >/dev/null 2>&1 && unshare -r -m true 2>/dev/null; then
    exec unshare -r -m bash "$(readlink -f -- "$0")" --inner "$@"
  fi
  printf '  SKIP: нужен root или unshare -r -m\n'
  exit 0
}

write_mock(){
  local path=$1 content=$2
  printf '%s\n' "$content" >"$path"
  chmod +x "$path"
}
