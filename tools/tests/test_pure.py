# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Pure functions against published vectors: the MS5611 and MS5607
datasheets and AN520, Maxim AN27 and the DS18B20 datasheet, RFC 791/792/768
checksums of known packets, DHCP/ARP round trips, SD CID/CSD decoding,
Vivado's USR_ACCESS."""

import struct
import unittest

from ku5p import baro, ddr, ds18b20, flash, gpio, netpkt as np, qsfp, sd, sysinfo
from ku5p.report import hexdump


class Ms5611(unittest.TestCase):
    # MS5611-01BA03 datasheet, "Pressure and temperature calculation" example
    C = [0, 40127, 36924, 23317, 23282, 33464, 28312, 0]

    def test_datasheet_example(self):
        self.assertEqual(baro.compensate(self.C, 9085466, 8569150, part='MS5611'), (2007, 100009))

    def test_ms5607_datasheet_example(self):
        # MS5607-02BA03 datasheet, "Pressure and temperature calculation":
        # C1..C6 = 46372 43981 29059 27842 31553 28165, D1 = 6465444,
        # D2 = 8077636 -> dT 68, TEMP 2000 (20.00 degC), P 110002 (1100.02 mbar).
        c = [0, 46372, 43981, 29059, 27842, 31553, 28165, 0]
        self.assertEqual(baro.compensate(c, 6465444, 8077636, part="MS5607"), (2000, 110002))
        self.assertEqual(baro.compensate(c, 6465444, 8077636), (2000, 110002))

    def test_this_board_reads_as_an_ms5607(self):
        # The board's own PROM and one reading: 500 hPa as an MS5611,
        # 1000 hPa as an MS5607 -- the part is an MS5607.
        c = [0x087C, 37850, 36123, 24300, 23710, 31699, 28023, 0xD61D]
        self.assertAlmostEqual(baro.compensate(c, 6674384, 8620860, part="MS5611")[1] / 100, 500.19, 1)
        self.assertAlmostEqual(baro.compensate(c, 6674384, 8620860)[1] / 100, 1000.4, 0)

    def test_datasheet_intermediates(self):
        dt = 8569150 - (self.C[5] << 8)
        self.assertEqual(dt, 2366)
        self.assertEqual((self.C[2] << 16) + ((self.C[4] * dt) >> 7), 2420281617)   # OFF
        self.assertEqual((self.C[1] << 15) + ((self.C[3] * dt) >> 8), 1315097036)   # SENS

    def test_second_order_below_20C(self):
        # checked against a floating-point evaluation of the datasheet's formulas
        self.assertEqual(baro.compensate(self.C, 9085466, 8200000, part='MS5611'), (700, 97476))
        # without the second order the low-temperature result differs
        self.assertNotEqual(baro.compensate(self.C, 9085466, 8200000, second_order=False, part='MS5611'), (700, 97476))

    def test_second_order_below_minus_15C(self):
        self.assertEqual(baro.compensate(self.C, 9085466, 7300000, part='MS5611'), (-3023, 89834))

    def test_crc4_an520(self):
        # AN520's example PROM, whose CRC it gives as 0x0B
        prom = [0x3132, 0x3334, 0x3536, 0x3738, 0x3940, 0x4142, 0x4344, 0x4500]
        self.assertEqual(baro.crc4(prom), 0xB)
        # the CRC nibble itself is excluded from the calculation
        self.assertEqual(baro.crc4(prom[:7] + [0x450B]), 0xB)
        self.assertNotEqual(baro.crc4(prom[:6] + [0x4345, 0x4500]), 0xB)


class Ds18b20(unittest.TestCase):
    def test_crc8_an27_rom(self):
        # Maxim AN27's worked example: family 02, serial 00000001B81C, CRC A2
        rom = bytes([0x02, 0x1C, 0xB8, 0x01, 0x00, 0x00, 0x00])
        self.assertEqual(ds18b20.crc8(rom), 0xA2)
        self.assertEqual(ds18b20.crc8(rom + b"\xa2"), 0)

    def test_crc8_power_on_scratchpad(self):
        # DS18B20 power-on scratchpad (85 degC): 50 05 4B 46 7F FF 0C 10, CRC 1C
        sp = bytes.fromhex("50054b467fff0c101c")
        self.assertEqual(ds18b20.crc8(sp[:8]), 0x1C)
        self.assertEqual(ds18b20.crc8(sp), 0)
        self.assertEqual(ds18b20.scratch_temp(sp), 85.0)

    def test_negative_temperature(self):
        # datasheet table 1: -25.0625 degC = FE6F
        self.assertEqual(ds18b20.scratch_temp(bytes([0x6F, 0xFE])), -25.0625)
        self.assertEqual(ds18b20.scratch_temp(bytes([0x91, 0x01])), 25.0625)


class Checksums(unittest.TestCase):
    def test_ipv4_header(self):
        # the classic example header, checksum B861
        hdr = bytes.fromhex("450000730000400040110000c0a80001c0a800c7")
        self.assertEqual(np.checksum(hdr), 0xB861)
        built = np.ipv4_packet(bytes([192, 168, 0, 1]), bytes([192, 168, 0, 199]), 17, bytes(0x73 - 20))
        self.assertEqual(built[:20], hdr[:4] + b"\x00\x00\x40\x00\x40\x11\xb8\x61" + hdr[12:20])

    def test_icmp_windows_ping(self):
        # Windows ping.exe, id 1 seq 1, "abcdefghijklmnopqrstuvwabcdefghi": checksum 4D5A
        pkt = np.icmp_echo(8, 1, 1, b"abcdefghijklmnopqrstuvwabcdefghi")
        self.assertEqual(pkt[2:4], b"\x4d\x5a")
        self.assertEqual(np.checksum(pkt), 0)

    def test_udp_hand_worked(self):
        # 192.168.0.1:1 -> 192.168.0.2:2, empty payload. Sum of the 16-bit words:
        # c0a8+0001+c0a8+0002+0011+0008 (pseudo) + 0001+0002+0008+0000 = 0x18177,
        # folded 0x8178, complemented 0x7E87.
        seg = np.udp_packet(bytes([192, 168, 0, 1]), bytes([192, 168, 0, 2]), 1, 2, b"")
        self.assertEqual(seg, bytes.fromhex("0001000200087e87"))

    def test_udp_zero_becomes_ffff(self):
        # a computed 0 is sent as FFFF (0 means "no checksum"); find a payload that sums to 0
        src, dst = bytes(4), bytes(4)
        for word in range(0x10000):
            if np.checksum(np.pseudo_header(src, dst, 17, 10) + struct.pack("!HHHH", 0, 0, 10, 0)
                           + word.to_bytes(2, "big")) == 0:
                break
        seg = np.udp_packet(src, dst, 0, 0, word.to_bytes(2, "big"))
        self.assertEqual(seg[6:8], b"\xff\xff")
        self.assertIsNotNone(np.parse_udp(src, dst, seg))

    def test_odd_length(self):
        self.assertEqual(np.checksum(b"\x01"), ~0x0100 & 0xFFFF)

    def test_parse_rejects_bad_checksums(self):
        ip = bytearray(np.ipv4_packet(bytes(4), bytes(4), 1, b"x" * 8))
        ip[11] ^= 1
        self.assertIsNone(np.parse_ipv4(bytes(ip)))
        ic = bytearray(np.icmp_echo(0, 1, 2, b"abc"))
        ic[-1] ^= 1
        self.assertIsNone(np.parse_icmp(bytes(ic)))


class Packets(unittest.TestCase):
    MAC = bytes.fromhex("02 00 00 5c 05 04")

    def test_arp_round_trip(self):
        f = np.arp_frame(np.ARP_REQUEST, self.MAC, np.ip_bytes("10.0.0.5"), bytes(6), np.ip_bytes("10.0.0.1"))
        self.assertEqual(len(f), 42)
        dst, src, typ, payload = np.parse_eth(f)
        self.assertEqual((dst, src, typ), (np.BROADCAST, self.MAC, np.ETH_ARP))
        a = np.parse_arp(payload + b"\x00" * 18)       # padded as received
        self.assertEqual((a["op"], a["sha"], np.ip_str(a["spa"]), np.ip_str(a["tpa"])),
                         (1, self.MAC, "10.0.0.5", "10.0.0.1"))

    def test_icmp_frame_round_trip_with_padding(self):
        f = np.icmp_frame(b"\x11" * 6, self.MAC, np.ip_bytes("10.0.0.5"), np.ip_bytes("10.0.0.9"),
                          8, 0x1234, 7, b"hi")
        _, _, typ, payload = np.parse_eth(f + b"\x00" * 20)
        ip = np.parse_ipv4(payload)
        ic = np.parse_icmp(ip["payload"])
        self.assertEqual((typ, ip["proto"], ic["type"], ic["id"], ic["seq"], ic["data"]),
                         (np.ETH_IPV4, 1, 8, 0x1234, 7, b"hi"))

    def test_dhcp_discover_fields(self):
        msg = np.dhcp_client(np.DISCOVER, 0xDEADBEEF, self.MAC)
        self.assertGreaterEqual(len(msg), 300)
        self.assertEqual(msg[:4], bytes([1, 1, 6, 0]))
        self.assertEqual(msg[4:8], b"\xde\xad\xbe\xef")
        self.assertEqual(msg[10:12], b"\x80\x00")                 # broadcast flag
        self.assertEqual(msg[28:34], self.MAC)
        self.assertEqual(msg[236:240], b"\x63\x82\x53\x63")
        d = np.parse_dhcp(msg)
        self.assertEqual((d["op"], d["xid"], d["type"], d["chaddr"]), (1, 0xDEADBEEF, np.DISCOVER, self.MAC))
        self.assertEqual(d["options"][np.OPT_CLIENT_ID], b"\x01" + self.MAC)
        self.assertIn(np.OPT_ROUTER, d["options"][np.OPT_PARAMS])

    def test_dhcp_request_round_trip_through_udp(self):
        req = np.dhcp_client(np.REQUEST, 42, self.MAC, requested=np.ip_bytes("192.168.1.77"),
                             server=np.ip_bytes("192.168.1.1"))
        f = np.udp_frame(np.BROADCAST, self.MAC, np.ZERO_IP, np.BCAST_IP, 68, 67, req)
        _, _, _, payload = np.parse_eth(f)
        ip = np.parse_ipv4(payload)
        u = np.parse_udp(ip["src"], ip["dst"], ip["payload"])
        self.assertEqual((u["sport"], u["dport"]), (68, 67))
        d = np.parse_dhcp(u["payload"])
        self.assertEqual(d["type"], np.REQUEST)
        self.assertEqual(np.ip_str(d["options"][np.OPT_REQ_IP]), "192.168.1.77")
        self.assertEqual(np.ip_str(d["options"][np.OPT_SERVER]), "192.168.1.1")

    def test_dhcp_parse_skips_pad_and_describes_lease(self):
        opts = [(np.OPT_MSGTYPE, bytes([np.ACK])), (np.OPT_MASK, bytes([255, 255, 255, 0])),
                (np.OPT_ROUTER, bytes([10, 0, 0, 1])), (np.OPT_DNS, bytes([1, 1, 1, 1, 8, 8, 8, 8])),
                (np.OPT_LEASE, (7200).to_bytes(4, "big"))]
        msg = np.dhcp_message(2, 5, self.MAC, opts, yiaddr=bytes([10, 0, 0, 9]))
        msg = msg[:240] + b"\x00\x00" + msg[240:]              # PAD options
        lines = "\n".join(np.describe_lease(np.parse_dhcp(msg)))
        for want in ("10.0.0.9", "255.255.255.0", "10.0.0.1", "1.1.1.1, 8.8.8.8", "7200 s"):
            self.assertIn(want, lines)

    def test_address_helpers(self):
        self.assertEqual(np.mac_str(np.mac_bytes("02-00-00-5C-05-04")), "02:00:00:5c:05:04")
        self.assertRaises(ValueError, np.ip_bytes, "10.0.0.256")
        self.assertTrue(np.same_subnet(bytes([10, 0, 0, 5]), bytes([10, 0, 0, 200]), bytes([255, 255, 255, 0])))
        self.assertFalse(np.same_subnet(bytes([10, 0, 1, 5]), bytes([10, 0, 0, 200]), bytes([255, 255, 255, 0])))


class SdRegisters(unittest.TestCase):
    # CSD v2.0 of a SanDisk 8 GB card: C_SIZE [69:48] = 0x3B37 = 15159,
    # capacity (15159 + 1) x 512 KiB = 7,948,206,080 bytes
    CSD = int("400E00325B5900003B377F800A4040AF", 16)

    def test_csd_v2(self):
        d = sd.decode_csd(self.CSD)
        self.assertEqual((d.version, d.capacity, d.tran_speed, d.ccc), (2, 15160 * 512 * 1024, 0x32, 0x5B5))

    def test_csd_v1(self):
        # SDSC: READ_BL_LEN 9, C_SIZE 3863, C_SIZE_MULT 7 -> 3864 x 512 x 512 = 1 GB class
        v = 0 << 126 | 9 << 80 | 3863 << 62 | 7 << 47
        d = sd.decode_csd(v)
        self.assertEqual((d.version, d.capacity), (1, 3864 * 512 * 512))

    def test_cid(self):
        # Synthetic CID with a placeholder manufacturing month (bits built by field).
        cid = (0x03 << 120 | int.from_bytes(b"SD", "big") << 104 | int.from_bytes(b"SC64G", "big") << 64
               | 0x80 << 56 | 0x1234_5678 << 24 | 26 << 12 | 1 << 8)
        c = sd.decode_cid(cid)
        self.assertEqual((c.mid, c.maker, c.oid, c.pnm, c.prv, c.psn, c.year, c.month),
                         (3, "SanDisk", "SD", "SC64G", "8.0", 0x1234_5678, 2026, 1))

    def test_register_word_order(self):
        # ku5p_sd: word n = bits [32n+31:32n], so word 3 carries MID
        words = [(self.CSD >> 32 * n) & 0xFFFF_FFFF for n in range(4)]
        self.assertEqual(words[3] >> 24, 0x40)
        self.assertEqual(sd.words_to_128(words), self.CSD)

    def test_ocr(self):
        s = sd.decode_ocr(0xC0FF_8000)
        self.assertIn("ready", s)
        self.assertIn("SDHC", s)
        self.assertIn("2.7-3.6 V", s)

    def test_mbr(self):
        sec = bytearray(512)
        sec[446:462] = bytes([0x80, 0, 0, 0, 0x0C, 0, 0, 0]) + (2048).to_bytes(4, "little")             + (1000).to_bytes(4, "little")
        self.assertIsNone(sd.parse_mbr(bytes(sec)))
        sec[510:] = b"\x55\xaa"
        (p,) = sd.parse_mbr(bytes(sec))
        self.assertEqual((p["n"], p["boot"], p["type_name"], p["start"], p["sectors"]),
                         (1, True, "FAT32 LBA", 2048, 1000))


class UsrAccess(unittest.TestCase):
    def test_decode(self):
        # Fixed placeholder: day 1, month 1, year 26, midnight.
        v = 1 << 27 | 1 << 23 | 26 << 17
        self.assertEqual(str(sysinfo.decode_usr_access(v)), "2026-01-01 00:00:00")
        self.assertEqual(sysinfo.encode_usr_access(sysinfo.decode_usr_access(v)), v)

    def test_nonzero_time_fields(self):
        # Distinct synthetic fields detect swapped or shifted time fields.
        v = 1 << 27 | 1 << 23 | 26 << 17 | 1 << 12 | 2 << 6 | 3
        decoded = sysinfo.decode_usr_access(v)
        self.assertEqual((decoded.hour, decoded.minute, decoded.second), (1, 2, 3))
        self.assertEqual(sysinfo.encode_usr_access(decoded), v)

    def test_not_a_timestamp(self):
        self.assertIsNone(sysinfo.decode_usr_access(0))
        self.assertIsNone(sysinfo.decode_usr_access(0xFFFF_FFFF))


class Misc(unittest.TestCase):
    def test_jedec(self):
        desc, mbit = flash.decode_jedec(bytes([0x20, 0xBB, 0x19]))
        self.assertEqual(mbit, 256)
        self.assertIn("MT25QU256", desc)
        self.assertIn("MT25QU128", flash.decode_jedec(bytes([0x20, 0xBB, 0x18]))[0])

    def test_sfdp_and_sync(self):
        h = b"SFDP" + bytes([6, 1, 1, 0xFF, 0x00, 6, 1, 16, 0x30, 0, 0, 0xFF])
        s = flash.parse_sfdp(h)
        self.assertEqual((s["rev"], s["headers"], s["p0_id"], s["p0_dwords"], s["p0_ptr"]),
                         ("1.6", 2, 0xFF00, 16, 0x30))
        self.assertEqual(flash.find_sync(b"\xff" * 20 + bytes.fromhex("aa995566")), 20)

    def test_ber_bound(self):
        self.assertEqual(qsfp.ber_bound(0, 3_000_000_000_000), ("<", 1e-12))
        self.assertEqual(qsfp.ber_bound(5, 1000), ("=", 0.005))

    def test_ddr_sizes_and_rate(self):
        self.assertEqual(ddr.parse_size("64M"), 64 << 20)
        self.assertEqual(ddr.parse_size("1G"), 1 << 30)
        self.assertRaises(ValueError, ddr.parse_size, "2G")
        self.assertRaises(ValueError, ddr.parse_size, "33")
        # 2^21 beats of 32 bytes in 2^21 cycles at 200 MHz = 6400 MB/s
        self.assertEqual(ddr.mbps(1 << 21, 1 << 21), 6400.0)

    def test_pmod_pins(self):
        self.assertEqual(gpio.parse_pin("PMOD1_3"), 11)
        self.assertEqual(gpio.parse_pin("3.7"), 31)
        self.assertEqual(gpio.parse_pin("5"), 5)
        self.assertRaises(ValueError, gpio.parse_pin, "PMOD4_0")

    def test_hexdump_collapses_repeats(self):
        lines = hexdump(b"\xff" * 64 + b"AB")
        self.assertEqual(len(lines), 3)
        self.assertEqual(lines[1], "*")
        self.assertTrue(lines[-1].startswith("00000040  41 42"))


if __name__ == "__main__":
    unittest.main()
