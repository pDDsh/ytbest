package utlscurl

// Минимальный HTTP-клиент поверх готового uTLS-соединения (1.4): один GET/HEAD, считаем код
// ответа и байты тела. Вместо net/http + golang.org/x/net/http2 — минус ~1 МБ в бинарнике.
// HTTP/2: префейс, SETTINGS, окно 16 МБ, один HEADERS (HPACK без сжатия), чтение кадров до
// END_STREAM. HTTP/1.1: Content-Length, chunked или до закрытия. Тело читается не больше maxBody.

import (
	"bufio"
	"encoding/binary"
	"errors"
	"io"
	"strconv"
	"strings"
)

var errReset = errors.New("stream reset by server")

type req struct {
	head bool
	host string
	path string
	ua   string
}

// count — тело ответа в счётчик sizeDownload (виден и при обрыве); true — набрали maxBody.
func count(n int) bool {
	sizeDownload += int64(n)
	return sizeDownload >= maxBody
}

// ---------------------------------------------------------------- HTTP/1.1

func fetchH1(rw io.ReadWriter, r req) (int, error) {
	m := "GET"
	if r.head {
		m = "HEAD"
	}
	var b strings.Builder
	b.WriteString(m + " " + r.path + " HTTP/1.1\r\nHost: " + r.host + "\r\n")
	if r.ua != "" {
		b.WriteString("User-Agent: " + r.ua + "\r\n")
	}
	b.WriteString("Accept: */*\r\nConnection: close\r\n\r\n")
	if _, err := io.WriteString(rw, b.String()); err != nil {
		return 0, err
	}
	br := bufio.NewReader(rw)
	line, err := br.ReadString('\n')
	if err != nil {
		return 0, err
	}
	f := strings.Fields(line)
	if len(f) < 2 || !strings.HasPrefix(f[0], "HTTP/") {
		return 0, errors.New("bad status line")
	}
	code, err := strconv.Atoi(f[1])
	if err != nil {
		return 0, errors.New("bad status line")
	}
	cl, chunked := int64(-1), false
	for {
		h, err := br.ReadString('\n')
		if err != nil {
			return code, err
		}
		h = strings.TrimRight(h, "\r\n")
		if h == "" {
			break
		}
		k, v, ok := strings.Cut(h, ":")
		if !ok {
			continue
		}
		v = strings.TrimSpace(v)
		switch strings.ToLower(strings.TrimSpace(k)) {
		case "content-length":
			if n, err := strconv.ParseInt(v, 10, 64); err == nil && n >= 0 {
				cl = n
			}
		case "transfer-encoding":
			chunked = strings.Contains(strings.ToLower(v), "chunked")
		}
	}
	if r.head || code == 204 || code == 304 || (code >= 100 && code < 200) {
		return code, nil
	}
	buf := make([]byte, 16384)
	read := func(rd io.Reader) error {
		for {
			n, err := rd.Read(buf)
			if n > 0 && count(n) {
				return nil
			}
			if err == io.EOF {
				return nil
			}
			if err != nil {
				return err
			}
		}
	}
	switch {
	case chunked:
		for {
			s, err := br.ReadString('\n')
			if err != nil {
				return code, err
			}
			s = strings.TrimSpace(s)
			if i := strings.IndexByte(s, ';'); i >= 0 {
				s = s[:i]
			}
			n, err := strconv.ParseInt(s, 16, 64)
			if err != nil || n < 0 {
				return code, errors.New("bad chunk size")
			}
			if n == 0 {
				return code, nil
			}
			lr := &io.LimitedReader{R: br, N: n}
			if err := read(lr); err != nil {
				return code, err
			}
			if sizeDownload >= maxBody {
				return code, nil
			}
			if lr.N > 0 {
				return code, io.ErrUnexpectedEOF
			}
			if _, err := br.ReadString('\n'); err != nil {
				return code, err
			}
		}
	case cl >= 0:
		lr := &io.LimitedReader{R: br, N: cl}
		if err := read(lr); err != nil {
			return code, err
		}
		if lr.N > 0 && sizeDownload < maxBody {
			return code, io.ErrUnexpectedEOF
		}
		return code, nil
	default:
		return code, read(br)
	}
}

// ---------------------------------------------------------------- HTTP/2

const (
	frData         = 0x0
	frHeaders      = 0x1
	frRSTStream    = 0x3
	frSettings     = 0x4
	frPing         = 0x6
	frGoAway       = 0x7
	flEndStream    = 0x1
	flAck          = 0x1
	flEndHeaders   = 0x4
	flPadded       = 0x8
	flPriority     = 0x20
	h2Preface      = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n"
	h2Window       = 1 << 24
	h2MaxFrameRead = 1 << 24
)

func frame(t, flags byte, stream uint32, p []byte) []byte {
	b := make([]byte, 9, 9+len(p))
	b[0], b[1], b[2] = byte(len(p)>>16), byte(len(p)>>8), byte(len(p))
	b[3], b[4] = t, flags
	binary.BigEndian.PutUint32(b[5:], stream&0x7fffffff)
	return append(b, p...)
}

// hpInt — целое HPACK с префиксом n бит; first — старшие биты первого байта.
func hpInt(dst []byte, first byte, n uint, v int) []byte {
	max := 1<<n - 1
	if v < max {
		return append(dst, first|byte(v))
	}
	dst = append(dst, first|byte(max))
	v -= max
	for v >= 128 {
		dst = append(dst, byte(v%128+128))
		v /= 128
	}
	return append(dst, byte(v))
}

// hpLit — «литерал без индексации, имя из статической таблицы», строка без Хаффмана.
func hpLit(dst []byte, idx int, val string) []byte {
	dst = hpInt(dst, 0x00, 4, idx)
	dst = hpInt(dst, 0x00, 7, len(val))
	return append(dst, val...)
}

func h2Request(r req) []byte {
	var hb []byte
	if r.head {
		hb = hpLit(hb, 2, "HEAD")
	} else {
		hb = append(hb, 0x82) // :method GET
	}
	hb = hpLit(hb, 1, r.host) // :authority
	hb = append(hb, 0x87)     // :scheme https
	hb = hpLit(hb, 4, r.path) // :path
	if r.ua != "" {
		hb = hpLit(hb, 58, r.ua) // user-agent
	}
	hb = hpLit(hb, 19, "*/*") // accept
	return hb
}

// hpReadInt — целое HPACK с префиксом n бит из b; возвращает значение и сколько байт занято.
func hpReadInt(b []byte, n uint) (int, int, bool) {
	if len(b) == 0 {
		return 0, 0, false
	}
	max := 1<<n - 1
	v := int(b[0]) & max
	if v < max {
		return v, 1, true
	}
	m := 0
	for i := 1; i < len(b) && i < 6; i++ {
		v += int(b[i]&0x7f) << m
		m += 7
		if b[i]&0x80 == 0 {
			return v, i + 1, true
		}
	}
	return 0, 0, false
}

// Коды Хаффмана HPACK для цифр (RFC 7541, приложение B): '0'-'2' по 5 бит, '3'-'9' по 6 бит.
var hufDigits = [...]struct {
	code uint32
	bits uint
}{{0x0, 5}, {0x1, 5}, {0x2, 5}, {0x19, 6}, {0x1a, 6}, {0x1b, 6}, {0x1c, 6}, {0x1d, 6}, {0x1e, 6}, {0x1f, 6}}

// hufStatus — декодировать строку из цифр (код ответа); прочие символы — ошибка.
func hufStatus(p []byte) (string, bool) {
	var acc uint64
	var nb uint
	out := ""
	for _, c := range p {
		acc = acc<<8 | uint64(c)
		nb += 8
		for nb >= 5 {
			found := false
			for d, h := range hufDigits {
				if nb >= h.bits && uint32(acc>>(nb-h.bits))&(1<<h.bits-1) == h.code {
					out += string(rune('0' + d))
					nb -= h.bits
					acc &= 1<<nb - 1
					found = true
					break
				}
			}
			if !found {
				break
			}
		}
	}
	// остаток — набивка единицами (до 7 бит)
	if nb > 7 || acc != 1<<nb-1 {
		return "", false
	}
	return out, out != ""
}

// h2Status — код ответа из первого поля блока заголовков (псевдозаголовки идут первыми).
func h2Status(b []byte) int {
	for len(b) > 0 && b[0]&0xe0 == 0x20 { // изменение размера динамической таблицы
		_, k, ok := hpReadInt(b, 5)
		if !ok {
			return 0
		}
		b = b[k:]
	}
	if len(b) == 0 {
		return 0
	}
	if b[0]&0x80 != 0 {
		idx, _, _ := hpReadInt(b, 7)
		return map[int]int{8: 200, 9: 204, 10: 206, 11: 304, 12: 400, 13: 404, 14: 500}[idx]
	}
	var idx, k int
	var ok bool
	if b[0]&0x40 != 0 {
		idx, k, ok = hpReadInt(b, 6)
	} else {
		idx, k, ok = hpReadInt(b, 4)
	}
	if !ok || idx < 8 || idx > 14 {
		return 0
	}
	b = b[k:]
	if len(b) == 0 {
		return 0
	}
	huf := b[0]&0x80 != 0
	l, k, ok := hpReadInt(b, 7)
	if !ok || len(b) < k+l {
		return 0
	}
	s := string(b[k : k+l])
	if huf {
		if s, ok = hufStatus(b[k : k+l]); !ok {
			return 0
		}
	}
	n, _ := strconv.Atoi(s)
	return n
}

func fetchH2(rw io.ReadWriter, r req) (int, error) {
	var out []byte
	out = append(out, h2Preface...)
	st := make([]byte, 12)
	binary.BigEndian.PutUint16(st[0:], 2) // SETTINGS_ENABLE_PUSH = 0
	binary.BigEndian.PutUint16(st[6:], 4) // SETTINGS_INITIAL_WINDOW_SIZE
	binary.BigEndian.PutUint32(st[8:], h2Window)
	out = append(out, frame(frSettings, 0, 0, st)...)
	wu := make([]byte, 4)
	binary.BigEndian.PutUint32(wu, h2Window-65535) // окно соединения тоже 16 МБ
	out = append(out, frame(0x8, 0, 0, wu)...)
	out = append(out, frame(frHeaders, flEndStream|flEndHeaders, 1, h2Request(r))...)
	if _, err := rw.Write(out); err != nil {
		return 0, err
	}
	br := bufio.NewReaderSize(rw, 32768)
	hdr := make([]byte, 9)
	code := 0
	for {
		if _, err := io.ReadFull(br, hdr); err != nil {
			return code, err
		}
		n := int(hdr[0])<<16 | int(hdr[1])<<8 | int(hdr[2])
		t, fl, sid := hdr[3], hdr[4], binary.BigEndian.Uint32(hdr[5:])&0x7fffffff
		if n > h2MaxFrameRead {
			return code, errors.New("frame too large")
		}
		p := make([]byte, n)
		if _, err := io.ReadFull(br, p); err != nil {
			if t == frData && sid == 1 {
				count(n) // часть кадра пришла — для детектора обрыва неважно, но честнее
			}
			return code, err
		}
		pad := 0
		if fl&flPadded != 0 && (t == frData || t == frHeaders) && n > 0 {
			pad = int(p[0]) + 1
			if pad > n {
				return code, errors.New("bad padding")
			}
		}
		switch t {
		case frData:
			if sid != 1 {
				continue
			}
			if count(n - pad) {
				return code, nil
			}
			if fl&flEndStream != 0 {
				return code, nil
			}
		case frHeaders:
			if sid != 1 {
				continue
			}
			if code == 0 {
				b := p
				if fl&flPadded != 0 {
					b = b[1 : len(b)-(pad-1)]
				}
				if fl&flPriority != 0 && len(b) >= 5 {
					b = b[5:]
				}
				if c := h2Status(b); c >= 200 || c == 0 {
					code = c
				}
			}
			if fl&flEndStream != 0 {
				return code, nil
			}
		case frSettings:
			if fl&flAck == 0 {
				if _, err := rw.Write(frame(frSettings, flAck, 0, nil)); err != nil {
					return code, err
				}
			}
		case frPing:
			if fl&flAck == 0 {
				if _, err := rw.Write(frame(frPing, flAck, 0, p)); err != nil {
					return code, err
				}
			}
		case frRSTStream:
			if sid == 1 {
				return code, errReset
			}
		case frGoAway:
			return code, io.ErrUnexpectedEOF
		}
	}
}
