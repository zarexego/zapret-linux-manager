#!/usr/bin/env bash
# steam.sh — диагностика Steam: мастерская, Web API, CDN и путь через WARP.
# shellcheck shell=bash
# shellcheck disable=SC2034

service_steam_run() {
  PROBE_SERVICE=steam
  local body res
  local page_ok=0 api_ok=0 cdn_ok=0
  local warp_diag=0 warp_page_ok=0 warp_api_ok=0 warp_cdn_ok=0

  probe_check_dns steamcommunity.com dns

  body=$(mktemp)
  res=$(probe_http_to_file "https://steamcommunity.com/workshop/" "$body" \
        -H 'Accept-Language: en-US,en;q=0.9')
  probe_res_fields "$res"
  if probe_http_ok && probe_body_contains "$body" 'steamcommunity|workshop|steam'; then
    page_ok=1
    probe_add_check "steam_html" ok "http=${P_CODE} size=${P_SIZE} time=${P_TIME}s ip=${P_IP}"
  else
    probe_add_check "steam_html" fail "http=${P_CODE} size=${P_SIZE} rc=${P_RC}"
  fi

  res=$(probe_http_to_file "https://api.steampowered.com/ISteamWebAPIUtil/GetServerInfo/v1/" "$body")
  probe_res_fields "$res"
  if probe_http_ok && probe_body_contains "$body" 'servertime|server_time|steam'; then
    api_ok=1
    probe_add_check "steam_api" ok "http=${P_CODE} size=${P_SIZE} time=${P_TIME}s ip=${P_IP}"
  else
    probe_add_check "steam_api" fail "http=${P_CODE} size=${P_SIZE} rc=${P_RC}"
  fi

  res=$(probe_http_to_file "https://cdn.akamai.steamstatic.com/steam/apps/730/capsule_231x87.jpg" "$body")
  probe_res_fields "$res"
  if probe_http_ok && [[ "$P_CODE" == 2* && "$P_SIZE" -gt 0 ]]; then
    cdn_ok=1
    probe_add_check "steam_cdn" ok "http=${P_CODE} size=${P_SIZE} time=${P_TIME}s ip=${P_IP}"
  else
    probe_add_check "steam_cdn" fail "http=${P_CODE} size=${P_SIZE} rc=${P_RC}"
  fi

  if probe_warp_available; then
    warp_diag=1
    res=$(probe_warp_http_to_file "https://steamcommunity.com/workshop/" "$body")
    probe_res_fields "$res"
    if probe_http_ok && probe_body_contains "$body" 'steamcommunity|workshop|steam'; then
      warp_page_ok=1
      probe_add_check "warp_html" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
    else
      probe_add_check "warp_html" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
    fi
    res=$(probe_warp_http_to_file "https://api.steampowered.com/ISteamWebAPIUtil/GetServerInfo/v1/" "$body")
    probe_res_fields "$res"
    if probe_http_ok && probe_body_contains "$body" 'servertime|server_time|steam'; then
      warp_api_ok=1
      probe_add_check "warp_api" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
    else
      probe_add_check "warp_api" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
    fi
    res=$(probe_warp_http_to_file "https://cdn.akamai.steamstatic.com/steam/apps/730/capsule_231x87.jpg" "$body")
    probe_res_fields "$res"
    if probe_http_ok && [[ "$P_CODE" == 2* && "$P_SIZE" -gt 0 ]]; then
      warp_cdn_ok=1
      probe_add_check "warp_cdn" ok "http=${P_CODE} time=${P_TIME}s ip=${P_IP}"
    else
      probe_add_check "warp_cdn" fail "http=${P_CODE} rc=${P_RC} ip=${P_IP}"
    fi
  else
    probe_add_check "warp_probe" skip "WARP proxy недоступен или --no-warp"
  fi
  rm -f "$body"

  if (( page_ok && api_ok && cdn_ok )); then
    PROBE_PATH_CURRENT=ok
  else
    PROBE_PATH_CURRENT=fail
  fi
  if (( warp_diag )); then
    if (( warp_page_ok && warp_api_ok && warp_cdn_ok )); then PROBE_PATH_WARP=ok; else PROBE_PATH_WARP=fail; fi
  else
    PROBE_PATH_WARP=skip
  fi

  if (( PROBE_DNS_POISON )); then
    probe_finish DNS_POISON high dns_on "системный DNS отдаёт подменный IP для Steam; включите DoT/DoH"
  elif (( PROBE_DNS_FAIL )); then
    probe_finish DNS_POISON medium dns_on "системный резолвер не вернул IPv4 для Steam; включите DoT/DoH"
  elif (( page_ok && (!api_ok || !cdn_ok) )); then
    if (( warp_diag && warp_page_ok && warp_api_ok && warp_cdn_ok )); then
      probe_finish CDN_BLOCK high warp_proxy "HTML Steam открывается, API/CDN не работают напрямую; WARP proxy работает"
    else
      probe_finish CDN_BLOCK high warp_proxy "HTML Steam открывается, но API или CDN недоступны; нужен WARP/hostlist"
    fi
  elif (( !page_ok && warp_diag && warp_page_ok )); then
    probe_finish WARP_OK high warp_proxy "Steam недоступен напрямую, через WARP proxy работает"
  elif (( page_ok && api_ok && cdn_ok )); then
    probe_finish OK high none "Steam HTML, API и CDN работают"
  else
    probe_finish UNKNOWN medium unknown "Недостаточно данных для классификации Steam; соберите report"
  fi
}
