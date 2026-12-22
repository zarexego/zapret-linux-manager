#!/usr/bin/env bash
# report.sh — санитизированный диагностический архив для issue.
# Подключается через source из zapretctl.
# shellcheck shell=bash

report_sanitize_stream() {
  sed -E \
    -e 's#(https?://)[^/@[:space:]]+@#\1[REDACTED]@#g' \
    -e 's/(Cookie:[[:space:]]*).*/\1[REDACTED]/Ig' \
    -e 's/(Authorization:[[:space:]]*).*/\1[REDACTED]/Ig' \
    -e 's/(Bearer[[:space:]]+)[A-Za-z0-9._~+\/-]+/\1[REDACTED]/Ig' \
    -e 's/([?&][^=[:space:]"'"'"']*=)[^&[:space:]"'"'"']+/\1[REDACTED]/Ig' \
    -e 's/([A-Za-z0-9_]*(TOKEN|SECRET|PASSWORD|PASSWD|API_KEY|ACCESS_KEY)[A-Za-z0-9_]*[[:space:]]*[:=][[:space:]]*)[^[:space:]"'"'"']+/\1[REDACTED]/Ig' \
    -e 's/\b[A-Za-z0-9_-]{32,}\b/[REDACTED]/g' \
    -e 's/\b([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}\b/[MAC]/g' \
    -e 's/\b([0-9]{1,3}\.){3}[0-9]{1,3}\b/[IP]/g'
}

report_add_sanitized() {
  local dst=$1 rel=$2
  [[ -f "$rel" ]] || return 0
  mkdir -p "$(dirname "$dst")"
  report_sanitize_stream <"$rel" >"$dst" 2>/dev/null || true
  chmod 0600 "$dst" 2>/dev/null || true
}

cmd_report() {
  local output="" no_logs=0 arg
  while [[ $# -gt 0 ]]; do
    arg=$1
    case "$arg" in
      --output)
        [[ $# -ge 2 ]] || die "report: для --output нужен файл"
        output=$2; shift 2 ;;
      --no-logs) no_logs=1; shift ;;
      *) die "report: неизвестный аргумент: $arg" ;;
    esac
  done
  [[ -n "$output" ]] || output="$PWD/zapret-report-$(date -u +%Y%m%d-%H%M%S).tar.gz"
  [[ ! -e "$output" ]] || die "report: файл уже существует: $output"

  local old_umask tmp
  old_umask=$(umask)
  umask 077
  tmp=$(mktemp -d 2>/dev/null) || { umask "$old_umask"; die "report: не удалось создать временный каталог"; }
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'; umask '$old_umask'" RETURN

  {
    printf 'zapret-linux-manager report\n'
    printf 'generated=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if git -C "$ROOT" describe --tags --always >/dev/null 2>&1; then
      printf 'version=%s\n' "$(git -C "$ROOT" describe --tags --always 2>/dev/null)"
      printf 'commit=%s\n' "$(git -C "$ROOT" rev-parse HEAD 2>/dev/null)"
    else
      printf 'version=unknown\n'
    fi
    printf 'kernel=%s\n' "$(uname -srm 2>/dev/null || true)"
    if [[ -r /etc/os-release ]]; then
      grep -E '^(NAME|VERSION)=' /etc/os-release 2>/dev/null || true
    fi
    printf 'MODE=%s\n' "$MODE"
    printf 'WARP_MODE=%s\n' "$WARP_MODE"
    printf 'ZAPRET_SERVICE=%s\n' "$ZAPRET_SERVICE"
    printf 'ZAPRET_STRATEGY=%s\n' "$ZAPRET_STRATEGY"
    printf 'GAMEFILTER_TCP=%s\n' "$GAMEFILTER_TCP"
    printf 'GAMEFILTER_UDP=%s\n' "$GAMEFILTER_UDP"
    printf 'zapret_active=%s\n' "$(systemctl is-active "$ZAPRET_SERVICE" 2>/dev/null || true)"
    printf 'nfqws_running=%s\n' "$(pgrep -x nfqws >/dev/null 2>&1 && echo yes || echo no)"
    printf 'warp_active=%s\n' "$(systemctl is-active warp-svc.service 2>/dev/null || true)"
  } >"$tmp/summary.txt" 2>/dev/null || true

  report_add_sanitized "$tmp/config.sanitized" "$CONF"
  report_add_sanitized "$tmp/engine-conf.env.sanitized" "$ZAPRET_DIR/conf.env"
  report_add_sanitized "$tmp/last-good.conf.sanitized" "$STATE_DIR/last-good.conf"

  if [[ -d "$STATE_DIR" ]]; then
    local f
    for f in "$STATE_DIR"/diagnose-*.json "$STATE_DIR"/diagnose-*.env; do
      [[ -f "$f" ]] || continue
      report_add_sanitized "$tmp/diagnostics/$(basename "$f")" "$f"
    done
  fi

  if (( no_logs == 0 )); then
    {
      systemctl status "$ZAPRET_SERVICE" --no-pager 2>&1 || true
      printf '\n--- journalctl ---\n'
      journalctl -u "$ZAPRET_SERVICE" -n 200 --no-pager 2>&1 || true
    } >"$tmp/service.log" 2>/dev/null || true
    report_add_sanitized "$tmp/service.log.sanitized" "$tmp/service.log"
    rm -f "$tmp/service.log"
  else
    printf 'логи исключены (--no-logs)\n' >"$tmp/service.log"
    report_add_sanitized "$tmp/service.log.sanitized" "$tmp/service.log"
    rm -f "$tmp/service.log"
  fi

  report_sanitize_stream <"$tmp/summary.txt" >"$tmp/summary.txt.sanitized" 2>/dev/null || true
  mv -f "$tmp/summary.txt.sanitized" "$tmp/summary.txt"
  chmod 0600 "$tmp/summary.txt"

  local out_dir out_base tmp_archive=""
  out_dir=$(dirname "$output")
  out_base=$(basename "$output")
  mkdir -p "$out_dir" 2>/dev/null || { umask "$old_umask"; die "report: не удалось создать каталог: $out_dir"; }
  tmp_archive=$(mktemp "$out_dir/.$out_base.tmp.XXXXXX" 2>/dev/null) || {
    umask "$old_umask"; die "report: не удалось создать временный архив"; }
  if ! tar -C "$tmp" -czf "$tmp_archive" .; then
    rm -f "$tmp_archive"
    umask "$old_umask"
    die "report: не удалось собрать архив"
  fi
  if ! mv -f "$tmp_archive" "$output"; then
    rm -f "$tmp_archive"
    umask "$old_umask"
    die "report: не удалось сохранить $output"
  fi
  chmod 0600 "$output" 2>/dev/null || true
  umask "$old_umask"
  ok "отчёт сохранён: $output"
}
