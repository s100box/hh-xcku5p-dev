# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Every subcommand against the fake board: the healthy verdict, and the
failure or absence each one is meant to catch."""

import importlib
import io
import os
import re
import tempfile
import unittest
from dataclasses import replace
from unittest import mock

from ku5p import (baro, ddr, ds18b20, eeprom, eth, fanbeep, flash, freq, gpio, hdmi, qsfp, sd, sysinfo,
                  sysmon)
from ku5p import eyescan, m138peer, ports, qsfp_peer, zynq_m138, zynqpeer
from ku5p.bridge import Bridge
from ku5p.report import FAIL, PASS, SKIP, Result
from tests import fakeboard as fb

TIMED = ["bridge", "sysinfo", "gpio", "freq", "fanbeep", "i2c", "eeprom", "baro", "ds18b20", "flash",
         "ddr", "sd", "hdmi", "qsfp", "qsfp_peer", "zynqpeer", "eyescan", "eth",
         "m138peer", "zynq_m138"]


class BoardCase(unittest.TestCase):
    def setUp(self):
        self.clock = fb.FakeClock()
        fake_time = self.clock.time_module()
        for name in TIMED:
            p = mock.patch.object(importlib.import_module(f"ku5p.{name}"), "time", fake_time)
            p.start()
            self.addCleanup(p.stop)
        self.make()

    def make(self, **opt):
        self.board, self.m = fb.standard_board(self.clock, **opt)
        self.br = Bridge(fb.FakeSerial(self.board))

    def run_test(self, fn, *args, **kw) -> Result:
        self.out = io.StringIO()
        res = Result(fn.__name__, out=self.out)
        fn(self.br, res, *args, **kw)
        return res

    def assertVerdict(self, res, verdict, contains=None):
        msg = f"\n{self.out.getvalue()}\nfailures {res.failures} skips {res.skips}"
        self.assertEqual(res.verdict, verdict, msg)
        if contains:
            self.assertIn(contains, res.one_line + self.out.getvalue(), msg)


class System(BoardCase):
    def run_two_ports(self, iters):
        self.out = io.StringIO()
        res = Result("both-ports", out=self.out)
        sysinfo.run_both_ports(self.br, Bridge(fb.FakeSerial(self.board)), res, iters=iters)
        return res

    def test_info(self):
        res = self.run_test(sysinfo.run_info)
        self.assertVerdict(res, PASS, "built 2026-01-01 00:00:00")
        self.assertIn("CLK_LOCKED DDR4_CALIB QSFP_LOCKED", self.out.getvalue())

    def test_info_clears_stickies(self):
        self.board.timeout_sticky = True
        res = self.run_test(sysinfo.run_info, clear=True)
        self.assertVerdict(res, PASS, "a bus access timed out")
        self.assertFalse(self.board.timeout_sticky)

    def test_both_ports(self):
        res = self.run_two_ports(iters=20)
        self.assertVerdict(res, PASS)
        self.assertEqual((self.m.i2c_fmc.prescale, self.m.i2c_fmc.timeout), (249, 977))   # restored

    def test_both_ports_catches_a_torn_pair(self):
        self.m.i2c_fmc.tear = 1
        res = self.run_two_ports(iters=5)
        self.assertVerdict(res, FAIL, "torn pairs")


class Operator(io.StringIO):
    """The test's output stream, read by a simulated operator who does what
    each prompt asks."""

    def __init__(self, gpio_model, act=True):
        super().__init__()
        self.gpio = gpio_model
        self.act = act

    def write(self, text):
        if self.act:
            m = re.search(r">>> press and release K(\d)", text)
            if m:
                self.gpio.prompt("press", int(m.group(1)) - 1)
            m = re.search(r">>> flip(?: back)? DIP (\d)", text)
            if m:
                self.gpio.prompt("flip", int(m.group(1)) - 1)
        return super().write(text)


class Gpio(BoardCase):
    def run_operator(self, *args, act=True, **kw):
        self.out = Operator(self.m.gpio, act)
        res = Result("keys", out=self.out)
        gpio.run_keys_interactive(self.br, res, *args, **kw)
        return res

    def test_leds_walk_and_restore_auto(self):
        res = self.run_test(gpio.run_leds, step=0)
        self.assertVerdict(res, PASS)
        walked = [v for a, v in self.board.writes_to(0x100, 0x104)]
        self.assertEqual(walked, [1, 2, 4, 8, 16, 32, 64, 128, 0xFF, 0])
        self.assertEqual(self.m.gpio.led_mode, 1)

    def test_keys_snapshot(self):
        self.assertVerdict(self.run_test(gpio.run_keys), PASS)
        self.m.gpio.keys = 0b0100
        self.assertVerdict(self.run_test(gpio.run_keys), FAIL, "K3 reads pressed")

    def test_dip_snapshot(self):
        self.assertVerdict(self.run_test(gpio.run_dip), PASS, "1=ON 2=off 3=ON 4=off")

    def test_keys_interactive(self):
        res = self.run_operator(5.0)
        self.assertVerdict(res, PASS)
        self.assertEqual(self.m.gpio.dip, 0b0101)

    def test_keys_interactive_wrong_key(self):
        self.m.gpio.wrong_key = 2
        res = self.run_operator(5.0, dip=False)
        self.assertVerdict(res, FAIL, "asked for K1, counted K[3]")

    def test_keys_interactive_timeout(self):
        res = self.run_operator(1.0, act=False, dip=False)
        self.assertVerdict(res, FAIL, "K1: no press counted")

    def test_pmod_report_drives_nothing(self):
        res = self.run_test(gpio.run_pmod)
        self.assertVerdict(res, PASS)
        self.assertEqual(self.board.writes_to(0x114, 0x11C), [])

    def test_pmod_loop(self):
        self.m.gpio.jumpers = {0: 9}
        self.assertVerdict(self.run_test(gpio.run_pmod, loop="PMOD0_0:PMOD1_1"), PASS, "6/6")
        self.assertEqual(self.m.gpio.pmod_oe, 0)
        self.m.gpio.jumpers = {}
        self.assertVerdict(self.run_test(gpio.run_pmod, loop="0_0:1_1"), FAIL, "no jumper")

    def test_misc(self):
        res = self.run_test(gpio.run_misc)
        self.assertVerdict(res, PASS, "PERST#=1 W14=1 Y13=1 AA13=1 HPD=0")
        self.m.gpio.misc_in = 0b0_0111        # AA13 grounded
        self.run_test(gpio.run_misc)
        self.assertIn("ModPrsL and a module/plug fitted", self.out.getvalue())


class Clocks(BoardCase):
    def test_freq(self):
        res = self.run_test(freq.run_freq)
        self.assertVerdict(res, PASS, "156.25 MHz: the schematic's \"100M\" is a footprint label")
        self.assertIn("absent", self.out.getvalue())                   # PCIe/FMC channels

    def test_freq_each_lane_rx_clock_follows_its_far_end(self):
        # lane 1's far end 50 ppm fast, lane 2 free-running with nothing
        # locked, lane 3 dead: none of it is a failure of this board
        self.make(freq_hz={0: 200_000_000, 1: 156_250_000, 8: 201_416_016, 9: 201_416_016,
                           10: 201_426_087, 11: 200_625_000})
        res = self.run_test(freq.run_freq)
        self.assertVerdict(res, PASS)
        out = self.out.getvalue()
        self.assertRegex(out, r"10  QSFP lane 1 RX user clock \(far end\)\s+201,426,087\s+201,416,016\s+\+50\.0  ok")
        self.assertIn("ch11 QSFP lane 2 RX user clock (far end): -3927 ppm, so nothing is locked on that lane", out)
        self.assertIn("ch12 QSFP lane 3 RX user clock (far end) is dead", out)

    def test_freq_dead_required_channel(self):
        self.make(freq_hz={1: 156_250_000, 8: 201_416_016})
        self.assertVerdict(self.run_test(freq.run_freq), FAIL, "ch0 DDR4 UI clock (MIG, from X1 100 MHz): dead")

    def test_freq_off_frequency(self):
        self.make(freq_hz={0: 200_000_000, 1: 100_000_000, 8: 201_416_016, 9: 201_416_016})
        res = self.run_test(freq.run_freq)
        self.assertVerdict(res, FAIL, "X2 runs at 100 MHz")


class FanBeep(BoardCase):
    def test_fan_sweep_restores_full_speed(self):
        res = self.run_test(fanbeep.run_fan)
        self.assertVerdict(res, PASS, "2400 rpm at duty 255, 240 at duty 0, 0 forced off")
        self.assertEqual((self.m.fan.duty, self.m.fan.force), (255, 0))

    def test_no_fan(self):
        self.make(fan=fb.FanBeepModel(self.clock, tach=False))
        self.assertVerdict(self.run_test(fanbeep.run_fan), SKIP, "no tach pulses")

    def test_three_pin_fan(self):
        self.make(fan=fb.FanBeepModel(self.clock, follows_pwm=False))
        self.assertVerdict(self.run_test(fanbeep.run_fan), FAIL, "speed does not follow PWM")

    def test_scale_and_one_tone(self):
        self.assertVerdict(self.run_test(fanbeep.run_beep), PASS)
        self.assertEqual(self.m.fan.notes, [round(f, 1) for f in fanbeep.SCALE])
        self.m.fan.notes.clear()
        self.assertVerdict(self.run_test(fanbeep.run_beep, hz=440, ms=50), PASS, "440 Hz for 50 ms")
        self.assertEqual(self.m.fan.notes, [440.0])
        self.assertEqual(fanbeep.half_period(440), 113_636)        # ku5p_fan_beep's own example


class Sysmon(BoardCase):
    def test_healthy(self):
        self.assertVerdict(self.run_test(sysmon.run_sysmon), PASS, "VCCINT 0.851 V")

    def test_vccint_low(self):
        self.make(sysmon=fb.SysmonModel(vccint=0.78))
        self.assertVerdict(self.run_test(sysmon.run_sysmon), FAIL, "VCCINT 0.780")


class Eeproms(BoardCase):
    def test_scan_and_dump(self):
        with tempfile.TemporaryDirectory() as d:
            res = self.run_test(eeprom.run_eeprom, save_dir=d)
            self.assertVerdict(res, PASS)
            with open(os.path.join(d, "U16_BL24C256_50.bin"), "rb") as f:
                self.assertEqual(f.read(), bytes(self.m.u16.mem))
            self.assertEqual(len(os.listdir(d)), 3)
        out = self.out.getvalue()
        self.assertIn("0x50 U4 BL24C02", out)
        self.assertIn("0x51 U25 BL24C256", out)
        self.assertIn("no FMC card fitted", out)
        self.assertIn("blank (all 0xFF)", out)                     # U25

    def test_missing_part(self):
        del self.m.i2c_ee.dev[0x51]
        self.assertVerdict(self.run_test(eeprom.run_eeprom, show=False), FAIL, "U25 BL24C256 does not answer")

    def test_scan_is_address_only(self):
        self.run_test(eeprom.run_eeprom, show=False)
        self.assertEqual(self.m.u4.writes + self.m.u16.writes + self.m.u25.writes, 0)

    def test_write_test(self):
        u4_before, u25_before, u16_before = bytes(self.m.u4.mem), bytes(self.m.u25.mem), bytes(self.m.u16.mem)
        with tempfile.TemporaryDirectory() as d:
            res = self.run_test(eeprom.run_write_test, save_dir=d)
            self.assertVerdict(res, PASS)
            with open(os.path.join(d, "U4_BL24C02_50.bin"), "rb") as f:
                self.assertEqual(f.read(), u4_before)
        self.assertEqual(bytes(self.m.u4.mem), u4_before)
        self.assertEqual(bytes(self.m.u25.mem), u25_before)
        self.assertEqual(bytes(self.m.u16.mem), u16_before)
        self.assertGreater(self.m.u25.writes, 0)                    # the pattern really went in
        self.assertIn("write-protected", self.out.getvalue())

    def test_write_test_wp_not_effective(self):
        self.make(u16_wp=False)
        before = bytes(self.m.u16.mem)
        with tempfile.TemporaryDirectory() as d:
            res = self.run_test(eeprom.run_write_test, save_dir=d)
        self.assertVerdict(res, FAIL, "WP not effective (the byte changed; restore verified)")
        self.assertEqual(bytes(self.m.u16.mem), before)

    def test_page_writes_never_cross_a_page(self):
        from ku5p.i2c import I2C, U25, Eeprom
        ee = Eeprom(I2C(self.br, 0x840), U25)
        ee.write(0x7FB8, bytes(range(24)))                          # 8 bytes in one page, 16 in the next
        self.assertEqual(bytes(self.m.u25.mem[0x7FB8:0x7FD0]), bytes(range(24)))

    def test_identification_page_writes_never_reach_the_bus(self):
        from ku5p.i2c import I2C, I2CError, U25, Eeprom

        bus = mock.Mock(spec=I2C)
        for addr in range(0x58, 0x60):
            with self.subTest(addr=hex(addr)):
                dev = Eeprom(bus, replace(U25, addr7=addr))
                with self.assertRaisesRegex(I2CError, "refusing to write.*identification page"):
                    dev.write(0, b"\x00")
        self.assertEqual(bus.mock_calls, [])


class Sensors(BoardCase):
    def test_baro(self):
        self.assertVerdict(self.run_test(baro.run_baro), PASS, "1100.02 hPa, 20.00 degC")

    def test_baro_bad_crc(self):
        self.m.baro.prom[3] ^= 1
        self.assertVerdict(self.run_test(baro.run_baro), FAIL, "CRC4")

    def test_temp(self):
        self.assertVerdict(self.run_test(ds18b20.run_temp), PASS, "23.50 degC")

    def test_temp_absent(self):
        self.make(ds18b20=False)
        self.assertVerdict(self.run_test(ds18b20.run_temp), SKIP, "no presence pulse")

    def test_temp_bad_scratchpad_crc(self):
        self.m.ow.scratch = self.m.ow.scratch[:8] + bytes([self.m.ow.scratch[8] ^ 0x55])
        self.assertVerdict(self.run_test(ds18b20.run_temp), FAIL, "scratchpad CRC8")


class Flash(BoardCase):
    def test_read_only_identification(self):
        res = self.run_test(flash.run_flash)
        self.assertVerdict(res, PASS, "MT25QU128")
        self.assertIn("sync word AA995566 at 0x20", self.out.getvalue())
        self.assertIn("an MT25QU128, as fitted on this board", self.out.getvalue())
        self.assertLessEqual(set(self.m.qspi.opcodes), flash.SAFE_OPCODES)
        self.assertEqual(self.board.writes_to(0xB14, 0xB18), [])     # UNLOCK never touched

    def test_refuses_to_send_a_write_opcode(self):
        with self.assertRaises(ValueError):
            flash.Flash(self.br).txn(0x06)


class Ddr(BoardCase):
    def test_bist_and_single_words(self):
        res = self.run_test(ddr.run_ddr, size=1 << 20)
        self.assertVerdict(res, PASS, "1 MB x 5 patterns clean")
        self.assertEqual([r[0] for r in self.m.ddr.runs], [0, 1, 2, 3, 4])
        self.assertEqual({r[2] for r in self.m.ddr.runs}, {1 << 20})
        self.assertEqual(self.m.ddr.mem[0x100], (0x100 * 2654435761) & 0xFFFF_FFFF)   # restored

    def test_bist_error_detail(self):
        self.make(ddr=fb.DdrModel(error_pattern=2))
        res = self.run_test(ddr.run_ddr, size=1 << 20)
        self.assertVerdict(res, FAIL, "BIST HASH: 3 lane errors, first at 0x00123450")
        self.assertIn("xor 0x00000001", self.out.getvalue())

    def test_no_calibration(self):
        self.make(ddr=fb.DdrModel(calib=False))
        self.assertVerdict(self.run_test(ddr.run_ddr), FAIL, "calibration did not complete")


class Sd(BoardCase):
    def test_read_only_report(self):
        res = self.run_test(sd.run_sd, read_lba=5)
        self.assertVerdict(res, PASS, "SanDisk SC64G 7.40 GiB, 2 MBR partition(s)")
        out = self.out.getvalue()
        self.assertIn("FAT32 LBA", out)
        self.assertIn("made 2026-01", out)
        self.assertIn("00000a00  00 01 02 03", out)                  # LBA 5 hexdump at byte 5 x 512
        self.assertFalse(self.m.sd.write_attempted)
        self.assertFalse(self.m.sd.unlock_written)

    def test_no_card(self):
        self.make(sd=fb.default_sd(present=False))
        self.assertVerdict(self.run_test(sd.run_sd), SKIP, "no card answered")

    def test_no_write_path_exists(self):
        self.assertFalse(hasattr(sd, "C_WRITE"))
        self.assertFalse([n for n in dir(sd.SdCard) if "write" in n.lower()])


class Hdmi(BoardCase):
    def test_status_and_frame_rate(self):
        res = self.run_test(hdmi.run_hdmi)
        self.assertVerdict(res, PASS, "720p60 running")
        self.assertIn("left 1000.0 Hz", self.out.getvalue())
        self.assertIn("-18.1 dBFS", self.out.getvalue())

    def test_pattern_and_tone(self):
        self.run_test(hdmi.run_hdmi, pattern="2", tone="on", left_hz=440, right_hz=880)
        self.assertEqual(self.m.hdmi.ctrl & 0x707, 0x207)
        self.assertEqual(self.m.hdmi.inc_l, hdmi.tone_inc(440))
        self.assertAlmostEqual(hdmi.tone_hz(self.m.hdmi.inc_r), 880, places=3)

    def test_cycle_restores(self):
        self.m.hdmi.ctrl = 0x103
        self.run_test(hdmi.run_hdmi, pattern="cycle", dwell=0.1)
        self.assertEqual(self.m.hdmi.ctrl, 0x103)
        shown = {v >> 8 & 7 for a, v in self.board.writes_to(0x3000, 0x3004)}
        self.assertEqual(shown, {0, 1, 2, 3, 4, 5})


class Qsfp(BoardCase):
    def test_ber_and_injection(self):
        res = self.run_test(qsfp.run_qsfp, seconds=10)
        self.assertVerdict(res, PASS, "4 lanes x 10 s PRBS-31 error-free")
        out = self.out.getvalue()
        self.assertIn("< 1.16e-11", out)             # 3 / (10 s x 201.4 MHz x 128 = 2.58e11 bits)
        self.assertIn("inject lane 2: counters moved on [2]", out)

    def test_no_plug_skips_and_pma_passes(self):
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False))
        self.assertVerdict(self.run_test(qsfp.run_qsfp, seconds=1), SKIP, "no plug in J14")
        res = self.run_test(qsfp.run_qsfp, seconds=1, pma=True)
        self.assertVerdict(res, PASS, "(+ PMA loopback)")
        self.assertEqual(self.m.qsfp.loopback, 0)                   # restored

    def test_coupling_reported(self):
        self.run_test(qsfp.run_qsfp, seconds=1)
        self.assertIn("receivers AC-coupled", self.out.getvalue())
        self.make(qsfp=fb.QsfpModel(self.clock, rx_dc=True))
        self.run_test(qsfp.run_qsfp, seconds=1)
        self.assertIn("receivers DC-coupled", self.out.getvalue())

    def test_rate_change_on_a_multi_rate_build(self):
        self.make(qsfp=fb.QsfpModel(self.clock, rate=10_312_500))
        res = self.run_test(qsfp.run_qsfp, seconds=1, rate=1)
        self.assertVerdict(res, PASS)
        self.assertIn("line rate 6.25 Gb/s", self.out.getvalue())
        self.assertIn("built for 6.25000 Gb/s", self.out.getvalue())

    def test_rate_change_refused_by_a_fixed_build(self):
        res = self.run_test(qsfp.run_qsfp, seconds=1, rate=0)
        self.assertVerdict(res, FAIL, "the rate change to 3.125 Gb/s failed: refused")

    def test_rate_change_failure_says_why(self):
        self.make(qsfp=fb.QsfpModel(self.clock, rate=10_312_500, rate_fails=2))
        res = self.run_test(qsfp.run_qsfp, seconds=1, rate=1)
        self.assertVerdict(res, FAIL, "failed: QPLL1 did not lock")

    def test_crossed_lanes(self):
        self.make(qsfp=fb.QsfpModel(self.clock, lane_map=(1, 0, 2, 3)))
        self.assertVerdict(self.run_test(qsfp.run_qsfp, seconds=1), FAIL, "TX lane 0 showed on RX lanes [1]")

    def test_errors_counted_exactly_from_drp(self):
        self.make(qsfp=fb.QsfpModel(self.clock, noisy_lane=3))
        res = self.run_test(qsfp.run_qsfp, seconds=1)
        self.assertVerdict(res, FAIL, "lane 3: 5 bit errors (2 error cycles)")


class QsfpPeerM138(BoardCase):
    """qsfp-peer with a Tang Mega 138K Pro (mega138kpro-sfp) as the far end."""

    def link(self, *legs, rate=10_312_500, m138_rate=10_312_500, msb_first=False, rev=0, pll_lock=True):
        cable = fb.Cable(*legs)
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=rate, cable=cable))
        self.m138 = fb.M138Model(self.clock, cable, rate_kbps=m138_rate, msb_first=msb_first, pll_lock=pll_lock)
        self.peer = m138peer.M138Peer(fb.m138_bridge(self.m138), rev=rev)

    def run_peer(self, seconds=10):
        return self.run_test(qsfp_peer.run_qsfp_peer, self.peer, seconds=seconds)

    def test_lanes_1_and_2_clean_both_ways(self):
        self.link(fb.Leg(1, 0), fb.Leg(2, 1))
        res = self.run_peer()
        self.assertVerdict(res, PASS, "QSFP lanes 1, 2 error-free both ways")
        out = self.out.getvalue()
        self.assertIn("138K lane 0 <-> QSFP lane 1", out)
        self.assertIn("138K lane 1 <-> QSFP lane 2", out)
        self.assertIn("138K Pro: SerDes PRBS peer at 10.3125 Gb/s", out)
        self.assertIn("-- into the QSFP lanes (138K Pro TX -> XCKU5P RX) --", out)
        # a PMA reset, not a PCS one: only that makes a falsely locked Gowin CDR acquire
        self.assertEqual(self.m138.last_reset, 0x2)

    def test_polarity_found_and_restored(self):
        self.link(fb.Leg(1, 0, ku_to_z_inv=True), fb.Leg(2, 1, z_to_ku_inv=True))
        res = self.run_peer()
        self.assertVerdict(res, PASS)
        out = self.out.getvalue()
        self.assertIn("138K lane 0 receives QSFP lane 1 inverted", out)
        self.assertIn("QSFP lane 2 receives 138K lane 1 inverted", out)
        self.assertEqual(self.m138.cfg, 0)                        # restored

    def test_word_errors_counted(self):
        self.link(fb.Leg(1, 0, ku_to_z_errors=7), fb.Leg(2, 1))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "QSFP lane 1 -> 138K lane 0: 7 word errors")

    def test_other_rate_build_is_refused(self):
        self.link(fb.Leg(1, 0), m138_rate=3_125_000)
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "the 138K Pro's bitstream runs at 3.125 Gb/s, not 10.3125")
        self.assertIn("build.sh prog 10", res.failures[0])

    def test_msb_first_serdes_needs_rev(self):
        self.link(fb.Leg(1, 0), msb_first=True)
        self.assertVerdict(self.run_peer(), FAIL, "nothing crossed the breakout")
        self.link(fb.Leg(1, 0), msb_first=True, rev=1)
        self.assertVerdict(self.run_peer(), PASS, "QSFP lanes 1 error-free both ways")

    def test_no_reference_clock(self):
        self.link(fb.Leg(1, 0), pll_lock=False)
        self.assertVerdict(self.run_peer(), FAIL, "SerDes PLLs are not locked")

    def test_wrong_design_on_the_port(self):
        self.link(fb.Leg(1, 0))
        self.m138.rd = lambda off: 0x1234_5678
        self.assertVerdict(self.run_peer(), FAIL, "design ID reads 0x12345678")


class ZynqM138(BoardCase):
    """zynq-m138: the Zynq's SFP cages against the 138K Pro's, direct cables."""

    def link(self, **kw):
        self.dl = fb.DirectLink(self.clock, **kw)
        self.z = zynqpeer.ZynqPeer(fb.FakeSsh(self.dl.z, self.clock))
        self.mp = m138peer.M138Peer(fb.m138_bridge(self.dl.m))

    def run_link(self, seconds=60):
        self.out = io.StringIO()
        res = Result("zynq-m138", out=self.out)
        zynq_m138.run_zynq_m138(res, self.z, self.mp, seconds=seconds)
        return res

    def test_two_links_clean(self):
        self.link()
        res = self.run_link()
        self.assertVerdict(res, PASS, "SFP1 <-> 138K lane 0, SFP2 <-> 138K lane 1 error-free both ways")
        out = self.out.getvalue()
        self.assertIn("6.25 Gb/s (the 138K Pro's build)", out)
        self.assertIn("(3 x 20 s)", out)                   # windows the Zynq's counters can hold at 6.25
        self.assertEqual(self.dl.z.rate, 1)                 # the Zynq was put at the 138K Pro's rate
        self.assertEqual(self.dl.m.last_reset, 0x2)         # the 138K Pro's receivers got a PMA reset

    def test_crossed_cables_and_polarity(self):
        self.link(pairs=((0, 1), (1, 0)), z_to_m_inv={0}, m_to_z_inv={0})
        res = self.run_link()
        self.assertVerdict(res, PASS, "SFP1 <-> 138K lane 1, SFP2 <-> 138K lane 0")
        out = self.out.getvalue()
        self.assertIn("138K lane 1 receives the pattern, inverted", out)
        self.assertIn("SFP2 receives the pattern, inverted", out)

    def test_errors_one_way(self):
        self.link(z_to_m_errors={1: 5})
        res = self.run_link()
        self.assertVerdict(res, FAIL, "SFP2 -> 138K lane 1: 45 error bits")

    def test_one_direction_dead(self):
        self.link(dead={("z", 1)})
        res = self.run_link()
        self.assertVerdict(res, FAIL, "138K lane 1 -> SFP2 works, but SFP2 does not reach 138K lane 1")

    def test_nothing_plugged(self):
        self.link(dead={("z", 0), ("z", 1), ("m", 0), ("m", 1)})
        self.assertVerdict(self.run_link(), FAIL, "nothing crosses in either direction")

    def test_3_125(self):
        self.link(m_rate_kbps=3_125_000)
        res = self.run_link(seconds=100)
        self.assertVerdict(res, PASS, "3.125 Gb/s")
        self.assertEqual(self.dl.z.rate, 0)
        self.assertIn("(2 x 50 s)", self.out.getvalue())


class QsfpPeer(BoardCase):
    """qsfp-peer: the QSFP lanes against a Zynq's SFP cages through a breakout."""

    def link(self, *legs, rate=10_312_500, zynq_rate=0, operating=True):
        cable = fb.Cable(*legs)
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=rate, cable=cable))
        self.zynq = fb.ZynqGtxModel(self.clock, cable, rate=zynq_rate, operating=operating)
        self.peer = zynqpeer.ZynqPeer(fb.FakeSsh(self.zynq, self.clock))

    def run_peer(self, seconds=10):
        return self.run_test(qsfp_peer.run_qsfp_peer, self.peer, seconds=seconds)

    def test_two_legs_clean_both_ways(self):
        self.link(fb.Leg(0, 0), fb.Leg(1, 1))
        res = self.run_peer()
        self.assertVerdict(res, PASS, "QSFP lanes 0, 1 error-free both ways")
        out = self.out.getvalue()
        self.assertIn("SFP1 <-> QSFP lane 0", out)
        self.assertIn("SFP2 <-> QSFP lane 1", out)
        self.assertIn("lanes 2, 3 not tested", out)
        self.assertEqual(self.zynq.rate, 2)                  # the peer was put at 10.3125 Gb/s

    def test_legs_on_the_other_lanes(self):
        self.link(fb.Leg(3, 0), fb.Leg(2, 1))
        res = self.run_peer()
        self.assertVerdict(res, PASS, "QSFP lanes 2, 3 error-free both ways")
        self.assertIn("SFP1 <-> QSFP lane 3", self.out.getvalue())

    def test_polarity_found_in_each_direction(self):
        self.link(fb.Leg(0, 0, ku_to_z_inv=True), fb.Leg(1, 1, z_to_ku_inv=True))
        res = self.run_peer()
        self.assertVerdict(res, PASS)
        out = self.out.getvalue()
        self.assertIn("SFP1 receives QSFP lane 0 inverted", out)
        self.assertIn("QSFP lane 1 receives SFP2 inverted", out)
        self.assertEqual(self.m.qsfp.pol, 0)                  # restored
        self.assertEqual(self.zynq.rxpol(0), 0)

    def test_one_direction_dead(self):
        self.link(fb.Leg(0, 0, ku_to_z=False), fb.Leg(1, 1))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "SFP1: SFP1 -> QSFP lane 0 works, but no QSFP lane reaches SFP1")

    def test_other_direction_dead(self):
        self.link(fb.Leg(0, 0), fb.Leg(1, 1, z_to_ku=False))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "SFP2: QSFP lane 1 -> SFP2 works, but SFP2 reaches no QSFP lane")

    def test_errors_out_of_the_qsfp_lane(self):
        self.link(fb.Leg(0, 0, ku_to_z_errors=5), fb.Leg(1, 1))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "QSFP lane 0 -> SFP1: 5 word errors")
        self.assertEqual(len(res.failures), 1, res.failures)          # the noise is the only failure:
        for leg in ("SFP1 <-> QSFP lane 0", "SFP2 <-> QSFP lane 1"):  # both legs are still mapped
            self.assertIn(leg, self.out.getvalue())

    def test_a_heavily_erring_leg_is_still_found_and_measured(self):
        self.link(fb.Leg(0, 0), fb.Leg(1, 1, ku_to_z_errors=10_000_000))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "QSFP lane 1 -> SFP2: 10000000 word errors")
        self.assertEqual(len(res.failures), 1, res.failures)
        for leg in ("SFP1 <-> QSFP lane 0", "SFP2 <-> QSFP lane 1"):
            self.assertIn(leg, self.out.getvalue())

    def test_errors_into_the_qsfp_lane(self):
        cable = fb.Cable(fb.Leg(0, 0), fb.Leg(1, 1))
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, cable=cable, noisy_lane=1))
        self.zynq = fb.ZynqGtxModel(self.clock, cable)
        self.peer = zynqpeer.ZynqPeer(fb.FakeSsh(self.zynq, self.clock))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "SFP2 -> QSFP lane 1: 5 bit errors")
        self.assertEqual(len(res.failures), 1, res.failures)
        for leg in ("SFP1 <-> QSFP lane 0", "SFP2 <-> QSFP lane 1"):
            self.assertIn(leg, self.out.getvalue())

    def test_crossed_leg(self):
        self.link(fb.Leg(0, 0, z_to_ku_lane=2), fb.Leg(1, 1))
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "SFP1 receives QSFP lane 0 but transmits into QSFP lane 2")

    def test_nothing_connected(self):
        self.link()
        res = self.run_peer()
        self.assertVerdict(res, FAIL, "nothing crossed the breakout")

    def test_one_leg_only(self):
        self.link(fb.Leg(2, 1))
        res = self.run_peer()
        self.assertVerdict(res, PASS, "QSFP lanes 2 error-free both ways")
        self.assertIn("SFP1: nothing either way", self.out.getvalue())

    def test_lower_rates_set_the_peer_to_match(self):
        for kbps, code, gbps in ((6_250_000, 1, "6.25"), (3_125_000, 0, "3.125")):
            self.link(fb.Leg(0, 0), fb.Leg(1, 1), rate=kbps, zynq_rate=2)
            res = self.run_peer()
            self.assertVerdict(res, PASS, f"QSFP lanes 0, 1 error-free both ways through the breakout (10 s, "
                                          f"PRBS-31, {gbps} Gb/s)")
            self.assertEqual(self.zynq.rate, code)

    def test_all_rates_on_a_multi_rate_build(self):
        cable = fb.Cable(fb.Leg(0, 0), fb.Leg(1, 1))
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, cable=cable))
        self.zynq = fb.ZynqGtxModel(self.clock, cable, rate=2)
        self.peer = zynqpeer.ZynqPeer(fb.FakeSsh(self.zynq, self.clock))
        res = self.run_test(qsfp_peer.run_qsfp_peer_rates, self.peer, rates=(0, 1, 2), seconds=2)
        self.assertVerdict(res, PASS, "3.125 Gb/s PASS, 6.25 Gb/s PASS, 10.3125 Gb/s PASS")
        out = self.out.getvalue()
        for gbps in ("3.125", "6.25", "10.3125"):
            self.assertIn(f"-- 2 s of PRBS-31 at {gbps} Gb/s --", out)
        self.assertEqual(self.m.qsfp.RATE, 10_312_500)      # left at 10.3125
        self.assertEqual(self.zynq.rate, 2)

    def test_a_lower_rate_run_returns_to_10g(self):
        cable = fb.Cable(fb.Leg(0, 0))
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, cable=cable))
        self.zynq = fb.ZynqGtxModel(self.clock, cable, rate=2)
        self.peer = zynqpeer.ZynqPeer(fb.FakeSsh(self.zynq, self.clock))
        res = self.run_test(qsfp_peer.run_qsfp_peer_rates, self.peer, rates=(1,), seconds=2)
        self.assertVerdict(res, PASS, "6.25 Gb/s PASS")
        self.assertEqual(self.m.qsfp.RATE, 10_312_500)

    def test_all_rates_reports_each_rate(self):
        cable = fb.Cable(fb.Leg(0, 0), fb.Leg(1, 1, ku_to_z_errors=10_000_000))
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, cable=cable))
        self.zynq = fb.ZynqGtxModel(self.clock, cable, rate=2)
        self.peer = zynqpeer.ZynqPeer(fb.FakeSsh(self.zynq, self.clock))
        res = self.run_test(qsfp_peer.run_qsfp_peer_rates, self.peer, rates=(0, 2), seconds=2)
        self.assertVerdict(res, FAIL, "3.125 Gb/s: QSFP lane 1 -> SFP2")
        self.assertIn("3.125 Gb/s FAIL, 10.3125 Gb/s FAIL", self.out.getvalue())

    def test_wrong_rate_skips(self):
        self.link(fb.Leg(0, 0), rate=25_781_250)
        self.assertVerdict(self.run_peer(), SKIP, "build.sh synth 10")

    def test_peer_pl_not_operating_fails(self):
        self.link(fb.Leg(0, 0), operating=False)
        self.assertVerdict(self.run_peer(), FAIL, "PL is not operating")

    def test_window_is_capped_below_the_peer_counter_saturation(self):
        self.link(fb.Leg(0, 0))
        res = self.run_peer(seconds=60)
        self.assertVerdict(res, PASS)
        self.assertIn("15 s of PRBS-31", self.out.getvalue())


class EyeScan(BoardCase):
    def eye_board(self, eyes, rate=3_125_000):
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, eyes=eyes))
        qsfp.set_rate(self.br, {3_125_000: 0, 6_250_000: 1, 10_312_500: 2}[rate])

    def test_open_eye_and_closed_eye(self):
        self.eye_board([None, None, (0.3, 60), None])
        res = self.run_test(eyescan.run_eyescan, lanes=(2, 3), cols=9, rows=9)
        self.assertVerdict(res, FAIL, "lane 3: no open eye")
        out = self.out.getvalue()
        self.assertIn("lane 2 at 3.125 Gb/s (DFE", out)
        self.assertIn("lane 2: eye open 0.50 UI wide", out)
        self.assertEqual(self.m.qsfp.es_resets, 1)                  # enabled, then one RX reset
        for lane in (2, 3):
            mem = self.m.qsfp.drp_mem[lane]
            self.assertEqual(mem[0x03C] & 0x7FF, 0x300 | 3)           # scan + error detect on, prescale 3
            self.assertEqual([mem[a] for a in (0x049, 0x04A, 0x04B, 0x04C, 0x04D)],
                             [0xFFFF, 0xFFFF, 0xFFFF, 0, 0])          # 32-bit internal width: [79:48]
            self.assertTrue(all(mem[a] == 0xFFFF for a in range(0x0F1, 0x0F6)))
            self.assertTrue(all(mem[a] == 0xFFFF for a in (*range(0x044, 0x049), *range(0x0EC, 0x0F1))))
            self.assertEqual(mem[0x03C] >> 10, 0)                     # left stopped

    def test_horizontal_span_follows_the_divider(self):
        # the same eye in UI must measure the same at every rate
        for rate in (10_312_500, 6_250_000, 3_125_000):
            self.eye_board([(0.3, 60)] * 4, rate=rate)
            res = self.run_test(eyescan.run_eyescan, lanes=(0,), cols=9, rows=9)
            self.assertVerdict(res, PASS, "lane 0: eye open 0.50 UI wide")


class Ethernet(BoardCase):
    def test_status(self):
        self.assertVerdict(self.run_test(eth.run_eth_status), PASS, "gigabit link up, traffic seen")

    def test_status_no_link(self):
        self.make(eth_link=False)
        self.assertVerdict(self.run_test(eth.run_eth_status), SKIP, "no gigabit link")

    def test_dhcp_dora(self):
        res = self.run_test(eth.run_eth_dhcp)
        self.assertVerdict(res, PASS, "lease 192.168.1.77")
        self.assertEqual(self.m.peer.dhcp_seen, [1, 3])             # DISCOVER, REQUEST
        out = self.out.getvalue()
        for want in ("DHCPOFFER 192.168.1.77", "router       192.168.1.1", "DNS          8.8.8.8, 1.1.1.1",
                     "lease        3600 s"):
            self.assertIn(want, out)

    def test_ping_on_link_and_via_gateway(self):
        res = self.run_test(eth.run_eth_ping, "192.168.1.50", count=3, ip="192.168.1.99", gw="192.168.1.1")
        self.assertVerdict(res, PASS, "3/3 replies")
        res = self.run_test(eth.run_eth_ping, "8.8.8.8", count=2)           # address by DHCP
        self.assertVerdict(res, PASS, "8.8.8.8: 2/2 replies")
        self.assertIn("(gateway)", self.out.getvalue())

    def test_ping_no_answer(self):
        res = self.run_test(eth.run_eth_ping, "192.168.1.66", count=1, ip="192.168.1.99")
        self.assertVerdict(res, FAIL, "no ARP reply from 192.168.1.66")

    def test_serve_answers_arp_and_ping(self):
        board_ip = bytes([192, 168, 1, 99])
        mac = self.m.eth.mac
        self.m.eth.inject = [(self.clock.now + 1.0, self.m.peer.arp_request(board_ip)),
                             (self.clock.now + 1.5, self.m.peer.ping_request(bytes(mac), board_ip, 1)),
                             (self.clock.now + 2.0, self.m.peer.ping_request(bytes(mac), board_ip, 2))]
        res = self.run_test(eth.run_eth_serve, ip="192.168.1.99", seconds=5)
        self.assertVerdict(res, PASS, "192.168.1.99: 2 pings answered")
        self.assertVerdict(self.run_test(eth.run_eth_serve, ip="192.168.1.99", seconds=2), SKIP, "nobody pinged")
        replies = [f for f in self.m.peer.sent if f[12:14] == b"\x08\x00" and f[34] == 0]
        self.assertEqual(len(replies), 2)
        self.assertEqual(fb._csum(replies[0][34:]), 0)
        self.assertEqual(replies[0][42:], b"hello ku5p")
        arp_replies = [f for f in self.m.peer.sent if f[12:14] == b"\x08\x06" and f[21] == 2]
        self.assertEqual(len(arp_replies), 1)

    def test_bad_frame_is_released_unread(self):
        self.m.eth.deliver(b"\xff" * 60, bad=True)
        nic = eth.Emac(self.br)
        self.assertIsNone(nic.recv())
        self.assertEqual((nic.rx_bad, len(self.m.eth.ring)), (1, 0))


class Cli(BoardCase):
    def run_cli(self, *argv, found=("FAKE0", "FAKE1")):
        spec = importlib.util.spec_from_file_location(
            "ku5p_cli", os.path.join(os.path.dirname(__file__), "..", "ku5p.py"))
        cli = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(cli)
        opened = iter([self.br, Bridge(fb.FakeSerial(self.board))])
        out = io.StringIO()
        def find():
            if isinstance(found, Exception):
                raise found
            return found
        with mock.patch.object(cli, "_open", lambda name: next(opened)), mock.patch("sys.stdout", out),                 mock.patch.object(cli.ports, "find", find), mock.patch.object(cli.ports, "partner", lambda d: None):
            code = cli.main(list(argv))
        return code, out.getvalue()

    def test_qsfp_peer_command(self):
        cable = fb.Cable(fb.Leg(0, 0), fb.Leg(1, 1))
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, cable=cable))
        ssh = fb.FakeSsh(fb.ZynqGtxModel(self.clock, cable), self.clock)
        hosts = []
        with mock.patch("ku5p.zynqpeer.ssh_runner", lambda host, key=None: hosts.append((host, key)) or ssh):
            code, text = self.run_cli("qsfp-peer", "--zynq", "root@zynq", "--seconds", "2")
        self.assertEqual(code, 0, text)
        self.assertEqual(hosts, [("root@zynq", None)])
        self.assertIn("qsfp-peer: PASS -- QSFP lanes 0, 1 error-free both ways", text)

    def test_qsfp_peer_m138_rate_all_is_refused(self):
        opened = []
        with mock.patch("ku5p.m138peer.M138Peer.open", lambda port, rev=0: opened.append(port)):
            code, text = self.run_cli("qsfp-peer", "--m138", "COM99", "--rate", "all")
        self.assertEqual(code, 1, text)
        self.assertIn("--rate all needs --zynq", text)
        self.assertEqual(opened, [])

    def test_qsfp_peer_m138_closes_its_port(self):
        cable = fb.Cable(fb.Leg(1, 0), fb.Leg(2, 1))
        self.make(qsfp=fb.QsfpModel(self.clock, plug=False, rate=10_312_500, cable=cable))
        peer = m138peer.M138Peer(fb.m138_bridge(fb.M138Model(self.clock, cable)))
        closed = []
        peer.br.close = lambda: closed.append(True)
        with mock.patch("ku5p.m138peer.M138Peer.open", lambda port, rev=0: peer):
            code, text = self.run_cli("qsfp-peer", "--m138", "COM99", "--seconds", "2")
        self.assertEqual(code, 0, text)
        self.assertEqual(closed, [True])

    def test_eyescan_zynq_regbase(self):
        bases = []
        class Peer:
            def __init__(self, run, regbase=0x8010_0000):
                bases.append(regbase)
            def check(self):
                raise zynqpeer.PeerError("no design")
        with mock.patch("ku5p.zynqpeer.ssh_runner", lambda host, key=None: None),                 mock.patch("ku5p.zynqpeer.ZynqPeer", Peer):
            code, text = self.run_cli("eyescan", "--zynq", "root@zynq", "--regbase", "0x40000000")
        self.assertEqual(code, 1, text)
        self.assertEqual(bases, [0x4000_0000])

    def test_no_cp2105_found(self):
        code, text = self.run_cli("info", found=ports.PortError("no CP2105 (USB 10C4:EA70) found"))
        self.assertEqual(code, 1, text)
        self.assertIn("info: FAIL -- no CP2105", text)

    def test_both_ports_without_a_known_partner_skips(self):
        code, text = self.run_cli("--port", "COM99", "both-ports")
        self.assertIn("both-ports: SKIP -- the other port of COM99 is not known", text)

    def test_all(self):
        code, text = self.run_cli("all", "--ddr-size", "1M", "--qsfp-seconds", "1")
        self.assertIn("== summary ==", text)
        self.assertEqual(code, 0, text)
        self.assertIn("all: PASS", text)
        for name in ("info", "both-ports", "eeprom", "sd", "qsfp", "eth"):
            self.assertRegex(text, rf"\n  {name}\s+PASS")
        self.assertNotIn("eeprom-write", text)
        # nothing destructive happened
        self.assertEqual(self.m.u4.writes + self.m.u16.writes + self.m.u25.writes, 0)
        self.assertFalse(self.m.sd.write_attempted or self.m.sd.unlock_written)
        self.assertLessEqual(set(self.m.qspi.opcodes), flash.SAFE_OPCODES)

    def test_all_with_eeprom_write_still_spares_u16(self):
        self.make(u16_wp=False)                  # a U16 write would stick, so it would show
        with tempfile.TemporaryDirectory() as d:
            cwd = os.getcwd()
            os.chdir(d)                           # the backup directory lands here
            try:
                code, text = self.run_cli("all", "--with-eeprom-write", "--ddr-size", "1M",
                                          "--qsfp-seconds", "1")
            finally:
                os.chdir(cwd)
        self.assertEqual(code, 0, text)
        self.assertRegex(text, r"\n  eeprom-write\s+PASS")
        self.assertGreater(self.m.u25.writes, 0)
        self.assertEqual(self.m.u16.writes, 0)

    def test_single_command_verdict_and_exit_code(self):
        self.make(ds18b20=False)
        code, text = self.run_cli("temp")
        self.assertEqual(code, 2)
        self.assertTrue(text.rstrip().splitlines()[-1].startswith("temp: SKIP -- no presence pulse"))

    def test_wrong_design_answers(self):
        self.br.port.id = 0x1234_5678
        code, text = self.run_cli("info")
        self.assertEqual(code, 1)
        self.assertIn("not ku5p_board", text)


if __name__ == "__main__":
    unittest.main()
