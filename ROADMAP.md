# Roadmap

Текущая версия: **v1.3.3** (2026-12-28).

Документ фиксирует направление развития проекта, границы версий и критерии
готовности. Это не жёсткий контракт: порядок работ может меняться, если
меняется поведение DPI или ломается совместимость со стратегиями.

## Принципы

- Сначала диагностика причины, потом изменение конфигурации.
- Минимальное достаточное вмешательство: не включать VPN/WARP, если хватает
  hostlist, DNS или PAC.
- Любое применение настроек должно иметь `last-good` и безопасный откат.
- Сетевые проверки не должны требовать root, если они не меняют систему.
- Совместимость с существующими `.bat`-стратегиями и `nfqws1` сохраняется.
- Сначала systemd-дистрибутивы; другие init-системы — отдельный этап.
- Не обещать «разблокирует всё»: результат зависит от провайдера и региона.

---

## v1.3.0 — Service Doctor + Smart Route

### Цель

Превратить ручную диагностику YouTube/Steam/DNS в повторяемый инструмент:
понять, **что именно сломано**, и предложить **минимальный маршрут обхода**.

Основная проблема текущих форков: они проверяют доступность сайта или
перебирают стратегии, но не объясняют причину сбоя и не выбирают между
`zapret`, `warp-proxy`, `warp` и точечным PAC.

### Пользовательские сценарии

```bash
# Только диагностика, без изменений в системе
zapretctl diagnose youtube
zapretctl diagnose steam
zapretctl diagnose --json youtube

# Рекомендация на основе последней диагностики
zapretctl advise
zapretctl advise --json

# План изменений и безопасное применение
zapretctl route status
zapretctl route plan --profile auto
sudo zapretctl route apply --profile auto

# Диагностический архив для issue
zapretctl report --output /tmp/zapret-report.tar.gz
```

### CLI-контракт

```text
zapretctl diagnose <service> [--json] [--no-warp]
zapretctl advise [--json]
zapretctl route status
zapretctl route plan --profile auto
zapretctl route apply --profile <auto|direct|zapret|warp-proxy|warp> [--yes]
zapretctl report [--output FILE] [--no-logs]
```

Коды возврата `diagnose`:

- `0` — сервис работает;
- `1` — работает с деградацией;
- `2` — сервис недоступен;
- `3` — недостаточно данных/неизвестный результат.

`route apply` без `--yes` запрашивает подтверждение. `route plan` ничего не
меняет. `diagnose` и `advise` не требуют root.

### Этапы v1.3.0

1. **Реестр сервисов**
   - `engine/services.d/youtube.sh`, `steam.sh`, `dns.sh`.
   - Каждый файл описывает домены, URL, тип проверки и ожидаемый признак
     успеха. Без YAML и новых зависимостей — обычные shell-функции.
   - Общий загрузчик `engine/probe.sh`.

2. **Многослойные пробы**
   - DNS: системный резолвер против DoH; обнаружение подмены/заглушек.
   - TCP: connect/timeout/RST до SNI-хоста.
   - TLS: handshake, SNI, явные alert'ы.
   - HTTP: статус и маркер в теле, а не просто `200`.
   - QUIC: `curl --http3-only`, наличие рабочего H3.
   - Реальный объект:
     - YouTube: SABR/player endpoint и небольшой range-запрос к
       `googlevideo`;
     - Steam: HTML мастерской, `GetPublishedFileDetails`, CDN/API Akamai.
   - Альтернативный путь: те же проверки через WARP SOCKS5.

3. **Классификатор**
   - Начальные вердикты:
     - `DNS_POISON` — системный DNS отдаёт подмену;
     - `TCP_DPI` — TCP/TLS режется, QUIC работает;
     - `QUIC_BLOCK` — QUIC не проходит, TCP работает;
     - `BAD_GGC` — конкретный GGC-хост недоступен по TCP и QUIC;
     - `CDN_BLOCK` — HTML открывается, CDN/API-объект нет;
     - `WARP_OK` — прямой путь сломан, через WARP работает;
     - `UNKNOWN` — данных недостаточно.
   - Для каждого вердикта — уверенность `high|medium|low` и список evidence.

4. **Рекомендации**
   - `DNS_POISON` → DoH/DoT.
   - `TCP_DPI` + рабочий QUIC → HTTP/3/PAC.
   - `BAD_GGC` → PAC/WARP только для проблемных GGC-хостов.
   - `CDN_BLOCK` → hostlist или WARP для конкретных CDN.
   - `WARP_OK` → `warp-proxy`, а не полный туннель.
   - `UNKNOWN` → собрать `report`, не менять настройки вслепую.

5. **Безопасный маршрут**
   - `route apply` использует существующие `last-good` и откат.
   - `auto` выбирает только из явно разрешённых профилей.
   - Первый этап split-routing: PAC/hostlist для браузера и выбор глобального
     режима. Полноценный per-app/per-domain system split — позже.
   - При ошибке применения возвращается предыдущее состояние.

6. **Отчёт**
   - Версия, ОС/ядро, конфиг без секретов, состояние сервиса, результаты проб,
     хвост логов.
   - Редактирование: публичные IP, MAC, токены, cookies, query-параметры.
   - `--no-logs` для отчёта без журналов.

7. **Тесты и документация**
   - Fixture-тесты проб без сети: успех, RST, timeout, DNS-подмена, плохой GGC,
     CDN-блок, WARP-fallback.
   - JSON-схема `schema: 1` и проверка через тесты.
   - README: новые команды, примеры вывода, ограничения.
   - CHANGELOG и `ROADMAP.md`.

### JSON-контракт

Минимальная структура `diagnose --json`:

```json
{
  "schema": 1,
  "service": "youtube",
  "timestamp": "2026-12-22T00:00:00Z",
  "paths": {
    "current": "fail",
    "warp_proxy": "ok"
  },
  "checks": [
    {
      "name": "dns",
      "status": "ok",
      "evidence": "system and DoH answers match"
    }
  ],
  "verdict": "BAD_GGC",
  "confidence": "high",
  "recommendation": {
    "action": "warp_proxy_pac",
    "reason": "GGC host is blocked on TCP and QUIC"
  }
}
```

Схема должна быть стабильной внутри v1.3.x; ломающие изменения — только в
новой major/minor-версии.

### Критерии готовности v1.3.0

- `diagnose youtube` на фикстуре «плохой GGC» даёт `BAD_GGC` и рекомендует
  PAC/WARP, а не полный туннель.
- `diagnose steam` отличает «HTML открылся, CDN/API сломан» от полного отказа.
- `route plan` не меняет систему; `route apply` без `--yes` спрашивает
  подтверждение.
- При сбое `route apply` происходит откат на `last-good`.
- `report` не содержит токенов, cookies и публичного IP.
- `make test` проходит без сети; `make check` и ShellCheck зелёные.
- README/CHANGELOG обновлены.

### Вне scope v1.3.0

- Переписывание на Rust.
- Переход на `zapret2`/Lua-стратегии.
- GUI.
- Per-app split через cgroup.
- Автоматическое применение изменений без подтверждения.

### v1.3.x — после ядра

- Добавить Discord и Telegram.
- Подбор TTL (идея из `zapret-discord-youtube-rust`).
- Режимы IPSet Filter `none|loaded|any` (идея из Flowseal/kartavkun).
- YouTube WS (`wssize`) как отдельный переключатель, если совместим с текущими
  стратегиями.
- Обновление набора стратегий с проверкой и откатом.
- `diagnose --watch` для периодической проверки без автоматического переключения.
- VPN-совместимость: автопауза zapret при активном Happ/Xray/WireGuard/OpenVPN
  и возобновление после отключения (реализовано в v1.3.2).

---

## v1.4.0 — Packaging foundation + AUR

### Цель

Сделать проект устанавливаемым из пакета, а не только из git-клона/архива.
Первая цель — **AUR**, затем systemd-дистрибутивы.

### Почему AUR нельзя делать сразу

Сейчас `zapretctl`, `engine/service.sh` и `watchdog.sh` хранят `config`,
`conf.env` и состояние внутри каталога проекта. Пакет в `/usr` доступен только
для чтения, поэтому сначала нужен вынос изменяемых данных:

| Данные | Сейчас | Целевое расположение |
|---|---|---|
| Код и движок | каталог проекта | `/usr/lib/zapret-linux-manager/` |
| Стратегии и списки по умолчанию | `engine/zapret-latest` | `/usr/lib/zapret-linux-manager/engine/` |
| Конфиг | `$ROOT/config` | `/etc/zapret-linux-manager/config` |
| Пользовательские списки | `engine/user-lists` | `/etc/zapret-linux-manager/user-lists/` |
| Состояние | `engine/state` | `/var/lib/zapret-linux-manager/state/` |
| systemd-юниты | генерируются в `/etc/systemd/system` | `/usr/lib/systemd/system/` |
| Документация | корень проекта | `/usr/share/doc/zapret-linux-manager/` |

Дополнительно:

- `ZAPRET_ROOT`, `ZAPRET_CONF`, `ZAPRET_STATE_DIR` — явные override-переменные.
- `zapretctl setup` создаёт конфиг и каталоги состояния, если их нет.
- Пакет **не** включает сервис автоматически; пользователь выполняет
  `sudo zapretctl boot enable`.
- `install.sh` остаётся для tar.gz, но использует ту же раскладку.
- `tmpfiles.d` создаёт `/var/lib/zapret-linux-manager`.
- `uninstall.sh` и `pacman -R` не удаляют пользовательский конфиг без явного
  флага.

### AUR

Пакеты:

- `zapret-linux-manager` — стабильный релиз;
- `zapret-linux-manager-git` — опционально, из `main`.

Требования к `PKGBUILD`:

- источник — release tar.gz + SHA-256, без `git clone` при сборке;
- `arch=('x86_64')`, пока в поставке x86_64 `nfqws`; для ARM — отдельная
  сборка движка;
- зависимости: `bash`, `curl`, `nftables`, `iproute2`, `procps-ng`, `systemd`;
- опционально: `networkmanager` (DoT), `cloudflare-warp-bin` (WARP);
- никаких записей в `/usr` во время работы;
- `post_install` только печатает следующие шаги, не включает сервис;
- `backup=()` для `/etc/zapret-linux-manager/config` и пользовательских списков;
- `LICENSE` и `THIRD_PARTY.md` включены в пакет.

### Критерии готовности v1.4.0

- `makepkg -si` на чистом Arch Linux.
- После установки работают `zapretctl doctor`, `status`, `boot enable`,
  `start/stop`, `strategy set`, `tune`, `ggc update`.
- Конфиг и состояние переживают переустановку пакета.
- `pacman -R` не ломает систему и не удаляет пользовательский конфиг.
- Пакет не пишет в `/usr` и не требует git.
- CI собирает пакет в Arch-контейнере.
- README содержит раздел «Установка из AUR».

### v1.4.x — другие дистрибутивы

Порядок:

1. **Debian/Ubuntu** — `.deb`, `debhelper`, systemd, зависимости `nftables`,
   `iproute2`, `procps`, `curl`.
2. **Fedora/openSUSE** — RPM spec, те же зависимости.
3. **NixOS/SteamDeck** — flake/пакет, если будет спрос; учитывать read-only
   rootfs и отсутствие git.
4. **Non-systemd** (OpenRC/runit/s6/dinit) — только после абстракции init;
   не блокирует AUR.

Для каждого дистрибутива нужен одинаковый набор smoke-тестов:
установка, `doctor`, `start/stop`, `boot enable/disable`, обновление,
удаление с сохранением конфига.

### Вне scope v1.4

- Новые движки и стратегии.
- GUI/TUI.
- Полная поддержка OpenWrt/Android.

---

## v1.5+ — исследования

Не является обещанием. Кандидаты, которые имеют смысл только после v1.4:

- **Экспериментальный backend `zapret2`** (`ENGINE=zapret2`, Lua-стратегии) с
  сохранением `nfqws1` по умолчанию.
- **Per-app split** через cgroup v2 + nftables marks: браузер/Steam через
  WARP, остальное напрямую.
- **Per-domain system split** без PAC: mark/routing для конкретных доменов.
- **Router mode** для раздачи обхода на другие устройства.
- **Локальная телеметрия** (только opt-in): какие вердикты и стратегии чаще
  срабатывают у пользователей; без отправки доменов и IP.
- **TUI** для диагностики и `route`, если CLI станет слишком большим.

---

## Backlog идей из других форков

Не входит в обязательства версий, но стоит держать в виду:

- TTL-автоподбор — `Sergeydigl3/zapret-discord-youtube-rust`.
- YouTube WS (`wssize`) — Flowseal, `kartavkun`.
- IPSet Filter `none|loaded|any` — Flowseal, `kartavkun`.
- Per-app bypass — `medvedeff-true/Zapret-GUI` (Windows; на Linux нужен cgroup).
- Мульти-init (OpenRC/runit/s6/dinit) — `kartavkun`.
- SteamDeck/NixOS — `kartavkun`.
- Адаптивная генерация профиля — `medvedeff-true/Zapret-GUI`; у нас должна
  оставаться диагностика и рекомендация, а не «магия».

При заимствовании стратегий/кода проверять лицензии и совместимость с
`nfqws1`; чужие `.bat` не всегда переносятся один-в-один.

---

## Риски

- **Ложные вердикты диагностики.** Смягчение: confidence, fixtures, `UNKNOWN`
  вместо догадок, изменения только по явному `route apply`.
- **AUR и архитектуры.** В репозитории x86_64 `nfqws`; ARM потребует сборки
  или отдельного пакета.
- **Вынос путей затронет все скрипты и тесты.** Делать до AUR, отдельным
  коммитом, с тестами на обе раскладки.
- **Соблазн сделать GUI, Rust или zapret2 раньше времени.** Держать фокус:
  сначала диагностика и упаковка.
- **Сетевые тесты в CI.** Только mock/fixtures; реальные проверки — отдельный
  opt-in job.

---

## Чек-лист релиза

1. `make check`, `make test`, `make package`.
2. Обновить README/CHANGELOG/ROADMAP.
3. Проверить работу на живом стенде: `doctor`, `status`, `diagnose`, `route`.
4. Собрать пакет целевого дистрибутива и проверить установку/удаление.
5. Поставить тег `vX.Y.Z` и опубликовать Release.
6. Для AUR обновить `PKGBUILD`/`.SRCINFO` и проверить `makepkg -si`.
