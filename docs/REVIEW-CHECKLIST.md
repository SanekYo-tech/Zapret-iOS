# Review checklist

Перед релизом проверить:

## Сборка

- [ ] `xcodegen generate` без ошибок.
- [ ] `tools/build-native.sh` собирает `libtpws.a` и `libhev.a` для `iphoneos` и `iphonesimulator`.
- [ ] `Native/build/*/libhev.a` собран из пропатченного hev (`socks5.udp-port`).
- [ ] Сборка схемы `Zapret` для симулятора без signing.
- [ ] `ZapretTests` проходят в симуляторе.
- [ ] Ни одного unguarded `.glassEffect` / iOS 26 API.
- [ ] `App/Zapret.entitlements`, `Tunnel/ZapretTunnel.entitlements`, `Widgets/ZapretWidgets.entitlements` подписаны с Network Extension + App Group.

## Стратегии

- [ ] Все 24 `general*.bat` представлены в `Preset.all`.
- [ ] Каждая стратегия проходит `StrategyCheck`.
- [ ] Google-вариант отличается только там, где это нужно.
- [ ] Импорт `winws` показывает неподдерживаемые флаги, а не молчит.
- [ ] Редактор не даёт сохранить невалидные флаги.

## Сеть

- [ ] TCP идёт в tpws, UDP — в relay на 10809.
- [ ] `UDP: off` не запускает relay, hev не обещает UDP.
- [ ] `fake` отправляет QUIC/Discord/Game фейки с TTL и повторами.
- [ ] `direct` не шлёт фейки.
- [ ] `blockQuic` дропает только UDP/443.
- [ ] IPv4 и IPv6 destinations.
- [ ] Malformed SOCKS5-заголовок не роняет extension.
- [ ] Нет утечки памяти при 10 000 UDP-датаграмм.
- [ ] Логи relay попадают в `tunnel.log`.

## Списки

- [ ] Встроенные списки копируются в App Group при первом запуске.
- [ ] `removeOrphanFiles` не удаляет `flowseal-*`.
- [ ] Списки не склеиваются в extension.
- [ ] Подписки обновляются, ошибка сохраняет старый файл.
- [ ] «Не трогать» реально исключает из всех профилей.
- [ ] ipset-all выключен по умолчанию и предупреждает о памяти.

## UI/UX

- [ ] Первый запуск: onboarding, затем главный экран.
- [ ] Светлая/тёмная тема, Dynamic Type, VoiceOver labels.
- [ ] iPad: sidebar, карточки не растягиваются на 1000 pt.
- [ ] Reduce Motion отключает пружины.
- [ ] Все новые строки есть в ru.json и en.json.
- [ ] `python3 tools/l10n.py check -m` не падает.
- [ ] Нет emoji, фиолетовых градиентов, «New ✨».

## Безопасность и лицензии

- [ ] Нет телеметрии, аккаунтов, аналитики.
- [ ] Нет чужих bundle ID и личных путей.
- [ ] `NOTICE` содержит всех авторов.
- [ ] `Vendor/zapret/LICENSE.txt`, `Vendor/hev-socks5-tunnel/LICENSE`, `Resources/flowseal/LICENSE.txt` на месте.
- [ ] README честно перечисляет невозможные на iOS приёмы.
