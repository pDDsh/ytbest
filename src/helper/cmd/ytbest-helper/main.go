// ytbest-helper — один бинарник вместо двух (utlscurl + ytsniff): общий рантайм Go
// хранится во флеше один раз (arm64: 8,26 МБ -> 6,49 МБ).
//
// Выбор программы — по имени, под которым запущен (симлинки utlscurl и ytsniff),
// или подкомандой: ytbest-helper utlscurl ... / ytbest-helper ytsniff ...
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"ytbest-helper/utlscurl"
	"ytbest-helper/ytsniff"
)

var version = "dev"

func run(name string) bool {
	switch strings.TrimSuffix(name, ".exe") {
	case "utlscurl":
		utlscurl.Main()
	case "ytsniff":
		ytsniff.Main()
	default:
		return false
	}
	return true
}

func main() {
	if run(filepath.Base(os.Args[0])) {
		return
	}
	if len(os.Args) >= 2 {
		sub := os.Args[1]
		// подкоманда: убираем её из аргументов, как будто запущены под этим именем
		os.Args = append([]string{sub}, os.Args[2:]...)
		if run(sub) {
			return
		}
		if sub == "--version" || sub == "version" {
			fmt.Println("ytbest-helper", version)
			return
		}
	}
	fmt.Fprintln(os.Stderr, "ytbest-helper", version, "— запуск: ytbest-helper utlscurl|ytsniff [ключи]  (или через симлинки utlscurl / ytsniff)")
	os.Exit(2)
}
