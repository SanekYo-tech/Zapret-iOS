# План: Zapret for iOS — объединённый идеальный клиент

## 1. Что делаем

Одно нативное iOS-приложение на **SwiftUI + Network Extension**, которое запускает
настоящий **zapret/tpws** локально на iPhone/iPad, без сервера и без утечки трафика.
За основу берётся современная архитектура `gorlev/Zapret-iOS`; из
`Flowseal/zapret-discord-youtube` переносятся все стратегии, списки и UDP-фейки;
`absolute2007/zapret-ios` не используется как движок (byedpi), но его идеи
(профили сетей, UDP-фейки, понятные статусы) переосмыслены под tpws.

Целевая платформа: **iOS 18+**, Swift 6, Xcode 26, arm64 device + simulator.
iPhone и iPad, светлая/тёмная тема, Liquid Glass на iOS 26 через availability.

## 2. Архитектура

```
Приложение (SwiftUI)
  │  App Group: стратегия, списки, настройки, логи
  ▼
NETunnelProviderManager
  ▼
NEPacketTunnelProvider (ZapretTunnel)
  │
  ├── utun ──► hev-socks5-tunnel ──► tpws (SOCKS5 127.0.0.1:10808) ──► TCP/интернет
  │                                  split / disorder / oob / tlsrec /
  │                                  hostcase / hostpad / tamper-start ...
  │
  └── UDP ──► hev (UDP ASSOCIATE) ──► ZapretUDPRelay (127.0.0.1:10809)
                                      │
                                      ├── QUIC fake (quic_initial*.bin)
                                      ├── Discord voice fake (ACTIVE_DISCORD_UDP.bin)
                                      ├── Game filter fake (ACTIVE_GAME_UDP.bin)
                                      ├── QUIC padding (udplen, 1200–1300)
                                      └── passthrough / block QUIC
```

Ключевое отличие от исходного Zapret-iOS: **UDP больше не выбрасывается**. Новый
лёгкий C-слой `ZapretUDPRelay` принимает SOCKS5 UDP ASSOCIATE от hev и умеет:
- пропускать UDP напрямую (Discord, игры, DNS-фолбэки);
- подмешивать фейковые QUIC/Discord/Game-пакеты с настраиваемым TTL и числом повторов;
- блокировать UDP/443, чтобы приложения перешли на TCP;
- добавлять QUIC padding (`udplen`) для обхода фильтров по длине.

hev патчится минимально: новый ключ `socks5.udp-port`, чтобы UDP-сессия шла в
relay, а TCP — в tpws. Патч документируется и собирается из vendor-исходников.

## 3. Стратегии: полный перенос Flowseal

Каталог содержит **все 24 файла `general*.bat`** плюс мобильные и iOS-пресеты:
general, ALT…ALT14, EXP, FAKE TLS AUTO + ALT…ALT4, SIMPLE FAKE + ALT/ALT2,
Mobile (iOS), TLS Record + Split, Split at Domain, Split at Server Name,
Multi-split, Split + Disorder, OOB, HTTP tricks, Padded HTTP, Everything.

Для каждой стратегии хранится:
- `originFile` — исходный `.bat`;
- `originalArgs` — оригинальные `--lua-desync` / `--filter-*` (для прозрачности);
- `commandLine` — адаптированные флаги tpws для общего списка;
- `googleCommandLine` — отдельные флаги для `list-google` (YouTube);
- `blurb` — человеческое описание;
- `techniques` — split / disorder / OOB / TLS record / host tricks;
- `compatibility` — что именно невозможно повторить через SOCKS5 и что заменено;
- `udp` — какие UDP-фейки включает стратегия (QUIC, Discord, Game).

Честная граница возможного: `fake` с `badseq/ts/md5sig`, `seqovl`, `syndata`,
`ip_id=zero` и сырые TCP-пакеты на iOS невозможны. Они **не имитируются
молча**: каждая карточка показывает оригинал и объясняет замену. Всё, что
tpws умеет через обычные сокеты, доступно без ограничений.

Дополнительно: **импорт стратегии из zapret** — вставить строку `winws`/`winws2`
или старый `--dpi-desync=...`; парсер переведёт поддерживаемые флаги в tpws,
покажет неподдерживаемые и предложит сохранить результат как свою стратегию.

## 4. Списки и совместимость с Flowseal

- Встроенные списки: `list-general`, `list-google`, `list-exclude`, `ipset-all`,
  `ipset-exclude` (из Flowseal, с лицензией).
- Свои домены и IP, «Не трогать», импорт файлов, отмена действий.
- Подписки на внешние списки (gzip), ежедневное обновление.
- Автосписок tpws (`--hostlist-auto`).
- Обновление встроенных списков из Flowseal по расписанию.
- Режимы «Все сайты» и «Только мой список»; отдельные профили для `list-google`.
- Контроль памяти: предупреждение при >250 000 записей (лимит extension ~50 МБ).

## 5. Интерфейс

iPhone: 4 вкладки + лист «Подбор»; iPad: sidebar. iOS 26 — Liquid Glass, iOS 18/25 — материалы.

1. **Обзор** — большая кнопка включения, аптайм, соединения, сайты, активная
   стратегия, режим сайтов, DNS, статус UDP (QUIC/Discord), проверка сайта,
   недавние сайты.
2. **Стратегии** — поиск, фильтры «Все / Из zapret / Для iOS / Избранное»,
   карточки с техниками и бейджем совместимости, детали, дублирование,
   редактор своих стратегий, импорт из zapret, запуск подбора.
3. **Сайты** — область действия, мои сайты, «Не трогать», встроенные списки
   Flowseal, подписки, автосписок, массовая вставка, swipe-действия, undo.
4. **Подбор** — диагностика блокировки (DNS / IP / DPI), быстрый/полный/тщательный
   скан, TLS 1.3 и 1.2, рейтинг, «Использовать», история по Wi-Fi/сотовой.
5. **Журнал** — вкладки tpws и туннеля, поиск, фильтры, копирование, экспорт.
6. **Настройки** — акцент, запуск при открытии, keep-on, IPv6, DNS (Cloudflare,
   Google, Quad9, AdGuard, DoH/plain), UDP-режим, TTL/повторы, verbose, шаринг
   SOCKS5 по Wi-Fi с QR, импорт/экспорт, лицензии, сброс.

Первый запуск: короткий onboarding «это локальный VPN, сервера нет».
Виджеты: Home/Lock Screen + Control Center + Siri/Shortcuts/Action Button.

## 6. Производительность и надёжность

- tpws собирается `-Os` с `-ffunction-sections`, hev — `-O2`.
- tpws и UDP relay стартуют параллельно; hev — после готовности портов.
- Списки не склеиваются: tpws получает пути к файлам (экономия памяти).
- Логи читаются инкрементально, кольцевой буфер 2000 строк.
- Кэш проверок, ленивые списки, статические каталоги стратегий (без JSON в рантайме).
- Перезапуск туннеля только при смене стратегии/списков/DNS, не на каждый чих.
- On-demand: iOS поднимает VPN после перезагрузки/смены сети.
- Понятные ошибки: занятый порт, отсутствующий entitlement, битый список.
- Юнит-тесты чистой логики: валидатор tpws-флагов, парсер списков, переводчик
  winws→tpws, сборка TunnelConfig, ранжирование подбора.

## 7. Сборка и поставка

- `project.yml` (XcodeGen), цели: App, Tunnel, Widgets, Tests.
- `tools/build-native.sh` — tpws + hev для device/simulator (arm64 + x86_64 simulator), с кэшем; UDP relay собирает Xcode в target туннеля.
- `tools/build-ipa.sh` — подписанная IPA, `--install`.
- `tools/build-sideload-ipa.sh` — ad-hoc IPA для AltStore/Feather/Sideloadly.
- GitHub Actions: сборка симулятора, тесты, проверка локализаций, артефакт IPA.
- README на русском: возможности, установка, ограничения, архитектура, лицензии.

## 8. Лицензии и честность

Все три образца — MIT. В `NOTICE` и `README` указываются:
`gorlev/Zapret-iOS`, `bol-van/zapret`, `heiher/hev-socks5-tunnel`,
`Flowseal/zapret-discord-youtube`. Код приложения — MIT. Никакой телеметрии,
никаких серверов, все настройки — в App Group на устройстве.

## 9. Порядок работ

1. База: копия современного приложения, переименование, iOS 18, сборка.
2. Ядро: каталог 24+ стратегий, метаданные, валидатор, импорт winws→tpws.
3. Сеть: UDP relay, патч hev, новые поля TunnelConfig, сборка native.
4. UI: новые экраны стратегий/деталей/импорта, UDP-настройки, onboarding.
5. Ресурсы: списки/фейки Flowseal, локализация ru/en, документация.
6. Саб-агенты: ядро, туннель, UI, ресурсы/сборка — параллельно.
7. Ревью: компиляция/конкурентность, сеть/безопасность, UX/локализация, сборка/лицензии.
8. Исправления по ревью, финальная проверка, итоговый отчёт.

## 10. Критерии готовности

- `xcodegen generate` + сборка симулятора без ошибок.
- Все цели собираются, entitlement’ы и App Group корректны.
- 24 оригинальные стратегии присутствуют и имеют валидные tpws-флаги.
- UDP relay собирается и покрыт тестами парсера/фейков.
- Русский интерфейс полный; английский — полный; остальные языки не ломаются.
- Нет секретов, путей автора, чужих bundle ID и телеметрии.
- README позволяет собрать и установить приложение с нуля.
