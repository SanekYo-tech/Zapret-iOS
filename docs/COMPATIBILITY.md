# Совместимость стратегий zapret → iOS

Это таблица честного порта. Слева — оригинальный профиль Flowseal и его
ключевой приём, справа — что запускается на iPhone через `tpws`. Точные флаги
всегда видны в приложении на экране стратегии.

Обозначения:

- **split** — `--split-pos`, разрезание первого сегмента;
- **disorder** — `--disorder`, отправка сегментов не по порядку;
- **OOB** — `--oob`, срочный байт;
- **TLS record** — `--tlsrec`, разбиение TLS-записи;
- **host** — `--split-pos` по границе Host/SNI;
- **UDP** — фейки в `ZapretUDPRelay`.

## Flowseal: classic

| Файл | Оригинал | iOS-профиль | Что заменено |
|---|---|---|---|
| `general.bat` | multisplit pos=1, seqovl 568/681 | split 1 + midsld, TLS record sniext+1 | seqovl → второй split + TLS record |
| `general (ALT).bat` | fake + fakedsplit 1,sld+1,midsld+1, seqovl 620 | disorder + TLS record sniext+1 | fake/seqovl → disorder |
| `general (ALT2).bat` | multisplit pos=2, seqovl 652 | split 2 + midsld, TLS record | seqovl → split |
| `general (ALT3).bat` | fake + hostfakesplit ya.ru | split host+1 + midsld, disorder | fake host → split по реальному хосту |
| `general (ALT4).bat` | fake zero4/tls_google3 + multisplit 1,sld,sld+3,endhost-1 | split 1,midsld + disorder + TLS record | несколько fake → disorder |
| `general (ALT5).bat` | syndata + multidisorder 1,midsld | split 1,midsld + TLS record | syndata недоступна |
| `general (ALT6).bat` | multisplit pos=1, seqovl 681 | split 1 + TLS record | seqovl → TLS record |
| `general (ALT7).bat` | multisplit 2,sld+2,midsld+2,endhost-3 | split 2,midsld,endhost-1 + TLS record | seqovl → TLS record |
| `general (ALT8).bat` | fake default TLS tcp_seq=2 | disorder + TLS record | fake/seq → disorder |
| `general (ALT9).bat` | hostfakesplit ozon.ru + tcp_md5 | split host+1,midsld + disorder | md5sig/fake host → split |
| `general (ALT10).bat` | fake tls_google tcp_ts | только disorder | минимальный профиль |
| `general (ALT11).bat` | fake stun2/tls_sferum + multisplit pos=1 | split 1 + OOB + TLS record | fake/seqovl → OOB |
| `general (ALT12).bat` | hostfakesplit для YouTube, fake+multisplit для остальных | YouTube: split host+1,midsld + disorder; остальные: split + OOB + TLS record | hostfake → split |
| `general (ALT13).bat` | hostfakesplit www.google.com / mail.ru + TLS blob | то же, OOB + TLS record | fake host/blob → split/OOB |
| `general (ALT14).bat` | fake zero4/default + multidisorder 1,midsld | disorder + split 1,midsld | fake → disorder |

## Flowseal: experimental / fake TLS

| Файл | Оригинал | iOS-профиль | Что заменено |
|---|---|---|---|
| `general (EXP).bat` | fake tls_sferum + multisplit pos=1, seqovl 480 | disorder + split 1,midsld + TLS record | seqovl → TLS record |
| `general (FAKE TLS AUTO).bat` | fake zero4/default + multidisorder 1,midsld | disorder + split 1,midsld + TLS record | fake → disorder |
| `general (FAKE TLS AUTO ALT).bat` | fake default + fakedsplit 1,sld+2,midsld-1 | disorder + TLS record midsld | fake split → disorder |
| `general (FAKE TLS AUTO ALT2).bat` | fake default + multisplit pos=1, seqovl 681 | split 1 + TLS record midsld | seqovl → TLS record |
| `general (FAKE TLS AUTO ALT3).bat` | fake zero4/default + multisplit 1,midsld-1,endhost-1 | split sniext+1 + OOB + TLS record | fake/seqovl → OOB |
| `general (FAKE TLS AUTO ALT4).bat` | fake zero4/default + multidisorder 1,midsld | disorder + split 1,midsld | fake → disorder |
| `general (SIMPLE FAKE).bat` | fake tls_google; YouTube hostfakesplit | TLS record sniext+1; YouTube split host+1 + disorder | fake → TLS record |
| `general (SIMPLE FAKE ALT).bat` | fake stun2/tls_google tcp_seq=2 | split sniext+1 + OOB | fake → OOB |
| `general (SIMPLE FAKE ALT2).bat` | fake stun2/tls_sferum tcp_ts | disorder + TLS record | fake → disorder |

## UDP: общий для всех

| Оригинал | iOS |
|---|---|
| QUIC fake `quic_google`, 6–11 повторов | `ZapretUDPRelay`: QUIC blob, TTL/repeats |
| Discord voice fake `ACTIVE_DISCORD` | relay: порты 19294–19344, 50000–50100 |
| Game filter fake `ACTIVE_GAME` | relay + `ipset-all`, если включён |
| `udplen` 1200–1300 | relay: QUIC padding |
| Блокировка QUIC | режим «Block QUIC» |

## iOS-пресеты

| Имя | Назначение |
|---|---|
| Mobile (iOS) | сотовые сети и CGNAT: split + disorder + TLS record + host tricks |
| TLS Record + Split | профиль по умолчанию, работает у большинства |
| Split at Domain | минимальный split середины домена |
| Split at Server Name | split на начале SNI |
| Split in Many Places | несколько split-точек |
| Split + Disorder | split и нарушенный порядок |
| Out-of-Band Byte | OOB-байт |
| HTTP Header Tricks | hostcase/hostdot/methodeol для HTTP |
| Padded HTTP Header | hostpad для HTTP |
| Everything at Once | тяжёлый профиль на крайний случай |

## Что физически невозможно на iOS

`tpws` работает через обычные сокеты и SOCKS5. Всё, что требует
самостоятельно собранных пакетов, недоступно:

- `fake` с `badseq`, `ts`, `md5sig`, `tcp_seq`, `tcp_ack`;
- `seqovl` / `seqovl_pattern`;
- `syndata`;
- `ip_id=zero`;
- WinDivert/NFQUEUE и драйверные фильтры.

Эти приёмы не «эмулируются» молча. Приложение показывает оригинальную команду
и объясняет, чем она заменена. Для импортированной строки `winws` выводится
список неподдерживаемых флагов.
