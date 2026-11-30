# SPDX-License-Identifier: MIT OR Apache-2.0
# SPDX-FileCopyrightText: 2026 Howard M. Harte
"""Open a serial port through serbridge when a bridge is serving it.

``serbridge --listen`` writes the URL of its RFC 2217 server to a file named
for the port it holds. :func:`open_port` looks there first, so a tool keeps
naming the port it always named (``COM20``, ``/dev/ttyUSB0``) and, when a
bridge is running, shares the port through it: the bridge keeps logging
everything the board says, rides out a re-plug, and lets several tools use the
port at once. With no bridge, the port is opened directly.

This file is copied into each repository that uses it; the canonical copy is
``retrosim-transports/serbridge/clients/python/bridgeport.py``.

Differences from opening the port directly, all from pySerial's RFC 2217
client: ``write_timeout`` is not supported, and DTR and RTS are asserted on
open unless ``dtr=False``/``rts=False`` are passed — the same default as a
real port, which on a board whose reset is wired to DTR resets it.
"""

import os
import string
import sys
from pathlib import Path


_PORT_SEPARATORS = str.maketrans("/\\:", "___")
_WINDOWS_PORT_NAME = str.maketrans(string.ascii_lowercase + "?", string.ascii_uppercase + "_")
# Rust str::trim uses Unicode White_Space. Python also strips U+001C–U+001F.
_URL_WHITESPACE = (
    "\t\n\v\f\r \x85\xa0\u1680\u2000\u2001\u2002\u2003\u2004\u2005"
    "\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000"
)


def _windows_temp_dir():
    """Return the temp directory using the Win32 API used by Rust."""
    import ctypes

    # Cygwin and MSYS use the 64-bit Windows calling convention with CDLL.
    kernel = getattr(ctypes, "WinDLL", ctypes.CDLL)("kernel32.dll")
    temp_path = getattr(kernel, "GetTempPath2W", None) or kernel.GetTempPathW
    temp_path.argtypes = (ctypes.c_uint32, ctypes.c_void_p)
    temp_path.restype = ctypes.c_uint32
    size = 260
    while True:
        buffer = ctypes.create_string_buffer(size * 2)
        length = temp_path(size, buffer)
        if not length:
            raise OSError("GetTempPath could not find the Windows temp directory")
        if length < size:
            return buffer.raw[: length * 2].decode("utf-16-le", errors="surrogatepass")
        size = length + 1


def _windows_root(root, *, posix):
    if root and posix:
        import subprocess

        # TEMP may already be a POSIX path. cygpath accepts both forms.
        try:
            output = subprocess.check_output(["cygpath", "-u", "--", root])
        except subprocess.CalledProcessError as error:
            raise OSError("cygpath could not convert the serbridge directory") from error
        root = os.fsdecode(output).rstrip("\r\n")
    return Path(root)


def _unix_temp_dir():
    root = os.environ.get("TMPDIR")
    if root is not None:
        return root
    if sys.platform == "darwin":
        root = os.confstr(65537)  # _CS_DARWIN_USER_TEMP_DIR
        if root is not None:
            return root
    return "/tmp"


def url_file(name: str) -> Path:
    """Where a bridge holding ``name`` writes its URL (serbridge's rule)."""
    while name.startswith("/dev/"):
        name = name[5:]
    base = name.translate(_PORT_SEPARATORS)
    windows_posix = sys.platform.startswith(("cygwin", "msys"))
    if sys.platform == "win32" or windows_posix:
        root = os.environ.get("LOCALAPPDATA")
        if root is None:
            root = os.environ.get("TEMP")
        if root is None:
            root = _windows_temp_dir()
        base = base.translate(_WINDOWS_PORT_NAME)
        return _windows_root(root, posix=windows_posix) / "serbridge" / f"{base}.url"
    run = os.environ.get("XDG_RUNTIME_DIR")
    if run is not None:
        return Path(run) / "serbridge" / f"{base}.url"
    try:
        user = os.fsencode(os.environ.get("USER", "user")).decode("utf-8")
    except UnicodeError:
        user = "user"
    return Path(_unix_temp_dir()) / f"serbridge-{user}" / f"{base}.url"


def bridge_url(name: str):
    """The ``rfc2217://`` URL of the bridge holding ``name``, or None."""
    try:
        text = url_file(name).read_bytes().decode("utf-8")
    except (OSError, ValueError):
        return None
    url = text.partition("\n")[0].strip(_URL_WHITESPACE)
    return url if url.startswith("rfc2217://") else None


def open_port(name: str, baudrate: int = 115200, **kwargs):
    """Open ``name`` through its bridge if one serves it, else directly.

    ``name`` may also be a pySerial URL (``rfc2217://host:port``,
    ``socket://...``), which is opened as given. Keyword arguments are
    pySerial's (``timeout``, ``dtr``, ``rts``, ``do_not_open``...).

    ``dtr`` and ``rts`` are applied before the port opens, so a board whose
    reset is on DTR never sees it pulse: pySerial itself opens with both
    asserted and only then applies a later ``port.dtr = False``.
    """
    import serial

    dtr = kwargs.pop("dtr", None)
    rts = kwargs.pop("rts", None)
    deferred = kwargs.pop("do_not_open", False)

    def make(target, url):
        if url:
            p = serial.serial_for_url(target, baudrate=baudrate, do_not_open=True, **kwargs)
        else:
            p = serial.Serial(None, baudrate=baudrate, **kwargs)
            p.port = target
        if dtr is not None:
            p.dtr = dtr
        if rts is not None:
            p.rts = rts
        if not deferred:
            p.open()
        return p

    if "://" in name:
        return make(name, True)
    url = bridge_url(name)
    if url:
        try:
            return make(url, True)
        except serial.SerialException as e:
            # A file left by a bridge that did not stop cleanly.
            print(f"bridgeport: {url} for {name} did not answer ({e}); "
                  f"opening {name} directly", file=sys.stderr)
    return make(name, False)
