"""QEMU human-monitor client and sendkey names used by the guest lanes."""
from __future__ import annotations

import socket
from pathlib import Path


def key_name(char: str) -> str:
    mapping = {
        " ": "spc",
        "-": "minus",
        "/": "slash",
        ".": "dot",
        ",": "comma",
        "=": "equal",
        "_": "shift-minus",
    }
    if char in mapping:
        return mapping[char]
    if char.isdigit() or ("a" <= char <= "z"):
        return char
    if "A" <= char <= "Z":
        return "shift-" + char.lower()
    raise ValueError(f"no sendkey name for {char!r}")


class QemuMonitor:
    def __init__(self, path: Path):
        self.sock = socket.socket(socket.AF_UNIX)
        self.sock.connect(str(path))
        self.sock.settimeout(10)
        self._read_prompt()

    def _read_prompt(self) -> bytes:
        buf = b""
        while b"(qemu)" not in buf:
            chunk = self.sock.recv(4096)
            if not chunk:
                break
            buf += chunk
        return buf

    def cmd(self, line: str, timeout: float = 20) -> str:
        self.sock.settimeout(timeout)
        self.sock.sendall((line + "\n").encode())
        return self._read_prompt().decode("utf-8", "replace")
