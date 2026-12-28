# Changelog

## v1.3.3 — 2026-12-28

### PAC для Telegram Web через WARP SOCKS5

- Добавлена команда `zapretctl pac status|on|off|path`: генерирует PAC-файл
  `engine/state/tg-web.pac`, который маршрутизирует Telegram-домены
  (`*.telegram.org`, `*.t.me`, `*.telegram.me`, `*.telesco.pe`) через
  `SOCKS5 127.0.0.1:$WARP_PROXY_PORT`, а всё остальное — `DIRECT`.
- `pac on` автоматически поднимает WARP в режиме proxy (`warp-svc`, `mode proxy`,
  `proxy port $WARP_PROXY_PORT`, `connect`) при необходимости, затем пишет PAC;
  генерация идемпотентна — неизменный файл не перезаписывается.
- `pac status` показывает наличие файла, состояние WARP и прослушивание SOCKS5;
  `pac path` печатает путь к PAC; `pac off` удаляет файл. Системный прокси не
  меняется — PAC указывается в браузере вручную.
- В интерактивное меню добавлен пункт `PAC (Telegram Web через WARP)`.

### Тесты и документация

- Добавлен `tests/test_pac.sh`: пустой статус, `path`, `on` с автоподъёмом WARP
  и проверкой доменов/fallback `DIRECT`/порта, идемпотентность (mtime),
  статус после `on`, удаление через `off`.
- README и ROADMAP обновлены до v1.3.3.

## v1.3.2 — 2026-12-23

### VPN-совместимость (Happ/Xray, WireGuard, OpenVPN)

- Добавлен `engine/vpn-guard.sh`: определяет активный сторонний VPN/TUN по
  `default`/split-default маршрутам (`0.0.0.0/1`, `128.0.0.0/1` и IPv6-аналоги)
  через TUN/TAP/WireGuard-подобные интерфейсы (`tun*`, `utun*`, `wg*`, `zt*` для
  Happ/ZeroTier, `tailscale*`, `ppp*`, `happ*` и др.).
- При активном VPN zapret автоматически ставится на паузу: останавливается
  `zapret-engine.service`, очищаются правила nftables и `nfqws`, при этом
  `MODE`/стратегия в `config` сохраняются. `start zapret` при уже активном VPN
  сразу создаёт паузу и не поднимает движок.
- После отключения VPN zapret возобновляется автоматически (через
  `zapretctl restart`) после двух чистых проверок подряд (гистерезис ~20с);
  состояние паузы хранится в `engine/state/vpn-pause.env`.
- Добавлен `zapret-vpn-guard.timer` (проверка каждые 10с), устанавливается через
  `boot enable`/`watchdog enable`; `watchdog` уважает VPN-паузу и не
  перезапускает zapret поверх VPN.
- Новый ключ `config`: `VPN_AUTOPAUSE=true` (можно отключить `false`).
  `status`/`route status` показывают причину паузы и активный VPN-интерфейс;
  `doctor` проверяет `vpn-guard.sh` и предупреждает о VPN.

### Тесты и документация

- Добавлен `tests/test_vpn.sh`: детект Happ/ZT (`ztpp6mfwyb`), `wg0`, `tun0`,
  автопауза/повторная пауза, уважение watchdog, возобновление с гистерезисом,
  `start` при VPN и `VPN_AUTOPAUSE=false`.
- `tests/test_zapretctl.sh`, `test_watchdog.sh`, `test_tune.sh`,
  `test_diagnose.sh` изолированы mock-`ip`; `install.sh`, `uninstall.sh`,
  `scripts/package.sh`, `config.example`, README и ROADMAP обновлены до v1.3.2.


## v1.3.1 — 2026-12-22

### Исправления после live smoke-test

- YouTube/GGC: исправлено извлечение `serverAbrStreamingUrl` — сохраняется полный
  поддомен `*.googlevideo.com` (раньше получался `https://googlevideo.com/...`,
  что давало ложную TLS-ошибку `curl rc=60`). GGC-пробы считают узел доступным
  при HTTP `2xx/3xx/4xx` с успешным соединением, поэтому QUIC-ответ `403`
  трактуется как рабочий QUIC-путь, а не как блокировка.
- DNS: расхождение системного резолвера и DoH для разных публичных A-записей
  теперь только `warn` (CDN-балансировка), а не `DNS_POISON`; вердикт
  `DNS_POISON` остаётся для подмены на `DNS_BLOCKED_IP` или отсутствия ответа.
- `route plan --profile auto` не предлагает повторное применение, если целевой
  профиль (`zapret` или `warp-proxy`) уже активен.
- Тесты: фикстура проверяет полный поддомен GGC и сценарий DNS mismatch;
  `make check`, `make test` и live-прогон `diagnose`/`advise`/`route plan`/`report`
  пройдены.


## v1.3.0 — 2026-12-22

### Service Doctor и Smart Route

- Добавлен общий probe-слой `engine/probe.sh`: DNS system vs DoH, HTTP/HTTPS
  через `curl`, TCP-range, QUIC (`curl --http3-only`), WARP SOCKS5, единый
  JSON (`schema: 1`) и сохранение состояния в `engine/state/diagnose-*.json/.env`.
- Добавлены сервисы `engine/services.d/youtube.sh`, `steam.sh`, `dns.sh`:
  - YouTube: HTML, `googlevideo` range, GGC TCP/QUIC, WARP-путь → `BAD_GGC`,
    `QUIC_BLOCK`, `TCP_DPI`, `WARP_OK`, `DNS_POISON`, `UNKNOWN`;
  - Steam: HTML мастерской, Web API, Akamai CDN, WARP-путь → `CDN_BLOCK`;
  - DNS: `www.youtube.com`/`www.instagram.com`, сравнение с DoH → `DNS_POISON`.
- Новые команды `zapretctl diagnose <youtube|steam|dns> [--json] [--no-warp]`,
  `advise [--json] [service]`, `route status|plan|apply`, `report`.
  `diagnose`/`advise` не требуют root; коды `diagnose` — `0/1/2/3`.
- `route plan --profile auto` читает последнюю диагностику и не меняет систему;
  `route apply` требует подтверждение (или `--yes`), поддерживает профили
  `auto|direct|zapret|warp-proxy|warp` и DoT для `dns_on`, при ошибке
  откатывается на `last-good` и возвращает ошибку.
- `engine/report.sh` собирает `tar.gz` с версией/ОС/санитизированным конфигом,
  состоянием и диагностикой; вырезает публичные IP, MAC, токены, cookies,
  query-параметры и userinfo; поддерживает `--no-logs` и не перезаписывает файл.
- `apply_with_rollback` получил флаг `APPLY_ROLLED_BACK`, чтобы `route apply`
  отличал успешное применение от отката.

### Тесты, сборка и документация

- Добавлен `tests/test_diagnose.sh` (fixture-моки без сети): плохой GGC,
  Steam CDN-блок, DNS-подмена, UNKNOWN, JSON-схема, `advise`, plan без
  изменений, non-TTY без `--yes`, откат и успех `route apply`, санитизация
  `report` и отказ перезаписывать архив.
- `Makefile`/`install.sh`/`scripts/package.sh` включают новые файлы;
  `make check` (bash -n + ShellCheck) и `make test` проходят.
- README: раздел «Диагностика и маршрут», новые команды и ограничения;
  `ROADMAP.md`: проект переведён на текущую версию v1.3.0.


## v1.2.0 — 2026-12-22

### Game Filter (Flowseal)

- Добавлены `GAMEFILTER_TCP`/`GAMEFILTER_UDP` (по умолчанию `false`) в `zapretctl`,
  `tune.sh`, `config.example` и `last-good`; значения валидируются и сохраняются
  при применении стратегий и tune-откате.
- Новая команда `zapretctl gamefilter status|off|tcp|udp|all`: подставляет порты
  `1024-65535` в правила через `conf.env` (`gamefiltertcp`/`gamefilterudp`),
  отключённая сторона получает dummy-порт `12`, `off` убирает доп. правила.
  При ошибке применения возвращается прежний режим; `status` показывает
  текущий Game Filter.
- Добавлен пункт Game Filter в интерактивное меню.

### UX и меню

- В меню добавлены GGC (`show/sync/update`), watchdog (`status/enable/disable`)
  и откат на `last-good`; tune-меню расширено профилями и проверкой YouTube.
- Пункт «Включить обход» теперь вызывает `start zapret` (с сохранением
  `last-good`), а не обходит штатный путь применения.
- Редактор конфига сам ищет nano/vim/vi и предлагает применить изменения;
  исправлены ShellCheck-замечания в `zapretctl` и `uninstall.sh`.
- `tune.sh` после успешного отката неудачного `--apply` обновляет `last-good`.
- Для тестов доступен override пути systemd-юнита `ZAPRET_ENGINE_UNIT`.

### Сеть и совместимость

- Steam Workshop: в `list-general-user.txt` добавлены домены CDN/API Steam
  (`steamcommunity-a.akamaihd.net`, `cdn.akamai.steamstatic.com`,
  `store.akamai.steamstatic.com`, `cdn.fastly.steamstatic.com`,
  `steamuserimages-a.akamaihd.net`, `steamusercontent.com`,
  `api.steampowered.com` и др.); устраняет пустую мастерскую при доступной
  HTML-странице.
- README: описана рабочая схема YouTube через HTTPS RR + DoH, отключение IPv6
  для проблемных сетей и опциональный PAC через WARP для недоступных GGC-хостов.

### CI, тесты и упаковка

- Добавлены `tests/` (`run.sh` + sandbox-тесты GGC, service/Game Filter,
  tune, watchdog, `zapretctl`), `Makefile` (`check`, `test`, `package`) и
  `scripts/package.sh` (воспроизводимый tar.gz + SHA-256 без личных/runtime
  файлов).
- GitHub Actions: `ci.yml` (lint, ShellCheck, тесты, smoke-сборка на push/PR) и
  `release.yml` (сборка и публикация GitHub Release по тегу `v*`).
- Обновлены `README.md`, `.gitignore` (`dist/`) и `config.example`.

## v1.1.0 — 2026-12-18

- Лицензионная чистота: `engine/service.sh` переписан с нуля под MIT и больше
  не использует стороннюю Linux-обёртку; удалены `engine/src/` и
  нелицензированные `engine/custom-strategies/`.
- Новый `engine/service.sh` самодостаточен: `daemon`, `kill`, `run -s/-i/-fb`,
  nftables-правила, парсинг `.bat`, синхронизация `user-lists`, безопасное
  чтение `conf.env`.
- Поддерживается только nftables; для пользовательских стратегий можно
  создавать собственные `.bat` в `engine/custom-strategies/` (в репозиторий не
  входят).

### Надёжность (GGC, watchdog, tune v2, откат)

- GGC-ipset вынесен из вендорного `ipset-all.txt`: добавлены
  `engine/ggc.sh`, ручной `engine/user-lists/ipset-ggc-user.txt`, шаблон
  `ggc-hosts.txt` и генерируемые `ipset-ggc-auto.txt` / runtime
  `lists/ipset-ggc.txt`. `engine/service.sh` подставляет
  `--ipset=lists/ipset-ggc.txt` в группы правил с `ipset-all.txt`.
- `ggc update` строит автосписок /24 из `*.googlevideo.com` на watch-странице
  YouTube; при 429/сетевой ошибке сохраняет прежний автосписок и использует
  ручные хосты, не затирая данные redirector-диапазоном.
- Добавлены `zapretctl ggc show|sync|update`.
- Добавлен `engine/watchdog.sh` + systemd timer (`zapretctl watchdog
  status|enable|disable`): проверка сервиса/`nfqws`/`inet zapretunix`/YouTube,
  2 страйка для сетевых сбоев, не более 3 перезапусков в час, откат на
  last-good, пауза на `tune.lock` и при `MODE=off/warp`. `boot enable` включает
  watchdog, `boot disable` удаляет его юниты.
- `tune.sh` v2: QUIC-пробы через `curl --http3-only`, проба `yt_ggc_sabr`
  (weight 8) по реальному `serverAbrStreamingUrl` с кэшем
  `engine/state/yt-probe.url`, деградация без HTTP/3/кэша, lock
  `engine/state/tune.lock`, сохранение предыдущих `conf.env`/`config` и откат
  при неудачном `--apply`.
- Добавлены last-good и откат: `zapretctl rollback`, автоматический откат при
  ошибке `start/restart`/`strategy set`/tune apply; `last-good` обновляется
  только после успешного применения. `status` показывает GGC/watchdog,
  `doctor` проверяет новые скрипты и HTTP/3 в curl.
- Обновлены `install.sh`/`uninstall.sh` (права/установка/удаление watchdog и
  GGC-файлов), `.gitignore`, `README.md`, `THIRD_PARTY.md`.
- Проверено: `bash -n`, парсинг всех стратегий с инъекцией GGC, mock-тесты
  service/cleanup, watchdog (восстановление, сетевой страйк, лимит 3/час,
  откат), `zapretctl` (rollback при сбое warp-proxy/strategy, ggc update),
  tune `--apply` (успех/откат). Live-применение проверено: `nfqws` с 2
  `--ipset=lists/ipset-ggc.txt`, watchdog active, `last-good` сохранён.

### Известные ограничения

- `yt_ggc_sabr` проверяет доступность SABR-эндпоинта по HTTP/3 (ответ
  400/403 считается признаком живого GGC-пути), но не гарантирует
  воспроизведение видеопотока YouTube.
- Автосписок GGC зависит от разметки watch-страницы YouTube; при 429/бот-блоке
  используется кэш/прежний автосписок/ручные списки.

## v0.1.0 — 2026-12-17

Первый публичный релиз.

### Возможности

- CLI `zapretctl` и интерактивное меню поверх `nfqws` (zapret):
  `status`, `doctor`, `start/stop/restart`, `strategy`, `warp`, `dns`, `boot`, `tune`, `menu`.
- Режимы: `zapret`, `warp-proxy`, `warp` (с автоматическим откатом на zapret при неудачном подключении), `off`.
- `tune.sh`: каталог сервисов (`services.list`) с профилями и параллельный
  подбор стратегий (TCP/QUIC, веса, таблицы, `--apply`).
- DoT через `resolvectl` + NetworkManager-dispatcher (постоянно переживает ребут).
- Автозапуск через systemd (`zapretctl boot enable`), юнит WARP-прокси
  `warp-proxy-autoconnect.service` ставится и снимается автоматически.
- Синхронизация `engine/user-lists/*` в `engine/zapret-latest/lists/` перед стартом.
- Исправления RU-специфичных проблем: домены в user-list и подсеть
  `94.24.132.0/24` в `ipset-all.txt` для YouTube QUIC.

### Исправления/улучшения

- Конфиг читается безопасным парсером (без `source` под root).
- Пути в systemd-юнитах заключены в кавычки.
- `warp on` теперь корректно выключает zapret (полный туннель).
- `boot disable` не пытается включить несуществующий legacy-юнит.
- Удалены личные одноразовые скрипты и Windows-бинарь из движка.
- Добавлены `LICENSE`, `THIRD_PARTY.md`, `.gitignore`, `config.example`,
  `install.sh`, `uninstall.sh`, обновлён `README.md`.

### Известные ограничения

- `tune` проверяет доступность главной/`redirector.googlevideo.com`, а не
  реальное воспроизведение видео YouTube (SABR/UMP). Для YouTube-видео нужен
  включённый HTTP/3 в браузере (QUIC) либо обход TCP-блока RU GGC.
- Полный WARP (`warp`/`warp on`) режется в некоторых сетях; используйте
  `warp-proxy` (SOCKS5 `127.0.0.1:40000`) и откат на zapret.
- DoT по умолчанию на Cloudflare; Cloudflare не резолвит `*.proton.me`
  (SERVFAIL/DNSSEC). Рабочий IP Proton приходится задавать в `/etc/hosts`.
- Подсеть `94.24.132.0/24` и заглушка `78.29.1.40` зависят от сети/региона.
- Нет CI/юнит-тестов; проверка — `bash -n`, `shellcheck` (желательно) и ручной smoke-test.
