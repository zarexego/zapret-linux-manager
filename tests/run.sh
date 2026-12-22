#!/usr/bin/env bash
# Запуск всех тестов проекта.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd "$ROOT"

shopt -s nullglob
tests=(tests/test_*.sh)
if ((${#tests[@]} == 0)); then
  echo "тесты не найдены" >&2
  exit 1
fi

for t in "${tests[@]}"; do
  printf '== %s ==\n' "$t"
  bash "$t"
done
printf '\nВсе тесты пройдены (%d).\n' "${#tests[@]}"
