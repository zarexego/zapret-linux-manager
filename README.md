<div align="center">

# 🚀 Zapret Linux Manager 🐧

### Менеджер обхода замедления YouTube и Discord на Linux: zapret + WARP + DoT

На базе стратегий [Flowseal](https://github.com/Flowseal/zapret-discord-youtube) и [zapret](https://github.com/bol-van/zapret) от bol-van

**Проверено на:**
Arch Linux • systemd • NetworkManager + systemd-resolved

[![License](https://img.shields.io/badge/License-MIT-green?style=for-the-badge)](LICENSE)
[![Release](https://img.shields.io/badge/Release-v0.1.0-blue?style=for-the-badge)](../../releases)
[![Platform](https://img.shields.io/badge/Platform-Linux%20%2F%20systemd-important?style=for-the-badge&logo=linux&logoColor=white)](../../)
[![Stars](https://img.shields.io/github/stars/zarexego/zapret-linux-manager?style=social)](https://github.com/zarexego/zapret-linux-manager/stargazers)
[![Forks](https://img.shields.io/github/forks/zarexego/zapret-linux-manager?style=social)](https://github.com/zarexego/zapret-linux-manager/network/members)

</div>

---

<div align="center">

[Быстрый старт](#быстрый-старт) • [Возможности](#возможности) • [Использование](#использование) • [Конфиг](#конфиг) • [Подбор стратегий](#подбор-стратегий-tune) • [DNS и DoT](#dns-и-dot) • [YouTube и QUIC](#youtube-и-quic) • [WARP](#warp) • [Автозагрузка](#автозагрузка) • [Поддержка](#поддержка-и-помощь)

</div>

---

## Быстрый старт

```bash
git clone https://github.com/zarexego/zapret-linux-manager.git
cd zapret-linux-manager

./install.sh
```

`install.sh` проверит зависимости, создаст `config` из `config.example`, выполнит `doctor` и включит автозапуск.

Или вручную:

```bash
./zapretctl doctor
sudo ./zapretctl start zapret
sudo ./zapretctl boot enable
```

Интерактивное меню (один запрос sudo):

```bash
sudo ./zapretctl menu
```

> 💡 **Работа без пароля:** запускайте `sudo ./zapretctl menu` — скрипт сам запросит sudo один раз.

> 💡 Что-то не работает? Сначала прочитайте раздел [Поддержка и помощь](#поддержка-и-помощь)

---

**Требования:**
- Linux с **systemd** (нужен для `zapretctl start`/автозапуска)
- **NetworkManager + systemd-resolved** (`resolvectl`) — для `zapretctl dns`
- Работает через **nftables** (`nft`), нужны `curl`, `ip`, `pgrep`, `awk`, `getent`
- Опционально: `cloudflare-warp-bin` (`warp-cli`) для режимов WARP
- Движок `engine/nfqws` — бинарник **x86-64 Linux** (для других архитектур пересоберите из upstream, см. [THIRD_PARTY.md](THIRD_PARTY.md))

---

## Возможности

- **Чем отличается от upstream**
  - Надстройка, а не форк: `nfqws` и стратегии вендорены в `engine/`, наш код — `zapretctl` и `tune.sh`
  - Linux-нативная интеграция: systemd-юниты, автозапуск, NM-dispatcher, systemd-resolved
  - Режимы: `zapret`, `warp-proxy` (SOCKS5 + zapret), `warp` (полный туннель с откатом), `off`
  - Каталог сервисов и tune-матрица с профилями и пробами TCP/QUIC
  - DoT-подсистема с персистом через NetworkManager-dispatcher
  - Практические фиксы RU-сети: user-list доменов и подсеть `94.24.132.0/24` в ipset для YouTube QUIC

- **Команды**
  - `status`, `doctor`, `start/stop/restart`, `strategy`, `warp`, `dns`, `boot`, `tune`, `menu`
  - Проверка состояния сервисов/`nfqws`/WARP и доступности Google/YouTube/Discord

---

## Использование

### Основные команды

```bash
./zapretctl status
./zapretctl doctor

sudo ./zapretctl start zapret        # только zapret (по умолчанию)
sudo ./zapretctl start warp-proxy    # zapret + WARP SOCKS5 (127.0.0.1:40000)
sudo ./zapretctl start warp          # только WARP (полный туннель, с откатом на zapret)
sudo ./zapretctl stop                # всё выключить (MODE=off)
sudo ./zapretctl restart             # применить текущий MODE
```

`start`, `stop`, `restart` и `boot enable` требуют root (скрипт сам вызывает `sudo`).

### Стратегии

```bash
./zapretctl strategy list
sudo ./zapretctl strategy set general_alt10.bat
sudo ./zapretctl strategy auto
```

### Интерактивное меню

```bash
sudo ./zapretctl menu
```

Пункты: статус, включить/выключить/перезапустить, выбор стратегии, подбор стратегий (tune), WARP, DNS, автозапуск, doctor, редактирование конфига.

---

## Конфиг

Файл `config` рядом со скриптом (или путь из `ZAPRETCTL_CONF`). Пример — [config.example](config.example).
Конфиг читается безопасным парсером (не `source`).

<details>
<summary>Допустимые ключи config</summary>

```ini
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

Перед каждым стартом `engine/user-lists/*.txt` синхронизируются в `engine/zapret-latest/lists/` — правьте user-lists в `engine/user-lists/`.

</details>

---

## Подбор стратегий (tune)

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

Профили: `default`, `youtube`, `discord`, `social`, `media`, `ai`, `misc`, `blocked`, `all`.
Каталог сервисов — [services.list](services.list), результаты — `results/tune-*.tsv` (каталог в `.gitignore`).

> [!WARNING]
> `tune` проверяет доступность страниц и `redirector.googlevideo.com`, а не реальное воспроизведение видео YouTube (SABR/UMP). Для видео важна доступность именно GGC-хостов `*.googlevideo.com` (см. [YouTube и QUIC](#youtube-и-quic)).

---

## DNS и DoT

Провайдер может подменять DNS-ответ для отдельных доменов на заглушку (например, `78.29.1.40`). `nfqws` это не лечит — нужен шифрованный DNS:

```bash
./zapretctl dns status
sudo ./zapretctl dns on
sudo ./zapretctl dns off
./zapretctl dns test www.instagram.com
```

`dns on` ставит DoT на default-интерфейс через `resolvectl` и сохраняет его через NetworkManager-dispatcher `/etc/NetworkManager/dispatcher.d/90-zapret-dot` (переживает перезагрузку/переподключение). `dns off` возвращает DNS по DHCP.

<details>
<summary>Особенности DoT и резолверов</summary>

- Резолверы задаются в `DOT_RESOLVERS` (по умолчанию Cloudflare).
- Cloudflare даёт рабочие edge-IP Instagram, но не резолвит `*.proton.me` (SERVFAIL/DNSSEC); Google наоборот.
- Для `proton.me` можно прописать актуальные IP в `/etc/hosts` вручную (IP зависят от сети и могут устареть).
- `Telegram` в сетях с IP-блокировкой ходит только через WARP-прокси (`127.0.0.1:40000`). В Telegram: Настройки → Продвинутые → Тип соединения → SOCKS5.

</details>

---

## YouTube и QUIC

- Браузер должен поддерживать и использовать **HTTP/3 (QUIC)**: в Firefox проверьте `network.http.http3.enable = true` (в `about:config` или `user.js` профиля).
- В этом релизе в `engine/zapret-latest/lists/ipset-all.txt` добавлена подсеть `94.24.132.0/24` (RU GGC-ноды), чтобы QUIC-правила zapret применялись к ним.
- Если провайдер/Google сменит подсети, добавьте актуальные диапазоны или добавьте `googlevideo.com` в `engine/user-lists/list-general-user.txt`.

> [!NOTE]
> Без QUIC (только TCP) видео RU GGC может не грузиться даже при работающей главной странице YouTube — это ограничение сети/DPI, а не tune-проверки.

---

## WARP

```bash
./zapretctl warp status
sudo ./zapretctl warp register
sudo ./zapretctl warp proxy          # WARP SOCKS5-прокси (не выключает zapret)
sudo ./zapretctl warp on             # полный WARP (выключает zapret)
sudo ./zapretctl warp off
```

- **proxy** — SOCKS5-прокси на `127.0.0.1:40000` (remote DNS), не меняет маршруты системы и не мешает zapret. Удобно для Telegram/Proton/браузера.
- **warp / warp on** — полный туннель; выключает zapret. Если WARP блокируется провайдером, `zapretctl` автоматически откатывается на zapret.
- `warp-proxy-autoconnect.service` создаётся/включается автоматически при `boot enable`/`warp proxy` и удаляется при `boot disable`/`uninstall.sh`.

```bash
curl --socks5-hostname 127.0.0.1:40000 https://proton.me/
```

---

## Автозагрузка

```bash
./zapretctl boot print
./zapretctl boot status
sudo ./zapretctl boot enable
sudo ./zapretctl boot disable
```

`zapretctl.service` при загрузке выполняет `zapretctl restart` (применяет текущий `MODE` из `config`), при остановке — `zapretctl stop --keep-mode`.

<details>
<summary>Логи и статус systemd</summary>

```bash
systemctl status zapretctl.service
journalctl -u zapretctl.service -n 50 --no-pager

systemctl status zapret-engine.service
journalctl -u zapret-engine.service -n 50 --no-pager
```

</details>

---

## Удаление

```bash
./uninstall.sh
```

Удаляет systemd-юниты (включая `warp-proxy-autoconnect.service`), NM-dispatcher/DoT, управляемую запись Proton в `/etc/hosts`. Файлы проекта остаются на месте.

---

## Поддержка и помощь

> [!IMPORTANT]
> Это **менеджер/адаптер**. Он не гарантирует, что стратегии разблокируют всё: результат зависит от провайдера, региона и текущих блокировок.

### Если ничего не работает

**Прежде чем создавать Issue или Discussion:**

1. Выполните `./zapretctl doctor` и `sudo ./zapretctl status`.
2. Попробуйте другой профиль/стратегию: `sudo ./zapretctl tune run --profile blocked` или `sudo ./zapretctl strategy set general_alt10.bat`.
3. Для YouTube-видео проверьте HTTP/3 в браузере и подсеть GGC в `ipset-all.txt` (см. [YouTube и QUIC](#youtube-и-quic)).
4. Посмотрите [Issues в репозитории со стратегиями Flowseal](https://github.com/Flowseal/zapret-discord-youtube/issues) — возможно, проблема уже обсуждается там.

### Когда писать Issue в этот репозиторий

- Ошибки и вопросы по **`zapretctl`, `tune.sh`, systemd/DoT/WARP-интеграции**
- Предложения по улучшению менеджера и документации
- Проблемы воспроизводимости `install.sh`/`uninstall.sh`

**Pull Request приветствуются!**

---

## Лицензия и благодарности

Наш код — **MIT** ([LICENSE](LICENSE)). Сторонние компоненты и их лицензии — [THIRD_PARTY.md](THIRD_PARTY.md).

Спасибо [bol-van](https://github.com/bol-van/zapret) (zapret), [Flowseal](https://github.com/Flowseal/zapret-discord-youtube) (стратегии) и [Sergeydigl3](https://github.com/Sergeydigl3/zapret-discord-youtube-linux) (Linux-обёртка).

> ⚠️ Перед публичным распространением ознакомьтесь с разделом про лицензию обёртки в [THIRD_PARTY.md](THIRD_PARTY.md).

---

<div align="center">

[![Star History Chart](https://api.star-history.com/svg?repos=zarexego/zapret-linux-manager&type=Date)](https://star-history.com/#zarexego/zapret-linux-manager&Date)

</div>
