# ytbest 1.4: установка пакетом (.ipk) и проверка на роутере

Роутер: Routerich AX3000, OpenWrt 24.10 (opkg). Нужны три файла `.ipk` для архитектуры роутера:
`ytbest-helper_1.4.0-r1_<arch>.ipk`, `ytbest_1.4.0-r1_all.ipk`, `luci-app-ytbest_1.4.0-r1_all.ipk`.

## 0. Узнать архитектуру и свободное место (до установки)

```sh
opkg print-architecture | tail -1         # ожидаем aarch64_cortex-a53
df -k /overlay                            # запомнить «Available» — сравним после установки
opkg list-installed | grep -iE 'zapret|bcw|tspu'
ytbest status                             # подбор не должен идти; если идёт — дождаться или ytbest stop
```

Если архитектура не `aarch64_cortex-a53` — напишите Claude, какая (сборки есть ещё для
`aarch64_generic`, `arm_cortex-a7_neon-vfpv4`, `mipsel_24kc`, `x86_64`).

## 1. Скачать пакеты (на ПК)

GitHub → репозиторий → **Actions** → последний зелёный запуск **build** (ветка PR или main) → внизу
**Artifacts** → `ytbest-aarch64_cortex-a53-24.10.8-ipk` (zip). Распаковать: внутри три `.ipk`.
(После выпуска с тегом `v1.4.0` те же файлы будут в **Releases**.)

```sh
scp -O ytbest-helper_*.ipk ytbest_*.ipk luci-app-ytbest_*.ipk root@192.168.1.1:/tmp/
ssh root@192.168.1.1
```

## 2. Установить (на роутере)

```sh
cd /tmp
opkg install ./ytbest-helper_*.ipk ./ytbest_*.ipk ./luci-app-ytbest_*.ipk
```

Что произойдёт само:
- старый симлинк `/usr/bin/ytbest` → `/root/ytbest/ytbest.sh` заменится скриптом из пакета;
- данные 1.3 (`nodes.txt`, эталон `check.base`, `apply.state`, копии конфига, отчёты) скопируются в
  `/etc/ytbest`, ничего не перезаписывая; в `/root/ytbest` появится файл `MOVED`;
- строка сторожа в cron перепишется на `/usr/bin/ytbest` (сторож по умолчанию включён в `/etc/config/ytbest`);
- в LuCI появится **Службы → YouTube (ytbest)** (если не видно — обновить страницу с Ctrl+F5 или перезайти).

## 3. Проверки после установки (по порядку)

```sh
ytbest selftest
```
Ожидаем: `ytbest 1.4.0`, `установка: пакет (данные /etc/ytbest, помощники /usr/libexec/ytbest)`,
`utlscurl: работает`, `счёт байтов есть`, `ytsniff: работает`, `эталон check: …` (перенесён из 1.3),
`Сторож: включён`.

```sh
ls -l /etc/ytbest /etc/ytbest/backup     # данные 1.3 на месте, есть копия zapret2.*.migrate
cat /root/ytbest/MOVED
grep ytbest /etc/crontabs/root           # строка сторожа с /usr/bin/ytbest
ytbest status --json                     # одна строка JSON
ubus call luci.ytbest status             # то же через rpcd (так его читает LuCI)
df -k /overlay                           # сколько заняли пакеты
```

Дальше — в веб-интерфейсе (**Службы → YouTube (ytbest)**):
1. **Обзор**: видна последняя проверка и эталон. Нажать **Проверить** (20 попыток, ~40 с) — через
   минуту таблица обновится сама, внизу «Последняя задача: проверка».
2. **Блок и откат**: виден текущий блок (секция `YoutubeNEWCLAUDE_copy_copy`) и список копий.
   Нажать **Проверить только текущий** (~3 мин, Zapret2 на это время выключен — сверху красная плашка
   «Zapret2 выключен ytbest'ом до ~ЧЧ:ММ»). После окончания плашка пропадает, появляется
   «blockcheck2 принял блок одной строкой: да».
3. **Настройки**: поменять «Попыток на адрес» и нажать «Сохранить и применить»; включить
   «Плановая проверка» → `grep ytbest /etc/crontabs/root` покажет строку `# ytbest-check`.
4. Подбор (**Подбор → Подобрать**, ~25 мин) — только дома и когда YouTube можно отключить.

Когда всё работает — освободить флеш от файлов ручной установки (~8 МБ):
```sh
ytbest cleanup-old          # удаляет /root/ytbest/{ytbest.sh,utlscurl,ytsniff}; данные там остаются
df -k /overlay
```
(или кнопка «Удалить старые файлы из /root/ytbest» на вкладке «Настройки»).

## Первый запуск на новом роутере (для тех, кому даёте ytbest)

Если ytbest ставится впервые или YouTube не открывается совсем:
```sh
ytbest first          # ~40 мин; терминал можно закрыть, ход: ytbest status
```
или в LuCI: **Службы → YouTube (ytbest)** → «Первый запуск» (плашка «Следующий шаг» или вкладка «Подбор»).
1. Шаг 1 (~15 мин): подбор для сайта www.youtube.com и вставка блока в Zapret2. Узлы видео не нужны.
2. Шаг 2: появится просьба **«ВКЛЮЧИТЕ СЕЙЧАС ВИДЕО»** (в терминале и жёлтой плашкой в LuCI) — включить любой ролик
   на ПК или телефоне на 2 минуты. Дальше подбор под найденные узлы видео (~20 мин), вставка, эталон `check --save`.

Нужно заранее: Zapret2 с blockcheck2 и в его конфиге хотя бы одна стратегия со списком `list_hosts_youtube`
(порт 443, TCP, TLS; скрипт любой) — ytbest впишет блок рядом с ней. Если список называется иначе:
`uci set ytbest.main.hostlist=ИМЯ; uci commit ytbest`. Первый запуск проверяет и широкий набор кандидатов
(`/usr/share/ytbest/candidates.wide.txt`: TTL, badsum, hostfakesplit… — для других провайдеров); для обычного
подбора он включается в «Настройках» («Широкий набор кандидатов»).

## Что прислать Claude

1. Вывод `opkg install ...` (целиком), `ytbest selftest`, `df -k /overlay` до и после.
2. Если LuCI-страница пустая или с ошибкой — скриншот и `logread | grep -iE 'rpcd|luci|ytbest' | tail -30`.
3. Для проверки дизайна на роутере (раздел 5 дизайн-документа):
   `uci -q get rpcd.@rpcd[0].timeout`, `grep -E '^START|^STOP' /etc/init.d/zapret2`,
   `mount | grep overlay`.

## Обновление и удаление

- Новая версия: `opkg install ./ytbest_*.ipk ...` поверх. Если идёт подбор — пакет его остановит
  (до 60 с), вернёт Zapret2; проверенное останется («Показать частичный отчёт»).
- Удаление: сначала, если нужно, `ytbest undo` (блок `ytbest` в конфиге Zapret2 пакет не трогает), затем
  `opkg remove luci-app-ytbest ytbest ytbest-helper`. Данные в `/etc/ytbest` остаются.
- Вернуться на 1.3 (ручная): `opkg remove luci-app-ytbest ytbest ytbest-helper`,
  `rm /root/ytbest/MOVED`, `ln -s /root/ytbest/ytbest.sh /usr/bin/ytbest`, `ytbest watchdog on`
  (работает, только если `cleanup-old` ещё не делали).

## Известные ограничения

- `.apk` для OpenWrt 25.12 собирается в CI, но на устройстве не проверялся.
- После «Сохранить и применить» строки cron переписываются по событию применения настроек; если
  сторож/плановая проверка не обновились — `/etc/init.d/ytbest reload`.
- Узлы googlevideo в таблицах — «? не проверен»: поток видео без подписанной ссылки проверить нельзя.
