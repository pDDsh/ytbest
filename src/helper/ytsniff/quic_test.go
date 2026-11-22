package ytsniff

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"testing"

	"golang.org/x/crypto/hkdf"
)

func clientHello(host string) []byte {
	p := make([]byte, 34)
	p[0], p[1] = 3, 3
	p = append(p, 0, 0, 2, 0x13, 0x01, 1, 0) // Session ID, cipher suites, compression.
	ext := append([]byte{0, 0, 0, byte(5 + len(host)), 0, byte(3 + len(host)), 0, 0, byte(len(host))}, host...)
	p = append(p, 0, byte(len(ext)))
	p = append(p, ext...)
	return append([]byte{1, 0, 0, byte(len(p))}, p...)
}

func appendVarint(b []byte, value int) []byte {
	if value < 64 {
		return append(b, byte(value))
	}
	return append(b, byte(value>>8)|0x40, byte(value))
}

func cryptoFrame(offset int, data []byte) []byte {
	b := appendVarint([]byte{6}, offset)
	b = appendVarint(b, len(data))
	return append(b, data...)
}

func syntheticInitial(version uint32, pn byte, frames []byte) []byte {
	v := quicVersions[version]
	header := []byte{0xc0 | v.packetType<<4, 0, 0, 0, 0, 8, 1, 2, 3, 4, 5, 6, 7, 8, 0, 0}
	binary.BigEndian.PutUint32(header[1:5], version)
	secret := expandQUIC(hkdf.Extract(sha256.New, header[6:14], v.salt), "client in", 32)
	iv := expandQUIC(secret, v.label+"iv", 12)
	iv[11] ^= pn
	key, _ := aes.NewCipher(expandQUIC(secret, v.label+"key", 16))
	aead, _ := cipher.NewGCM(key)
	plain := append(append([]byte(nil), frames...), make([]byte, 1200-len(header)-2-1-aead.Overhead()-len(frames))...)
	header = appendVarint(header, 1+len(plain)+aead.Overhead())
	off := len(header)
	header = append(header, pn)
	packet := append(append([]byte(nil), header...), aead.Seal(nil, iv, plain, header)...)
	hp, _ := aes.NewCipher(expandQUIC(secret, v.label+"hp", 16))
	var mask [16]byte
	hp.Encrypt(mask[:], packet[off+4:off+20])
	packet[0] ^= mask[0] & 0x0f
	packet[off] ^= mask[1]
	return packet
}

func TestRFC9001InitialKey(t *testing.T) {
	v := quicVersions[1]
	cid, _ := hex.DecodeString("8394c8f03e515708")
	secret := expandQUIC(hkdf.Extract(sha256.New, cid, v.salt), "client in", 32)
	if got := hex.EncodeToString(expandQUIC(secret, v.label+"key", 16)); got != "1f369613dd76d5467730efcbe3b1a22d" {
		t.Fatalf("RFC 9001 Appendix A key: %s", got)
	}
}

func TestQUICInitialVersionsAndFragmentation(t *testing.T) {
	const host = "rr1---sn-example.googlevideo.com"
	hello := clientHello(host)
	for _, version := range []uint32{1, 0x6b3343cf} {
		var flight quicHello
		_, tail := openInitial(syntheticInitial(version, 2, cryptoFrame(19, hello[19:])))
		if got, done := flight.add(tail); done || got != "" {
			t.Fatalf("version %x counted an incomplete ClientHello", version)
		}
		_, head := openInitial(syntheticInitial(version, 1, cryptoFrame(0, hello[:19])))
		if got, done := flight.add(head); !done || got != host {
			t.Fatalf("version %x returned %q, %t", version, got, done)
		}
	}
}

func TestUnrelatedAndInvalidUDP(t *testing.T) {
	valid := syntheticInitial(1, 0, cryptoFrame(0, clientHello("demo.googlevideo.com")))
	invalidTag := append([]byte(nil), valid...)
	invalidTag[len(invalidTag)-1] ^= 1
	unsupported := append([]byte(nil), valid...)
	unsupported[4] = 0xff
	for _, packet := range [][]byte{nil, make([]byte, 1200), valid[:1199], invalidTag, unsupported} {
		if _, frames := openInitial(packet); frames != nil {
			t.Fatal("accepted invalid UDP as a QUIC Initial")
		}
	}
}
