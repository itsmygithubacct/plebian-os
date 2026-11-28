"""Gate records written to GATES.json."""

from __future__ import annotations

import json
import re
from pathlib import Path

RAN = re.compile(r"^Ran (\d+) tests? in ", re.M)
RESULT_LINE = re.compile(
    r"^(?:FAILED \((?P<failed>.*)\)|OK(?: \(skipped=(?P<skipped>\d+)\))?)$",
    re.M,
)
# The optional prefix keeps counts for the retired selector runner.
# Release logs use the bare line. check_req28 rejects the prefixed form.
KILLED = re.compile(r"^(?:F109 selector )?mutations killed: (\d+)/(\d+)$", re.M)


def counts_from(text: str) -> dict:
    counts: dict = {}
    ran = list(RAN.finditer(text))
    if ran:
        counts["ran"] = int(ran[-1].group(1))
    results = list(RESULT_LINE.finditer(text, ran[-1].end() if ran else 0))
    if results:
        result = results[-1]
        body = result["failed"]
        if body is None:
            counts.update(failures=0, errors=0, skipped=int(result["skipped"] or 0))
        else:
            counts.update((name, _piece(body, name)) for name in ("failures", "errors", "skipped"))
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
