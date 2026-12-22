# Changelog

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
