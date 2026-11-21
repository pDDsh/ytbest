#!/bin/sh
# Подготовка фида openwrt/ к сборке в OpenWrt SDK (локально и в GitHub Actions):
#   1) ytbest.sh и списки кандидатов из корня репозитория -> openwrt/ytbest/files/
#   2) Go-помощник под нужные архитектуры -> openwrt/ytbest-helper/files/<GOARCH>/ytbest-helper
# Запуск из корня репозитория:  sh openwrt/prepare.sh [arm64|arm|mipsle|mips|amd64|386 ...]
# Без аргументов — arm64. Нужен Go 1.24+.
set -e
cd "$(dirname "$0")/.."
VER=$(sed -n 's/^VER=//p' ytbest.sh | head -1)
cp ytbest.sh openwrt/ytbest/files/ytbest.sh
cp candidates.txt openwrt/ytbest/files/candidates.txt
cp candidates.extra.txt openwrt/ytbest/files/candidates.extra.txt
cp candidates.wide.txt openwrt/ytbest/files/candidates.wide.txt
[ $# -gt 0 ] || set -- arm64
for A in "$@"; do
	O=openwrt/ytbest-helper/files/$A
	mkdir -p "$O"
	case "$A" in
		arm) EXTRA="GOARM=7" ;;
		mipsle|mips) EXTRA="GOMIPS=softfloat" ;;
		386) EXTRA="GO386=softfloat" ;;
		*) EXTRA="" ;;
	esac
	# -gcflags=all=-l (без встраивания функций): −0,4–0,6 МБ, скорость для проверок не важна
	( cd src/helper && env CGO_ENABLED=0 GOOS=linux GOARCH="$A" $EXTRA \
		go build -trimpath -gcflags=all=-l -ldflags "-s -w -X main.version=$VER" -o "../../$O/ytbest-helper" ./cmd/ytbest-helper )
	echo "ytbest-helper $VER linux/$A: $(wc -c < "$O/ytbest-helper") байт"
done
