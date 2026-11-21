package utlscurl

import (
	"bytes"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	utls "github.com/refraction-networking/utls"
)

// Сервер net/http (h1 или h2) и наш клиент поверх uTLS с отпечатком Chrome, как в Main.
func serve(t *testing.T, h2 bool) *httptest.Server {
	mux := http.NewServeMux()
	mux.HandleFunc("/len", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", "300000")
		w.Write(bytes.Repeat([]byte("a"), 300000))
	})
	mux.HandleFunc("/chunked", func(w http.ResponseWriter, r *http.Request) {
		for i := 0; i < 50; i++ {
			w.Write(bytes.Repeat([]byte("b"), 5000))
			w.(http.Flusher).Flush()
		}
	})
	mux.HandleFunc("/big", func(w http.ResponseWriter, r *http.Request) {
		w.Write(bytes.Repeat([]byte("c"), 3<<20))
	})
	mux.HandleFunc("/redir", func(w http.ResponseWriter, r *http.Request) {
		if r.UserAgent() != "ytb-test" || r.Header.Get("Accept") != "*/*" || r.Host != "test.local" {
			w.WriteHeader(400)
			return
		}
		http.Redirect(w, r, "/len", http.StatusFound)
	})
	mux.HandleFunc("/teapot", func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(418); w.Write([]byte("tea")) })
	s := httptest.NewUnstartedServer(mux)
	s.EnableHTTP2 = h2
	s.StartTLS()
	return s
}

func get(t *testing.T, s *httptest.Server, wantProto string, r req) (int, int64) {
	t.Helper()
	c, err := net.Dial("tcp", s.Listener.Addr().String())
	if err != nil {
		t.Fatal(err)
	}
	defer c.Close()
	uc := utls.UClient(c, &utls.Config{ServerName: "test.local", InsecureSkipVerify: true, NextProtos: []string{"h2", "http/1.1"}}, utls.HelloChrome_Auto)
	if err := uc.Handshake(); err != nil {
		t.Fatal(err)
	}
	p := uc.ConnectionState().NegotiatedProtocol
	if p != wantProto && !(wantProto == "http/1.1" && p == "") {
		t.Fatalf("ALPN %q, want %q", p, wantProto)
	}
	sizeDownload = 0
	var code int
	if p == "h2" {
		code, err = fetchH2(uc, r)
	} else {
		code, err = fetchH1(uc, r)
	}
	if err != nil {
		t.Fatalf("%s %s: %v", p, r.path, err)
	}
	return code, sizeDownload
}

func TestFetch(t *testing.T) {
	for _, h2 := range []bool{true, false} {
		s := serve(t, h2)
		proto := "http/1.1"
		if h2 {
			proto = "h2"
		}
		cases := []struct {
			r    req
			code int
			size int64
		}{
			{req{host: "test.local", path: "/len"}, 200, 300000},
			{req{host: "test.local", path: "/chunked"}, 200, 250000},
			{req{host: "test.local", path: "/big"}, 200, maxBody},
			{req{host: "test.local", path: "/redir", ua: "ytb-test"}, 302, -1},
			{req{host: "test.local", path: "/teapot"}, 418, 3},
			{req{host: "test.local", path: "/nope"}, 404, -1},
			{req{host: "test.local", path: "/len", head: true}, 200, 0},
		}
		for _, c := range cases {
			code, size := get(t, s, proto, c.r)
			if code != c.code {
				t.Errorf("%s %s head=%v: code %d, want %d", proto, c.r.path, c.r.head, code, c.code)
			}
			if c.size == maxBody && size < maxBody {
				t.Errorf("%s %s: size %d, want >= %d", proto, c.r.path, size, maxBody)
			} else if c.size >= 0 && c.size != maxBody && size != c.size {
				t.Errorf("%s %s head=%v: size %d, want %d", proto, c.r.path, c.r.head, size, c.size)
			}
		}
		s.Close()
	}
}

// Код ответа из HPACK: индекс статической таблицы, литерал, Хаффман (у Google часто так).
func TestH2Status(t *testing.T) {
	cases := map[string]int{
		"\x88":             200,
		"\x8d":             404,
		"\x48\x03302":      302,
		"\x08\x03418":      418,
		"\x3f\xe1\x1f\x88": 200, // изменение размера таблицы, потом индекс
		"\x48\x82\x64\x02": 302, // Хаффман "302": 011001 00010 00010 + набивка 11
		"\x48\x82\x10\x01": 200, // Хаффман "200": 00010 00000 00000 + набивка 1
	}
	for in, want := range cases {
		if got := h2Status([]byte(in)); got != want {
			t.Errorf("%q: %d, want %d", in, got, want)
		}
	}
	if s, ok := hufStatus([]byte{0x64, 0x02}); !ok || s != "302" {
		t.Errorf("huffman 302: %q %v", s, ok)
	}
	if _, ok := hufStatus([]byte{0x64, 0x03}); ok {
		t.Errorf("bad padding accepted")
	}
	if !strings.HasPrefix(string(h2Request(req{host: "a", path: "/"})), "\x82\x01\x01a\x87\x04\x01/") {
		t.Errorf("request header block: %q", h2Request(req{host: "a", path: "/"}))
	}
}
