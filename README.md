# zapret-linux-manager

Компактный Linux-менеджер обхода DPI-блокировок и замедления YouTube/Discord
поверх **zapret (`nfqws`)** с опциональным **Cloudflare WARP** и шифрованным DNS (DoT).

Версия: `v0.1.0` (см. `CHANGELOG.md`).

## Чем отличается от upstream

- **Надстройка, а не форк движка**: `nfqws` и стратегии Flowseal/bol-van
  вендорены в `engine/`; наш код — `zapretctl` (CLI + меню) и `tune.sh`.
- **Linux-нативная интеграция**: systemd-юниты, автозапуск, NetworkManager-dispatcher
  и systemd-resolved для DoT; без ручного `service.sh` и Windows-`.bat`-логики.
- **Режимы**: `zapret`, `warp-proxy` (SOCKS5 + zapret), `warp` (полный туннель с
  автоматическим откатом на zapret при неудаче), `off`.
- **Каталог сервисов и tune-матрица**: `services.list`, профили
  `default/youtube/discord/social/media/ai/misc/blocked/all`, параллельные пробы
  TCP/QUIC, веса, score, таблицы, `--apply`.
- **DoT-подсистема**: `zapretctl dns on/off/status/test` с персистом через
  NM-dispatcher.
- **Практические фиксы RU-сети**: user-list с доменами, подсеть `94.24.132.0/24`
  в ipset для YouTube QUIC, диагностика `doctor`/`status`.

## Поддерживаемые системы

- Linux с **systemd** (нужен для `zapretctl start`/автозапуска);
- **NetworkManager + systemd-resolved** (`resolvectl`) — для `zapretctl dns`;
- `nft`, `curl`, `ip`, `pgrep`, `awk`, `getent`;
- опционально `cloudflare-warp-bin` (`warp-cli`) для режимов WARP;
- движок `engine/nfqws` — готовый бинарник **x86-64 Linux**. Для других
  архитектур пересоберите `nfqws` из upstream (см. `THIRD_PARTY.md`).

## Установка

```bash
git clone <URL> zapret-linux-manager
cd zapret-linux-manager
./install.sh
```

`install.sh` проверит зависимости, создаст `config` из `config.example` (если его
нет), выполнит `doctor` и включит автозапуск (`zapretctl boot enable`).

Вручную:

```bash
./zapretctl doctor
sudo ./zapretctl start zapret
sudo ./zapretctl boot enable
```

Удаление системных интеграций (юниты, dispatcher, DoT, управляемая запись в `/etc/hosts`):

```bash
./uninstall.sh
```

## Использование

```bash
./zapretctl status
./zapretctl doctor

sudo ./zapretctl start zapret        # только zapret (по умолчанию)
sudo ./zapretctl start warp-proxy    # zapret + WARP SOCKS5 (127.0.0.1:40000)
sudo ./zapretctl start warp          # только WARP (полный туннель, с откатом на zapret)
sudo ./zapretctl stop                # всё выключить (MODE=off)
sudo ./zapretctl restart             # применить текущий MODE

./zapretctl strategy list
sudo ./zapretctl strategy set general_alt10.bat
sudo ./zapretctl strategy auto

./zapretctl warp status
sudo ./zapretctl warp register
sudo ./zapretctl warp proxy          # WARP SOCKS5-прокси (не выключает zapret)
sudo ./zapretctl warp on             # полный WARP (выключает zapret)
sudo ./zapretctl warp off

./zapretctl dns status
sudo ./zapretctl dns on
sudo ./zapretctl dns off
./zapretctl dns test www.instagram.com

./zapretctl boot print
./zapretctl boot status
sudo ./zapretctl boot enable
sudo ./zapretctl boot disable

sudo ./zapretctl menu                # интерактивное меню
```

`start`, `stop`, `restart` и `boot enable` требуют root (скрипт сам вызывает `sudo`).

## Конфиг

Файл `config` рядом со скриптом (или путь из `ZAPRETCTL_CONF`), пример — `config.example`.
Конфиг читается безопасным парсером (не `source`), допустимые ключи:

```
MODE=zapret                                  # zapret | warp | warp-proxy | off
ZAPRET_DIR=${ROOT}/engine
ZAPRET_SERVICE=zapret-engine.service
ZAPRET_STRATEGY=general_alt11.bat
ZAPRET_INTERFACE=any                         # или имя интерфейса, напр. eth0
WARP_MODE=proxy                              # proxy | warp
WARP_PROXY_PORT=40000
DOT_RESOLVERS="1.1.1.1#cloudflare-dns.com 1.0.0.1#cloudflare-dns.com"
DNS_BLOCKED_IP=78.29.1.40                    # заглушка DNS вашего провайдера
```

Перед каждым стартом `engine/user-lists/*.txt` синхронизируются в
`engine/zapret-latest/lists/` — правьте user-lists в `engine/user-lists/`.

## Подбор стратегий (`tune`)

```bash
./zapretctl tune list
./zapretctl tune probe                     # проверить текущую сеть
./zapretctl tune probe --profile blocked
sudo ./zapretctl tune run                  # матрица по default
sudo ./zapretctl tune run --profile all
sudo ./zapretctl tune run --profile blocked
sudo ./zapretctl tune run --profile discord --apply
./zapretctl tune run --limit 8 --wait 3 --parallel 8
./zapretctl tune run --strategies general_alt10.bat,general_nix1.bat
```

Каталог сервисов — `services.list` (формат описан в файле), результаты —
`results/tune-*.tsv` (каталог в `.gitignore`).

**Ограничение:** tune проверяет доступность страниц и `redirector.googlevideo.com`,
а не реальное воспроизведение YouTube-видео (SABR/UMP). Для видео YouTube важна
доступность именно GGC-хостов `*.googlevideo.com`.

## DNS-подмена и DoT

Провайдер может подменять DNS-ответ для отдельных доменов на заглушку
(например `78.29.1.40`). `nfqws` это не лечит — нужен шифрованный DNS:

```bash
./zapretctl dns on       # DoT через resolvectl на default-интерфейс + NM-dispatcher
./zapretctl dns off      # вернуть DNS к DHCP
./zapretctl dns status   # проверить, что instagram не указывает на заглушку
```

Резолверы задаются в `DOT_RESOLVERS` (по умолчанию Cloudflare). Важно:

- Cloudflare даёт рабочие edge-IP Instagram, но не резолвит `*.proton.me`
  (SERVFAIL/DNSSEC); Google наоборот. При необходимости смените `DOT_RESOLVERS`.
- Для `proton.me` можно прописать актуальные IP в `/etc/hosts` вручную
  (IP зависят от сети и могут устареть).
- `Telegram` в сетях с IP-блокировкой ходит только через WARP-прокси
  (`127.0.0.1:40000`). В Telegram: Настройки → Продвинутые → Тип соединения → SOCKS5.

## YouTube и QUIC

- Браузер должен поддерживать и использовать **HTTP/3 (QUIC)**: в Firefox проверьте
  `network.http.http3.enable = true` (в `about:config` или `user.js` профиля).
- В этом релизе в `engine/zapret-latest/lists/ipset-all.txt` добавлена подсеть
  `94.24.132.0/24` (RU GGC-ноды), чтобы QUIC-правила zapret применялись к ним.
  Если провайдер/Google сменит подсети, добавьте актуальные диапазоны или
  добавьте `googlevideo.com` в `engine/user-lists/list-general-user.txt`.
- Без QUIC (только TCP) видео RU GGC может не грузиться даже при работающей
  главной странице YouTube — это ограничение сети/Dpi, а не tune-проверки.

## WARP

- **proxy** — SOCKS5-прокси на `127.0.0.1:40000` (remote DNS), не меняет маршруты
  системы и не мешает zapret. Удобно для Telegram/Proton/браузера.
- **warp / warp on** — полный туннель; выключает zapret. Если WARP блокируется
  провайдером, `zapretctl` автоматически откатывается на zapret.
- `warp-proxy-autoconnect.service` создаётся/включается автоматически при
  `boot enable`/`warp proxy` и удаляется при `boot disable`/`uninstall.sh`.

## Безопасность и ограничения

- `zapretctl` работает от root и меняет системные настройки (systemd, nftables через
  движок, resolvectl, NM-dispatcher, `/etc/hosts`). Запускайте только доверенный код.
- Движок вендорен вместе с проектом; см. `THIRD_PARTY.md` — лицензия обёртки
  Sergeydigl3 требует уточнения перед публичным распространением.
- Полный WARP и DoT-резолверы зависят от сети; IP-заглушка и подсети GGC —
  регионозависимые значения.
- Нет CI и автотестов; базовая проверка — `bash -n`/`shellcheck` и `zapretctl doctor`.

## Лицензия и благодарности

Наш код — MIT (`LICENSE`). Сторонние компоненты и их лицензии — `THIRD_PARTY.md`.
Спасибо bol-van (zapret), Flowseal (стратегии) и Sergeydigl3 (Linux-обёртка).
