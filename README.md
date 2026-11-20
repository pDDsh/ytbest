# ytbest — подбор стратегии Zapret2 для YouTube (OpenWrt)

Инструмент для роутера с OpenWrt + Zapret2 (nfqws2). Подбирает блок `circular` для YouTube
под конкретный ТСПУ провайдера, проверяет, жива ли стратегия, и вставляет новую в конфиг
с копией и автооткатом.

Текущая версия: **1.2.4** (CLI). Планы: 1.3 (доработки по совету моделей), затем пакет `.ipk` + страница LuCI.

## Чем отличается от аналогов (честно)

Сильные стороны (то, что мы измерили сами):
- **Проверка с отпечатком браузера** — `utlscurl` (uTLS, Chrome) вместо обычного curl. Порядок
  лучших стратегий по браузеру и по curl заметно различается.
- **Тест на трудных узлах** — `ytsniff` слушает, куда ходит YouTube; мягкие узлы и кэш провайдера отсеиваются.
- **Лесенка circular** — ступени подбираются так, чтобы закрывать узлы, где слабы предыдущие.
- **`check` с эталоном по каждому адресу** и **`apply`/`undo`** с копией конфига и автооткатом.

Слабые стороны:
- медленно (blockcheck2 последовательный): `fix` 15–20 мин, на это время Zapret2 выключен;
- только YouTube; iPhone (свой TLS) не моделируется; проверено на одном провайдере;
- сравнения с аналогами на одинаковых условиях не было — «лучше аналогов» не утверждаем.

## Установка на роутер (пока вручную)

Нужны: `ytbest.sh`, `candidates.txt`, `candidates.extra.txt`, бинарники `utlscurl` и `ytsniff`
(aarch64, сборка — ниже). На роутере:

```sh
mkdir -p /root/ytbest
# положить файлы в /root/ytbest
chmod +x /root/ytbest/ytbest.sh /root/ytbest/utlscurl /root/ytbest/ytsniff
ln -sf /root/ytbest/ytbest.sh /usr/bin/ytbest
ytbest selftest
```

## Команды

| Команда | Что делает |
|---|---|
| `ytbest selftest` | проверка установки |
| `ytbest check [-n 10] [--save]` | ~30 с, при работающем Zapret2: соединения с отпечатком браузера к www.youtube.com, i.ytimg.com и узлам; сравнение с эталоном по каждому адресу. `--save` — записать эталон (`check -n 20 --save` точнее) |
| `ytbest fix [-s] [-t сек]` | аварийный подбор 15–20 мин: прослушка узлов (смотрите YouTube), предпроверка, кандидаты, перепроверка лидеров, лесенка, блок целиком против текущего |
| `ytbest status` / `report` / `block` / `stop` | ход / отчёт / готовый блок / остановить (Zapret2 вернётся) |
| `ytbest apply [-y] [-n] [файл]` | вставить блок в `/etc/config/zapret2`: копия, секция `ytbest`, старые YouTube-секции выключаются, замер до/после, автооткат |
| `ytbest undo` | вернуть конфиг как был до `apply` |
| `ytbest nodes [сек]`, `auto`, `start` | найти узлы; полный подбор (старый режим, ~25 мин) |

Порядок при новой блокировке: `check` → `fix` → `report` → `apply` → 4K-ролик + айфон →
хорошо: `check -n 20 --save`, плохо: `undo`.

## Сборка бинарников (Go 1.24)

```sh
cd src/utlscurl && go mod tidy && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o ../../dist/utlscurl
cd ../ytsniff  && CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags "-s -w" -o ../../dist/ytsniff
```

## Тесты (макет роутера под BusyBox)

```sh
sh tests/mock/smoke.sh
```

## Документы

- `docs/council-2026-11-21-transcript.md` — ревью 9 моделей (совет), выводы — в `CLAUDE.md`
- `docs/for-tspu-test-author.md`, `docs/tspu-test-2.6.5-review.md` — материалы для автора TSPU test
