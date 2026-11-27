"""Local VM-lane checks. This module does not start or restore a guest.

Network cases take the established lock. Dry-run does not. Tests pass a
replacement lock path. A release run is a separate review of this harness.
"""

from __future__ import annotations

import fcntl
import hashlib
import os
import re
import signal
import subprocess
import tempfile
from pathlib import Path

from qual.gitutil import rev_parse
from qual.upstream import git_env

DEFAULT_LOCK = "/mnt/nvme1n1p1/tmp/023-final-qual/lanes/network.lock"
CASES = (
    "restore-clock",
    "stage-candidate",
    "forward-upgrade",
    "interrupt-int",
    "interrupt-term",
    "interrupt-hup",
    "interrupt-ssh",
)
NETWORK_CASES = frozenset(
    {"forward-upgrade", "interrupt-int", "interrupt-term", "interrupt-hup", "interrupt-ssh"}
)
INTERRUPT_SIGNALS = {
    "interrupt-int": signal.SIGINT,
    "interrupt-term": signal.SIGTERM,
    "interrupt-hup": signal.SIGHUP,
    "interrupt-ssh": signal.SIGTERM,
}
APT_KEYS = ("timestamp", "ps", "timers", "journal", "update_log", "dpkg_audit")
SHA = re.compile(r"[0-9a-f]{40}")


def dry_plan(commit: str, cases: list[str], lock: str, clock_policy: str) -> dict:
    unknown = [name for name in cases if name not in CASES]
    if unknown:
        raise SystemExit(f"refusing unknown case {unknown[0]}")
    if clock_policy not in {"wait", "record"}:
        raise SystemExit(f"refusing clock policy {clock_policy}")
    return {
        "mode": "dry-run",
        "commit": commit,
        "lock": lock,
        "lock_taken": False,
        "guests_started": False,
        "release_evidence": False,
        "clock_policy": clock_policy,
        "cases": [
            {"name": name, "network": name in NETWORK_CASES, "would_lock": name in NETWORK_CASES}
            for name in cases
        ],
    }


def hold_lock(path: Path):
    path.parent.mkdir(parents=True, exist_ok=True)
    handle = path.open("a+")
    fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
    return handle


def release_lock(handle) -> None:
    fcntl.flock(handle.fileno(), fcntl.LOCK_UN)
    handle.close()


def clock_after_restore(guest_epoch: int, host_epoch: int, policy: str) -> dict:
    delta = host_epoch - guest_epoch
    stepped = delta >= 2 or delta < 0
    if not stepped:
        action = "none"
    elif policy == "wait":
        action = "wait-apt-timers"
    elif policy == "record":
        action = "record-apt-timers-due"
    else:
        raise SystemExit(f"refusing clock policy {policy}")
    return {"stepped": stepped, "delta_seconds": delta, "action": action, "wait_called": False}


def apply_clock(guest_epoch: int, host_epoch: int, policy: str, wait=None) -> dict:
    plan = clock_after_restore(guest_epoch, host_epoch, policy)
    if plan["action"] == "wait-apt-timers":
        if wait is None:
            raise SystemExit("refusing: clock policy wait has no waiter")
        plan["wait_called"] = True
        plan["wait_exit"] = wait()
        plan["completed"] = plan["wait_exit"] == 0
    elif plan["action"] == "record-apt-timers-due":
        plan["completed"] = True
    else:
        plan["completed"] = True
    return plan


def _refuse_private(path: Path) -> None:
    text = str(path)
    if "/.ssh/" in text or text.endswith("/.ssh") or "id_rsa" in text or "id_ed25519" in text:
        raise SystemExit("refusing: staging path looks like a private key")


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def stage_from_bundle(source: Path, commit: str, dest: Path) -> dict:
    if not SHA.fullmatch(commit):
        raise SystemExit("refusing: stage commit is not 40 hex")
    _refuse_private(source)
    _refuse_private(dest)
    dest.mkdir(parents=True, mode=0o700, exist_ok=True)
    bundle = dest / "candidate.bundle"
    if bundle.exists():
        raise SystemExit("refusing to reuse bundle")
    env = git_env()
    # A raw commit is not a ref, and current git refuses that bundle as empty.
    # The temporary mirror gets a detached HEAD at the requested commit. The
    # source repository is not modified.
    with tempfile.TemporaryDirectory(prefix="plebian-qual-bundle-") as temporary:
        mirror = Path(temporary) / "mirror"
        mirrored = subprocess.run(
            ["git", "clone", "--local", "--no-hardlinks", "--quiet", str(source), str(mirror)],
            text=True,
            capture_output=True,
            check=False,
            env=env,
        )
        if mirrored.returncode != 0:
            detail = mirrored.stderr.strip() or mirrored.stdout.strip()
            raise SystemExit(f"refusing: bundle mirror failed: {detail}")
        checked = subprocess.run(
            ["git", "-C", str(mirror), "checkout", "--quiet", "--detach", commit],
            text=True,
            capture_output=True,
            check=False,
            env=env,
        )
        if checked.returncode != 0:
            detail = checked.stderr.strip() or checked.stdout.strip()
            raise SystemExit(f"refusing: bundle commit is not in the source: {detail}")
        named = subprocess.run(
            ["git", "-C", str(mirror), "update-ref", "refs/heads/candidate", commit],
            text=True,
            capture_output=True,
            check=False,
            env=env,
        )
        if named.returncode != 0:
            detail = named.stderr.strip() or named.stdout.strip()
            raise SystemExit(f"refusing: could not name the bundle commit: {detail}")
        created = subprocess.run(
            ["git", "-C", str(mirror), "bundle", "create", str(bundle), "refs/heads/candidate"],
            text=True,
            capture_output=True,
            check=False,
            env=env,
        )
    if created.returncode != 0:
        detail = created.stderr.strip() or created.stdout.strip()
        raise SystemExit(f"refusing: bundle create failed: {detail}")
    verified = subprocess.run(
        ["git", "-C", str(source), "bundle", "verify", str(bundle)],
        text=True,
        capture_output=True,
        check=False,
        env=env,
    )
    if verified.returncode != 0:
        detail = verified.stderr.strip() or verified.stdout.strip()
        raise SystemExit(f"refusing: bundle verify failed: {detail}")
    clone = dest / "candidate"
    cloned = subprocess.run(
        ["git", "clone", "--quiet", str(bundle), str(clone)],
        text=True,
        capture_output=True,
        check=False,
        env=env,
    )
    if cloned.returncode != 0:
        detail = cloned.stderr.strip() or cloned.stdout.strip()
        raise SystemExit(f"refusing: bundle clone failed: {detail}")
    head = rev_parse(clone, "HEAD")
    if head != commit:
        checkout = subprocess.run(
            ["git", "-C", str(clone), "checkout", "--detach", commit],
            text=True,
            capture_output=True,
            check=False,
            env=env,
        )
        if checkout.returncode != 0:
            raise SystemExit("refusing: staged checkout failed")
        head = rev_parse(clone, "HEAD")
    if head != commit:
        raise SystemExit(f"refusing: staged HEAD {head} != {commit}")
    return {
        "commit": head,
        "bundle_sha256": sha256_file(bundle),
        "bundle": str(bundle),
        "clone": str(clone),
        "guests_started": False,
    }


def assemble_apt(parts: dict) -> dict:
    missing = [key for key in APT_KEYS if not str(parts.get(key, "")).strip()]
    record = {"shape": "aptcap", "missing": missing, "ok": not missing}
    for key in APT_KEYS:
        record[key] = parts.get(key, "")
    return record


def write_sentinel(path: Path) -> str:
    blob = os.urandom(32)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(blob)
    return hashlib.sha256(blob).hexdigest()


def sentinel_ok(path: Path, digest: str) -> bool:
    if not path.is_file():
        return False
    return hashlib.sha256(path.read_bytes()).hexdigest() == digest


def read_pid(path: Path) -> int:
    text = path.read_text().strip()
    if not re.fullmatch(r"[0-9]+", text):
        raise SystemExit("refusing: pid file must contain one integer")
    return int(text)


def signal_pidfile(path: Path, sig: signal.Signals, killer=os.kill) -> int:
    pid = read_pid(path)
    killer(pid, sig)
    return pid


def checksums(paths: list[Path]) -> dict[str, str]:
    return {str(path): sha256_file(path) for path in paths}


def execute_case(
    name: str,
    *,
    lock: Path,
    clock_policy: str = "record",
    guest_epoch: int | None = None,
    host_epoch: int | None = None,
    wait=None,
    source: Path | None = None,
    dest: Path | None = None,
    commit: str | None = None,
    pid_file: Path | None = None,
    ssh_pid_file: Path | None = None,
    sentinel: Path | None = None,
    sentinel_digest: str | None = None,
    apt_parts: dict | None = None,
    guest=None,
    killer=os.kill,
) -> dict:
    """Run one local case. ``guest`` is a test double. It is not a VM starter."""

    if name not in CASES:
        raise SystemExit(f"refusing unknown case {name}")
    result: dict = {
        "name": name,
        "lock_taken": False,
        "guests_started": False,
        "release_evidence": False,
    }
    handle = None
    if name in NETWORK_CASES:
        handle = hold_lock(lock)
        result["lock_taken"] = True
    try:
        if sentinel is not None and sentinel_digest is None:
            sentinel_digest = write_sentinel(sentinel)
            result["sentinel"] = sentinel_digest
        if name == "restore-clock":
            if guest_epoch is None or host_epoch is None:
                raise SystemExit("refusing: restore-clock needs guest and host epochs")
            result["clock"] = apply_clock(guest_epoch, host_epoch, clock_policy, wait)
            result["passed"] = bool(result["clock"]["completed"])
        elif name == "stage-candidate":
            if source is None or dest is None or commit is None:
                raise SystemExit("refusing: stage-candidate needs source, dest, and commit")
            result["stage"] = stage_from_bundle(source, commit, dest)
            result["passed"] = result["stage"]["commit"] == commit
        elif name == "forward-upgrade":
            if guest is None:
                raise SystemExit("refusing: VM harness has no reviewed guest runner")
            result["guest"] = guest()
            result["guests_started"] = False
            result["passed"] = bool(result["guest"].get("ok"))
        elif name in INTERRUPT_SIGNALS:
            target = ssh_pid_file if name == "interrupt-ssh" else pid_file
            if target is None:
                raise SystemExit("refusing: interrupt case needs a pid file")
            if guest is not None:
                result["guest"] = guest()
            result["signaled_pid"] = signal_pidfile(target, INTERRUPT_SIGNALS[name], killer)
            result["signal"] = INTERRUPT_SIGNALS[name].name
            result["passed"] = True
        else:
            raise SystemExit(f"refusing unknown case {name}")
        if apt_parts is not None:
            result["apt"] = assemble_apt(apt_parts)
            result["passed"] = bool(result["passed"]) and result["apt"]["ok"]
        if sentinel is not None:
            result["sentinel_ok"] = sentinel_ok(sentinel, sentinel_digest or "")
            result["passed"] = bool(result["passed"]) and result["sentinel_ok"]
        return result
    finally:
        if handle is not None:
            release_lock(handle)
