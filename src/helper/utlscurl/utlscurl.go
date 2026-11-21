// utlscurl — минимальная замена curl для blockcheck2, отправляющая TLS ClientHello
// с отпечатком браузера (uTLS, Chrome: X25519MLKEM768, hello ~1.8 КБ в 2 TCP-сегментах).
//
// Поддерживается только то, что blockcheck2 использует в HTTPS-тесте:
//
//	-w "%{time_total} %{size_download} %{http_code} %{time_appconnect}"
//	--connect-to DOM::IP[:PORT]  -A UA  --max-time SEC
//	--tlsv1.3 / --tlsv1.2  --tls-max X  -o FILE  -S -s -Ss -I  URL(https://...)
//
// Всё остальное (нет --connect-to, не https, --version, DoH-запросы, проверки
// возможностей curl) передаётся настоящему curl без изменений.
// Коды выхода как у curl: 0 успех, 6 не резолвится, 7 нет соединения,
// 28 таймаут, 35 ошибка TLS, 56 обрыв при получении данных.
package utlscurl

import (
	"bufio"
	"context"
	"crypto/x509"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"strconv"
	"strings"
	"syscall"
	"time"

	utls "github.com/refraction-networking/utls"
	"golang.org/x/net/http2"
)

const realCurl = "/usr/bin/curl"

// Сколько байт тела ответа читать (контроль, что данные идут после рукопожатия).
const maxBody = 1 << 20

// Счётчики для -w (как у curl). Заполняются по ходу, поэтому и при ошибке видно,
// сколько данных пришло до обрыва (детектор обрыва потока в ytbest check, 1.3).
var (
	sizeDownload int64
	httpCode     int
	appConnect   time.Duration
)

type countWriter struct{}

func (countWriter) Write(p []byte) (int, error) {
	sizeDownload += int64(len(p))
	return len(p), nil
}

func writeOut(o *opts, start time.Time) {
	if o.writeOut == "" {
		return
	}
	r := strings.NewReplacer(
		"%{time_total}", fmt.Sprintf("%.6f", time.Since(start).Seconds()),
		"%{size_download}", strconv.FormatInt(sizeDownload, 10),
		"%{http_code}", fmt.Sprintf("%03d", httpCode),
		"%{response_code}", fmt.Sprintf("%03d", httpCode),
		"%{time_appconnect}", fmt.Sprintf("%.6f", appConnect.Seconds()),
		`\n`, "\n",
	)
	fmt.Print(r.Replace(o.writeOut))
}

type opts struct {
	writeOut  string
	connectTo string
	ua        string
	maxTime   float64
	tls12     bool
	head      bool
	url       string
	silent    bool
	showErr   bool
	hello     string
}

func delegate() {
	// Если делегируется HTTPS-проверка с --connect-to, результат будет «как у curl», а не
	// браузерный — фиксируем это в журнале (UTLSCURL_LOG), чтобы ytbest предупредил.
	if lf := os.Getenv("UTLSCURL_LOG"); lf != "" {
		j := strings.Join(os.Args[1:], " ")
		if strings.Contains(j, "--connect-to") && strings.Contains(j, "https://") && !strings.Contains(j, "--tlsv1.2") {
			if f, err := os.OpenFile(lf, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0600); err == nil {
				fmt.Fprintln(f, "delegated:", j)
				f.Close()
			}
		}
	}
	args := append([]string{realCurl}, os.Args[1:]...)
	env := os.Environ()
	err := syscall.Exec(realCurl, args, env)
	fmt.Fprintf(os.Stderr, "utlscurl: cannot exec %s: %v\n", realCurl, err)
	os.Exit(2)
}

func parse() (*opts, bool) {
	o := &opts{maxTime: 10, hello: os.Getenv("UTLS_HELLO")}
	a := os.Args[1:]
	for i := 0; i < len(a); i++ {
		s := a[i]
		next := func() (string, bool) {
			if i+1 < len(a) {
				i++
				return a[i], true
			}
			return "", false
		}
		switch {
		case s == "-w" || s == "--write-out":
			v, ok := next()
			if !ok {
				return nil, false
			}
			o.writeOut = v
		case s == "--connect-to":
			v, ok := next()
			if !ok {
				return nil, false
			}
			o.connectTo = v
		case s == "-A" || s == "--user-agent":
			v, ok := next()
			if !ok {
				return nil, false
			}
			o.ua = v
		case s == "-m" || s == "--max-time":
			v, ok := next()
			if !ok {
				return nil, false
			}
			f, err := strconv.ParseFloat(v, 64)
			if err != nil {
				return nil, false
			}
			o.maxTime = f
		case s == "-o" || s == "--output":
			if _, ok := next(); !ok {
				return nil, false
			}
		case s == "--tls-max":
			if _, ok := next(); !ok {
				return nil, false
			}
		case s == "--tlsv1.3":
		case s == "--tlsv1.2":
			o.tls12 = true
		case s == "-I" || s == "--head":
			o.head = true
		case s == "-v":
		case strings.HasPrefix(s, "-") && !strings.HasPrefix(s, "--") && strings.Trim(s[1:], "SsIv") == "":
			// комбинированные короткие флаги: -Ss, -Is, -SsI ...
			if strings.Contains(s, "s") {
				o.silent = true
			}
			if strings.Contains(s, "S") {
				o.showErr = true
			}
			if strings.Contains(s, "I") {
				o.head = true
			}
		case strings.HasPrefix(s, "https://"):
			o.url = s
		default:
			return nil, false // неизвестный аргумент — пусть работает настоящий curl
		}
	}
	if o.connectTo == "" || o.url == "" {
		return nil, false
	}
	return o, true
}

func fail(o *opts, code int, msg string, start time.Time) {
	if o.showErr || !o.silent {
		fmt.Fprintf(os.Stderr, "curl: (%d) %s\n", code, msg)
	}
	writeOut(o, start)
	os.Exit(code)
}

func helloID(name string) utls.ClientHelloID {
	switch strings.ToLower(name) {
	case "safari":
		return utls.HelloSafari_Auto
	case "firefox":
		return utls.HelloFirefox_Auto
	case "edge":
		return utls.HelloEdge_Auto
	case "ios":
		return utls.HelloIOS_Auto
	default:
		return utls.HelloChrome_Auto
	}
}

func classify(err error, deadline time.Time) (int, string) {
	if err == nil {
		return 0, ""
	}
	var ne net.Error
	if errors.Is(err, context.DeadlineExceeded) || (errors.As(err, &ne) && ne.Timeout()) || time.Now().After(deadline) {
		return 28, "Operation timed out"
	}
	if errors.Is(err, syscall.ECONNRESET) {
		return 56, "Recv failure: Connection reset by peer"
	}
	if errors.Is(err, io.EOF) || errors.Is(err, io.ErrUnexpectedEOF) {
		return 56, "Recv failure: unexpected EOF"
	}
	return 56, err.Error()
}

// Main — точка входа utlscurl (вызывается из ytbest-helper).
func Main() {
	if len(os.Args) < 2 {
		delegate()
	}
	o, ok := parse()
	if !ok || o.tls12 {
		// TLS 1.2 браузерным отпечатком честно не изобразить — отдаём настоящему curl
		delegate()
	}
	start := time.Now()
	deadline := start.Add(time.Duration(o.maxTime * float64(time.Second)))

	// --connect-to DOM::IP[:PORT]  (IP может быть в [] для IPv6)
	parts := strings.SplitN(o.connectTo, "::", 2)
	if len(parts) != 2 {
		delegate()
	}
	dom := strings.ToLower(parts[0])
	target := parts[1]
	host, port := target, "443"
	if strings.HasPrefix(target, "[") {
		if j := strings.Index(target, "]"); j > 0 {
			host = target[1:j]
			if strings.HasPrefix(target[j+1:], ":") {
				port = target[j+2:]
			}
		}
	} else if j := strings.LastIndex(target, ":"); j > 0 {
		host, port = target[:j], target[j+1:]
	}
	path := "/"
	if u := strings.TrimPrefix(o.url, "https://"); strings.Contains(u, "/") {
		path = u[strings.Index(u, "/"):]
	}

	d := net.Dialer{Deadline: deadline}
	raw, err := d.Dial("tcp", net.JoinHostPort(host, port))
	if err != nil {
		if time.Now().After(deadline) {
			fail(o, 28, fmt.Sprintf("Connection timed out after %d milliseconds", time.Since(start).Milliseconds()), start)
		}
		fail(o, 7, "Failed to connect: "+err.Error(), start)
	}
	_ = raw.SetDeadline(deadline)

	cfg := &utls.Config{
		ServerName:         dom,
		InsecureSkipVerify: true, // имя сертификата проверяем сами ниже
		NextProtos:         []string{"h2", "http/1.1"},
	}
	uc := utls.UClient(raw, cfg, helloID(o.hello))
	if err := uc.Handshake(); err != nil {
		code, msg := classify(err, deadline)
		if code == 28 {
			msg = fmt.Sprintf("Connection timed out after %d milliseconds", time.Since(start).Milliseconds())
		} else {
			code, msg = 35, "TLS connect error: "+err.Error()
		}
		fail(o, code, msg, start)
	}
	appConnect = time.Since(start)
	st := uc.ConnectionState()
	if len(st.PeerCertificates) == 0 {
		fail(o, 60, "no server certificate", start)
	}
	if err := st.PeerCertificates[0].VerifyHostname(dom); err != nil {
		var he x509.HostnameError
		_ = errors.As(err, &he)
		fail(o, 60, "certificate does not match "+dom, start)
	}

	method := http.MethodGet
	if o.head {
		method = http.MethodHead
	}
	req, _ := http.NewRequest(method, "https://"+dom+path, nil)
	if o.ua != "" {
		req.Header.Set("User-Agent", o.ua)
	}
	req.Header.Set("Accept", "*/*")

	var resp *http.Response
	if st.NegotiatedProtocol == "h2" {
		tr := &http2.Transport{}
		cc, err := tr.NewClientConn(uc)
		if err != nil {
			code, msg := classify(err, deadline)
			fail(o, code, msg, start)
		}
		resp, err = cc.RoundTrip(req)
		if err != nil {
			code, msg := classify(err, deadline)
			fail(o, code, msg, start)
		}
	} else {
		if err := req.Write(uc); err != nil {
			code, msg := classify(err, deadline)
			fail(o, code, msg, start)
		}
		resp, err = http.ReadResponse(bufio.NewReader(uc), req)
		if err != nil {
			code, msg := classify(err, deadline)
			fail(o, code, msg, start)
		}
	}
	httpCode = resp.StatusCode
	if _, err := io.Copy(countWriter{}, io.LimitReader(resp.Body, maxBody)); err != nil {
		code, msg := classify(err, deadline)
		fail(o, code, msg, start)
	}
	resp.Body.Close()
	writeOut(o, start)
	os.Exit(0)
}
