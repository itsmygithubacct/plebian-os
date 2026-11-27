"""Local VM harness checks. No guest is started."""

import fcntl
import json
import os
import signal
import subprocess
import tempfile
import time
import unittest
from pathlib import Path

from qual.vm.harness import (
    DEFAULT_LOCK,
    assemble_apt,
    apply_clock,
    dry_plan,
    execute_case,
    read_pid,
    stage_from_bundle,
)

ROOT = Path(__file__).resolve().parents[1]
COMMIT_CHARS = "0123456789abcdef"


def git(repo, *args):
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True)


def init_repo(path):
    path.mkdir(parents=True)
    git(path, "init", "-q", "-b", "main")
    git(path, "config", "user.email", "itsmygithubacct@users.noreply.github.com")
    git(path, "config", "user.name", "itsmygithubacct")
    (path / "README").write_text("one\n")
    git(path, "add", "README")
    git(path, "commit", "-q", "-m", "init")
    return subprocess.run(
        ["git", "-C", str(path), "rev-parse", "HEAD"], check=True, capture_output=True, text=True
    ).stdout.strip()


class DryRunTests(unittest.TestCase):
    def test_dry_run_does_not_take_the_lock_or_start_a_guest(self):
        self.assertEqual(DEFAULT_LOCK, "/mnt/nvme1n1p1/tmp/023-final-qual/lanes/network.lock")
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        lock = Path(tmp.name) / "network.lock"
        handle = lock.open("a+")
        self.addCleanup(handle.close)
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        plan = dry_plan("a" * 40, ["forward-upgrade", "restore-clock"], str(lock), "record")
        self.assertFalse(plan["lock_taken"])
        self.assertFalse(plan["guests_started"])
        self.assertFalse(plan["release_evidence"])
        script = ROOT / "qual" / "vm" / "run"
        completed = subprocess.run(
            [
                "python3",
                str(script),
                "--commit",
                "a" * 40,
                "--case",
                "forward-upgrade",
                "--lock",
                str(lock),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["mode"], "dry-run")
        self.assertFalse(payload["lock_taken"])
        self.assertFalse(payload["guests_started"])


class ClockTests(unittest.TestCase):
    def test_a_restored_clock_can_wait_or_be_recorded(self):
        calls = []
        recorded = apply_clock(100, 10_000, "record", lambda: calls.append("wait") or 0)
        self.assertEqual(recorded["action"], "record-apt-timers-due")
        self.assertFalse(recorded["wait_called"])
        self.assertEqual(calls, [])
        waited = apply_clock(100, 10_000, "wait", lambda: calls.append("wait") or 0)
        self.assertEqual(waited["action"], "wait-apt-timers")
        self.assertTrue(waited["wait_called"])
        self.assertEqual(waited["wait_exit"], 0)
        self.assertEqual(calls, ["wait"])
        still = apply_clock(50, 51, "wait", lambda: calls.append("again") or 0)
        self.assertEqual(still["action"], "none")
        self.assertEqual(calls, ["wait"])


class StageTests(unittest.TestCase):
    def test_bundle_round_trip_checks_out_the_exact_commit(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        source = Path(tmp.name) / "source"
        tip = init_repo(source)
        staged = stage_from_bundle(source, tip, Path(tmp.name) / "stage")
        self.assertEqual(staged["commit"], tip)
        self.assertEqual(len(staged["bundle_sha256"]), 64)
        self.assertFalse(staged["guests_started"])
        with self.assertRaises(SystemExit):
            stage_from_bundle(Path("/tmp/id_ed25519"), tip, Path(tmp.name) / "other")

    def test_private_destination_is_refused(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        source = Path(tmp.name) / "source"
        tip = init_repo(source)
        with self.assertRaises(SystemExit):
            stage_from_bundle(source, tip, Path(tmp.name) / ".ssh" / "stage")


class AptAndInterruptTests(unittest.TestCase):
    def test_apt_record_requires_the_captured_fields(self):
        partial = assemble_apt({"timestamp": "2026-11-26T00:00:00Z", "ps": "ps", "timers": "timers"})
        self.assertFalse(partial["ok"])
        self.assertIn("journal", partial["missing"])
        self.assertIn("dpkg_audit", partial["missing"])
        full = assemble_apt(
            {
                "timestamp": "2026-11-26T00:00:00Z",
                "ps": "pid args",
                "timers": "apt-daily",
                "journal": "journal",
                "update_log": "update.log",
                "dpkg_audit": "audit",
            }
        )
        self.assertTrue(full["ok"])
        self.assertEqual(full["shape"], "aptcap")

    def test_interrupts_signal_only_the_pid_in_the_file(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        pidfile = Path(tmp.name) / "case.pid"
        sshfile = Path(tmp.name) / "ssh.pid"
        pidfile.write_text("4242\n")
        sshfile.write_text("not-a-pid\n")
        seen = []

        def killer(pid, sig):
            seen.append((pid, sig))

        def guest():
            return {"ok": True}

        lock = Path(tmp.name) / "network.lock"
        result = execute_case(
            "interrupt-term",
            lock=lock,
            pid_file=pidfile,
            guest=guest,
            killer=killer,
            sentinel=Path(tmp.name) / "sentinel",
        )
        self.assertEqual(seen, [(4242, signal.SIGTERM)])
        self.assertTrue(result["sentinel_ok"])
        self.assertTrue(result["lock_taken"])
        self.assertFalse(result["guests_started"])
        with self.assertRaises(SystemExit):
            read_pid(sshfile)
        sshfile.write_text("77\n")
        seen.clear()
        ssh = execute_case(
            "interrupt-ssh",
            lock=lock,
            ssh_pid_file=sshfile,
            killer=killer,
            sentinel=Path(tmp.name) / "sentinel-ssh",
        )
        self.assertEqual(seen, [(77, signal.SIGTERM)])
        self.assertEqual(ssh["signal"], "SIGTERM")
        missing = Path(tmp.name) / "gone"
        digest = "a" * 64
        missing.write_bytes(b"present")
        # Replace the sentinel after recording its digest by pointing at a missing path.
        gone = execute_case(
            "interrupt-hup",
            lock=lock,
            pid_file=pidfile,
            killer=killer,
            sentinel=Path(tmp.name) / "absent",
            sentinel_digest=digest,
        )
        self.assertFalse(gone["sentinel_ok"])
        self.assertFalse(gone["passed"])

    def test_a_network_case_holds_the_lock_and_dry_run_does_not_wait(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        lock = Path(tmp.name) / "network.lock"
        handle = lock.open("a+")
        self.addCleanup(handle.close)
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        script = ROOT / "qual" / "vm" / "run"
        started = time.monotonic()
        dry = subprocess.run(
            ["python3", str(script), "--commit", "b" * 40, "--case", "interrupt-int", "--lock", str(lock)],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(dry.returncode, 0, dry.stderr)
        self.assertLess(time.monotonic() - started, 2)
        child = subprocess.Popen(["sleep", "30"])
        self.addCleanup(lambda: child.poll() is not None or (child.kill(), child.wait()))
        pidfile = Path(tmp.name) / "sleep.pid"
        pidfile.write_text(f"{child.pid}\n")
        with self.assertRaises(subprocess.TimeoutExpired):
            subprocess.run(
                [
                    "python3",
                    str(script),
                    "--execute",
                    "--commit",
                    "b" * 40,
                    "--case",
                    "interrupt-int",
                    "--lock",
                    str(lock),
                    "--pid-file",
                    str(pidfile),
                ],
                check=False,
                capture_output=True,
                text=True,
                timeout=2,
            )
        self.assertIsNone(child.poll())

    def test_execute_signals_the_recorded_pid_after_the_lock_is_free(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        child = subprocess.Popen(["sleep", "30"])
        self.addCleanup(lambda: child.poll() is not None or os.kill(child.pid, signal.SIGKILL))
        pidfile = Path(tmp.name) / "sleep.pid"
        pidfile.write_text(f"{child.pid}\n")
        sentinel = Path(tmp.name) / "sentinel"
        completed = subprocess.run(
            [
                "python3",
                str(ROOT / "qual" / "vm" / "run"),
                "--execute",
                "--commit",
                "c" * 40,
                "--case",
                "interrupt-int",
                "--lock",
                str(Path(tmp.name) / "network.lock"),
                "--pid-file",
                str(pidfile),
                "--sentinel",
                str(sentinel),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertFalse(payload["release_evidence"])
        self.assertEqual(payload["cases"][0]["signaled_pid"], child.pid)
        self.assertEqual(payload["cases"][0]["signal"], "SIGINT")
        self.assertTrue(sentinel.is_file())
        self.assertEqual(child.wait(timeout=2), -signal.SIGINT)

    def test_forward_upgrade_without_a_guest_runner_is_refused(self):
        completed = subprocess.run(
            [
                "python3",
                str(ROOT / "qual" / "vm" / "run"),
                "--execute",
                "--commit",
                "d" * 40,
                "--case",
                "forward-upgrade",
                "--lock",
                str(Path(tempfile.mkdtemp()) / "network.lock"),
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("no reviewed guest runner", completed.stderr)

    def test_harness_does_not_search_for_processes_by_name(self):
        text = (ROOT / "qual" / "vm" / "harness.py").read_text() + (ROOT / "qual" / "vm" / "run").read_text()
        for word in ("pgrep", "pkill", "killall"):
            self.assertNotIn(word, text)


class ClockExecuteTests(unittest.TestCase):
    def test_cli_records_a_stepped_clock_without_a_guest(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        completed = subprocess.run(
            [
                "python3",
                str(ROOT / "qual" / "vm" / "run"),
                "--execute",
                "--commit",
                "e" * 40,
                "--case",
                "restore-clock",
                "--lock",
                str(Path(tmp.name) / "network.lock"),
                "--guest-epoch",
                "10",
                "--host-epoch",
                "500",
                "--clock-policy",
                "record",
            ],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        payload = json.loads(completed.stdout)
        self.assertEqual(payload["cases"][0]["clock"]["action"], "record-apt-timers-due")
        self.assertFalse(payload["cases"][0]["guests_started"])
        self.assertFalse((Path(tmp.name) / "network.lock").exists())


if __name__ == "__main__":
    unittest.main()
