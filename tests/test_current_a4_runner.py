"""Mutation sites, scratch selection and baseline acceptance for the release A4 runner."""

import io
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

import tests.run_current_a4_mutations as runner
from qual.qualify_run import _a4_scratch

ROOT = Path(__file__).resolve().parents[1]
PRIVATE_WORKER = Path("/home/pleb/scratch-workers")


def _completed(status: int, text: str) -> subprocess.CompletedProcess[str]:
    return subprocess.CompletedProcess(["unittest"], status, stdout=text, stderr="")


def _ok(count: int) -> str:
    noun = "test" if count == 1 else "tests"
    return (
        ".\n"
        "----------------------------------------------------------------------\n"
        f"Ran {count} {noun} in 0.001s\n"
        "\n"
        "OK\n"
    )


class ReleaseA4RunnerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.saved_mutations = runner.MUTATIONS
        self.saved_run = runner.run_tests
        self.addCleanup(self._restore_runner)

    def _restore_runner(self):
        runner.MUTATIONS = self.saved_mutations
        runner.run_tests = self.saved_run

    def test_declared_mutations_match_the_current_sources(self):
        for mutation in runner.MUTATIONS:
            with self.subTest(name=mutation.name):
                source = (ROOT / mutation.path).read_text()
                self.assertEqual(source.count(mutation.old), mutation.occurrences)

    def test_real_skipped_unittest_is_not_a_passing_baseline(self):
        suite = Path(self.tmp.name) / "suite"
        suite.mkdir()
        (suite / "skip_probe.py").write_text(
            "import unittest\n"
            "class SkipProbe(unittest.TestCase):\n"
            "    def test_skipped(self):\n"
            "        self.skipTest('not a control')\n"
        )
        completed = subprocess.run(
            [sys.executable, "-m", "unittest", "skip_probe.SkipProbe.test_skipped"],
            cwd=suite,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        self.assertFalse(runner.baseline_passed(completed, 1))

    def test_zero_status_with_no_tests_is_not_a_passing_baseline(self):
        text = (
            "----------------------------------------------------------------------\n"
            "Ran 0 tests in 0.000s\n"
            "\n"
            "NO TESTS RAN\n"
        )
        self.assertFalse(runner.baseline_passed(_completed(0, text), 1))
        self.assertFalse(runner.baseline_passed(_completed(0, _ok(0)), 0))

    def test_exact_ok_matches_the_requested_count(self):
        self.assertTrue(runner.baseline_passed(_completed(0, _ok(2)), 2))
        self.assertFalse(runner.baseline_passed(_completed(0, _ok(2)), 1))
        skipped = _ok(2).replace("OK\n", "OK (skipped=2)\n")
        self.assertFalse(runner.baseline_passed(_completed(0, skipped), 2))
        self.assertFalse(runner.baseline_passed(_completed(1, _ok(2)), 2))

    def test_main_rejects_a_zero_status_that_did_not_run_the_controls(self):
        cases = {
            "skipped": _ok(1).replace("OK\n", "OK (skipped=1)\n"),
            "none": "----------------------------------------------------------------------\nRan 0 tests in 0.000s\n\nNO TESTS RAN\n",
        }
        for name, text in cases.items():
            with self.subTest(name=name):
                code, err = self._run_main(_completed(0, text))
                self.assertEqual(code, 2)
                self.assertIn("baseline controls failed", err)
                self.assertNotIn("mutations killed:", err)

    def test_default_scratch_is_the_platform_temp_directory(self):
        saved = {key: os.environ.pop(key, None) for key in ("TMPDIR", "TEMP", "TMP")}
        self.addCleanup(self._restore_env, saved)
        tempfile.tempdir = None
        try:
            scratch = runner.mutation_scratch()
        finally:
            tempfile.tempdir = None
        self.assertIsNotNone(scratch)
        self.assertEqual(Path(scratch).resolve(), Path(tempfile.gettempdir()).resolve())
        self.assertNotEqual(Path(scratch).resolve(), PRIVATE_WORKER)
        self.assertTrue(os.access(scratch, os.W_OK))

    def test_scratch_selection_when_the_private_worker_path_is_absent(self):
        # The namespace hides /home, which may contain both the checkout and TMPDIR.
        visible = Path(self.enterContext(tempfile.TemporaryDirectory(dir="/tmp")))
        (visible / "tests").mkdir()
        runner_path = Path("tests/run_current_a4_mutations.py")
        shutil.copyfile(ROOT / runner_path, visible / runner_path)
        shutil.copytree(ROOT / "qual", visible / "qual", ignore=shutil.ignore_patterns("__pycache__"))
        evidence = visible / "evidence"
        (evidence / "scratch").mkdir(parents=True)
        (evidence / "scratch").chmod(stat.S_IRWXU)
        script = (
            "import os, sys\n"
            "from pathlib import Path\n"
            "os.environ.pop('TMPDIR', None)\n"
            "os.environ.pop('TEMP', None)\n"
            "os.environ.pop('TMP', None)\n"
            "sys.path.insert(0, os.environ['REPO'])\n"
            "import tests.run_current_a4_mutations as runner\n"
            "from qual.qualify_run import _a4_scratch\n"
            "private = Path('/home/pleb/scratch-workers')\n"
            "if private.exists():\n"
            "    raise SystemExit('private worker path is still visible')\n"
            "scratch = runner.mutation_scratch()\n"
            "if not scratch or not os.path.isdir(scratch) or not os.access(scratch, os.W_OK):\n"
            "    raise SystemExit(f'runner scratch unusable: {scratch!r}')\n"
            "if Path(scratch) == private or 'scratch-workers' in scratch:\n"
            "    raise SystemExit(f'runner used the private path: {scratch}')\n"
            "evidence = Path(os.environ['EVID'])\n"
            "chosen = _a4_scratch(evidence)\n"
            "if chosen != evidence / 'scratch':\n"
            "    raise SystemExit(f'launcher scratch: {chosen}')\n"
            "if 'scratch-workers' in str(chosen):\n"
            "    raise SystemExit(f'launcher used the private path: {chosen}')\n"
            "print(scratch)\n"
            "print(chosen)\n"
        )
        completed = subprocess.run(
            [
                "unshare",
                "--user",
                "--map-root-user",
                "--mount",
                "bash",
                "-c",
                "mount -t tmpfs tmpfs /home && python3 -c \"$PY_SCRIPT\"",
            ],
            capture_output=True,
            text=True,
            check=False,
            cwd=visible,
            env={
                "PATH": "/usr/local/bin:/usr/bin:/bin",
                "HOME": "/tmp",
                "LANG": "C.UTF-8",
                "REPO": str(visible),
                "EVID": str(evidence),
                "PY_SCRIPT": script,
                "PYTHONSAFEPATH": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
        )
        self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
        self.assertIn(str(evidence / "scratch"), completed.stdout)
        self.assertNotIn("scratch-workers", completed.stdout)

    def test_launcher_prefers_qualification_scratch_over_configured_temp(self):
        evidence = Path(self.tmp.name) / "evidence"
        (evidence / "scratch").mkdir(parents=True)
        configured = Path(self.tmp.name) / "configured"
        configured.mkdir()
        saved = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = str(configured)
        self.addCleanup(self._restore_env, {"TMPDIR": saved})
        self.assertEqual(_a4_scratch(evidence), evidence / "scratch")
        removed = evidence / "scratch"
        removed.rmdir()
        self.assertEqual(_a4_scratch(evidence), configured)

    def _run_main(self, completed: subprocess.CompletedProcess[str]) -> tuple[int, str]:
        runner.MUTATIONS = (
            runner.Mutation(
                "stand-in",
                "tests/run_current_a4_mutations.py",
                "def main() -> int:",
                "def main() -> int:  # mutated",
                ("tests.test_current_a4_runner.ReleaseA4RunnerTests.test_exact_ok_matches_the_requested_count",),
            ),
        )
        runner.run_tests = lambda root, tests, scratch: completed
        saved = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = self.tmp.name
        stdout, stderr = io.StringIO(), io.StringIO()
        try:
            with redirect_stdout(stdout), redirect_stderr(stderr):
                code = runner.main()
        finally:
            if saved is None:
                os.environ.pop("TMPDIR", None)
            else:
                os.environ["TMPDIR"] = saved
        return code, stderr.getvalue()

    @staticmethod
    def _restore_env(saved: dict[str, str | None]) -> None:
        for key, value in saved.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value
