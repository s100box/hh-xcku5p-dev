# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Ethernet, ARP, IPv4, ICMP, UDP and DHCP packets: build and parse.

Pure functions on bytes, no I/O. Frames are without preamble and FCS: the
MAC adds both on transmit, and on receive the FCS stays in the RX window but
the reported length excludes it, so the host never reads it.
"""

from __future__ import annotations

import struct

ETH_IPV4, ETH_ARP = 0x0800, 0x0806
PROTO_ICMP, PROTO_UDP = 1, 17
BROADCAST = b"\xff" * 6
ZERO_IP = b"\x00" * 4
BCAST_IP = b"\xff" * 4


# ---- addresses ---------------------------------------------------------------------
def mac_bytes(text: str) -> bytes:
    parts = text.replace("-", ":").split(":")
    if len(parts) != 6:
        raise ValueError(f"bad MAC {text!r}")
    return bytes(int(p, 16) for p in parts)


def mac_str(b: bytes) -> str:
    return ":".join(f"{x:02x}" for x in b)


def ip_bytes(text: str) -> bytes:
    parts = text.split(".")
    if len(parts) != 4 or not all(p.isdigit() and int(p) < 256 for p in parts):
        raise ValueError(f"bad IPv4 address {text!r}")
    return bytes(int(p) for p in parts)


def ip_str(b: bytes) -> str:
    return ".".join(str(x) for x in b)


def same_subnet(a: bytes, b: bytes, mask: bytes) -> bool:
    return all((x & m) == (y & m) for x, y, m in zip(a, b, mask))


# ---- checksum ----------------------------------------------------------------------
def checksum(data: bytes) -> int:
    """RFC 1071 Internet checksum: ones' complement of the ones' complement
    sum of 16-bit big-endian words (odd length padded with a zero byte).
    Over data that includes a correct checksum it returns 0."""
    if len(data) % 2:
        data += b"\x00"
    s = sum(struct.unpack(f"!{len(data) // 2}H", data))
    while s >> 16:
        s = (s & 0xFFFF) + (s >> 16)
    return ~s & 0xFFFF


def pseudo_header(src: bytes, dst: bytes, proto: int, length: int) -> bytes:
    return src + dst + struct.pack("!BBH", 0, proto, length)


# ---- Ethernet ----------------------------------------------------------------------
def eth_frame(dst: bytes, src: bytes, ethertype: int, payload: bytes) -> bytes:
    return dst + src + struct.pack("!H", ethertype) + payload


def parse_eth(frame: bytes):
    if len(frame) < 14:
        return None
    return frame[0:6], frame[6:12], struct.unpack("!H", frame[12:14])[0], frame[14:]


# ---- ARP ---------------------------------------------------------------------------
ARP_REQUEST, ARP_REPLY = 1, 2


def arp_packet(op: int, sha: bytes, spa: bytes, tha: bytes, tpa: bytes) -> bytes:
    return struct.pack("!HHBBH", 1, ETH_IPV4, 6, 4, op) + sha + spa + tha + tpa


def parse_arp(p: bytes) -> dict | None:
    if len(p) < 28:
        return None
    htype, ptype, hlen, plen, op = struct.unpack("!HHBBH", p[:8])
    if (htype, ptype, hlen, plen) != (1, ETH_IPV4, 6, 4):
        return None
    return {"op": op, "sha": p[8:14], "spa": p[14:18], "tha": p[18:24], "tpa": p[24:28]}


# ---- IPv4 --------------------------------------------------------------------------
def ipv4_packet(src: bytes, dst: bytes, proto: int, payload: bytes, ident: int = 0, ttl: int = 64) -> bytes:
    hdr = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(payload), ident & 0xFFFF, 0x4000, ttl,
                      proto, 0, src, dst)
    csum = checksum(hdr)
    return hdr[:10] + struct.pack("!H", csum) + hdr[12:] + payload


def parse_ipv4(p: bytes) -> dict | None:
    """Header fields and the payload trimmed to Total Length (a short frame
    arrives padded to 60 bytes). None if malformed or the checksum fails."""
    if len(p) < 20 or p[0] >> 4 != 4:
        return None
    ihl = (p[0] & 0xF) * 4
    total = struct.unpack("!H", p[2:4])[0]
    if ihl < 20 or total < ihl or len(p) < total or checksum(p[:ihl]) != 0:
        return None
    return {"src": p[12:16], "dst": p[16:20], "proto": p[9], "ttl": p[8],
            "ident": struct.unpack("!H", p[4:6])[0], "payload": p[ihl:total]}


# ---- ICMP --------------------------------------------------------------------------
ICMP_ECHO_REPLY, ICMP_ECHO_REQUEST = 0, 8


def icmp_echo(typ: int, ident: int, seq: int, data: bytes) -> bytes:
    body = struct.pack("!BBHHH", typ, 0, 0, ident, seq) + data
    return body[:2] + struct.pack("!H", checksum(body)) + body[4:]


def parse_icmp(p: bytes) -> dict | None:
    if len(p) < 8 or checksum(p) != 0:
        return None
    typ, code, _, ident, seq = struct.unpack("!BBHHH", p[:8])
    return {"type": typ, "code": code, "id": ident, "seq": seq, "data": p[8:]}


# ---- UDP ---------------------------------------------------------------------------
def udp_packet(src_ip: bytes, dst_ip: bytes, sport: int, dport: int, payload: bytes) -> bytes:
    length = 8 + len(payload)
    hdr = struct.pack("!HHHH", sport, dport, length, 0)
    csum = checksum(pseudo_header(src_ip, dst_ip, PROTO_UDP, length) + hdr + payload)
    return struct.pack("!HHHH", sport, dport, length, csum or 0xFFFF) + payload


def parse_udp(src_ip: bytes, dst_ip: bytes, p: bytes) -> dict | None:
    if len(p) < 8:
        return None
    sport, dport, length, csum = struct.unpack("!HHHH", p[:8])
    if length < 8 or length > len(p):
        return None
    seg = p[:length]
    if csum and checksum(pseudo_header(src_ip, dst_ip, PROTO_UDP, length) + seg) != 0:
        return None
    return {"sport": sport, "dport": dport, "payload": seg[8:]}


# ---- whole frames ------------------------------------------------------------------
def udp_frame(dst_mac, src_mac, src_ip, dst_ip, sport, dport, payload, ident=0) -> bytes:
    return eth_frame(dst_mac, src_mac, ETH_IPV4,
                     ipv4_packet(src_ip, dst_ip, PROTO_UDP, udp_packet(src_ip, dst_ip, sport, dport, payload),
                                 ident))


def icmp_frame(dst_mac, src_mac, src_ip, dst_ip, typ, ident, seq, data, ip_ident=0) -> bytes:
    return eth_frame(dst_mac, src_mac, ETH_IPV4,
                     ipv4_packet(src_ip, dst_ip, PROTO_ICMP, icmp_echo(typ, ident, seq, data), ip_ident))


def arp_frame(op, sha, spa, tha, tpa, dst_mac=None) -> bytes:
    dst = dst_mac if dst_mac is not None else (BROADCAST if op == ARP_REQUEST else tha)
    return eth_frame(dst, sha, ETH_ARP, arp_packet(op, sha, spa, tha, tpa))


# ---- DHCP (RFC 2131 / 2132) --------------------------------------------------------
DHCP_MAGIC = b"\x63\x82\x53\x63"
DISCOVER, OFFER, REQUEST, DECLINE, ACK, NAK, RELEASE, INFORM = range(1, 9)
DHCP_NAMES = {1: "DISCOVER", 2: "OFFER", 3: "REQUEST", 4: "DECLINE", 5: "ACK", 6: "NAK",
              7: "RELEASE", 8: "INFORM"}
OPT_MASK, OPT_ROUTER, OPT_DNS, OPT_HOSTNAME, OPT_DOMAIN = 1, 3, 6, 12, 15
OPT_REQ_IP, OPT_LEASE, OPT_MSGTYPE, OPT_SERVER, OPT_PARAMS = 50, 51, 53, 54, 55
OPT_RENEW, OPT_REBIND, OPT_CLIENT_ID, OPT_END, OPT_PAD = 58, 59, 61, 255, 0
CLIENT_PORT, SERVER_PORT = 68, 67


def dhcp_message(op: int, xid: int, mac: bytes, options: list[tuple[int, bytes]], ciaddr=ZERO_IP,
                 yiaddr=ZERO_IP, siaddr=ZERO_IP, broadcast: bool = True) -> bytes:
    fixed = struct.pack("!BBBBIHH4s4s4s4s16s64s128s", op, 1, 6, 0, xid, 0, 0x8000 if broadcast else 0,
                        ciaddr, yiaddr, siaddr, ZERO_IP, mac, b"", b"")
    opts = b"".join(bytes([code, len(val)]) + val for code, val in options) + bytes([OPT_END])
    msg = fixed + DHCP_MAGIC + opts
    return msg + b"\x00" * max(0, 300 - len(msg))       # BOOTP minimum; some relays insist


def dhcp_client(msgtype: int, xid: int, mac: bytes, requested: bytes | None = None,
                server: bytes | None = None, ciaddr: bytes = ZERO_IP, hostname: bytes = b"ku5p") -> bytes:
    opts = [(OPT_MSGTYPE, bytes([msgtype])), (OPT_CLIENT_ID, b"\x01" + mac)]
    if requested:
        opts.append((OPT_REQ_IP, requested))
    if server:
        opts.append((OPT_SERVER, server))
    if msgtype in (DISCOVER, REQUEST):
        opts.append((OPT_HOSTNAME, hostname))
        opts.append((OPT_PARAMS, bytes([OPT_MASK, OPT_ROUTER, OPT_DNS, OPT_DOMAIN, OPT_LEASE,
                                        OPT_SERVER, OPT_RENEW, OPT_REBIND])))
    return dhcp_message(1, xid, mac, opts, ciaddr=ciaddr, broadcast=msgtype != RELEASE)


def parse_dhcp(p: bytes) -> dict | None:
    if len(p) < 240 or p[236:240] != DHCP_MAGIC:
        return None
    op, _htype, hlen, _hops, xid, _secs, flags = struct.unpack("!BBBBIHH", p[:12])
    d = {"op": op, "xid": xid, "flags": flags, "ciaddr": p[12:16], "yiaddr": p[16:20],
         "siaddr": p[20:24], "chaddr": p[28:28 + hlen], "options": {}}
    i = 240
    while i < len(p):
        code = p[i]
        if code == OPT_PAD:
            i += 1
            continue
        if code == OPT_END or i + 1 >= len(p):
            break
        n = p[i + 1]
        d["options"][code] = p[i + 2:i + 2 + n]
        i += 2 + n
    mt = d["options"].get(OPT_MSGTYPE)
    d["type"] = mt[0] if mt else None
    return d


def describe_lease(d: dict) -> list[str]:
    o = d["options"]

    def ips(v):
        return ", ".join(ip_str(v[i:i + 4]) for i in range(0, len(v) - 3, 4))
    out = [f"address      {ip_str(d['yiaddr'])}"]
    if OPT_MASK in o:
        out.append(f"netmask      {ip_str(o[OPT_MASK])}")
    if OPT_ROUTER in o:
        out.append(f"router       {ips(o[OPT_ROUTER])}")
    if OPT_DNS in o:
        out.append(f"DNS          {ips(o[OPT_DNS])}")
    if OPT_DOMAIN in o:
        out.append(f"domain       {o[OPT_DOMAIN].decode('ascii', 'replace')}")
    if OPT_SERVER in o:
        out.append(f"DHCP server  {ip_str(o[OPT_SERVER])}")
    if OPT_LEASE in o:
        secs = struct.unpack("!I", o[OPT_LEASE])[0]
        out.append(f"lease        {secs} s ({secs / 3600:.1f} h)")
    return out
