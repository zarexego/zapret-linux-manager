#!/usr/bin/env bash
# engine/service.sh: парсинг всех стратегий, GGC-инъекция и Game Filter.
set -euo pipefail
source "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
repo="$TMP/repo"
make_sandbox_repo "$repo"

# shellcheck disable=SC1090
source "$repo/engine/service.sh"

conf="$repo/engine/conf.env"
write_conf(){
  cat >"$conf" <<EOF
interface=any
gamefiltertcp=$1
gamefilterudp=$2
strategy=general_alt11.bat
firewall_backend=auto
EOF
}

has_arg(){
  local needle=$1 a
  for a in "${NFQWS_ARGS[@]}"; do
    [[ "$a" == "$needle" ]] && return 0
  done
  return 1
}

write_conf false false
set_defaults
load_conf "$conf"
sync_user_lists

runtime="$repo/engine/zapret-latest/lists/ipset-ggc.txt"
[[ -s "$runtime" ]] || fail "sync_user_lists не создал runtime GGC"
pass "runtime GGC создан из ручного списка"

count=0
for f in "$repo/engine/zapret-latest"/*.bat; do
  [[ "${f##*/}" == service.bat ]] && continue
  parse_strategy_file "$f"
  all=0 ggc=0
  for a in "${NFQWS_ARGS[@]}"; do
    [[ "$a" == "--ipset=lists/ipset-all.txt" ]] && all=$((all+1))
    [[ "$a" == "--ipset=lists/ipset-ggc.txt" ]] && ggc=$((ggc+1))
  done
  (( ggc >= 1 && ggc == all )) || fail "GGC-инъекция ${f##*/}: all=$all ggc=$ggc"
  count=$((count+1))
done
assert_eq "$count" "20" "количество стратегий"
pass "все $count стратегий парсятся с GGC-инъекцией"

write_conf true false
set_defaults; load_conf "$conf"
parse_strategy_file "$repo/engine/zapret-latest/general_alt11.bat"
assert_contains "$TCP_PORTS" "1024-65535" "tcp: TCP_PORTS"
assert_contains "$UDP_PORTS" ",12" "tcp: UDP_PORTS должен использовать dummy-порт 12"
has_arg "--filter-tcp=1024-65535" || fail "tcp: нет правила --filter-tcp=1024-65535"
has_arg "--filter-udp=12" || fail "tcp: нет dummy-правила --filter-udp=12"
pass "Game Filter TCP включает 1024-65535 и отключает UDP dummy-портом"

write_conf false false
set_defaults; load_conf "$conf"
parse_strategy_file "$repo/engine/zapret-latest/general_alt11.bat"
assert_not_contains "$TCP_PORTS" "1024-65535" "off: TCP_PORTS"
assert_not_contains "$UDP_PORTS" "1024-65535" "off: UDP_PORTS"
for a in "${NFQWS_ARGS[@]}"; do
  [[ "$a" == *"%GameFilter"* ]] && fail "off: плейсхолдер остался в NFQWS_ARGS: $a"
  [[ "$a" == "--filter-tcp=1024-65535" || "$a" == "--filter-udp=1024-65535" ]] && fail "off: лишнее правило $a"
done
pass "Game Filter off не оставляет плейсхолдеров и правил 1024-65535"

printf 'Service-тесты пройдены.\n'
