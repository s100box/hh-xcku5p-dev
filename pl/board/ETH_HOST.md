# Ethernet: host programmer's guide

<!-- SPDX-License-Identifier: MIT OR Apache-2.0 -->
<!-- SPDX-FileCopyrightText: 2026 Howard M. Harte -->

This guide describes how a PC program sends and receives Ethernet frames on the XCKU5P board through the
UART register bridge ([`SPEC.md`](SPEC.md#the-uart-bridge-protocol)). The RTL is `pl/board/rtl/ku5p_eth.sv`: hh-emac's `emac_core` with the
`emac_gmii_xilinx` adapter, driving the RTL8211EG PHY. The PHY runs in GMII mode on its straps, and no
MDIO reaches the FPGA.

The design is **gigabit only.** The MAC has no 10/100 (MII) datapath, so a link that negotiates below
1000 Mb/s passes no frames. The packet path runs on the PHY's recovered 125 MHz RX_CLK, and GTX_CLK is
forwarded from it. With no link there is no transmit clock.

All addresses below are 24-bit bridge addresses. All values are 32-bit words, big-endian on the wire as
[`SPEC.md`](SPEC.md) defines.

## 1. Two windows

| Base | Size | What |
|---|---|---|
| `0x01_0000` | 32 KB | `emac_core`'s 13-bit **byte** bus: emac byte `n` is the word at `0x01_0000 + 4*n` |
| `0x01_8000` | 256 B | wrapper registers: PHY reset and straps, link detect, counters |

In the emac window, each word carries **one byte**. A read returns it in bits 7:0 with bits 31:8 zero, and
a write uses bits 7:0 of the word. To move a buffer, use the bridge's incrementing commands: `0x01` reads
and `0x02` writes up to 256 words per command, and one word is one frame byte. The emac window has no
access side effects, so any register or buffer byte can be read at any time.

| emac bytes `n` | Host address | Contents |
|---|---|---|
| `0x0000-0x07FF` | `0x01_0000-0x01_1FFC` | TX buffer (2048 bytes): the frame to send, destination MAC first |
| `0x0800-0x0FFF` | `0x01_2000-0x01_3FFC` | RX window: the **head** received frame at offset 0, **FCS included** |
| `0x1000 + r` | `0x01_4000 + 4*r` | emac register `r` (table below) |

## 2. emac registers

| r | Host addr | Name | Access | Meaning |
|---|---|---|---|---|
| `00` | `0x01_4000` | STATUS | RO | [0] RX_READY: a frame is at the head. [1] TX_BUSY. [2] RX_ERR: the head frame has a bad FCS or had RX_ER. [3] RX_OVF: sticky, a frame was dropped because the ring was full. [4] LINK |
| `01` | `0x01_4004` | COMMAND | W | [0] TX start. [1] release the head RX frame. [2] clear RX_ERR/RX_OVF. [4] PROMISC. [5] ALLMULTI. A read returns [4] and [5] |
| `02` | `0x01_4008` | TX_LEN_LO | RW | frame length without FCS, bits 7:0 |
| `03` | `0x01_400C` | TX_LEN_HI | RW | bits 11:8 (value in bits 3:0) |
| `04` | `0x01_4010` | RX_LEN_LO | RO | head frame length **without** FCS, bits 7:0 |
| `05` | `0x01_4014` | RX_LEN_HI | RO | bits 11:8 |
| `06` | `0x01_4018` | IRQ_STATUS | R/W1C | [0] RX frame arrived (once per frame). [1] TX done. [2] RX error frame. [3] overflow. [4] link changed. Bits set regardless of IRQ_ENABLE |
| `07` | `0x01_401C` | IRQ_ENABLE | RW | mask for the wrapper's STATUS[7] (EMAC_IRQ); polling does not need it |
| `08-0D` | `0x01_4020-0x01_4034` | MAC0-MAC5 | RW | station address in wire order: `08` is the first byte |
| `10-14` | `0x01_4040-0x01_4050` | MDIO | - | not connected on this board; do not use |
| `15` | `0x01_4054` | BOARD_ID | RO | `0x04` |
| `16` | `0x01_4058` | PHY_STATE | RW | [0] link, [2:1] speed. The wrapper writes `0x05` after reset. Leave it alone |
| `17` | `0x01_405C` | RX_DEPTH | RO | frames queued now (0-8) |
| `18` | `0x01_4060` | RX_HIGH | RO | the most frames ever queued |
| `19-1F` | `0x01_4064-0x01_407C` | SEAM | - | PHY-seam diagnostics (`hh-emac`'s `doc/hh-emac-design.md`). `1C` bit 0 = accept runts, bit 1 = force promiscuous, bit 2 (write) = clear the seam counters |

STATUS[4] LINK is the wrapper's link detect ([section 7](#7-wrapper-registers-0x01_8000)) ANDed with PHY_STATE[0].

⚠ **Every COMMAND write also rewrites PROMISC [4] and ALLMULTI [5].** Keep the filter bits you want in a
variable and OR them into every COMMAND write: start is `filt | 0x01`, release is `filt | 0x02`. Writing
a bare `0x01` turns promiscuous mode off.

The reset MAC address is **`02:00:00:5C:05:04`**, a locally administered unicast address. Change it
before using the board on a LAN that has another one of these boards.

## 3. Bring-up

1. Read `0x01_8000`. It must be `0x4554_4801`.
2. Poll the wrapper STATUS at `0x01_8008` until bit 1 (PHY_BUSY) is 0. After power-on this takes about
   60 ms: 20 ms in reset and 40 ms of settle.
3. Poll until bit 5 (LINK) and bit 6 (TXCLK_OK) are 1. Auto-negotiation to a gigabit switch takes
   about 3 s. Check that RXCLK_KHZ (`0x01_800C`) reads about 125000.
4. Write the six MAC bytes to `0x01_4020-0x01_4034`.
5. Write COMMAND = `filt | 0x04` (clear flags), and write `0xFF` to IRQ_STATUS.
6. Optionally, write CNT_CLEAR (`0x01_8014`) = 1.

A switch port always carries some broadcast traffic, so RX_BURSTS (`0x01_8024`) should start to climb
within seconds. It is the proof that the link is live ([section 7](#7-wrapper-registers-0x01_8000)).

## 4. Address filter

A received frame goes into the ring only if its destination is one of these:

- the station MAC
- `ff:ff:ff:ff:ff:ff`
- any multicast address (first byte odd), if ALLMULTI is set
- any address at all, if PROMISC is set (COMMAND[4], or SEAM `1C` bit 1)

Frames shorter than 64 bytes including FCS (runts) are dropped unless SEAM `1C` bit 0 is set. Frames with
a bad FCS or RX_ER are **still queued**, with STATUS[2] set, so the host must release them too. The
emac counts none of the frames it filters out. The wrapper's RX_FRAMES counts every frame on the wire.

For DHCP/ARP/ping, use `filt = 0x00`: the station MAC plus broadcast. That includes the DHCP OFFER/ACK
when the DISCOVER sets the broadcast flag.

## 5. Transmit a frame

```
wait until STATUS[1] (TX_BUSY) == 0          # 0x01_4000
write the frame to 0x01_0000 + 4*i           # dst, src, type, payload; NO preamble, NO FCS
write TX_LEN_LO = len & 0xFF                 # 0x01_4008
write TX_LEN_HI = len >> 8                   # 0x01_400C
write IRQ_STATUS = 0x02                      # 0x01_4018: clear TX-done
write COMMAND = filt | 0x01                  # 0x01_4004: start
poll IRQ_STATUS[1] until 1                   # done (at gigabit, microseconds)
```

- `len` is 14-1522. The MAC pads anything shorter than 60 bytes with zeros to 60, then appends the FCS,
  and sends 7 bytes of `0x55` and one `0xD5` first.
- ⚠ **A start is dropped with no error** if `len` is out of range or TX_BUSY is set. If IRQ_STATUS[1]
  never sets, check both.
- ⚠ **Do not start a frame without a transmit clock.** Wrapper STATUS[6] (TXCLK_OK) must be 1. With no
  RX_CLK, a start waits inside the MAC and goes out whenever the clock returns, possibly long after. Two
  starts cannot queue two frames: the first accepted start sets TX_BUSY in the register domain
  immediately, and another start while busy is ignored. Keep the buffer unchanged until completion.
- Use IRQ_STATUS[1] to detect completion. TX_BUSY includes the pending request and remains set until
  completion crosses back from the transmit clock domain. IRQ status bits are sticky notifications;
  repeated events can coalesce before software clears them.
- The wrapper's TX_FRAMES counts each frame put on the wire.

## 6. Receive a frame and free it

```
poll STATUS (0x01_4000) until bit 0 == 1
len = RX_LEN_LO | RX_LEN_HI << 8             # 0x01_4010 / 0x01_4014; excludes FCS
if STATUS[2]: bad frame -> skip to release
read len words from 0x01_2000                # byte i at 0x01_2000 + 4*i
(optional) 4 more words: the FCS, LSB first  # at 0x01_2000 + 4*len
write COMMAND = filt | 0x02                  # release; for a bad frame use filt | 0x06
```

- The RX window always shows the **oldest** queued frame at offset 0. A frame that wraps around the ring
  reads back contiguously.
- Releasing a frame moves the head to the next one, if any. STATUS[0] then shows whether another frame is
  waiting. Frames come out in arrival order.
- The ring holds 2048 bytes and at most 8 frames. When either limit is reached, arriving frames are
  dropped whole: STATUS[3] and IRQ_STATUS[3] are set, and the frames already queued are not touched. At
  921,600 baud, reading a 1500-byte frame takes about 70 ms. Poll often. Read only as many bytes as you
  need to classify a frame (for example the first 42: Ethernet, IP and UDP/ICMP headers), then release
  it. RX_DEPTH and RX_HIGH show how close the ring is to full.
- Release only when STATUS[0] is 1. A release with an empty ring is ignored.

## 7. Wrapper registers (`0x01_8000`)

| Offset | Host addr | Name | Access | Meaning |
|---|---|---|---|---|
| `00` | `0x01_8000` | ID | RO | `0x4554_4801` |
| `04` | `0x01_8004` | CTRL | RW | [0] PHY_RESET: write 1 to start a PHY reset sequence (reads 0). [1] PHY_HOLD: 1 keeps PHYRST_n low. [2] STRAP_EN. [4:3] STRAP_AN = AN[1:0]. [9:8] LINK_MODE: 00 or 11 auto, 01 force up, 10 force down. Reset value `0x18` |
| `08` | `0x01_8008` | STATUS | RO | [0] PHYRST_n pin. [1] PHY_BUSY. [2] STRAP_DRIVE. [3] RXCLK_PRESENT (1 MHz or more). [4] RXCLK_GIGABIT (120-130 MHz for two windows). [5] LINK. [6] TXCLK_OK. [7] EMAC_IRQ. [9:8] PHASE: 0 reset low, 1 strap hold, 2 settle, 3 running |
| `0C` | `0x01_800C` | RXCLK_KHZ | RO | RX_CLK frequency in kHz, measured every 1 ms against the 100 MHz register clock: 125000 at gigabit, 25000 or 2500 for a 100 or 10 link, 0 with no clock |
| `10` | `0x01_8010` | STRAP_HOLD | RW | [15:0] register-clock cycles (10 ns each) the strap drive continues after PHYRST_n rises. Default 1000 (10 us) |
| `14` | `0x01_8014` | CNT_CLEAR | W | bit 0 = 1: zero all five counters |
| `20` | `0x01_8020` | TX_FRAMES | RO | frames sent |
| `24` | `0x01_8024` | RX_BURSTS | RO | RX_DV bursts of any kind |
| `28` | `0x01_8028` | RX_FRAMES | RO | bursts with a preamble and SFD: every frame on the wire, before the address filter |
| `2C` | `0x01_802C` | RX_FCS_ERR | RO | of those, frames with a wrong FCS |
| `30` | `0x01_8030` | RX_PHY_ERR | RO | bursts in which the PHY raised RX_ER |

Counters are 32 bits and wrap. They read 0 after reset and after CNT_CLEAR. They are counted in the
RX_CLK domain, so they stop while there is no link, and they keep their values.

**What LINK means.** With no MDIO, the only thing the FPGA can see is the PHY's receive clock. LINK
(STATUS[5]) is RXCLK_GIGABIT with PHYRST_n high: RX_CLK at 125 MHz, which is the only condition in which
this MAC can pass frames. A 100 or 10 Mb/s link (25 or 2.5 MHz) reads as no link. ⚠ This is a clock test,
not a carrier test: a PHY that keeps RX_CLK at 125 MHz with the cable unplugged reads LINK = 1. Treat
**RX_BURSTS increasing** as the real proof of a link. LINK_MODE can force the answer if the detector
misjudges.

**TXCLK_OK** (STATUS[6]) means that the BUFG-buffered RX_CLK, which also clocks the transmit engine and
the ODDRE1 that forwards GTX_CLK, is running, and that the adapter is out of reset. The check needs no
external loopback.

## 8. PHY reset and speed straps

At power-on, the wrapper holds PHYRST_n low for 20 ms (the datasheet asks for at least 10 ms), releases
it, and then waits 40 ms before clearing PHY_BUSY (the datasheet asks for 30 ms). CTRL bit 0 repeats
the same sequence at any time. PHY_HOLD keeps the PHY in reset until it is cleared.

The RTL8211EG latches its auto-negotiation straps AN[1:0] from RX_ER and RXD7 when PHYRST_n rises. The
board pulls both up, which gives `11` and advertises everything including 1000Base-T. With STRAP_EN set,
the FPGA drives STRAP_AN onto those two pins for the whole reset-low time. It keeps driving them for
STRAP_HOLD cycles after the rise, so the PHY samples the driven value and not the pull-ups, and then
releases them as inputs.

| STRAP_AN | Advertised |
|---|---|
| `00` | 10Base-T only |
| `01` | 100Base-TX half, 10Base-T |
| `10` | 100Base-TX full/half, 10Base-T |
| `11` | everything, including 1000Base-T (board default) |

To re-strap, write `CTRL = (an << 3) | 0x04 | 0x01`, then wait for PHY_BUSY to clear and LINK to return.
Anything other than `11` gives a link this MAC cannot use. The feature exists to test the PHY. For
example, AN `00` against a gigabit switch should read RXCLK_KHZ = 2500, which confirms that the strap
took. To return to normal, write `CTRL = 0x18 | 0x01`: straps not driven, reset.

⚠ The datasheet gives no setup or hold times for the straps. The design assumes that the PHY does not
drive RXD7/RX_ER within STRAP_HOLD of the rise. An idle PHY drives them low, so a driven 0 cannot
conflict, but a driven 1 could. This is why STRAP_EN is off by default.

## 9. Minimal host loop (sketch)

```python
E, W = 0x010000, 0x018000
reg = lambda r: E + 0x4000 + 4 * r
filt = 0x00
assert rd(W) == 0x45544801
while rd(W + 8) & 0x02: pass                     # PHY_BUSY
while not rd(W + 8) & 0x20: pass                 # LINK
for i, b in enumerate(mac): wr(reg(8 + i), b)
wr(reg(1), filt | 0x04); wr(reg(6), 0xFF)

def send(frame):
    while rd(reg(0)) & 0x02: pass
    wr_block(E, list(frame))                     # CMD 0x02, one byte per word
    wr(reg(2), len(frame) & 0xFF); wr(reg(3), len(frame) >> 8)
    wr(reg(6), 0x02); wr(reg(1), filt | 0x01)
    while not rd(reg(6)) & 0x02: pass

def recv(maxbytes=1518):
    st = rd(reg(0))
    if not st & 0x01: return None
    n = rd(reg(4)) | rd(reg(5)) << 8
    data = None if st & 0x04 else bytes(rd_block(E + 0x2000, min(n, maxbytes)))
    wr(reg(1), filt | (0x06 if st & 0x04 else 0x02))
    return data
```
