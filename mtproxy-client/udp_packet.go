package main

import (
	"encoding/binary"
	"net/netip"
)

const (
	udpData       = 0x20
	udpMaxPayload = 1472
)

type udpTuple struct{ src, dst netip.AddrPort }

func internetSum(b []byte) uint32 {
	var s uint32
	for len(b) >= 2 {
		s += uint32(binary.BigEndian.Uint16(b))
		b = b[2:]
	}
	if len(b) > 0 {
		s += uint32(b[0]) << 8
	}
	return s
}

func internetSumAddr(a netip.Addr) uint32 {
	if a.Is4() {
		v4 := a.As4()
		return internetSum(v4[:])
	}
	v6 := a.As16()
	return internetSum(v6[:])
}

func putAddr(dst []byte, a netip.Addr) {
	if a.Is4() {
		v4 := a.As4()
		copy(dst, v4[:])
		return
	}
	v6 := a.As16()
	copy(dst, v6[:])
}

func foldSum(s uint32) uint16 {
	for s>>16 != 0 {
		s = (s & 65535) + (s >> 16)
	}
	return ^uint16(s)
}

func udpChecksum(src, dst netip.Addr, u []byte) uint16 {
	s := internetSumAddr(src) + internetSumAddr(dst) + uint32(len(u)) + 17
	return foldSum(s + internetSum(u))
}

// No fragments or extension headers: selected voice datagrams must fit the
// 1500-byte TUN MTU. Reject inconsistent lengths and corrupt packets.
func parseUDPPacket(b []byte) (udpTuple, []byte, bool) {
	var src, dst netip.Addr
	off := 0
	if len(b) < 20 {
		return udpTuple{}, nil, false
	}
	switch b[0] >> 4 {
	case 4:
		off = int(b[0]&15) * 4
		if off < 20 || len(b) < off+8 || int(binary.BigEndian.Uint16(b[2:4])) != len(b) || b[9] != 17 || binary.BigEndian.Uint16(b[6:8])&0x3fff != 0 || foldSum(internetSum(b[:off])) != 0 {
			return udpTuple{}, nil, false
		}
		src, _ = netip.AddrFromSlice(b[12:16])
		dst, _ = netip.AddrFromSlice(b[16:20])
	case 6:
		off = 40
		if len(b) < 48 || len(b) > 1500 || b[6] != 17 || int(binary.BigEndian.Uint16(b[4:6]))+40 != len(b) {
			return udpTuple{}, nil, false
		}
		src, _ = netip.AddrFromSlice(b[8:24])
		dst, _ = netip.AddrFromSlice(b[24:40])
	default:
		return udpTuple{}, nil, false
	}
	u := b[off:]
	if len(u) < 8 || len(u) > udpMaxPayload+8 || int(binary.BigEndian.Uint16(u[4:6])) != len(u) {
		return udpTuple{}, nil, false
	}
	if binary.BigEndian.Uint16(u[6:8]) != 0 {
		if udpChecksum(src, dst, u) != 0 {
			return udpTuple{}, nil, false
		}
	} else if src.Is6() {
		return udpTuple{}, nil, false
	}
	sp, dp := binary.BigEndian.Uint16(u), binary.BigEndian.Uint16(u[2:])
	if sp == 0 || dp == 0 || !src.IsGlobalUnicast() || !dst.IsGlobalUnicast() || src.Is4In6() || dst.Is4In6() {
		return udpTuple{}, nil, false
	}
	return udpTuple{netip.AddrPortFrom(src, sp), netip.AddrPortFrom(dst, dp)}, u[8:], true
}

func makeUDPPacket(t udpTuple, data []byte) []byte {
	return makeUDPPacketInto(nil, t, data)
}

// makeUDPPacketInto writes an IPv4/IPv6+UDP packet into dstBuf (if large enough)
// to avoid heap allocations on the TUN receive path.
func makeUDPPacketInto(dstBuf []byte, t udpTuple, data []byte) []byte {
	off := 20
	if t.src.Addr().Is6() {
		off = 40
	}
	total := off + 8 + len(data)
	var b []byte
	if cap(dstBuf) >= total {
		b = dstBuf[:total]
	} else {
		b = make([]byte, total)
	}
	u := b[off:]
	binary.BigEndian.PutUint16(u, t.src.Port())
	binary.BigEndian.PutUint16(u[2:], t.dst.Port())
	binary.BigEndian.PutUint16(u[4:], uint16(len(u)))
	binary.BigEndian.PutUint16(u[6:], 0)
	copy(u[8:], data)
	sum := udpChecksum(t.src.Addr(), t.dst.Addr(), u)
	if sum == 0 {
		sum = 65535
	}
	binary.BigEndian.PutUint16(u[6:], sum)
	if off == 20 {
		clear(b[:20])
		b[0] = 0x45
		b[8] = 64
		b[9] = 17
		binary.BigEndian.PutUint16(b[2:], uint16(total))
		putAddr(b[12:16], t.src.Addr())
		putAddr(b[16:20], t.dst.Addr())
		binary.BigEndian.PutUint16(b[10:], foldSum(internetSum(b[:20])))
	} else {
		clear(b[:40])
		b[0] = 0x60
		b[6] = 17
		b[7] = 64
		binary.BigEndian.PutUint16(b[4:], uint16(len(u)))
		putAddr(b[8:24], t.src.Addr())
		putAddr(b[24:40], t.dst.Addr())
	}
	return b
}

// encodeUDPDatagramFrame serializes a full mux UDP frame in one allocation:
// [stream_id u16 BE][0x20][addr_type][addr][port u16 BE][payload].
func encodeUDPDatagramFrame(id uint16, dst netip.AddrPort, data []byte) []byte {
	n := 4
	typ := byte(addrIPv4)
	if dst.Addr().Is6() {
		n = 16
		typ = addrIPv6
	}
	b := make([]byte, 3+n+3+len(data))
	binary.BigEndian.PutUint16(b[0:2], id)
	b[2] = udpData
	b[3] = typ
	putAddr(b[4:4+n], dst.Addr())
	binary.BigEndian.PutUint16(b[4+n:6+n], dst.Port())
	copy(b[6+n:], data)
	return b
}

func udpEndpoint(a netip.AddrPort) []byte {
	n := 4
	typ := byte(addrIPv4)
	if a.Addr().Is6() {
		n = 16
		typ = addrIPv6
	}
	b := make([]byte, n+3)
	b[0] = typ
	putAddr(b[1:1+n], a.Addr())
	binary.BigEndian.PutUint16(b[1+n:], a.Port())
	return b
}

func readUDPEndpoint(b []byte) (netip.AddrPort, []byte, bool) {
	if len(b) < 1 {
		return netip.AddrPort{}, nil, false
	}
	n := 0
	switch b[0] {
	case addrIPv4:
		n = 4
	case addrIPv6:
		n = 16
	default:
		return netip.AddrPort{}, nil, false
	}
	if len(b) < n+3 || len(b) > n+3+udpMaxPayload || (n == 16 && len(b) > 19+1452) {
		return netip.AddrPort{}, nil, false
	}
	a, ok := netip.AddrFromSlice(b[1 : 1+n])
	p := binary.BigEndian.Uint16(b[1+n:])
	if !ok || p == 0 {
		return netip.AddrPort{}, nil, false
	}
	return netip.AddrPortFrom(a, p), b[n+3:], true
}
