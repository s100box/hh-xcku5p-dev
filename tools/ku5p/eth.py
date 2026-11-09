# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Gigabit Ethernet through the register bridge (ku5p_eth; pl/board/ETH_HOST.md).

Raw frames go in and out one byte per bus word. At 921,600 baud the bridge
moves about 90 KB/s, i.e. ~22,000 frame bytes/s each way, so the receive loop
reads the six emac registers STATUS..RX_LEN_HI in one command, reads only
the first 64 bytes of a frame to classify it, and releases anything it does
not want at once (the ring holds 8 frames).
"""

from __future__ import annotations

import os
import struct
import time

from . import netpkt as np
from . import regs
from .bridge import Bridge
from .report import Result

# emac registers: byte r at ETH + 0x4000 + 4r
R_STATUS, R_COMMAND, R_TX_LEN_LO, R_TX_LEN_HI, R_RX_LEN_LO, R_RX_LEN_HI = 0, 1, 2, 3, 4, 5
R_IRQ_STATUS, R_IRQ_ENABLE, R_MAC, R_BOARD_ID, R_PHY_STATE, R_RX_DEPTH, R_RX_HIGH = 6, 7, 8, 0x15, 0x16, 0x17, 0x18
S_RX_READY, S_TX_BUSY, S_RX_ERR, S_RX_OVF, S_LINK = 1, 2, 4, 8, 16
C_TX_START, C_RX_RELEASE, C_CLEAR, C_PROMISC, C_ALLMULTI = 1, 2, 4, 16, 32
IRQ_TX_DONE = 2
TX_BUF, RX_WIN = 0x0000, 0x0800          # emac byte offsets

# wrapper at ETHW
W_ID, W_CTRL, W_STATUS, W_RXCLK_KHZ, W_STRAP_HOLD, W_CNT_CLEAR = 0x00, 0x04, 0x08, 0x0C, 0x10, 0x14
W_TX_FRAMES, W_RX_BURSTS, W_RX_FRAMES, W_RX_FCS_ERR, W_RX_PHY_ERR = 0x20, 0x24, 0x28, 0x2C, 0x30
WRAPPER_ID = 0x4554_4801
WS_PHYRST_N, WS_PHY_BUSY, WS_STRAP_DRIVE, WS_RXCLK, WS_GIGABIT, WS_LINK, WS_TXCLK_OK, WS_IRQ = (
    1, 2, 4, 8, 16, 32, 64, 128)
DEFAULT_MAC = bytes.fromhex("02 00 00 5c 05 04")
CLASSIFY = 64


def emac(byte_off: int) -> int:
    return regs.ETH + 4 * byte_off


def reg(r: int) -> int:
    return emac(0x1000 + r)


class EthError(IOError):
    pass


class Emac:
    def __init__(self, br: Bridge, mac: bytes = DEFAULT_MAC, filt: int = 0):
        self.br = br
        self.mac = mac
        self.filt = filt                   # PROMISC/ALLMULTI kept here: every COMMAND write rewrites them
        self.rx_bad = 0

    # ---- wrapper -----------------------------------------------------------------
    def wrapper(self) -> dict:
        w = self.br.read(regs.ETHW, 13)
        return {"id": w[0], "ctrl": w[1], "status": w[2], "rxclk_khz": w[3], "strap_hold": w[4],
                "tx_frames": w[8], "rx_bursts": w[9], "rx_frames": w[10], "rx_fcs_err": w[11],
                "rx_phy_err": w[12]}

    def bring_up(self, link_timeout: float = 5.0) -> dict:
        """ETH_HOST.md section 3. Raises EthError without a usable link."""
        ident = self.br.rd(regs.ETHW + W_ID)
        if ident != WRAPPER_ID:
            raise EthError(f"wrapper ID {ident:#010x}, expected {WRAPPER_ID:#010x}")
        deadline = time.monotonic() + link_timeout
        while True:
            w = self.wrapper()
            if not w["status"] & WS_PHY_BUSY and w["status"] & WS_LINK and w["status"] & WS_TXCLK_OK:
                break
            if time.monotonic() > deadline:
                raise EthError(f"no gigabit link (RX_CLK {w['rxclk_khz']} kHz, status {w['status']:#x})")
            time.sleep(0.1)
        self.br.write(reg(R_MAC), list(self.mac))
        self.br.wr(reg(R_COMMAND), self.filt | C_CLEAR)
        self.br.wr(reg(R_IRQ_STATUS), 0xFF)
        return w

    # ---- transmit ----------------------------------------------------------------
    def send(self, frame: bytes, timeout: float = 1.0):
        if not 14 <= len(frame) <= 1522:
            raise ValueError(f"frame length {len(frame)} outside 14..1522")
        deadline = time.monotonic() + timeout
        while self.br.rd(reg(R_STATUS)) & S_TX_BUSY:
            if time.monotonic() > deadline:
                raise EthError("TX_BUSY never cleared")
        self.br.write(emac(TX_BUF), list(frame))
        self.br.write(reg(R_TX_LEN_LO), [len(frame) & 0xFF, len(frame) >> 8])
        self.br.wr(reg(R_IRQ_STATUS), IRQ_TX_DONE)
        self.br.wr(reg(R_COMMAND), self.filt | C_TX_START)
        while not self.br.rd(reg(R_IRQ_STATUS)) & IRQ_TX_DONE:
            if time.monotonic() > deadline:
                raise EthError("TX done never came (no transmit clock?)")

    # ---- receive -----------------------------------------------------------------
    def recv(self, want=None) -> bytes | None:
        """The head frame, or None if the ring is empty or the frame was
        dropped. ``want(first_bytes, length)`` decides from the first 64
        bytes whether to fetch the rest; unwanted frames are released unread."""
        st, _cmd, _tl, _th, ll, lh = self.br.read(reg(R_STATUS), 6)
        if not st & S_RX_READY:
            return None
        n = (ll & 0xFF) | (lh & 0xF) << 8
        if st & S_RX_ERR:
            self.rx_bad += 1
            self.br.wr(reg(R_COMMAND), self.filt | C_RX_RELEASE | C_CLEAR)
            return None
        head = bytes(w & 0xFF for w in self.br.read(emac(RX_WIN), min(n, CLASSIFY)))
        data = head
        if want is None or want(head, n):
            if n > CLASSIFY:
                data += bytes(w & 0xFF for w in self.br.read(emac(RX_WIN + CLASSIFY), n - CLASSIFY))
        else:
            data = None
        self.br.wr(reg(R_COMMAND), self.filt | C_RX_RELEASE)
        return data


class Stack:
    """Just enough IPv4 for DHCP, ARP and ping: answers ARP requests for its
    address (and ICMP echo when ``serve``), and hands other frames to a waiter."""

    def __init__(self, nic: Emac, res: Result, ip: bytes = np.ZERO_IP):
        self.nic = nic
        self.res = res
        self.ip = ip
        self.mask = b"\xff\xff\xff\x00"
        self.gw: bytes | None = None
        self.serve_icmp = False
        self.arp_cache: dict[bytes, bytes] = {}
        self.stats = {"arp_answered": 0, "echo_answered": 0, "frames": 0}
        self.ip_ident = int.from_bytes(os.urandom(2), "big")

    def _next_ident(self) -> int:
        self.ip_ident = (self.ip_ident + 1) & 0xFFFF
        return self.ip_ident

    def _want(self, head: bytes, n: int) -> bool:
        eth = np.parse_eth(head)
        if not eth:
            return False
        dst, _src, typ, _ = eth
        if typ == np.ETH_ARP:
            return True
        if typ != np.ETH_IPV4 or len(head) < 34:
            return False
        proto, ipdst = head[23], head[30:34]
        if proto == np.PROTO_UDP:          # DHCP replies may be broadcast
            return head[36:38] == struct.pack("!H", np.CLIENT_PORT) if len(head) >= 38 else False
        return proto == np.PROTO_ICMP and (ipdst == self.ip or dst == self.nic.mac)

    def _handle(self, frame: bytes):
        """Answer what the stack answers; return the frame if a waiter might want it."""
        _dst, src, typ, payload = np.parse_eth(frame)
        if typ == np.ETH_ARP:
            a = np.parse_arp(payload)
            if not a:
                return None
            self.arp_cache[a["spa"]] = a["sha"]
            if a["op"] == np.ARP_REQUEST and self.ip != np.ZERO_IP and a["tpa"] == self.ip:
                self.nic.send(np.arp_frame(np.ARP_REPLY, self.nic.mac, self.ip, a["sha"], a["spa"]))
                self.stats["arp_answered"] += 1
                self.res.line(f"    ARP: {np.ip_str(a['spa'])} ({np.mac_str(a['sha'])}) asked for "
                              f"{np.ip_str(self.ip)}; answered")
                return None
            return frame
        if typ == np.ETH_IPV4:
            ip = np.parse_ipv4(payload)
            if not ip:
                return None
            if ip["proto"] == np.PROTO_ICMP and self.serve_icmp and ip["dst"] == self.ip:
                ic = np.parse_icmp(ip["payload"])
                if ic and ic["type"] == np.ICMP_ECHO_REQUEST:
                    self.nic.send(np.icmp_frame(src, self.nic.mac, self.ip, ip["src"], np.ICMP_ECHO_REPLY,
                                                ic["id"], ic["seq"], ic["data"], self._next_ident()))
                    self.stats["echo_answered"] += 1
                    self.res.line(f"    ICMP echo from {np.ip_str(ip['src'])} id {ic['id']} seq "
                                  f"{ic['seq']} ({len(ic['data'])} data bytes): replied")
                    return None
            return frame
        return None

    def poll(self, match, timeout: float):
        """Receive until ``match(frame)`` returns non-None or the time runs out."""
        deadline = time.monotonic() + timeout
        while True:
            f = self.nic.recv(self._want)
            if f is not None:
                self.stats["frames"] += 1
                f = self._handle(f)
                if f is not None and match is not None:
                    m = match(f)
                    if m is not None:
                        return m
            elif time.monotonic() > deadline:
                return None

    # ---- DHCP --------------------------------------------------------------------
    def _dhcp_match(self, xid: int, types: tuple[int, ...]):
        def match(frame):
            _d, src, typ, payload = np.parse_eth(frame)
            if typ != np.ETH_IPV4:
                return None
            ip = np.parse_ipv4(payload)
            if not ip or ip["proto"] != np.PROTO_UDP:
                return None
            u = np.parse_udp(ip["src"], ip["dst"], ip["payload"])
            if not u or u["dport"] != np.CLIENT_PORT:
                return None
            d = np.parse_dhcp(u["payload"])
            if d and d["xid"] == xid and d["op"] == 2 and d["type"] in types:
                d["server_mac"] = src
                return d
            return None
        return match

    def _dhcp_send(self, msg: bytes):
        self.nic.send(np.udp_frame(np.BROADCAST, self.nic.mac, np.ZERO_IP, np.BCAST_IP,
                                   np.CLIENT_PORT, np.SERVER_PORT, msg, self._next_ident()))

    def dhcp(self, tries: int = 3, timeout: float = 4.0) -> dict | None:
        """Full DORA. On an ACK the stack takes the address, mask and router."""
        mac = self.nic.mac
        for attempt in range(1, tries + 1):
            xid = int.from_bytes(os.urandom(4), "big")
            self.res.line(f"    DHCPDISCOVER xid {xid:#010x} (try {attempt})")
            self._dhcp_send(np.dhcp_client(np.DISCOVER, xid, mac))
            offer = self.poll(self._dhcp_match(xid, (np.OFFER,)), timeout)
            if not offer:
                continue
            server = offer["options"].get(np.OPT_SERVER, offer["siaddr"])
            self.res.line(f"    DHCPOFFER {np.ip_str(offer['yiaddr'])} from {np.ip_str(server)}")
            self._dhcp_send(np.dhcp_client(np.REQUEST, xid, mac, requested=offer["yiaddr"], server=server))
            ack = self.poll(self._dhcp_match(xid, (np.ACK, np.NAK)), timeout)
            if not ack:
                self.res.line("    no answer to DHCPREQUEST")
                continue
            if ack["type"] == np.NAK:
                self.res.line("    DHCPNAK")
                continue
            self.res.line(f"    DHCPACK {np.ip_str(ack['yiaddr'])}")
            o = ack["options"]
            self.ip = ack["yiaddr"]
            self.mask = o.get(np.OPT_MASK, self.mask)
            self.gw = o[np.OPT_ROUTER][:4] if np.OPT_ROUTER in o else None
            return ack
        return None

    def dhcp_release(self, ack: dict):
        server = ack["options"].get(np.OPT_SERVER, ack["siaddr"])
        msg = np.dhcp_client(np.RELEASE, int.from_bytes(os.urandom(4), "big"), self.nic.mac,
                             server=server, ciaddr=self.ip)
        self.nic.send(np.udp_frame(ack["server_mac"], self.nic.mac, self.ip, server,
                                   np.CLIENT_PORT, np.SERVER_PORT, msg, self._next_ident()))

    # ---- ARP and ping ------------------------------------------------------------
    def arp(self, target: bytes, tries: int = 3, timeout: float = 1.0) -> bytes | None:
        if target in self.arp_cache:
            return self.arp_cache[target]

        def match(frame):
            _d, _s, typ, payload = np.parse_eth(frame)
            a = np.parse_arp(payload) if typ == np.ETH_ARP else None
            return a["sha"] if a and a["op"] == np.ARP_REPLY and a["spa"] == target else None
        for _ in range(tries):
            self.nic.send(np.arp_frame(np.ARP_REQUEST, self.nic.mac, self.ip, b"\x00" * 6, target))
            mac = self.poll(match, timeout)
            if mac:
                self.arp_cache[target] = mac
                return mac
        return None

    def gratuitous_arp(self):
        self.nic.send(np.arp_frame(np.ARP_REQUEST, self.nic.mac, self.ip, b"\x00" * 6, self.ip))

    def ping(self, target: bytes, count: int = 4, timeout: float = 1.0, size: int = 32) -> list[float | None]:
        hop = target if self.gw is None or np.same_subnet(target, self.ip, self.mask) else self.gw
        mac = self.arp(hop)
        if mac is None:
            raise EthError(f"no ARP reply from {np.ip_str(hop)}"
                           + (" (the gateway)" if hop != target else ""))
        self.res.line(f"    {np.ip_str(hop)} is at {np.mac_str(mac)}" + (" (gateway)" if hop != target else ""))
        ident = int.from_bytes(os.urandom(2), "big")
        data = bytes((0x61 + i % 23) for i in range(size))
        rtts: list[float | None] = []
        for seq in range(1, count + 1):
            def match(frame, seq=seq):
                _d, _s, typ, payload = np.parse_eth(frame)
                ip = np.parse_ipv4(payload) if typ == np.ETH_IPV4 else None
                ic = np.parse_icmp(ip["payload"]) if ip and ip["proto"] == np.PROTO_ICMP else None
                if ic and ic["type"] == np.ICMP_ECHO_REPLY and ic["id"] == ident and ic["seq"] == seq \
                        and ip["src"] == target:
                    return ic
                return None
            t0 = time.perf_counter()
            self.nic.send(np.icmp_frame(mac, self.nic.mac, self.ip, target, np.ICMP_ECHO_REQUEST,
                                        ident, seq, data, self._next_ident()))
            got = self.poll(match, timeout)
            rtt = (time.perf_counter() - t0) * 1000 if got else None
            if got and got["data"] != data:
                self.res.line(f"    seq {seq}: reply data differs from what was sent")
                rtt = None
            rtts.append(rtt)
            self.res.line(f"    seq {seq}: " + (f"reply in {rtt:.1f} ms" if rtt is not None else "no reply"))
        return rtts


# ---- subcommands ---------------------------------------------------------------------
def link_report(nic: Emac, res: Result, watch: float = 2.0) -> str:
    """Report the wrapper; return 'up', 'no-link' or 'no-traffic'."""
    w = nic.wrapper()
    st = w["status"]
    res.line(f"  wrapper ID {w['id']:#010x}   CTRL {w['ctrl']:#06x}   STATUS {st:#06x}")
    if w["id"] != WRAPPER_ID:
        res.fail(f"wrapper ID {w['id']:#010x}, expected {WRAPPER_ID:#010x}")
        return "bad"
    phase = ["reset low", "strap hold", "settle", "running"][st >> 8 & 3]
    res.line(f"  PHY: PHYRST_n {st & 1}, busy {st >> 1 & 1}, phase {phase}; RX_CLK {w['rxclk_khz']:,} kHz "
             f"(present {st >> 3 & 1}, gigabit {st >> 4 & 1}); LINK {st >> 5 & 1}; TXCLK_OK {st >> 6 & 1}")
    e = nic.br.read(reg(R_STATUS), 1)[0]
    mac = bytes(v & 0xFF for v in nic.br.read(reg(R_MAC), 6))
    depth, high = nic.br.read(reg(R_RX_DEPTH), 2)
    res.line(f"  emac: STATUS {e & 0xFF:#04x} (link {e >> 4 & 1}, rx ready {e & 1}, overflow {e >> 3 & 1}); "
             f"MAC {np.mac_str(mac)}; RX ring {depth & 0xFF} now, {high & 0xFF} most")
    res.line(f"  counters: TX {w['tx_frames']}  RX bursts {w['rx_bursts']}  RX frames {w['rx_frames']}  "
             f"FCS errors {w['rx_fcs_err']}  PHY errors {w['rx_phy_err']}")
    if st & WS_PHY_BUSY and phase != "running":
        res.line("  PHY reset sequence still running")
    khz = w["rxclk_khz"]
    if not st & WS_LINK:
        speed = {25000: "100 Mb/s", 2500: "10 Mb/s"}.get(round(khz / 100) * 100 if khz else 0)
        if speed:
            res.line(f"  the PHY linked at {speed}: this MAC is gigabit only")
        return "no-link"
    time.sleep(watch)
    b2 = nic.br.rd(regs.ETHW + W_RX_BURSTS)
    moved = (b2 - w["rx_bursts"]) & 0xFFFF_FFFF
    res.line(f"  RX bursts +{moved} in {watch:.0f} s")
    if w["rx_fcs_err"] or w["rx_phy_err"]:
        res.line("  note: receive errors counted since reset/clear")
    return "up" if moved else "no-traffic"


def run_eth_status(br: Bridge, res: Result):
    nic = Emac(br)
    state = link_report(nic, res)
    if state == "no-link":
        res.skip("no gigabit link (RX_CLK not at 125 MHz)")
    elif state == "no-traffic":
        res.skip("LINK reads 1 but no receive bursts: RX_CLK may free-run with no cable")
    res.summary = "gigabit link up, traffic seen" if state == "up" else ""


def _stack(br: Bridge, res: Result, mac: bytes) -> Stack | None:
    nic = Emac(br, mac=mac)
    try:
        w = nic.bring_up()
    except EthError as e:
        res.skip(str(e))
        return None
    res.line(f"  link up (RX_CLK {w['rxclk_khz']:,} kHz), MAC {np.mac_str(mac)}")
    return Stack(nic, res)


def run_eth_dhcp(br: Bridge, res: Result, mac: bytes = DEFAULT_MAC, release: bool = False):
    s = _stack(br, res, mac)
    if s is None:
        return
    ack = s.dhcp()
    if not ack:
        res.fail("no DHCP lease after 3 tries (no server answered, or its replies were lost)")
        return
    res.line("  lease:")
    for ln in np.describe_lease(ack):
        res.line("    " + ln)
    if release:
        s.dhcp_release(ack)
        res.line("  DHCPRELEASE sent")
    res.summary = f"lease {np.ip_str(ack['yiaddr'])}"


def _address(s: Stack, res: Result, ip: str | None, mask: str, gw: str | None) -> bool:
    if ip:
        s.ip, s.mask = np.ip_bytes(ip), np.ip_bytes(mask)
        s.gw = np.ip_bytes(gw) if gw else None
        res.line(f"  static address {ip}/{mask}" + (f" via {gw}" if gw else ""))
        return True
    ack = s.dhcp()
    if not ack:
        res.fail("no DHCP lease")
        return False
    res.line(f"  DHCP address {np.ip_str(s.ip)}/{np.ip_str(s.mask)}"
             + (f" via {np.ip_str(s.gw)}" if s.gw else ""))
    return True


def run_eth_ping(br: Bridge, res: Result, target: str, count: int = 4, ip: str | None = None,
                 mask: str = "255.255.255.0", gw: str | None = None, mac: bytes = DEFAULT_MAC):
    s = _stack(br, res, mac)
    if s is None or not _address(s, res, ip, mask, gw):
        return
    s.gratuitous_arp()
    try:
        rtts = s.ping(np.ip_bytes(target), count)
    except EthError as e:
        res.fail(str(e))
        return
    ok = [r for r in rtts if r is not None]
    res.line(f"  {len(ok)}/{count} replies" + (f", RTT min/avg/max {min(ok):.1f}/{sum(ok) / len(ok):.1f}/"
                                               f"{max(ok):.1f} ms (includes the UART bridge)" if ok else ""))
    res.check(len(ok) > 0, f"no echo reply from {target}")
    res.summary = f"{target}: {len(ok)}/{count} replies"


def run_eth_serve(br: Bridge, res: Result, ip: str | None = None, mask: str = "255.255.255.0",
                  gw: str | None = None, seconds: float = 60.0, mac: bytes = DEFAULT_MAC):
    s = _stack(br, res, mac)
    if s is None or not _address(s, res, ip, mask, gw):
        return
    s.serve_icmp = True
    s.gratuitous_arp()
    res.line(f"  answering ARP and ping for {np.ip_str(s.ip)} for {seconds:.0f} s "
             f"(try: ping {np.ip_str(s.ip)})")
    s.poll(None, seconds)
    res.line(f"  answered {s.stats['arp_answered']} ARP request(s) and {s.stats['echo_answered']} echo request(s); "
             f"{s.stats['frames']} frames examined; {s.nic.rx_bad} bad frames dropped")
    if not s.stats["echo_answered"]:
        res.skip(f"nobody pinged {np.ip_str(s.ip)} in {seconds:.0f} s")
    res.summary = f"{np.ip_str(s.ip)}: {s.stats['echo_answered']} pings answered"
