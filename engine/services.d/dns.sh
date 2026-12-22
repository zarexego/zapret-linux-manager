#!/usr/bin/env bash
# dns.sh — диагностика подмены DNS для YouTube и Instagram.
# shellcheck shell=bash
# shellcheck disable=SC2034

service_dns_run() {
  PROBE_SERVICE=dns
  probe_check_dns www.youtube.com dns_youtube
  probe_check_dns www.instagram.com dns_instagram

  if (( PROBE_DNS_POISON )); then
    PROBE_PATH_CURRENT=fail
    probe_finish DNS_POISON high dns_on "системный DNS отдаёт подменный IP; включите DoT/DoH"
  elif (( PROBE_DNS_FAIL )); then
    PROBE_PATH_CURRENT=fail
    probe_finish DNS_POISON medium dns_on "системный резолвер не вернул IPv4; включите DoT/DoH"
  elif (( PROBE_DNS_MISMATCH )); then
    PROBE_PATH_CURRENT=ok
    probe_finish OK medium none "ответы DNS и DoH отличаются (возможна CDN-балансировка), явной подмены нет"
  else
    PROBE_PATH_CURRENT=ok
    probe_finish OK high none "системный DNS и DoH дают согласованные IPv4"
  fi
}
