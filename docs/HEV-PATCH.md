# Патч hev-socks5-tunnel: `socks5.udp-port`

Туннель использует две точки SOCKS5: одну для TCP и одну для UDP.

```
hev-socks5-tunnel
  ├── TCP CONNECT   → 127.0.0.1:10808 → tpws
  └── UDP ASSOCIATE → 127.0.0.1:10809 → ZapretUDPRelay
```

В оригинальном `hev-socks5-tunnel` есть только `socks5.port`.
`hev_socks5_session_run()` всегда подключается к нему, поэтому UDP ASSOCIATE
уходил бы в `tpws`. `tpws` — TCP-прокси и UDP не обслуживает. Приложение могло
бы либо выбрасывать UDP, либо пытаться посадить tpws и relay на один порт, что
невозможно для двух независимых обработчиков.

Патч минимальный: три небольших изменения. Поведение по умолчанию
сохраняется: если `udp-port` нет или он равен `0`, всё работает как раньше.

Важно: vendor-дерево hev в этом репозитории — не чистый upstream. В нём уже
есть iOS-адаптации от gorlev/Zapret-iOS (освобождение стеков простаивающих
задач, GSO/pbuf-оптимизации). Наш вклад сверх них — только `socks5.udp-port`
и проверка в `tools/build-native.sh`. Перед обновлением hev сравните дерево с
upstream, а не считайте его чистым.

## 1. `src/hev-config.h`

В `HevConfigServer` добавлено поле:

```c
/* Zapret patch: a separate SOCKS5 port for UDP ASSOCIATE, so UDP can go
 * to ZapretUDPRelay while TCP goes to tpws. 0 keeps the old behaviour. */
unsigned short udp_port;
```

Структура обнуляется при сбросе конфига, отдельная инициализация не нужна.

## 2. `src/hev-config.c`

В `hev_config_parse_socks5()` читается необязательный ключ:

```c
const char *udp_port = NULL;
...
else if (0 == strcmp(key, "udp-port"))
    udp_port = value;
...
srv.udp_port = udp_port ? strtoul(udp_port, NULL, 10) : 0;
```

Значение — обычный десятичный порт. Отдельная проверка диапазона не нужна:
приложение всегда передаёт известную константу, а `socks5.port` в upstream
тоже не проверяется.

## 3. `src/hev-socks5-session.c`

В `hev_socks5_session_run()` UDP-сессия подключается к отдельному порту:

```c
int port = srv->port;
if (srv->udp_port && HEV_SOCKS5(self)->type == HEV_SOCKS5_TYPE_UDP_IN_UDP)
    port = srv->udp_port;

res = hev_socks5_client_connect(HEV_SOCKS5_CLIENT(self), srv->addr, port);
```

`HEV_SOCKS5_TYPE_UDP_IN_UDP` выбирается ключом `socks5.udp: 'udp'`.
Существующий `udp-address` продолжает работать; Zapret его не использует,
потому что hev и relay оба на `127.0.0.1`.

## Конфигурация туннеля

Когда relay запущен, `PacketTunnelProvider` передаёт:

```yaml
socks5:
  port: 10808
  udp-port: 10809
  address: 127.0.0.1
  udp: 'udp'
```

Когда relay не запустился или UDP выключен, `udp-port` и `udp` не
передаются: hev работает как раньше, UDP не обслуживается. TCP по-прежнему
идёт в tpws.

## Почему патч не больше

Патч не трогает SOCKS5-клиент hev, UDP-пересылку, lwIP и state machine
сессий. Поэтому обновлять upstream просто: повторить три правки и проверить,
что `socks5.udp-port` доходит до `hev_socks5_client_connect()` только для
`HEV_SOCKS5_TYPE_UDP_IN_UDP`.

Сам relay — отдельный (`Tunnel/UDPRelay.c`) и говорит на стандартном SOCKS5
UDP ASSOCIATE. Его можно проверить без hev через `tools/udp-relay-check.c`.

## Сборка

`tools/build-native.sh` собирает hev из `Vendor/hev-socks5-tunnel`, поэтому
пропатченные исходники используются и для `iphoneos`, и для
`iphonesimulator`:

```sh
tools/build-native.sh
```

`Tunnel/UDPRelay.c` не входит в этот скрипт и в `libhev.a`. Xcode компилирует
его прямо в расширение `ZapretTunnel`, как `TunFD.c`.

## Проверка relay без hev

На macOS можно запустить необязательный smoke-тест: он стартует relay на
свободном loopback-порту, делает настоящий SOCKS5 UDP ASSOCIATE и проверяет
круговой обмен через локальный UDP echo-сервер.

```sh
python3 tools/udp-relay-test.py
```

Скрипт компилирует `Tunnel/UDPRelay.c` вместе с `tools/udp-relay-check.c`
системным `clang`. Xcode-проект и сеть не нужны.
