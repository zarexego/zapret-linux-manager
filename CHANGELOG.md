# Changelog

## Unreleased

- Лицензионная чистота: `engine/service.sh` переписан с нуля под MIT и больше
  не использует стороннюю Linux-обёртку; удалены `engine/src/` и
  нелицензированные `engine/custom-strategies/`.
- Новый `engine/service.sh` самодостаточен: `daemon`, `kill`, `run -s/-i/-fb`,
  nftables-правила, парсинг `.bat`, синхронизация `user-lists`, безопасное
  чтение `conf.env`.
- Поддерживается только nftables; для пользовательских стратегий можно
  создавать собственные `.bat` в `engine/custom-strategies/` (в репозиторий не
  входят).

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
