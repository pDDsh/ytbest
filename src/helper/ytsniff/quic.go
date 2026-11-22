package ytsniff

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"io"

	"golang.org/x/crypto/hkdf"
)

const maxClientHello = 16384

type quicVersion struct {
	packetType byte
	salt       []byte
	label      string
}

var quicVersions = map[uint32]quicVersion{
	1:          {0, decodeSalt("38762cf7f55934b34d179ae6a4c80cadccbb7f0a"), "quic "},   // RFC 9001
	0x6b3343cf: {1, decodeSalt("0dede3def700a6db819381be6e269dcbf9bd2ed9"), "quicv2 "}, // RFC 9369
}

func decodeSalt(s string) []byte {
	b, _ := hex.DecodeString(s)
	return b
}

func quicVarint(b []byte) (uint64, int) {
	if len(b) == 0 {
		return 0, 0
	}
	n := 1 << (b[0] >> 6)
	if len(b) < n {
		return 0, 0
	}
	v := uint64(b[0] & 63)
	for _, x := range b[1:n] {
		v = v<<8 | uint64(x)
	}
	return v, n
}

func expandQUIC(secret []byte, label string, n int) []byte {
	label = "tls13 " + label
	info := append([]byte{0, byte(n), byte(len(label))}, label...)
	info = append(info, 0)
	out := make([]byte, n)
	_, _ = io.ReadFull(hkdf.Expand(sha256.New, secret, info), out)
	return out
}

// openInitial authenticates only the client Initial, using the public Initial
// keys. It cannot read application data or an encrypted inner ClientHello.
func openInitial(b []byte) (string, []byte) {
	if len(b) < 1200 || b[0]&0xc0 != 0xc0 {
		return "", nil
	}
	v, ok := quicVersions[binary.BigEndian.Uint32(b[1:5])]
	if !ok || (b[0]>>4)&3 != v.packetType {
		return "", nil
	}
	d := int(b[5])
	if d == 0 || d > 20 {
		return "", nil
	}
	cid := b[6 : 6+d]
	s := int(b[6+d])
	if s > 20 {
		return "", nil
	}
	off := 7 + d + s
	token, n := quicVarint(b[off:])
	if n == 0 || token > uint64(len(b)-off-n) {
		return "", nil
	}
	off += n + int(token)
	length, n := quicVarint(b[off:])
	off += n
	if n == 0 || length < 20 || length > uint64(len(b)-off) {
		return "", nil
	}
	end := off + int(length)
	secret := expandQUIC(hkdf.Extract(sha256.New, cid, v.salt), "client in", 32)
	hp, _ := aes.NewCipher(expandQUIC(secret, v.label+"hp", 16))
	var mask [16]byte
	hp.Encrypt(mask[:], b[off+4:off+20])
	first := b[0] ^ (mask[0] & 0x0f)
	if first&0x0c != 0 {
		return "", nil
	}
	pnLen := int(first&3) + 1
	header := append([]byte(nil), b[:off+pnLen]...)
	header[0] = first
	iv := expandQUIC(secret, v.label+"iv", 12)
	for i := 0; i < pnLen; i++ {
		header[off+i] ^= mask[1+i]
		iv[len(iv)-pnLen+i] ^= header[off+i]
	}
	key, _ := aes.NewCipher(expandQUIC(secret, v.label+"key", 16))
	aead, _ := cipher.NewGCM(key)
	plaintext, err := aead.Open(nil, iv, b[off+pnLen:end], header)
	if err != nil {
		return "", nil
	}
	return string(cid), plaintext
}

type quicHello struct {
	data, seen []byte
	size       int
}

// add collects CRYPTO frames by offset, including frames in different datagrams.
func (h *quicHello) add(frames []byte) (string, bool) {
	take := func() (uint64, bool) {
		v, n := quicVarint(frames)
		frames = frames[n:]
		return v, n != 0
	}
	for len(frames) > 0 {
		frame, valid := take()
		if !valid {
			break
		}
		switch frame {
		case 0, 1: // Padding, Ping
		case 2, 3: // ACK, ACK with ECN
			take()
			take()
			ranges, ok := take()
			if !ok || ranges > 256 {
				return "", false
			}
			fields := 1 + 2*ranges
			if frame == 3 {
				fields += 3
			}
			for i := uint64(0); i < fields; i++ {
				if _, ok := take(); !ok {
					return "", false
				}
			}
		case 6: // CRYPTO
			off, ok := take()
			n, valid := take()
			if !ok || !valid || off > maxClientHello || n > uint64(len(frames)) || off+n > maxClientHello {
				return "", false
			}
			if h.data == nil {
				h.data, h.seen = make([]byte, maxClientHello), make([]byte, maxClientHello)
			}
			for i, b := range frames[:n] {
				h.data[int(off)+i], h.seen[int(off)+i] = b, 1
			}
			for h.size < len(h.seen) && h.seen[h.size] != 0 {
				h.size++
			}
			frames = frames[n:]
		default:
			frames = nil
		}
	}
	if h.size < 4 {
		return "", false
	}
	if h.data[0] != 1 {
		return "", true
	}
	n := 4 + int(h.data[1])<<16 + int(h.data[2])<<8 + int(h.data[3])
	if n > maxClientHello {
		return "", true
	}
	if h.size < n {
		return "", false
	}
	// Reuse the TCP ClientHello parser by prefixing a synthetic TLS record header.
	record := append([]byte{22, 3, 3, byte(n >> 8), byte(n)}, h.data[:n]...)
	host, _, _ := parseSNI(record)
	return host, true
}
