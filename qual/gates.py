"""Gate records written to GATES.json."""

from __future__ import annotations

import json
import re
from pathlib import Path

RAN = re.compile(r"^Ran (\d+) tests? in ", re.M)
FAIL_LINE = re.compile(r"^FAILED \((.*)\)$", re.M)
OK_LINE = re.compile(r"^OK(?: \(skipped=(\d+)\))?$", re.M)
# The optional prefix keeps counts for the retired selector runner.
# Release logs use the bare line. check_req28 rejects the prefixed form.
KILLED = re.compile(r"^(?:F109 selector )?mutations killed: (\d+)/(\d+)$", re.M)


def counts_from(text: str) -> dict:
    counts: dict = {}
    ran = RAN.findall(text)
    if ran:
        counts["ran"] = int(ran[-1])
    failed = FAIL_LINE.findall(text)
    if failed:
        body = failed[-1]
        counts["failures"] = _piece(body, "failures")
        counts["errors"] = _piece(body, "errors")
        counts["skipped"] = _piece(body, "skipped")
    elif OK_LINE.search(text):
        counts["failures"] = 0
        counts["errors"] = 0
        skipped = OK_LINE.findall(text)
        counts["skipped"] = int(skipped[-1] or 0) if skipped else 0
    killed = KILLED.findall(text)
    if killed:
        counts["killed"] = int(killed[-1][0])
        counts["total"] = int(killed[-1][1])
    return counts


def _piece(body: str, name: str) -> int:
    for part in body.split(","):
        part = part.strip()
        if part.startswith(name + "="):
            return int(part.split("=", 1)[1])
    return 0


def gate_row(
    gate_id: str,
    commit: str,
    exit_status: int,
    log: Path,
    *,
    lane: str | None = None,
    context: str | None = None,
    name: str | None = None,
    text: str = "",
    passed: bool | None = None,
    extra: dict | None = None,
) -> dict:
    row = {
        "id": gate_id,
        "lane": lane,
        "context": context,
        "name": name,
        "commit": commit,
        "counts": counts_from(text),
        "exit_status": exit_status,
        "log": str(log),
        "passed": (exit_status == 0) if passed is None else passed,
    }
    if extra:
        row.update(extra)
    return row


def write_gates(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, mode=0o700, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(payload, indent=2) + "\n")
    temporary.replace(path)
