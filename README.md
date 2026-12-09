# Zapret for iOS

Нативное приложение для iPhone и iPad, которое запускает **zapret/tpws** прямо на устройстве: без сервера, без аккаунта и без телеметрии. Обход работает как локальный VPN (Network Extension), поэтому через него идут все приложения, а не только браузер.

Это объединение трёх проектов:

| Что взято | Откуда |
|---|---|
| Современный интерфейс, подбор стратегий, подписки, виджеты, App Intents | [gorlev/Zapret-iOS](https://github.com/gorlev/Zapret-iOS) (MIT) |
| Движок обхода `tpws` | [bol-van/zapret](https://github.com/bol-van/zapret) (MIT) |
| tun2socks | [heiher/hev-socks5-tunnel](https://github.com/heiher/hev-socks5-tunnel) (MIT) |
| Все стратегии, списки и UDP-фейки | [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) (MIT) |

> **Важно:** для VPN-расширения нужен **платный Apple Developer Program**. Бесплатный Apple ID не может подписать Network Extension. Инструкция ниже.

---

## Что умеет

- **Один выключатель** на главном экране, в Пункте управления, на виджете, через Siri, Shortcuts и Action Button.
- **Все приложения** в режиме «Все сайты» идут через обход: IPv4 и IPv6, без настройки прокси.
- **24 оригинальные стратегии Flowseal**: general, ALT…ALT14, EXP, FAKE TLS AUTO + ALT…ALT4, SIMPLE FAKE + ALT/ALT2. Плюс мобильные и iOS-пресеты.
- **Понятная совместимость**: у каждой стратегии видно исходный `.bat`, оригинальные приёмы и то, что именно заменено на iOS.
- **Свои стратегии** из формы tpws-опций: split, disorder, OOB, TLS records, host tricks, padding, порты, протоколы.
- **Импорт из zapret**: вставьте строку `winws`/`winws2` или `--lua-desync=...`; приложение переведёт поддерживаемое в tpws и покажет, что невозможно.
- **UDP, QUIC и Discord voice**: отдельный лёгкий relay умеет фейковые QUIC/Discord/Game-пакеты, пропуск UDP напрямую, блокировку QUIC и QUIC padding. Это то, чего не было в исходном Zapret-iOS.
- **Подбор стратегии**: диагностика DNS/IP/DPI, быстрый и тщательный скан, TLS 1.3/1.2, рейтинг по скорости.
- **Списки**: встроенные `list-general`, `list-google`, `list-exclude`, `ipset-all` из Flowseal; свои домены и IP; «Не трогать»; подписки; автосписок tpws; ежедневное обновление.
- **DNS over HTTPS**: Cloudflare, Google, Quad9, AdGuard; обычный 1.1.1.1 и DNS провайдера тоже доступны. Если UDP выключен, приложение принудительно переходит на DoH, чтобы не потерять поиск имён.
- **Журнал** tpws и туннеля, поиск, фильтры, экспорт.
- **Шаринг SOCKS5 по Wi-Fi** (только TCP) с QR-кодом для компьютера или ТВ.
- **Русский и английский** полностью; остальные языки исходного приложения сохранены для базовых строк.
- Светлая/тёмная тема, акцентный цвет, VoiceOver, Reduce Motion, Liquid Glass на iOS 26 (с fallback на iOS 18–25).

---

## Как это работает

```
Приложение (SwiftUI)
  │  App Group: стратегия, списки, настройки, логи
  ▼
NETunnelProviderManager
  ▼
ZapretTunnel (NEPacketTunnelProvider)
  │
  ├── utun ──► hev-socks5-tunnel ──► tpws (SOCKS5 127.0.0.1:10808) ──► TCP/интернет
  │                                   split / disorder / oob / tlsrec /
  │                                   hostcase / hostpad / tamper-start …
  │
  └── UDP ──► hev (UDP ASSOCIATE) ──► ZapretUDPRelay (127.0.0.1:10809)
                                      ├── QUIC fake (quic_initial*.bin)
                                      ├── Discord voice fake
                                      ├── Game filter fake
                                      ├── QUIC padding (udplen)
                                      └── direct / block QUIC
```

- **tpws** занимается TCP: режет ClientHello, меняет порядок сегментов, добавляет OOB-байт, разбивает TLS-запись и правит HTTP-заголовки.
- **ZapretUDPRelay** — новый C-слой. `hev` отправляет UDP-сессии на отдельный SOCKS5-порт, relay подмешивает фейки и отправляет реальные датаграммы. Поэтому Discord voice и QUIC не «умирают», как в TCP-only версии.
- **hev-socks5-tunnel** превращает IP-пакеты из utun в TCP/UDP-сессии. Наш патч добавляет ключ `socks5.udp-port`; остальные iOS-адаптации — из базового проекта. Патч описан в [docs/HEV-PATCH.md](docs/HEV-PATCH.md).
- **DNS** — DNS over HTTPS в настройках туннеля; запросы проходят через туннель. Если QUIC заблокирован, DoH использует TCP-фолбэк.
- **tpws запускается один раз на процесс расширения.** Смена стратегии, списков или DNS перезапускает туннель (пара секунд).

---

## Установка

### Вариант 1: собрать из исходников (рекомендуется)

Нужны:

- Mac с **Xcode 26** или новее;
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`);
- платный Apple Developer Program, добавленный в Xcode → Settings → Accounts;
- iPhone с включённым Developer Mode.

```bash
git clone https://github.com/yourname/Zapret-iOS.git Zapret
cd Zapret
ZAPRET_BUNDLE_ID=com.yourname.zapret tools/build-ipa.sh --install
```

`tools/build-ipa.sh`:

1. собирает `tpws` и `hev-socks5-tunnel` из `Vendor/` в статические библиотеки;
2. генерирует `Zapret.xcodeproj` из `project.yml`;
3. подписывает приложение, VPN-расширение и виджет вашим сертификатом;
4. складывает IPA в `build/ipa/Zapret.ipa`;
5. с `--install` ставит его на подключённый iPhone.

`ZAPRET_BUNDLE_ID` должен быть свободен в вашем аккаунте. Если у вас несколько команд, задайте `TEAM_ID=XXXXXXXXXX`. Профиль действует год; для продления запустите команду снова.

Если автоматическая подпись не находит профиль, проверьте в Apple Developer → Certificates, Identifiers & Profiles:

1. Для App ID приложения, туннеля (`<bundle>.tunnel`) и виджета (`<bundle>.widgets`) включена capability **Network Extensions → Packet Tunnel**.
2. Создана группа **App Groups** `group.<bundle>` и она включена у всех трёх App ID.
3. В Xcode у каждого target в Signing & Capabilities выбрана одна и та же команда.

Чаще всего ошибка «doesn't include the application-groups entitlement» означает, что группа создана, но не отмечена у App ID расширения.

Можно собрать вручную:

```bash
tools/build-native.sh
xcodegen generate
open Zapret.xcodeproj
```

Схема **Zapret**, устройство — ваш iPhone. Симулятор показывает интерфейс, но VPN в нём не работает.

### Вариант 2: установить готовый IPA

Каждый релиз содержит `Zapret-iOS-<версия>.ipa`. Он подписан ad-hoc, без сертификата и профиля, поэтому его нужно переподписать своим **платным** сертификатом:

- [Feather](https://github.com/khcrysalis/Feather)
- [Sideloadly](https://sideloadly.io)
- [AltStore](https://altstore.io)

Инструмент должен сохранить для приложения **и обоих расширений** (`ZapretTunnel`, `ZapretWidgets`):

- **Network Extensions → Packet Tunnel**;
- **App Groups** (имя группы может быть любым; приложение читает его из профиля).

После установки откройте Zapret и нажмите кнопку питания. iOS попросит добавить VPN-конфигурацию — разрешите.

> **Бесплатный Apple ID не подойдёт.** AltStore/SideStore с бесплатным аккаунтом установят приложение, но не смогут подписать VPN-расширение, и переключатель не запустится. «Дикие» сертификаты обычно тоже не имеют нужных capability.

---

## Как пользоваться

1. **Включите обход.** Нажмите круглую кнопку. В строке состояния появится VPN.
2. **Проверьте сайт.** Введите адрес в «Проверить сайт». Если не открывается — запустите **Подбор стратегии**.
3. **Выберите рабочую стратегию.** Подбор сам прогонит все стратегии в текущей сети и покажет, какие работают и с какой скоростью. Нажмите «Использовать».
4. **Настройте списки.** По умолчанию обход работает для всех сайтов. Если нужны только заблокированные — переключите «Сайты» на «Мой список» и включите списки Flowseal на вкладке «Сайты».
5. **Добавьте виджет** на экран блокировки или Пункт управления.

Совет: прогоните подбор отдельно на Wi-Fi и на мобильной сети — DPI у них разный.

---

## Что именно портировано из zapret, а что нет

**Работает через tpws:**

- `--split-pos` (включая маркеры `host`, `sld`, `midsld`, `endsld`, `endhost`, `sniext`, `method`);
- `--disorder` (в том числе `=http` / `=tls`);
- `--oob`, `--oob-data`;
- `--tlsrec`, `--tlsrec-pos`;
- `--hostcase`, `--domcase`, `--hostdot`, `--hosttab`, `--hostnospace`, `--hostspell`, `--hostpad`;
- `--methodeol`, `--methodspace`, `--unixeol`;
- `--filter-tcp`, `--filter-l7`, `--filter-l3`;
- `--tamper-start`, `--tamper-cutoff`;
- `--hostlist`, `--hostlist-exclude`, `--hostlist-auto`, `--ipset`, `--ipset-exclude`;
- несколько профилей через `--new`.

**Работает через UDP relay:**

- QUIC fake (выбранный `quic_initial*.bin`) с TTL и числом повторов;
- Discord voice fake (`ACTIVE_DISCORD_UDP.bin`) на 19294–19344 и 50000–50100;
- Game filter fake (`ACTIVE_GAME_UDP.bin`) для IPv4-адресов из «Моего списка»;
- `udplen` / QUIC padding (дополнение UDP-датаграмм, а не кадр внутри QUIC);
- блокировка UDP/443;
- прямой пропуск UDP.

**Невозможно на стоковом iOS (честно показано в приложении):**

- `fake` с `badseq`, `ts`, `md5sig` и другими сырыми TCP-полями;
- `seqovl` (перекрытие sequence numbers);
- `syndata`;
- `ip_id=zero` и прочие поля IP-заголовка;
- WinDivert/NFQUEUE, разумеется, тоже.

Ничего не «делает вид», что работает: в карточке каждой стратегии есть исходный файл, оригинальная команда и список замен. Для импортированной строки `winws` приложение показывает те же предупреждения.

---

## Ограничения

- **Один VPN одновременно.** Включение другого VPN выключает Zapret.
- **Память расширения ~50 МБ.** tpws держит списки в памяти; приложение предупреждает, когда подписки превышают ~250 000 записей. Встроенный `ipset-all` большой, поэтому по умолчанию выключен.
- **Стратегии зависят от провайдера.** То, что работает в одной сети, может не работать в другой. Для этого есть подбор.
- **IP-блокировки** tpws не обходит; подбор сообщает, если проблема в адресе.
- **Симулятор** показывает интерфейс, но VPN работает только на устройстве.
- **Свободный Apple ID** не подписывает Network Extension.
- **Виджет и Пункт управления** используют последнюю сохранённую конфигурацию. После переподписи с другим bundle ID откройте приложение один раз, чтобы они нашли VPN-профиль.
- **Локальная сеть исключена из туннеля:** mDNS, AirPlay, принтеры, Chromecast и локальные игры не идут через VPN.

---

## Разработка

```
App/            SwiftUI: экраны, подбор, списки, редактор, настройки
Shared/         модели, каталог стратегий, tpws-флаги, конфиг туннеля, списки
Tunnel/         NEPacketTunnelProvider, UDP relay на C, поиск utun
Widgets/        виджет и Control Center
Intents/        Siri, Shortcuts, Action Button
Native/         C-мост для tpws/hev
Vendor/         zapret/tpws и пропатченный hev-socks5-tunnel
Resources/      списки и фейки Flowseal (MIT)
Localization/   en/ru и остальные языки, инструмент сборки String Catalog
Tests/          юнит-тесты каталога, импорта, конфига и UDP
tools/          сборка native/IPA, локализация, проверки
docs/           план, совместимость, патч hev
```

Проверки:

| Что | Команда |
|---|---|
| Сборка симулятора | `xcodegen generate && xcodebuild -project Zapret.xcodeproj -scheme Zapret -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath build/DD CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES build` |
| Тесты | `xcodebuild -project Zapret.xcodeproj -scheme Zapret -destination 'platform=iOS Simulator,name=iPhone 16 Pro' ONLY_ACTIVE_ARCH=YES test` |
| Все стратегии валидны | тест `StrategyCatalogTests.testEveryPresetIsValidTpws` |
| Локализации | `python3 tools/l10n.py check -m` и `python3 tools/l10n.py build` |
| UDP relay (macOS) | `python3 tools/udp-relay-test.py` |
| Подписанная IPA | `tools/build-ipa.sh` |
| Ad-hoc IPA для релиза | `tools/build-sideload-ipa.sh` |

Debug-состояния для скриншотов: `ZAPRET_DEMO=on` (работающий обход) и `ZAPRET_FINDER_SAMPLE=start|progress|verdict`.

---

## Приватность и безопасность

- Всё остаётся на iPhone: настройки и списки — в App Group, никакой аналитики и аккаунтов.
- Это **локальный** VPN: сервера нет, трафик выходит через вашу сеть, как обычно.
- Сетевые запросы приложения: загрузка подписок и списков Flowseal, проверка сайтов, DoH-запросы к выбранному провайдеру, диагностика блокировок.
- `tpws`, `hev` и UDP relay собираются из исходников при сборке; в репозитории нет готовых бинарников.
- Приложение не предназначено для обхода закона. Ответственность за использование — на вас.

---

## Лицензии

Код приложения — MIT. Подробности и полные тексты — в [NOTICE](NOTICE) и [LICENSE](LICENSE).

- [gorlev/Zapret-iOS](https://github.com/gorlev/Zapret-iOS) — MIT;
- [bol-van/zapret](https://github.com/bol-van/zapret) — MIT;
- [heiher/hev-socks5-tunnel](https://github.com/heiher/hev-socks5-tunnel) — MIT;
- [Flowseal/zapret-discord-youtube](https://github.com/Flowseal/zapret-discord-youtube) — MIT;
- [absolute2007/zapret-ios](https://github.com/absolute2007/zapret-ios) — MIT, идеи профилей сети и UDP-фейков; byedpi в этом проекте не используется.

---

## Благодарности

Спасибо **bol-van** за zapret, **Flowseal** за стратегии и списки, **heiher** за hev-socks5-tunnel, **gorlev** за современный iOS-клиент, на котором построен интерфейс.
