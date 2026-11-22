#!/bin/sh
# Подготовка фида openwrt/ к сборке в OpenWrt SDK (локально и в GitHub Actions):
#   1) Go-помощник под все архитектуры -> dist/helpers/ytbest-helper-<GOARCH>{,.gz} и helpers.sha256
#      (сумма несжатого файла; .gz кладутся в выпуск GitHub — их скачивает ytbest без пакета ytbest-helper)
#   2) ytbest.sh, списки кандидатов и helpers.sha256 -> openwrt/ytbest/files/
#   3) помощник под нужные архитектуры -> openwrt/ytbest-helper/files/<GOARCH>/ytbest-helper
# Запуск из корня репозитория:
#   sh openwrt/prepare.sh helpers            — только шаг 1 (все архитектуры)
#   sh openwrt/prepare.sh [arm64|arm|...]    — шаги 2–3 (шаг 1 — если dist/helpers ещё нет). Без аргументов — arm64.
# Нужен Go 1.24+ (для шага 1).
set -e
cd "$(dirname "$0")/.."
VER=$(sed -n 's/^VER=//p' ytbest.sh | head -1)
HELPER_VER=$(sed -n 's/^PKG_VERSION:=//p' openwrt/ytbest-helper/Makefile | head -1)
ALL="arm64 arm mipsle amd64"
HD=dist/helpers

build_helpers() {
	mkdir -p "$HD"
	: > "$HD/helpers.sha256"
	for A in $ALL; do
		case "$A" in
			arm) EXTRA="GOARM=7" ;;
			mipsle|mips) EXTRA="GOMIPS=softfloat" ;;
			*) EXTRA="" ;;
		esac
		# -gcflags=all=-l (без встраивания функций): −0,4–0,6 МБ, скорость для проверок не важна
		( cd src/helper && env CGO_ENABLED=0 GOOS=linux GOARCH="$A" $EXTRA \
			go build -trimpath -gcflags=all=-l -ldflags "-s -w -X main.version=$HELPER_VER" -o "../../$HD/ytbest-helper-$A" ./cmd/ytbest-helper )
		gzip -9 -n -c "$HD/ytbest-helper-$A" > "$HD/ytbest-helper-$A.gz"
		( cd "$HD" && sha256sum "ytbest-helper-$A" ) >> "$HD/helpers.sha256"
		echo "ytbest-helper $HELPER_VER linux/$A: $(wc -c < "$HD/ytbest-helper-$A") байт, .gz $(wc -c < "$HD/ytbest-helper-$A.gz")"
	done
}

if [ "$1" = helpers ]; then build_helpers; exit 0; fi
[ -s "$HD/helpers.sha256" ] || build_helpers

# The SDK package ships checksums from this build, so fetch matching binaries from its release.
sed "s/^HELPER_RELEASE=.*/HELPER_RELEASE=$VER/" ytbest.sh > openwrt/ytbest/files/ytbest.sh
cp candidates.txt openwrt/ytbest/files/candidates.txt
cp candidates.extra.txt openwrt/ytbest/files/candidates.extra.txt
cp candidates.wide.txt openwrt/ytbest/files/candidates.wide.txt
cp "$HD/helpers.sha256" openwrt/ytbest/files/helpers.sha256
[ $# -gt 0 ] || set -- arm64
for A in "$@"; do
	[ -f "$HD/ytbest-helper-$A" ] || { echo "Нет $HD/ytbest-helper-$A (архитектуры: $ALL)"; exit 1; }
	mkdir -p "openwrt/ytbest-helper/files/$A"
	cp "$HD/ytbest-helper-$A" "openwrt/ytbest-helper/files/$A/ytbest-helper"
	chmod 755 "openwrt/ytbest-helper/files/$A/ytbest-helper"
done
