# Обновление ytbest 1.2.x → 1.3 на роутере

Что меняется: `ytbest.sh` и `utlscurl` (умеет считать байты — нужен детектор обрыва потока).
`ytsniff`, `candidates*.txt`, `nodes.txt`, эталон `check.base`, `apply.state` — не трогаем, 1.3 их читает.

## 1. С ПК — скопировать архив на роутер

```sh
scp -O ytbest-1.3.tar.gz root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

## 2. На роутере

```sh
ytbest status                      # не должно идти подбора; если идёт — дождитесь или ytbest stop
cd /tmp && tar xzf ytbest-1.3.tar.gz
cp /root/ytbest/ytbest.sh /root/ytbest/ytbest.sh.1.2.4      # откат скрипта, если что
mv /root/ytbest/utlscurl /tmp/utlscurl.1.2.4               # старый бинарник — в /tmp (флеш бережём)
cp /tmp/ytbest-1.3/ytbest.sh /tmp/ytbest-1.3/utlscurl /root/ytbest/
chmod +x /root/ytbest/ytbest.sh /root/ytbest/utlscurl
ytbest selftest
```

В `selftest` должно быть: `ytbest 1.3`, `utlscurl: работает`, `utlscurl: счёт байтов есть`.

## 3. Проверки после установки (по порядку)

```sh
ytbest check            # ~40 с, Zapret2 работает; новое — строки про обрыв потока
ytbest blocktest -c     # ~3 мин, Zapret2 ВЫКЛЮЧЕН: принимает ли blockcheck2 текущий блок одной строкой
ytbest status           # дождаться «Готово»
ytbest report blk       # главное — строка «Проверка «блок одной строкой»: blockcheck2 ПРИНЯЛ / НЕ ...»
ytbest watchdog on      # по желанию: сторож в cron (раз в 5 мин поднимет Zapret2 после аварии подбора)
```

Что прислать Claude после проверки: вывод `ytbest selftest`, `ytbest check`, `ytbest report blk`.
Если в `report blk` написано «НЕ запустил» или «НЕ распознал» — ещё `head -40 /tmp/ytbest/blk/log.www.youtube.com`.

## Откат на 1.2.4

Сначала, пока стоит 1.3: если делали `ytbest apply` версией 1.3 — `ytbest undo`; если включали сторож — `ytbest watchdog off`.
(1.2.4 читает apply.state через `source`, а 1.3 пишет его без кавычек.)

```sh
cp /root/ytbest/ytbest.sh.1.2.4 /root/ytbest/ytbest.sh
cp /tmp/utlscurl.1.2.4 /root/ytbest/utlscurl        # только до перезагрузки роутера
```

Новый `utlscurl` совместим с 1.2.4 — его можно и не откатывать.
