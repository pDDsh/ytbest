// ytsniff — пассивно слушает интерфейсы роутера и собирает имена хостов (SNI) из
// TLS ClientHello, которые устройства отправляют на порт 443. Ничего не меняет
// в трафике и конфигурации: только читает копии пакетов (AF_PACKET).
//
//   ytsniff [-i br-lan,tailscale0] [-t 180] [-f googlevideo.com]
//
// Вывод (по окончании): «соединений<TAB>хост<TAB>IP1,IP2» — по убыванию.
// ClientHello браузеров с kyber занимает 2 TCP-сегмента — собираем по потоку.
package ytsniff

import (
	"encoding/binary"
	"flag"
	"fmt"
	"net"
	"os"
	"os/signal"
	"sort"
	"strings"
	"syscall"
	"time"
)

const ethPAll = 0x0003

func htons(v uint16) uint16 { return (v << 8) | (v >> 8) }

type flowKey struct {
	src, dst     [16]byte
	sport, dport uint16
}

type flowBuf struct {
	data []byte
	next uint32 // ожидаемый TCP seq следующего сегмента (повторы и дубли отбрасываются)
	seen time.Time
	dst  string
}

type stat struct {
	n, tcp, quic int
	ips          map[string]int
}

// Main — точка входа ytsniff (вызывается из ytbest-helper).
func Main() {
	ifs := flag.String("i", "br-lan,tailscale0", "интерфейсы через запятую (отсутствующие пропускаются)")
	dur := flag.Int("t", 180, "сколько секунд слушать (1..1800)")
	filt := flag.String("f", "googlevideo.com", "показывать только хосты, оканчивающиеся на это (пусто — все)")
	flag.Parse()
	if *dur < 1 || *dur > 1800 {
		fmt.Fprintln(os.Stderr, "ytsniff: -t 1..1800")
		os.Exit(2)
	}

	type sock struct {
		fd   int
		name string
		raw  bool // tun-интерфейс (tailscale0): пакеты без Ethernet-заголовка
	}
	var socks []sock
	for _, name := range strings.Split(*ifs, ",") {
		name = strings.TrimSpace(name)
		if name == "" {
			continue
		}
		ifc, err := net.InterfaceByName(name)
		if err != nil {
			continue
		}
		fd, err := syscall.Socket(syscall.AF_PACKET, syscall.SOCK_RAW, int(htons(ethPAll)))
		if err != nil {
			fmt.Fprintln(os.Stderr, "ytsniff: socket:", err)
			os.Exit(1)
		}
		ll := &syscall.SockaddrLinklayer{Protocol: htons(ethPAll), Ifindex: ifc.Index}
		if err := syscall.Bind(fd, ll); err != nil {
			fmt.Fprintln(os.Stderr, "ytsniff: bind", name, err)
			syscall.Close(fd)
			continue
		}
		tv := syscall.Timeval{Sec: 0, Usec: 200000}
		_ = syscall.SetsockoptTimeval(fd, syscall.SOL_SOCKET, syscall.SO_RCVTIMEO, &tv)
		// тип канального уровня: 65534 (ARPHRD_NONE) — tun без заголовка; остальное — Ethernet-кадр
		raw := false
		if t, err := os.ReadFile("/sys/class/net/" + name + "/type"); err == nil && strings.TrimSpace(string(t)) == "65534" {
			raw = true
		}
		socks = append(socks, sock{fd, name, raw})
	}
	if len(socks) == 0 {
		fmt.Fprintln(os.Stderr, "ytsniff: нет ни одного интерфейса из списка:", *ifs)
		os.Exit(1)
	}
	names := []string{}
	for _, s := range socks {
		names = append(names, s.name)
	}
	fmt.Fprintf(os.Stderr, "ytsniff: слушаю %s, %d с\n", strings.Join(names, ","), *dur)

	stats := map[string]*stat{}
	flows := map[flowKey]*flowBuf{}
	type quicKey struct {
		flow flowKey
		cid  string
	}
	type quicFlight struct {
		hello *quicHello
		seen  time.Time
	}
	qflows := map[quicKey]*quicFlight{}
	done := make(chan struct{})
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGINT, syscall.SIGTERM)
	go func() {
		select {
		case <-time.After(time.Duration(*dur) * time.Second):
		case <-sig:
		}
		close(done)
	}()

	type pkt struct {
		b   []byte
		raw bool
	}
	ch := make(chan pkt, 4096)
	for _, s := range socks {
		go func(fd int, raw bool) {
			buf := make([]byte, 65536)
			for {
				select {
				case <-done:
					return
				default:
				}
				n, from, err := syscall.Recvfrom(fd, buf, 0)
				if err != nil || n <= 0 {
					continue
				}
				// исходящие копии (PACKET_OUTGOING=4) пропускаем: нужен только трафик от устройств
				if ll, ok := from.(*syscall.SockaddrLinklayer); ok && ll.Pkttype == 4 {
					continue
				}
				c := make([]byte, n)
				copy(c, buf[:n])
				select {
				case ch <- pkt{c, raw}:
				default:
				}
			}
		}(s.fd, s.raw)
	}

	record := func(host, ip string, quic bool) {
		if host == "" || (*filt != "" && host != *filt && !strings.HasSuffix(host, "."+*filt)) {
			return
		}
		for _, c := range host {
			if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '.') {
				return
			}
		}
		st := stats[host]
		if st == nil {
			st = &stat{ips: map[string]int{}}
			stats[host] = st
		}
		st.n++
		if quic {
			st.quic++
		} else {
			st.tcp++
		}
		st.ips[ip]++
	}

	recordQUIC := func(k flowKey, dstIP net.IP, datagram []byte) {
		if len(datagram) < 8 || binary.BigEndian.Uint16(datagram[2:]) != 443 {
			return
		}
		length := int(binary.BigEndian.Uint16(datagram[4:]))
		if length < 8 || length > len(datagram) {
			return
		}
		k.sport, k.dport = binary.BigEndian.Uint16(datagram), 443
		cid, frames := openInitial(datagram[8:length])
		if frames == nil {
			return
		}
		key := quicKey{k, cid}
		flight := qflows[key]
		if flight == nil {
			if len(qflows) >= 96 {
				return
			}
			flight = &quicFlight{hello: &quicHello{}}
			qflows[key] = flight
		}
		flight.seen = time.Now()
		if flight.hello != nil {
			if host, complete := flight.hello.add(frames); complete {
				record(host, dstIP.String(), true)
				flight.hello = nil
			}
		}
	}

	handle := func(b []byte, l3 int) {
		// l3: смещение IP-заголовка (14 для Ethernet, 18 для VLAN, 0 для tun)
		if len(b) < l3+20 {
			return
		}
		var k flowKey
		var payload []byte
		var dstIP net.IP
		var seq uint32
		ver := b[l3] >> 4
		switch ver {
		case 4:
			ihl := int(b[l3]&0x0f) * 4
			if ihl < 20 || l3+ihl > len(b) || binary.BigEndian.Uint16(b[l3+6:])&0x3fff != 0 {
				return
			}
			if b[l3+9] == 17 {
				end := l3 + int(binary.BigEndian.Uint16(b[l3+2:]))
				if end >= l3+ihl && end <= len(b) {
					copy(k.src[:4], b[l3+12:l3+16])
					copy(k.dst[:4], b[l3+16:l3+20])
					recordQUIC(k, net.IP(b[l3+16:l3+20]), b[l3+ihl:end])
				}
				return
			}
			if b[l3+9] != 6 || len(b) < l3+ihl+20 {
				return
			}
			tot := int(binary.BigEndian.Uint16(b[l3+2:]))
			end := l3 + tot
			if end > len(b) || tot == 0 {
				end = len(b)
			}
			t := l3 + ihl
			copy(k.src[:4], b[l3+12:l3+16])
			copy(k.dst[:4], b[l3+16:l3+20])
			dstIP = net.IP(append([]byte(nil), b[l3+16:l3+20]...))
			k.sport = binary.BigEndian.Uint16(b[t:])
			k.dport = binary.BigEndian.Uint16(b[t+2:])
			seq = binary.BigEndian.Uint32(b[t+4:])
			doff := int(b[t+12]>>4) * 4
			if t+doff > end {
				return
			}
			payload = b[t+doff : end]
		case 6:
			if len(b) >= l3+40 && b[l3+6] == 17 {
				end := l3 + 40 + int(binary.BigEndian.Uint16(b[l3+4:]))
				if end <= len(b) {
					copy(k.src[:], b[l3+8:l3+24])
					copy(k.dst[:], b[l3+24:l3+40])
					recordQUIC(k, net.IP(b[l3+24:l3+40]), b[l3+40:end])
				}
				return
			}
			if len(b) < l3+40 || b[l3+6] != 6 {
				return
			}
			plen := int(binary.BigEndian.Uint16(b[l3+4:]))
			end := l3 + 40 + plen
			if end > len(b) {
				end = len(b)
			}
			t := l3 + 40
			if len(b) < t+20 {
				return
			}
			copy(k.src[:], b[l3+8:l3+24])
			copy(k.dst[:], b[l3+24:l3+40])
			dstIP = net.IP(append([]byte(nil), b[l3+24:l3+40]...))
			k.sport = binary.BigEndian.Uint16(b[t:])
			k.dport = binary.BigEndian.Uint16(b[t+2:])
			seq = binary.BigEndian.Uint32(b[t+4:])
			doff := int(b[t+12]>>4) * 4
			if t+doff > end {
				return
			}
			payload = b[t+doff : end]
		default:
			return
		}
		if k.dport != 443 || len(payload) == 0 {
			return
		}
		fb := flows[k]
		if fb == nil {
			if payload[0] != 0x16 {
				return
			}
			fb = &flowBuf{dst: dstIP.String(), next: seq}
			flows[k] = fb
		}
		fb.seen = time.Now()
		if seq != fb.next {
			return // повтор, дубль или сегмент не по порядку
		}
		fb.next = seq + uint32(len(payload))
		if len(fb.data) < 16384 {
			fb.data = append(fb.data, payload...)
		}
		sni, complete, isCH := parseSNI(fb.data)
		if !isCH || complete {
			if sni != "" {
				record(sni, fb.dst, false)
			}
			// поток разобран (или не TLS) — больше не копим, но помним ключ до чистки,
			// чтобы повторы сегментов не считались новым соединением
			fb.data = []byte{0xff}
		}
	}

	ticker := time.NewTicker(5 * time.Second)
loop:
	for {
		select {
		case <-done:
			break loop
		case <-ticker.C:
			now := time.Now()
			for k, f := range qflows {
				if now.Sub(f.seen) > 15*time.Second {
					delete(qflows, k)
				}
			}
			for k, f := range flows {
				if now.Sub(f.seen) > 30*time.Second {
					delete(flows, k)
				}
			}
		case p := <-ch:
			b := p.b
			if len(b) < 1 {
				continue
			}
			// tun-интерфейсы (tailscale0) отдают голый IP; Ethernet — с заголовком 14 байт
			if p.raw {
				handle(b, 0)
				continue
			}
			if len(b) < 14 {
				continue
			}
			et := binary.BigEndian.Uint16(b[12:])
			off := 14
			if et == 0x8100 && len(b) >= 18 {
				et = binary.BigEndian.Uint16(b[16:])
				off = 18
			}
			if et == 0x0800 || et == 0x86dd {
				handle(b, off)
			}
		}
	}
	for _, s := range socks {
		syscall.Close(s.fd)
	}

	type row struct {
		host string
		st   *stat
	}
	var rows []row
	for h, s := range stats {
		rows = append(rows, row{h, s})
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].st.n != rows[j].st.n {
			return rows[i].st.n > rows[j].st.n
		}
		return rows[i].host < rows[j].host
	})
	for _, r := range rows {
		var ips []string
		for ip := range r.st.ips {
			ips = append(ips, ip)
		}
		sort.Strings(ips)
		fmt.Printf("%d\t%s\t%s\t%d\t%d\n", r.st.n, r.host, strings.Join(ips, ","), r.st.tcp, r.st.quic)
	}
}
