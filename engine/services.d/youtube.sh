#!/usr/bin/env bash
# youtube.sh — диагностика YouTube: DNS, HTML, GGC TCP/QUIC и путь через WARP.
# shellcheck shell=bash
# shellcheck disable=SC2034

service_youtube_run() {
  PROBE_SERVICE=youtube
  local html ggc_body qbody
  local res vid=""
  local page_ok=0 ggc_tested=0 ggc_tcp_ok=0 ggc_quic_ok=0 ggc_quic_tested=0
  local page_quic_ok=0 warp_diag=0 warp_page_ok=0 warp_ggc_ok=0

  probe_check_dns www.youtube.com dns

  html=$(mktemp)
  res=$(probe_http_to_file "https://www.youtube.com/watch?v=jNQXAC9IVRw&hl=en" "$html" \
        -H 'Accept-Language: en-US,en;q=0.9')
  probe_res_fields "$res"
  if probe_http_ok && probe_body_contains "$html" 'serverAbrStreamingUrl|googlevideo\.com|ytInitialPlayerResponse|youtube'; then
    page_ok=1
    probe_add_check "youtube_html" ok "http=${P_CODE} size=${P_SIZE} time=${P_TIME}s ip=${P_IP}"
  else
    probe_add_check "youtube_html" fail "http=${P_CODE} size=${P_SIZE} rc=${P_RC}"
  fi

  vid=$(grep -oE '(https:(\\?/){2})?[A-Za-z0-9.-]+\.googlevideo\.com(\\?/)videoplayback[^"[:space:]]*' "$html" 2>/dev/null | head -n1 || true)
  if [[ -n "$vid" ]]; then
    vid=$(printf '%s' "$vid" | sed -e 's#\\u0026#\&#g' -e 's#\\/#/#g' -e 's#\\u003d#=#g')
    if [[ "$vid" != https://* && "$vid" != http://* ]]; then vid="https://$vid"; fi
    ggc_tested=1
    ggc_body=$(mktemp)
    res=$(probe_http_to_file "$vid" "$ggc_body" -r 0-2047)
    probe_res_fields "$res"
    if [[ "$P_RC" == 0 && "$P_CODE" =~ ^[234][0-9][0-9]$ ]]; then
      ggc_tcp_ok=1
      probe_add_check "ggc_tcp" ok "http=${P_CODE} size=${P_SIZE} time=${P_TIME}s ip=${P_IP}"
    else
      probe_add_check "ggc_tcp" fail "http=${P_CODE} size=${P_SIZE} rc=${P_RC} ip=${P_IP}"
    fi
    if probe_http3_supported; then
      ggc_quic_tested=1
      res=$(probe_quic_to_file "$vid" "$ggc_body" -r 0-2047)
      probe_res_fields "$res"
      if [[ "$P_RC" == 0 && "$P_CODE" =~ ^[234][0-9][0-9]$ ]]; then
        ggc_quic_ok=1
        probe_add_check "ggc_quic" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
      else
        probe_add_check "ggc_quic" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
      fi
    else
      probe_add_check "ggc_quic" skip "curl без HTTP/3"
    fi
    rm -f "$ggc_body"
  else
    probe_add_check "ggc_range" skip "googlevideo URL не найден в HTML"
  fi

  if probe_http3_supported; then
    qbody=$(mktemp)
    res=$(probe_quic_to_file "https://www.youtube.com/watch?v=jNQXAC9IVRw&hl=en" "$qbody" \
          -H 'Accept-Language: en-US,en;q=0.9')
    probe_res_fields "$res"
    if probe_http_ok && [[ "$P_CODE" == 2* ]]; then
      page_quic_ok=1
      probe_add_check "youtube_quic" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
    else
      probe_add_check "youtube_quic" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
    fi
    rm -f "$qbody"
  else
    probe_add_check "youtube_quic" skip "curl без HTTP/3"
  fi

  if probe_warp_available; then
    warp_diag=1
    qbody=$(mktemp)
    res=$(probe_warp_http_to_file "https://www.youtube.com/watch?v=jNQXAC9IVRw&hl=en" "$qbody" \
          -H 'Accept-Language: en-US,en;q=0.9')
    probe_res_fields "$res"
    if probe_http_ok && probe_body_contains "$qbody" 'serverAbrStreamingUrl|googlevideo\.com|ytInitialPlayerResponse|youtube'; then
      warp_page_ok=1
      probe_add_check "warp_page" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
    else
      probe_add_check "warp_page" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
    fi
    if [[ -n "$vid" ]]; then
      res=$(probe_warp_http_to_file "$vid" "$qbody" -r 0-2047)
      probe_res_fields "$res"
      if [[ "$P_RC" == 0 && "$P_CODE" =~ ^[234][0-9][0-9]$ ]]; then
        warp_ggc_ok=1
        probe_add_check "warp_ggc" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
      else
        probe_add_check "warp_ggc" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
      fi
    else
      probe_add_check "warp_ggc" skip "googlevideo URL не найден"
    fi
    rm -f "$qbody"
  else
    probe_add_check "warp_probe" skip "WARP proxy недоступен или --no-warp"
  fi
  rm -f "$html"

  if (( page_ok || ggc_tcp_ok )); then
    if (( page_ok && ggc_tcp_ok )); then PROBE_PATH_CURRENT=ok; else PROBE_PATH_CURRENT=fail; fi
  else
    PROBE_PATH_CURRENT=fail
  fi
  if (( warp_diag )); then
    if (( warp_page_ok && warp_ggc_ok )); then PROBE_PATH_WARP=ok; else PROBE_PATH_WARP=fail; fi
  else
    PROBE_PATH_WARP=skip
  fi

  if (( PROBE_DNS_POISON )); then
    probe_finish DNS_POISON high dns_on "системный DNS отдаёт подменный IP; включите DoT/DoH"
  elif (( PROBE_DNS_FAIL )); then
    probe_finish DNS_POISON medium dns_on "системный резолвер не вернул IPv4 для YouTube; включите DoT/DoH"
  elif (( !page_ok )); then
    if (( warp_diag && warp_page_ok )); then
      probe_finish WARP_OK high warp_proxy "прямой путь YouTube не работает, через WARP proxy работает"
    elif (( page_quic_ok )); then
      probe_finish TCP_DPI high zapret "TCP/TLS YouTube не проходит, QUIC работает; проверьте HTTP/3 или zapret"
    else
      probe_finish UNKNOWN medium unknown "YouTube HTML недоступен, недостаточно данных для вывода"
    fi
  elif (( !ggc_tested )); then
    probe_finish UNKNOWN medium unknown "HTML открылся, но не удалось извлечь GGC URL; соберите report"
  elif (( !ggc_tcp_ok && (!ggc_quic_tested || !ggc_quic_ok) )); then
    if (( warp_diag && warp_page_ok && warp_ggc_ok )); then
      probe_finish BAD_GGC high warp_proxy_pac "GGC-хост недоступен напрямую по TCP/QUIC, через WARP proxy работает"
    else
      local conf=high
      (( ggc_quic_tested )) || conf=medium
      probe_finish BAD_GGC "$conf" warp_proxy_pac "GGC-хост недоступен напрямую по TCP/QUIC; нужен PAC/WARP для GGC"
    fi
  elif (( ggc_tcp_ok && ggc_quic_tested && !ggc_quic_ok )); then
    probe_finish QUIC_BLOCK high zapret "QUIC GGC заблокирован, TCP GGC работает; ограничьте QUIC или включите zapret"
  elif (( !ggc_tcp_ok && ggc_quic_tested && ggc_quic_ok )); then
    probe_finish TCP_DPI high zapret "TCP GGC не проходит, QUIC работает; проверьте HTTP/3 или zapret"
  else
    probe_finish OK high none "YouTube HTML и GGC работают"
  fi
}
