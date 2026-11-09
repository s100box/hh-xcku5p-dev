#!/usr/bin/env python3
# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""ku5p -- test every peripheral of the XCKU5P board running ku5p_board.

The FPGA has no processor; this talks to its register bus through the UART
bridge on either CP2105 port (921,600 baud). Each subcommand prints a report
and ends with one line ``<test>: PASS|FAIL|SKIP``; the exit code is 0 / 1 / 2.
See tools/README.md.
"""

from __future__ import annotations

import argparse
import sys
import traceback

from ku5p import (baro, ddc, ddr, ds18b20, eeprom, eth, eyescan, fanbeep, flash, freq, gpio, hdmi, m138peer, netpkt,
                  ports, qsfp, qsfp_peer, sd, sysinfo, sysmon, zynq_m138, zynqpeer)
from ku5p.bridge import DESIGN_ID, Bridge, BridgeError
from ku5p.report import EXIT_CODE, FAIL, PASS, SKIP, Result


def _open(name: str) -> Bridge:
    br = Bridge.open(name)
    br.port.reset_input_buffer()
    return br


# ---- one function per subcommand: (args, bridge, result) -------------------------
def c_info(a, br, res):
    sysinfo.run_info(br, res, clear=a.clear)


def c_both_ports(a, br, res):
    if a.port2 is None:
        res.skip(f"the other port of {a.port} is not known; name it with --port2")
        return
    try:
        br2 = _open(a.port2)
    except Exception as e:  # pyserial raises its own SerialException
        res.skip(f"cannot open {a.port2}: {e}")
        return
    try:
        sysinfo.run_both_ports(br, br2, res, iters=a.rounds)
    finally:
        br2.close()


def c_leds(a, br, res):
    gpio.run_leds(br, res, step=a.step)


def c_keys(a, br, res):
    if a.wait:
        gpio.run_keys_interactive(br, res, a.timeout)
    else:
        gpio.run_keys(br, res)


def c_dip(a, br, res):
    if a.wait:
        gpio.run_keys_interactive(br, res, a.timeout, keys=False)
    else:
        gpio.run_dip(br, res)


def c_pmod(a, br, res):
    gpio.run_pmod(br, res, loop=a.loop)


def c_misc(a, br, res):
    gpio.run_misc(br, res)


def c_freq(a, br, res):
    freq.run_freq(br, res)


def c_fan(a, br, res):
    fanbeep.run_fan(br, res, settle_windows=a.settle)


def c_beep(a, br, res):
    fanbeep.run_beep(br, res, hz=a.hz, ms=a.ms)


def c_sysmon(a, br, res):
    sysmon.run_sysmon(br, res)


def c_eeprom(a, br, res):
    if a.write_test:
        eeprom.run_write_test(br, res, save_dir=a.save, wp_check=getattr(a, "wp_check", True))
    else:
        eeprom.run_eeprom(br, res, save_dir=a.save, show=not a.no_dump)


def c_baro(a, br, res):
    baro.run_baro(br, res, part=getattr(a, 'part', 'MS5607'))


def c_temp(a, br, res):
    ds18b20.run_temp(br, res)


def c_flash(a, br, res):
    flash.run_flash(br, res)


def c_ddr(a, br, res):
    size = ddr.SIZE_1G if a.full else ddr.parse_size(a.size)
    ddr.run_ddr(br, res, size=size, seed=a.seed)


def c_sd(a, br, res):
    sd.run_sd(br, res, read_lba=a.read, count=a.count)


def c_ddc(a, br, res):
    ddc.run_ddc(br, res)


def c_hdmi(a, br, res):
    hdmi.run_hdmi(br, res, pattern=a.pattern, tone=a.tone, left_hz=a.left_hz, right_hz=a.right_hz,
                  solid=a.solid, dwell=a.dwell)


def c_qsfp(a, br, res):
    rate = qsfp.RATE_CODE[a.rate] if getattr(a, "rate", None) else None
    qsfp.run_qsfp(br, res, seconds=a.seconds, pma=a.pma, rate=rate)


def c_qsfp_peer(a, br, res):
    if bool(a.zynq) == bool(a.m138):
        res.fail("name one far end: --zynq USER@HOST or --m138 PORT")
        return
    if a.m138 and a.rate == "all":
        res.fail("--rate all needs --zynq: a 138K Pro bitstream runs at one line rate "
                 "(mega138kpro-sfp: fpga/build.sh prog 3|6)")
        return
    if a.zynq:
        peer = zynqpeer.ZynqPeer(zynqpeer.ssh_runner(a.zynq, key=a.ssh_key), regbase=a.regbase)
    else:
        try:
            peer = m138peer.M138Peer.open(a.m138, rev=a.m138_rev)
        except OSError as e:
            res.fail(f"cannot open the 138K Pro's port {a.m138}: {e}")
            return
    try:
        if a.rate is None:
            qsfp_peer.run_qsfp_peer(br, res, peer, seconds=a.seconds)
        else:
            rates = (0, 1, 2) if a.rate == "all" else (qsfp.RATE_CODE[a.rate],)
            qsfp_peer.run_qsfp_peer_rates(br, res, peer, rates=rates, seconds=a.seconds)
    finally:
        if a.m138:
            peer.br.close()


def c_zynq_m138(a, br, res):
    z = zynqpeer.ZynqPeer(zynqpeer.ssh_runner(a.zynq, key=a.ssh_key), regbase=a.regbase)
    try:
        m = m138peer.M138Peer.open(a.m138)
    except OSError as e:
        res.fail(f"cannot open the 138K Pro's port {a.m138}: {e}")
        return
    try:
        zynq_m138.run_zynq_m138(res, z, m, seconds=a.seconds)
    finally:
        m.br.close()


def c_eyescan(a, br, res):
    if a.rate:
        try:
            qsfp.set_rate(br, qsfp.RATE_CODE[a.rate])
        except qsfp.RateError as e:
            res.fail(f"the rate change failed: {e}")
            return
    if a.zynq:
        # Put the far end at the same rate, sending PRBS-31, so there is a
        # signal to scan.
        rate = br.rd(qsfp.Q(qsfp.RATE))
        peer = zynqpeer.ZynqPeer(zynqpeer.ssh_runner(a.zynq, key=a.ssh_key), regbase=a.regbase)
        try:
            peer.check()
            peer.set_rate(zynqpeer.RATE_CODE[rate])
            peer.configure()
        except (zynqpeer.PeerError, KeyError) as e:
            res.fail(f"the Zynq could not be set to {rate / 1e6:g} Gb/s: {e}")
            return
    lanes = tuple(int(x) for x in a.lanes.split(","))
    eyescan.run_eyescan(br, res, lanes=lanes, cols=a.cols, rows=a.rows, prescale=a.prescale)


def c_eth(a, br, res):
    mac = netpkt.mac_bytes(a.mac)
    if a.action == "status":
        eth.run_eth_status(br, res)
    elif a.action == "dhcp":
        eth.run_eth_dhcp(br, res, mac=mac, release=a.release)
    elif a.action == "ping":
        if not a.target:
            raise ValueError("eth ping needs a target address")
        eth.run_eth_ping(br, res, a.target, count=a.count, ip=a.ip, mask=a.mask, gw=a.gw, mac=mac)
    elif a.action == "serve":
        eth.run_eth_serve(br, res, ip=a.ip, mask=a.mask, gw=a.gw, seconds=a.seconds, mac=mac)


# ---- all ------------------------------------------------------------------------------
# Every non-destructive, non-interactive test. None of them writes the SD card,
# the flash or U16; the EEPROM write test joins only with --with-eeprom-write.
def all_tests(a):
    ns = argparse.Namespace
    tests = [
        ("info", c_info, ns(clear=False)),
        ("both-ports", c_both_ports, ns(port2=a.port2, rounds=100)),
        ("leds", c_leds, ns(step=0.1)),
        ("keys", c_keys, ns(wait=False)),
        ("dip", c_dip, ns(wait=False)),
        ("pmod", c_pmod, ns(loop=None)),
        ("misc", c_misc, ns()),
        ("freq", c_freq, ns()),
        ("fan", c_fan, ns(settle=3)),
        ("beep", c_beep, ns(hz=880.0, ms=100)),
        ("sysmon", c_sysmon, ns()),
        ("eeprom", c_eeprom, ns(write_test=False, save=None, no_dump=True)),
        ("baro", c_baro, ns()),
        ("temp", c_temp, ns()),
        ("flash", c_flash, ns()),
        ("ddr", c_ddr, ns(full=False, size=a.ddr_size, seed=0x1234_5678)),
        ("sd", c_sd, ns(read=None, count=1)),
        ("hdmi", c_hdmi, ns(pattern=None, tone=None, left_hz=None, right_hz=None, solid=None, dwell=0)),
        ("qsfp", c_qsfp, ns(seconds=a.qsfp_seconds, pma=False)),
        ("eth", c_eth, ns(action="status", mac=netpkt.mac_str(eth.DEFAULT_MAC))),
    ]
    if a.with_eeprom_write:
        # U16 is never written from `all`, not even the one-byte WP probe
        tests.insert(12, ("eeprom-write", c_eeprom, ns(write_test=True, save=None, no_dump=True, wp_check=False)))
    return tests


def run_one(name, fn, args, br, out=None) -> Result:
    res = Result(name, out=out)
    try:
        fn(args, br, res)
    except (IOError, TimeoutError, ValueError) as e:     # BridgeError and the device errors are IOErrors
        res.fail(f"{type(e).__name__}: {e}")
        _recover(br)
    except Exception as e:  # a bug in this tool: keep `all` going, show where
        traceback.print_exc()
        res.fail(f"internal error {type(e).__name__}: {e}")
        _recover(br)
    return res


def _recover(br):
    try:
        br.resync()
    except Exception:
        pass


def c_all(a, br, _res, out=None) -> int:
    out = out or sys.stdout
    rows = []
    for name, fn, args in all_tests(a):
        print(f"\n== {name} ==", file=out, flush=True)
        res = run_one(name, fn, args, br, out)
        res.finish()
        rows.append((name, res.verdict, res.one_line))
    print("\n== summary ==", file=out)
    w = max(len(r[0]) for r in rows)
    for name, verdict, line in rows:
        print(f"  {name:<{w}}  {verdict:<4}  {line}", file=out)
    verdicts = [r[1] for r in rows]
    overall = FAIL if FAIL in verdicts else PASS       # a SKIP is an absent part, not a failure
    counts = ", ".join(f"{verdicts.count(v)} {v}" for v in (PASS, FAIL, SKIP))
    print(f"all: {overall} -- {counts}", file=out, flush=True)
    return EXIT_CODE[overall]


# ---- argument parsing -------------------------------------------------------------------
def build_parser() -> argparse.ArgumentParser:
    """Define commands without opening a bridge or touching board registers."""
    p = argparse.ArgumentParser(prog="ku5p", description=__doc__.split("\n\n")[0],
                                formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--port", help="serial port of a CP2105 bridge, e.g. COM11 or /dev/ttyUSB0 "
                   "(default: the Standard port of the one CP2105 attached)")
    p.add_argument("--port2", help="the other CP2105 port, for both-ports (default: the other port of "
                   "--port's CP2105)")
    sub = p.add_subparsers(dest="cmd", required=True, metavar="command")

    def add(name, fn, help_):
        s = sub.add_parser(name, help=help_, description=help_)
        s.set_defaults(fn=fn)
        return s

    s = add("info", c_info, "ID, version, build time, uptime, status bits, bus stickies")
    s.add_argument("--clear", action="store_true", help="clear the bus timeout/unmapped stickies afterwards")
    s = add("both-ports", c_both_ports, "ping on both ports, then concurrent bursts through the arbiter")
    s.add_argument("--rounds", type=int, default=200, help="command pairs per port (default 200)")
    s = add("leds", c_leds, "walk a 1 across LD0-LD7 in register mode, then restore auto mode")
    s.add_argument("--step", type=float, default=0.25, help="seconds per LED (default 0.25)")
    s = add("keys", c_keys, "K1-K4 live/debounced/counters; --wait: press each key, flip each DIP")
    s.add_argument("--wait", action="store_true", help="interactive: operator presses and flips")
    s.add_argument("--timeout", type=float, default=15.0, help="seconds per prompt (default 15)")
    s = add("dip", c_dip, "DIP switch live/debounced; --wait: flip each switch")
    s.add_argument("--wait", action="store_true", help="interactive: operator flips each switch")
    s.add_argument("--timeout", type=float, default=15.0, help="seconds per prompt (default 15)")
    s = add("pmod", c_pmod, "PMOD input levels; --loop A:B drives A and reads B (jumper test)")
    s.add_argument("--loop", metavar="A:B", help="e.g. PMOD0_0:PMOD0_1 (pins as PMODx_k, x_k or 0-31)")
    add("misc", c_misc, "PCIe PERST#, the unlabeled bank-84 pins W14/Y13/AA13, HDMI HPD")
    add("freq", c_freq, "every frequency counter channel: Hz, ppm, dead or absent")
    s = add("fan", c_fan, "fan duty sweep with tach readings, force-off, restore full speed")
    s.add_argument("--settle", type=int, default=3, help="one-second tach windows per step (default 3)")
    s = add("beep", c_beep, "play a short scale on the buzzer, or one tone")
    s.add_argument("--hz", type=float, help="one tone at this frequency instead of the scale")
    s.add_argument("--ms", type=int, default=150, help="milliseconds per note (default 150)")
    add("sysmon", c_sysmon, "die temperature and VCCINT/VCCAUX/VCCBRAM with min/max")
    s = add("eeprom", c_eeprom, "scan the three I2C buses; dump U4, U16, U25; --write-test")
    s.add_argument("--save", metavar="DIR", help="save each dump as DIR/<ref>_<part>_<addr>.bin")
    s.add_argument("--no-dump", action="store_true", help="scan and read, but do not print the hexdumps")
    s.add_argument("--write-test", action="store_true",
                   help="save all dumps, then write/verify/restore the last page of U25 and U4 and "
                        "check that U16's write protection holds")
    add("baro", c_baro, "barometer (behaves as an MS5607): PROM + CRC4, D1/D2 at OSR 4096, hPa and degC")
    add("temp", c_temp, "DS18B20 on J11: ROM, CONVERT T, scratchpad, CRC8, degC")
    add("flash", c_flash, "configuration flash: JEDEC ID, SFDP, bitstream sync word (read only)")
    s = add("ddr", c_ddr, "DDR4: calibration, single-word access, BIST of every pattern with MB/s")
    s.add_argument("--size", default="64M", help="BIST length, e.g. 64M, 256M, 1G (default 64M)")
    s.add_argument("--full", action="store_true", help="the whole 1 GB")
    s.add_argument("--seed", type=lambda x: int(x, 0), default=0x1234_5678,
                   help="HASH pattern seed (default 0x12345678)")
    s = add("sd", c_sd, "micro-SD (read only): init, CID, CSD, OCR, MBR")
    s.add_argument("--read", type=int, metavar="LBA", help="also hexdump blocks from this LBA")
    s.add_argument("--count", type=int, default=1, help="blocks to dump with --read (default 1)")
    add("ddc", c_ddc, "HDMI DDC: find which unlabeled bank-84 pins reach the connector, read the EDID")
    s = add("hdmi", c_hdmi, "HDMI: enable video and 5V, lock, HPD, frame rate, patterns, tone")
    s.add_argument("--pattern", metavar="N|cycle", help="0 bars, 1 ramp, 2 checker, 3 solid, 4 box, 5 black; "
                                                         "'cycle' shows each in turn")
    s.add_argument("--dwell", type=float, default=3.0, help="seconds per pattern with --pattern cycle (default 3)")
    s.add_argument("--solid", type=lambda x: int(x.lstrip("#"), 16), metavar="RRGGBB", help="color for pattern 3")
    s.add_argument("--tone", choices=["on", "off"], help="audio tone on or off")
    s.add_argument("--left-hz", type=float, help="left tone frequency")
    s.add_argument("--right-hz", type=float, help="right tone frequency")
    s = add("qsfp", c_qsfp, "QSFP28 GTY PRBS-31 BER test with per-lane error injection")
    s.add_argument("--seconds", type=float, default=10.0, help="test time per mode (default 10)")
    s.add_argument("--pma", action="store_true", help="repeat in near-end PMA loopback (no plug needed)")
    s.add_argument("--rate", choices=["10", "6", "3"],
                   help="first change the line rate (a multi-rate 10.3125 Gb/s build): 10.3125, 6.25 or 3.125 Gb/s")
    s = add("qsfp-peer", c_qsfp_peer, "QSFP lanes against an RK-ZYNQ7100's or a Tang Mega 138K Pro's SFP cages "
                                      "through a QSFP+ to 4x SFP+ active optical cable, each direction on its own "
                                      "(needs a 3.125, 6.25 or 10.3125 Gb/s build)")
    s.add_argument("--zynq", metavar="USER@HOST", help="the far end is this RK-ZYNQ7100 (ssh destination)")
    s.add_argument("--m138", metavar="PORT", help="the far end is a Tang Mega 138K Pro running "
                                                  "mega138kpro-sfp's m138_peer, on this serial port (its debugger's channel B)")
    s.add_argument("--m138-rev", type=int, choices=(0, 1), default=0,
                   help="reverse the 138K Pro's words both ways (if its SerDes sends bit 79 first)")
    s.add_argument("--ssh-key", help="ssh identity file for --zynq")
    s.add_argument("--regbase", type=lambda x: int(x, 0), default=0x8010_0000,
                   help="the Zynq design's register base (default 0x80100000)")
    s.add_argument("--seconds", type=float, default=10.0,
                   help="PRBS time, cut to what the Zynq's counters can hold (15 s at 10.3125 Gb/s) (default 10)")
    s.add_argument("--rate", choices=["10", "6", "3", "all"],
                   help="change the line rate first (a multi-rate build), or run at each of the three; "
                        "the lanes end at 10.3125 Gb/s")
    s = add("zynq-m138", c_zynq_m138, "the RK-ZYNQ7100's SFP cages against a Tang Mega 138K Pro's, through "
                                      "direct DAC cables (no XCKU5P board needed)")
    s.set_defaults(no_board=True)
    s.add_argument("--zynq", required=True, metavar="USER@HOST", help="ssh destination of the RK-ZYNQ7100")
    s.add_argument("--ssh-key", help="ssh identity file for --zynq")
    s.add_argument("--regbase", type=lambda x: int(x, 0), default=0x8010_0000,
                   help="the Zynq design's register base (default 0x80100000)")
    s.add_argument("--m138", required=True, metavar="PORT", help="the 138K Pro's serial port (its debugger's "
                                                                "channel B)")
    s.add_argument("--seconds", type=float, default=60.0,
                   help="PRBS time, in windows the Zynq's counters can hold (default 60)")
    s = add("eyescan", c_eyescan, "statistical eye of the QSFP lanes, with the GTYs' own eye-scan hardware")
    s.add_argument("--lanes", default="0,1,2,3", help="comma-separated lanes (default 0,1,2,3)")
    s.add_argument("--rate", choices=["10", "6", "3"], help="change the line rate first (a multi-rate build)")
    s.add_argument("--zynq", metavar="USER@HOST", help="also set this RK-ZYNQ7100 far end to the same rate, "
                                                       "sending PRBS-31")
    s.add_argument("--ssh-key", help="ssh identity file for --zynq")
    s.add_argument("--regbase", type=lambda x: int(x, 0), default=0x8010_0000,
                   help="the Zynq design's register base (default 0x80100000)")
    s.add_argument("--cols", type=int, default=17, help="horizontal points across the UI (default 17)")
    s.add_argument("--rows", type=int, default=17, help="vertical points (default 17)")
    s.add_argument("--prescale", type=int, default=3, help="ES_PRESCALE: 2^(1+n) cycles per sample count (default 3)")
    s = add("eth", c_eth, "Ethernet: link status; dhcp; ping IP; serve (answer ARP and ping)")
    s.add_argument("action", nargs="?", default="status", choices=["status", "dhcp", "ping", "serve"])
    s.add_argument("target", nargs="?", help="address to ping")
    s.add_argument("--mac", default=netpkt.mac_str(eth.DEFAULT_MAC), help="board MAC (default 02:00:00:5c:05:04)")
    s.add_argument("--ip", help="static address instead of DHCP (ping, serve)")
    s.add_argument("--mask", default="255.255.255.0", help="netmask with --ip (default 255.255.255.0)")
    s.add_argument("--gw", help="gateway with --ip")
    s.add_argument("--count", type=int, default=4, help="echo requests for ping (default 4)")
    s.add_argument("--seconds", type=float, default=60.0, help="how long serve runs (default 60)")
    s.add_argument("--release", action="store_true", help="dhcp: send DHCPRELEASE afterwards")
    s = add("all", c_all, "every non-destructive, non-interactive test, then a summary table")
    s.add_argument("--with-eeprom-write", action="store_true", help="include eeprom --write-test")
    s.add_argument("--ddr-size", default="64M", help="BIST length for the ddr step (default 64M)")
    s.add_argument("--qsfp-seconds", type=float, default=10.0, help="PRBS time for the qsfp step (default 10)")
    return p


def main(argv=None) -> int:
    a = build_parser().parse_args(argv)
    if getattr(a, "no_board", False):          # a test between two other boards
        try:
            return run_one(a.cmd, a.fn, a, None).finish()
        except KeyboardInterrupt:
            print(f"\n{a.cmd}: FAIL -- interrupted")
            return EXIT_CODE[FAIL]
    try:
        if a.port is None:
            a.port, found2 = ports.find()
            a.port2 = a.port2 or found2
        elif a.port2 is None:
            a.port2 = ports.partner(a.port)
    except Exception as e:  # PortError, or pyserial missing
        print(f"{a.cmd}: FAIL -- {e}")
        return EXIT_CODE[FAIL]
    try:
        br = _open(a.port)
    except Exception as e:
        print(f"cannot open {a.port}: {e}", file=sys.stderr)
        print(f"{a.cmd}: FAIL -- cannot open {a.port}")
        return EXIT_CODE[FAIL]
    try:
        try:
            ident = br.ping()
        except BridgeError as e:
            print(f"{a.cmd}: FAIL -- no answer on {a.port}: {e} (is ku5p_board loaded?)")
            return EXIT_CODE[FAIL]
        if ident != DESIGN_ID:
            print(f"{a.cmd}: FAIL -- {a.port} answers with ID {ident:#010x}, not ku5p_board")
            return EXIT_CODE[FAIL]
        if a.cmd == "all":
            return c_all(a, br, None)
        return run_one(a.cmd, a.fn, a, br).finish()
    except KeyboardInterrupt:
        print(f"\n{a.cmd}: FAIL -- interrupted")
        return EXIT_CODE[FAIL]
    finally:
        br.close()


if __name__ == "__main__":
    sys.exit(main())
