package ytsniff

import (
	"encoding/binary"
	"strings"
)

func parseSNI(b []byte) (string, bool, bool) {
	// returns sni, complete(enough data), isClientHello
	if len(b) < 5 || b[0] != 0x16 || b[1] != 0x03 {
		return "", true, false
	}
	recLen := int(binary.BigEndian.Uint16(b[3:5]))
	if len(b) < 5+4 {
		return "", false, true
	}
	if b[5] != 0x01 { // handshake type ClientHello
		return "", true, false
	}
	hsLen := int(b[6])<<16 | int(b[7])<<8 | int(b[8])
	need := 5 + 4 + hsLen
	if need > 5+recLen {
		// ClientHello больше одной TLS-записи — редкость; разбираем то, что есть
		need = 5 + recLen
	}
	if len(b) < need {
		return "", false, true
	}
	p := b[9:need]
	if len(p) < 2+32+1 {
		return "", true, true
	}
	i := 2 + 32
	sidLen := int(p[i])
	i += 1 + sidLen
	if i+2 > len(p) {
		return "", true, true
	}
	csLen := int(binary.BigEndian.Uint16(p[i:]))
	i += 2 + csLen
	if i+1 > len(p) {
		return "", true, true
	}
	cmLen := int(p[i])
	i += 1 + cmLen
	if i+2 > len(p) {
		return "", true, true
	}
	extEnd := i + 2 + int(binary.BigEndian.Uint16(p[i:]))
	i += 2
	if extEnd > len(p) {
		extEnd = len(p)
	}
	for i+4 <= extEnd {
		et := binary.BigEndian.Uint16(p[i:])
		el := int(binary.BigEndian.Uint16(p[i+2:]))
		i += 4
		if i+el > extEnd {
			break
		}
		if et == 0 && el >= 5 {
			q := p[i : i+el]
			// server_name_list: len(2) type(1) len(2) name
			if q[2] == 0 {
				nl := int(binary.BigEndian.Uint16(q[3:5]))
				if 5+nl <= len(q) {
					return strings.ToLower(string(q[5 : 5+nl])), true, true
				}
			}
		}
		i += el
	}
	return "", true, true
}
