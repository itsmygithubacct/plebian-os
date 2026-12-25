"""Qualify writes GATES.json for a passing fixture and for a failed gate."""

import errno
import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from qual import lanes, qualify_run, rootns
from qual.qualify_run import (
    _a6,
    _job_env,
    _resolve_hygiene_scan,
    _run,
    _scanner_env,
    qualify,
    scratch_clone,
    systemd_user_argv,
)

ROOT = Path(__file__).resolve().parents[1]

_BUS_UNREACHABLE = (
    "Failed to connect to bus",
    "Failed to connect to user scope bus",
    "No medium found",
    "XDG_RUNTIME_DIR not defined",
    "not been booted",
)


def _user_bus_unreachable(text: str) -> bool:
    return any(marker in text for marker in _BUS_UNREACHABLE)


def _restore_env(saved: dict[str, str | None]) -> None:
    for key, value in saved.items():
        if value is None:
            os.environ.pop(key, None)
        else:
            os.environ[key] = value


def git(repo, *args):
    subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True)


def init_repo(path):
    path.mkdir(parents=True)
    git(path, "init", "-q", "-b", "main")
    git(path, "config", "user.email", "itsmygithubacct@users.noreply.github.com")
    git(path, "config", "user.name", "itsmygithubacct")
    workflow = path / ".github" / "workflows"
    workflow.mkdir(parents=True)
    (workflow / "test.yml").write_text(
        "name: test\n"
        "jobs:\n"
        "  test:\n"
        "    steps:\n"
        "      - name: Check shell and Python syntax\n"
        "        run: python3 -c 'print(1)'\n"
        "      - name: Run desktop tests\n"
        "        run: python3 -c 'print(2)'\n"
        "      - name: Parse and lint scripts\n"
        "        run: python3 -c 'print(3)'\n"
        "      - name: F120 authority profile tests\n"
        "        run: python3 -c 'print(4)'\n"
    )
    (path / "README").write_text("one\n")
    git(path, "add", "README", ".github")
    git(path, "commit", "-q", "-m", "init")
    return subprocess.run(
        ["git", "-C", str(path), "rev-parse", "HEAD"], check=True, capture_output=True, text=True
    ).stdout.strip()


class QualifyTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.enterContext(patch.object(rootns, "INSTALLED", str(self.root / "root-helper")))
        self.enterContext(patch.object(rootns, "PUBLICATION_FILE", str(self.root / "publication")))
        self.repos = {}
        keys = ["PLEBIAN_OS_REF", *lanes.LANE_KEYS.values()]
        for key in keys:
            name = key.lower()
            self.repos[key] = init_repo(self.root / "src" / name)
        pins = "".join(f"{key}={sha}\n" for key, sha in self.repos.items())
        release = self.root / "releases"
        release.mkdir()
        (release / "fixture.env").write_text(pins)
        catalog = {
            "pins": [
                {"key": key, "url": "file://" + str(self.root / "src" / key.lower()), "fallback": "none"}
                for key in self.repos
            ]
        }
        qual = self.root / "qual"
        qual.mkdir()
        (qual / "catalog.json").write_text(json.dumps(catalog))
        self.sources = {key: self.root / "src" / key.lower() for key in self.repos}
        self.evidence = self.root / "evidence"

    def spec(self, fail_lane=False, fail_a6=False):
        def command(code):
            return ["python3", "-c", f"raise SystemExit({code})"]

        lanes_spec = {}
        for index, lane in enumerate(lanes.LANES):
            code = 1 if fail_lane and index == 0 else 0
            lanes_spec[lane] = {"name": "fixture", "command": command(code)}
        return {
            "lanes": lanes_spec,
            "a3": {"command": command(0)},
            "a4": {"command": ["python3", "-c", "print('mutations killed: 11/11')"]},
            "a6": {"command": command(1 if fail_a6 else 0)},
        }

    def _passthrough(self):
        wrapper = self.root / "passthrough.py"
        wrapper.write_text(
            "#!/usr/bin/env python3\n"
            "import os, sys\n"
            "idx = sys.argv.index('--')\n"
            "os.execvp(sys.argv[idx + 1], sys.argv[idx + 1:])\n"
        )
        wrapper.chmod(wrapper.stat().st_mode | stat.S_IXUSR)
        os.environ["PLEBIAN_QUAL_SYSTEMD_RUN"] = str(wrapper)
        self.addCleanup(os.environ.pop, "PLEBIAN_QUAL_SYSTEMD_RUN", None)

    def test_failed_gate_still_writes_gates_json(self):
        self._passthrough()
        os.environ["PLEBIAN_QUAL_FIXTURE"] = "1"
        self.addCleanup(os.environ.pop, "PLEBIAN_QUAL_FIXTURE", None)
        status = qualify("fixture", self.root, self.evidence, self.sources, fixture_spec=self.spec(fail_a6=True))
        payload = json.loads((self.evidence / "GATES.json").read_text())
        self.assertEqual(status, 1)
        self.assertFalse(payload["passed"])
        self.assertTrue(payload["fixture"])
        self.assertFalse(payload["release_evidence"])
        self.assertTrue(any(row["id"] == "A6" and row["passed"] is False for row in payload["gates"]))
        self.assertEqual(payload["commit"], self.repos["PLEBIAN_OS_REF"])

    def test_passing_fixture_records_counts_and_systemd_user_units(self):
        record = self.root / "argv.txt"
        wrapper = self.root / "wrap.py"
        wrapper.write_text(
            "#!/usr/bin/env python3\n"
            "import os, pathlib, sys\n"
            f"pathlib.Path({str(record)!r}).write_text('\\n'.join(sys.argv))\n"
            "idx = sys.argv.index('--')\n"
            "os.execvp(sys.argv[idx + 1], sys.argv[idx + 1:])\n"
        )
        wrapper.chmod(wrapper.stat().st_mode | stat.S_IXUSR)
        os.environ["PLEBIAN_QUAL_FIXTURE"] = "1"
        os.environ["PLEBIAN_QUAL_SYSTEMD_RUN"] = str(wrapper)
        self.addCleanup(os.environ.pop, "PLEBIAN_QUAL_FIXTURE", None)
        self.addCleanup(os.environ.pop, "PLEBIAN_QUAL_SYSTEMD_RUN", None)
        temporary = {}

        def runner(command, cwd, log, env):
            if env.get("QUAL_CONTEXT") in qualify_run.A2_CONTEXTS:
                path = Path(env["TMPDIR"])
                self.assertEqual(path, path.resolve())
                self.assertLess(len(os.fsencode(path)), 32)
                self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o700)
                temporary[cwd.name, env["QUAL_CONTEXT"]] = path
            return qualify_run._run(command, cwd, log, env)

        status = qualify(
            "fixture", self.root, self.evidence, self.sources, fixture_spec=self.spec(), runner=runner,
        )
        payload = json.loads((self.evidence / "GATES.json").read_text())
        self.assertEqual(status, 0, payload)
        self.assertTrue(payload["passed"])
        self.assertFalse(payload["release_evidence"])
        mutation = next(row for row in payload["gates"] if row["id"] == "A4")
        self.assertEqual(mutation["counts"]["killed"], 11)
        self.assertEqual(mutation["counts"]["total"], 11)
        self.assertEqual(mutation["exit_status"], 0)
        recorded = record.read_text()
        self.assertIn("systemd-run", recorded)
        self.assertIn("--user", recorded)
        self.assertIn("--wait", recorded)
        self.assertIn("--collect", recorded)
        self.assertIn("--pipe", recorded)
        last_lane = lanes.LANES[-1]
        last_cwd = (self.evidence / "scratch" / last_lane).resolve()
        last_commit = self.repos[lanes.LANE_KEYS[last_lane]]
        self.assertIn(f"--working-directory={last_cwd}", recorded)
        self.assertIn(f"--setenv=QUAL_COMMIT={last_commit}", recorded)
        self.assertIn("--setenv=QUAL_CONTEXT=clean-console", recorded)
        environment = self.evidence / "scratch" / "environment" / last_lane
        for context in ("live", "clean-console"):
            directory = environment / context / "home"
            self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o700)
        self.assertIn(f"--setenv=HOME={environment / 'clean-console' / 'home'}", recorded)
        self.assertIn(f"--setenv=TMPDIR={temporary[last_lane, 'clean-console']}", recorded)
        self.assertEqual(len(temporary), len(lanes.LANES) * len(qualify_run.A2_CONTEXTS))
        self.assertEqual(len(set(temporary.values())), len(temporary))
        self.assertTrue(all(not path.exists() for path in temporary.values()))
        clean = [row for row in payload["gates"] if row["context"] == "clean-console"]
        self.assertEqual(len(clean), len(lanes.LANES))

    def test_a2_temporary_directory_works_with_a_read_only_root(self):
        normal = tempfile.TemporaryDirectory

        def temporary(*, prefix, dir):
            if dir == "/var/tmp":
                raise OSError(errno.EROFS, "read-only file system")
            return normal(prefix=prefix, dir=dir)

        with patch.object(tempfile, "TemporaryDirectory", side_effect=temporary) as allocate:
            with qualify_run._a2_temporary_directory() as temp:
                directory = Path(temp)
                self.assertEqual(directory.parent, Path("/tmp"))
                self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o700)
                self.assertEqual(directory.resolve(), directory)
                self.assertLess(len(os.fsencode(directory)), 32)
            self.assertFalse(directory.exists())
            self.assertEqual([call.kwargs["dir"] for call in allocate.call_args_list], ["/var/tmp", "/tmp"])

    def test_toolkit_lane_socket_paths_fit(self):
        longest = ("qemu-mgr-test-g_csqn2a/shared-tmp/kilix-qemu-1000/"
                   "alpha-an-acl-with-a-mask-and-no-named-entry.qmp")
        with qualify_run._lane_temporary_directory("kilix-tui-utils") as temp:
            directory = Path(temp)
            self.assertEqual(directory.parent, Path("/tmp"))
            self.assertEqual(directory.resolve(), directory)
            self.assertEqual(stat.S_IMODE(directory.stat().st_mode), 0o700)
            self.assertLessEqual(len(os.fsencode(directory / longest)), 107)
            (directory / "left").mkdir()
        self.assertFalse(directory.exists())
        with patch.object(qualify_run, "_a2_temporary_directory") as ordinary:
            self.assertIs(qualify_run._lane_temporary_directory("kilix"), ordinary.return_value)

    def test_short_temporary_directory_never_adopts_an_existing_name(self):
        with qualify_run._short_temporary_directory() as taken:
            name = Path(taken).name
            with patch.object(qualify_run.secrets, "token_hex", return_value=name):
                with self.assertRaises(FileExistsError):
                    with qualify_run._short_temporary_directory():
                        self.fail("reused a taken name")
            self.assertTrue(Path(taken).is_dir())

    def test_kilix_a2_fixture_workflow_stages_only_expected_sources(self):
        repo = self.root / "kilix"
        workflow = repo / ".github" / "workflows" / "test.yml"
        workflow.parent.mkdir(parents=True)
        names = sorted(lanes.KILIX_FIXTURE_VARIABLES)
        workflow.write_text(
            "".join(f"- name: {title}\n  run: echo {key}\n"
                    for key, title in lanes.KILIX_FIXTURE_WORKFLOW)
        )

        def run(command, cwd, _log, env):
            self.assertEqual(cwd, repo)
            self.assertEqual(command, ["bash", "-e", "-c", "echo qwen\necho shared"])
            scratch = Path(env["RUNNER_TEMP"])
            with Path(env["GITHUB_ENV"]).open("w") as output:
                for name in names:
                    path = scratch / name.lower()
                    (path / ".git").mkdir(parents=True)
                    output.write(f"{name}={path}\n")
                if scratch.name == "invalid":
                    output.write("PATH=/usr/bin\n")
            return 0, ""

        env = qualify_run._kilix_test_fixtures(repo, self.root / "valid", self.root / "valid.log", run)
        self.assertEqual(set(env), set(names))
        self.assertTrue(all(Path(value).is_dir() for value in env.values()))
        with self.assertRaisesRegex(ValueError, "invalid source assignment"):
            qualify_run._kilix_test_fixtures(repo, self.root / "invalid", self.root / "invalid.log", run)

    def test_kilix_a2_requires_the_separate_omp_sizer_when_declared(self):
        repo = self.root / "kilix"
        workflow = repo / ".github" / "workflows" / "test.yml"
        workflow.parent.mkdir(parents=True)
        sizer = "KILIX_OMP_SIZER_TEST_SOURCE"
        base = sorted(lanes.KILIX_FIXTURE_VARIABLES)

        def stage(case, advertised, supplied):
            steps = {"qwen": "echo qwen", "shared": "echo shared"}
            if advertised:
                steps["shared"] = f'fetch_fixture kilix-system-monitor "$sizer_ref" {sizer} kilix-system-monitor-sizer'
            workflow.write_text("".join(
                f"- name: {title}\n  run: {steps[key]}\n" for key, title in lanes.KILIX_FIXTURE_WORKFLOW
            ))

            def run(command, _cwd, _log, env):
                self.assertEqual(command[-1], "echo qwen\n" + steps["shared"])
                with Path(env["GITHUB_ENV"]).open("w") as output:
                    for i, name in enumerate(supplied):
                        path = Path(env["RUNNER_TEMP"]) / f"source-{i}"
                        (path / ".git").mkdir(parents=True)
                        output.write(f"{name}={path}\n")
                return 0, ""

            return qualify_run._kilix_test_fixtures(repo, self.root / case, self.root / f"{case}.log", run)

        result = stage("new", True, base + [sizer])
        self.assertEqual(set(result), set(base + [sizer]))
        self.assertNotEqual(result[sizer], result["KILIX_DEVICE_LEASE_TEST_SOURCE"])
        with self.assertRaisesRegex(ValueError, "missing: " + sizer):
            stage("missing", True, base)
        with self.assertRaisesRegex(ValueError, "invalid source assignment"):
            stage("unexpected", False, base + [sizer])
        with self.assertRaisesRegex(ValueError, "invalid source assignment"):
            stage("repeated", True, base + [sizer, sizer])

    def test_counts_use_outer_unittest_summary_after_nested_failure(self):
        from qual.gates import counts_from

        nested = "Ran 1 test in 0.001s\n\nFAILED (errors=1)\n"
        outer = "Ran 3509 tests in 1.0s\n\nOK (skipped=134)\n"
        self.assertEqual(
            counts_from(nested + outer),
            {"ran": 3509, "failures": 0, "errors": 0, "skipped": 134},
        )
        self.assertEqual(
            counts_from(nested + "Ran 9 tests in 1.0s\n"),
            {"ran": 9},
        )

    def test_counts_preserve_outer_unittest_failure_after_nested_success(self):
        from qual.gates import counts_from

        nested = "Ran 1 test in 0.001s\n\nOK\n"
        outer = "Ran 5 tests in 1.0s\n\nFAILED (failures=1, errors=2, skipped=1)\n"
        self.assertEqual(
            counts_from(nested + outer),
            {"ran": 5, "failures": 1, "errors": 2, "skipped": 1},
        )

    def test_normal_a4_runs_the_current_release_guards(self):
        from qual.gates import counts_from
        from qual.qualify_run import _a4

        self.assertEqual(counts_from("mutations killed: 4/4\n"), {"killed": 4, "total": 4})
        self.assertEqual(
            counts_from("F109 selector mutations killed: 11/11\n"),
            {"killed": 11, "total": 11},
        )
        captured = {}

        def runner(command, cwd, log, env):
            captured["command"] = list(command)
            captured["env"] = dict(env)
            log.parent.mkdir(parents=True, exist_ok=True)
            text = "mutations killed: 4/4\n"
            log.write_text(text)
            return 0, text

        rows = _a4(self.root, "a" * 40, self.evidence, None, runner)
        self.assertEqual(captured["command"], ["python3", "tests/run_current_a4_mutations.py"])
        self.assertEqual(rows[0]["counts"], {"killed": 4, "total": 4})
        self.assertTrue(rows[0]["passed"])
        self.assertNotIn(
            "F109 selector mutations killed:",
            (self.evidence / "a4" / "mutations.log").read_text(),
        )
        self.assertEqual(captured["env"]["TMPDIR"], str(qualify_run._a4_scratch(self.evidence)))
        self.assertNotIn("scratch-workers", captured["env"]["TMPDIR"])
        self.assertTrue(Path(captured["env"]["TMPDIR"]).is_dir())

    def test_normal_a4_uses_the_qualification_scratch(self):
        from qual.qualify_run import _a4

        scratch = self.evidence / "scratch"
        scratch.mkdir(parents=True)
        scratch.chmod(0o700)
        other = self.root / "configured-temp"
        other.mkdir()
        saved = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = str(other)
        self.addCleanup(_restore_env, {"TMPDIR": saved})
        captured = {}

        def runner(command, cwd, log, env):
            captured["env"] = dict(env)
            log.parent.mkdir(parents=True, exist_ok=True)
            text = "mutations killed: 1/1\n"
            log.write_text(text)
            return 0, text

        rows = _a4(self.root, "a" * 40, self.evidence, None, runner)
        self.assertEqual(captured["env"]["TMPDIR"], str(scratch))
        self.assertTrue(rows[0]["passed"])

    def test_normal_a4_uses_configured_temp_when_scratch_is_absent(self):
        from qual.qualify_run import _a4

        self.assertFalse((self.evidence / "scratch").exists())
        configured = self.root / "configured-temp"
        configured.mkdir()
        saved = os.environ.get("TMPDIR")
        os.environ["TMPDIR"] = str(configured)
        self.addCleanup(_restore_env, {"TMPDIR": saved})
        captured = {}

        def runner(command, cwd, log, env):
            captured["env"] = dict(env)
            log.parent.mkdir(parents=True, exist_ok=True)
            text = "mutations killed: 1/1\n"
            log.write_text(text)
            return 0, text

        _a4(self.root, "a" * 40, self.evidence, None, runner)
        self.assertEqual(captured["env"]["TMPDIR"], str(configured))
        self.assertNotIn("scratch-workers", captured["env"]["TMPDIR"])

    def test_fixture_a4_does_not_set_a_mutation_scratch(self):
        from qual.qualify_run import _a4

        captured = {}

        def runner(command, cwd, log, env):
            captured["env"] = dict(env)
            log.parent.mkdir(parents=True, exist_ok=True)
            text = "mutations killed: 1/1\n"
            log.write_text(text)
            return 0, text

        _a4(self.root, "a" * 40, self.evidence, self.spec(), runner)
        self.assertNotIn("TMPDIR", captured["env"])

    def test_release_a4_sources_do_not_name_a_private_worker_directory(self):
        for relative in ("qual/qualify_run.py", "tests/run_current_a4_mutations.py"):
            self.assertNotIn("scratch-workers", (ROOT / relative).read_text())

    def test_missing_pin_is_a_failed_gate_not_a_skip(self):
        self._passthrough()
        text = (self.root / "releases" / "fixture.env").read_text().splitlines()
        kept = [line for line in text if not line.startswith("KILIX_LICENSE_REF=")]
        (self.root / "releases" / "fixture.env").write_text("\n".join(kept) + "\n")
        os.environ["PLEBIAN_QUAL_FIXTURE"] = "1"
        self.addCleanup(os.environ.pop, "PLEBIAN_QUAL_FIXTURE", None)
        status = qualify("fixture", self.root, self.evidence, self.sources, fixture_spec=self.spec())
        payload = json.loads((self.evidence / "GATES.json").read_text())
        self.assertEqual(status, 1)
        pins = [row for row in payload["gates"] if row["lane"] == "kilix-license" and row["name"] == "pin"]
        self.assertEqual(len(pins), 2)
        self.assertTrue(all(row["passed"] is False for row in pins))

    def test_fixture_spec_without_the_environment_marker_is_refused(self):
        os.environ.pop("PLEBIAN_QUAL_FIXTURE", None)
        with self.assertRaises(SystemExit):
            qualify("fixture", self.root, self.evidence, self.sources, fixture_spec=self.spec())

    def test_pin_file_cannot_carry_the_fixture_marker(self):
        with (self.root / "releases" / "fixture.env").open("a") as stream:
            stream.write("PLEBIAN_QUAL_FIXTURE=1\n")
        with self.assertRaises(SystemExit):
            qualify("fixture", self.root, self.evidence, self.sources)

    def test_a6_scans_catalog_pins_without_an_a2_lane(self):
        key = "KILIX_SECRETS_REF"
        repo = self.root / "src" / "kilix-secrets"
        commit = init_repo(repo)
        catalog_path = self.root / "qual" / "catalog.json"
        catalog = json.loads(catalog_path.read_text())
        catalog["pins"].extend([
            {"key": key, "url": repo.as_uri()},
            {"key": "NEURONTE_REF", "url": repo.as_uri(), "from_base": True},
        ])
        catalog_path.write_text(json.dumps(catalog))
        with (self.root / "releases" / "fixture.env").open("a") as stream:
            stream.write(f"{key}={commit}\n")
        self.sources[key] = repo
        with patch.dict(os.environ, {qualify_run.FIXTURE_KEY: "1"}):
            status = qualify(
                "fixture", self.root, self.evidence, self.sources,
                fixture_spec=self.spec(), runner=self._ok_runner(),
            )
        self.assertEqual(status, 1)
        payload = json.loads((self.evidence / "GATES.json").read_text())
        rows = {row["name"]: row for row in payload["gates"] if row["id"] == "A6"}
        self.assertEqual(rows[key]["commit"], commit)
        self.assertTrue(rows[key]["passed"])
        self.assertTrue(rows[key]["recursive"])
        missing = rows["NEURONTE_REF"]
        self.assertFalse(missing["passed"])
        self.assertIn("missing or invalid pin", Path(missing["log"]).read_text())

    def test_scratch_clone_limits_all_ref_history_to_the_pin(self):
        source = self.sources["PLEBIAN_OS_REF"]
        pin = self.repos["PLEBIAN_OS_REF"]
        subprocess.run(["git", "-C", source, "switch", "-c", "local-qa"], check=True, capture_output=True)
        subprocess.run(
            ["git", "-C", source, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "commit", "--allow-empty", "-m", "local branch"],
            check=True, capture_output=True,
        )
        subprocess.run(["git", "-C", source, "tag", "local-qa-tag"], check=True, capture_output=True)
        dest = self.evidence / "scratch" / "exact"
        scratch_clone(source, dest, pin)
        history = subprocess.check_output(["git", "-C", dest, "rev-list", "--all"], text=True)
        self.assertEqual(history.splitlines(), [pin])
        source_ref = subprocess.check_output(["git", "-C", source, "branch", "--show-current"], text=True)
        self.assertEqual(source_ref.strip(), "local-qa")

    def test_shallow_local_source_falls_back_to_full_history(self):
        key = "PLEBIAN_OS_REF"
        source = self.sources[key]
        previous = self.repos[key]
        subprocess.run(
            ["git", "-C", source, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "commit", "--allow-empty", "-m", "candidate"],
            check=True, capture_output=True,
        )
        pin = subprocess.check_output(["git", "-C", source, "rev-parse", "HEAD"], text=True).strip()
        shallow = self.root / "shallow"
        subprocess.run(["git", "clone", "--depth", "1", source.as_uri(), shallow],
                       check=True, capture_output=True)
        dest = self.evidence / "scratch" / "exact"
        with self.assertRaisesRegex(SystemExit, "incomplete history"):
            scratch_clone(shallow, dest, pin)
        catalog = {key: qualify_run.load_catalog(self.root / "qual" / "catalog.json")[0]}
        complete = qualify_run._source_for(key, pin, {key: shallow}, catalog, self.evidence / "objects")
        scratch_clone(complete, dest, pin)
        history = subprocess.check_output(["git", "-C", dest, "rev-list", "--all"], text=True)
        self.assertEqual(history.splitlines(), [pin, previous])

    def test_staging_fills_empty_gitlink_directories(self):
        repo = self.sources["PLEBIAN_OS_REF"]
        child = self.sources["PLEB_REF"]
        child_commit = self.repos["PLEB_REF"]
        path = "third_party/component"
        (repo / ".gitmodules").write_text(f'[submodule "component"]\n\tpath = {path}\n\turl = {child.as_uri()}\n')
        subprocess.run(["git", "-C", repo, "add", ".gitmodules"], check=True, capture_output=True)
        subprocess.run(["git", "-C", repo, "update-index", "--add", "--cacheinfo", f"160000,{child_commit},{path}"],
                       check=True, capture_output=True)
        subprocess.run(
            ["git", "-C", repo, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
             "commit", "-m", "pin component"],
            check=True, capture_output=True,
        )
        commit = subprocess.check_output(["git", "-C", repo, "rev-parse", "HEAD"], text=True).strip()
        dest = self.evidence / "scratch" / "parent"
        scratch_clone(repo, dest, commit)
        self.assertTrue((dest / path).is_dir())
        self.assertIsNone(qualify_run._materialize_submodules(
            dest, {path: child}, self.evidence / "objects", repo.as_uri(),
        ))
        self.assertEqual(qualify_run.rev_parse(dest / path, "HEAD"), child_commit)
        self.assertEqual(qualify_run.porcelain(dest), "")

    def test_unprivileged_production_run_does_not_pass_the_release_gate(self):
        def runner(command, cwd, log, env):
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text("Ran 1 test in 0.001s\nOK\n")
            return 0, log.read_text()

        def probe():
            return {
                "root_writable": False,
                "root_errno": 30,
                "tmp_writable": True,
                "tmp_mode": "1777",
                "session_env_exists": False,
                "local_hidden": True,
                "euid": 0,
                "uid_map": "0 0 1",
                "exit_status": 0,
            }

        os.environ.pop("PLEBIAN_QUAL_FIXTURE", None)
        status = qualify("fixture", self.root, self.evidence, self.sources, runner=runner, probe=probe)
        payload = json.loads((self.evidence / "GATES.json").read_text())
        release = next(row for row in payload["gates"] if row["name"] == "release-gate")
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertFalse(payload["release_evidence"])
        self.assertFalse(payload["fixture"])

    def _release_facts(self, euid=None):
        return {
            "root_writable": False,
            "root_errno": errno.EROFS,
            "tmp_writable": True,
            "tmp_mode": "1777",
            "session_env_exists": False,
            "local_hidden": True,
            "euid": os.geteuid() if euid is None else euid,
            "uid_map": rootns.host_uid_map(),
        }

    def _write_helper_evidence(self, publication, commit, *, record_commit=None, facts=None):
        gates_dir = rootns.evidence_gates(publication) / commit
        gates_dir.mkdir(parents=True, mode=0o700, exist_ok=True)
        (gates_dir / "suite.log").write_text("Ran 1 test in 0.001s\nOK\n")
        payload = {
            "commit": commit if record_commit is None else record_commit,
            "identity_ok": True,
            "identity": "identity ok",
            "isolation_ok": True,
            "facts": facts or self._release_facts(),
            "root_namespace": True,
            "suite_ran": True,
            "suite_exit": 0,
            "passed": True,
        }
        (gates_dir / "a3-helper.json").write_text(json.dumps(payload) + "\n")
        return gates_dir

    def _publication_file(self, publication):
        pointer = self.root / "publication-path"
        pointer.write_text(str(publication) + "\n")
        return pointer

    def _ok_runner(self):
        def runner(command, cwd, log, env):
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text("Ran 1 test in 0.001s\nOK\n")
            return 0, log.read_text()

        return runner

    def _user_namespace_probe(self):
        def probe():
            return {
                "root_writable": False,
                "root_errno": errno.EROFS,
                "tmp_writable": True,
                "tmp_mode": "1777",
                "session_env_exists": False,
                "local_hidden": True,
                "euid": 0,
                "uid_map": "0 1000 1",
                "exit_status": 0,
            }

        return probe

    def _production(self, runner, helper=None, publication=None):
        os.environ.pop("PLEBIAN_QUAL_FIXTURE", None)
        scanner = self._scanner(self.root / "fixture-bin")
        with (
            patch.object(qualify_run, "_TRUSTED_HYGIENE_SCANNERS", (scanner,)),
            patch.object(qualify_run, "_kilix_test_fixtures", return_value={}),
        ):
            return qualify(
                "fixture",
                self.root,
                self.evidence,
                self.sources,
                runner=runner,
                probe=self._user_namespace_probe(),
                helper=helper,
                publication_file=None if publication is None else self._publication_file(publication),
            )

    def _release_row(self):
        payload = json.loads((self.evidence / "GATES.json").read_text())
        release = next(row for row in payload["gates"] if row["id"] == "A3" and row["name"] == "release-gate")
        return payload, release

    def test_fresh_helper_evidence_opens_the_release_gate(self):
        publication = self.sources["PLEBIAN_OS_REF"]
        commit = self.repos["PLEBIAN_OS_REF"]

        def helper(requested):
            self.assertEqual(requested, commit)
            self._write_helper_evidence(publication, requested)
            return 0

        status = self._production(self._ok_runner(), helper, publication)
        payload, release = self._release_row()
        self.assertEqual(status, 0, payload)
        self.assertTrue(release["passed"], release)
        self.assertTrue(release["root_namespace"])
        self.assertTrue(payload["release_evidence"])
        self.assertFalse(payload["fixture"])
        isolation = json.loads((self.evidence / "a3" / "isolation.log").read_text())
        self.assertIs(isolation["root_writable"], False)
        self.assertIs(isolation["tmp_writable"], True)
        self.assertEqual(str(isolation["tmp_mode"]), "1777")
        self.assertIs(isolation["session_env_exists"], False)
        self.assertNotEqual(isolation["euid"], 0)
        probe = json.loads((self.evidence / "a3" / "probe.log").read_text())
        self.assertEqual(probe["euid"], 0)
        suite = next(row for row in payload["gates"] if row["id"] == "A3" and row["name"] == "suite")
        self.assertTrue(suite["passed"])
        self.assertNotEqual(suite["euid"], 0)
        self.assertIn("Ran 1 test", (self.evidence / "a3" / "suite.log").read_text())
        for name in ("closure", "syntax", "identity"):
            row = next(item for item in payload["gates"] if item["id"] == "A3" and item["name"] == name)
            self.assertTrue(row["passed"], name)

    def test_missing_helper_does_not_call_sudo(self):
        calls = []

        def runner(command, cwd, log, env):
            calls.append(list(command))
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text("Ran 1 test in 0.001s\nOK\n")
            return 0, log.read_text()

        status = self._production(runner)
        payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(payload["release_evidence"])
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertIn("not installed", (self.evidence / "a3" / "release-gate.log").read_text())
        self.assertFalse(any(command and command[0] == "sudo" for command in calls))

    def test_stale_helper_evidence_stays_closed(self):
        publication = self.sources["PLEBIAN_OS_REF"]
        commit = self.repos["PLEBIAN_OS_REF"]
        self._write_helper_evidence(publication, commit)

        def helper(requested):
            return 0

        status = self._production(self._ok_runner(), helper, publication)
        _payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertIn("stale", (self.evidence / "a3" / "release-gate.log").read_text())
        isolation = json.loads((self.evidence / "a3" / "isolation.log").read_text())
        self.assertEqual(isolation["euid"], 0)

    def test_helper_evidence_for_another_commit_is_rejected(self):
        publication = self.sources["PLEBIAN_OS_REF"]
        commit = self.repos["PLEBIAN_OS_REF"]
        other = "0123456789abcdef0123456789abcdef01234567"

        def helper(requested):
            self._write_helper_evidence(publication, requested, record_commit=other)
            return 0

        status = self._production(self._ok_runner(), helper, publication)
        _payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        text = (self.evidence / "a3" / "release-gate.log").read_text()
        self.assertIn(other, text)
        self.assertIn(commit, text)

    def test_nonzero_helper_exit_is_rejected(self):
        publication = self.sources["PLEBIAN_OS_REF"]

        def helper(requested):
            self._write_helper_evidence(publication, requested)
            return 3

        status = self._production(self._ok_runner(), helper, publication)
        _payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertIn("helper exited 3", (self.evidence / "a3" / "release-gate.log").read_text())

    def test_dirty_published_tree_closes_the_release_gate(self):
        publication = self.sources["PLEBIAN_OS_REF"]
        (publication / "dirty").write_text("x\n")

        def helper(requested):
            self._write_helper_evidence(publication, requested)
            return 0

        status = self._production(self._ok_runner(), helper, publication)
        payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertIn("not clean", (self.evidence / "a3" / "release-gate.log").read_text())
        identity = next(row for row in payload["gates"] if row["id"] == "A3" and row["name"] == "identity")
        self.assertFalse(identity["passed"])

    def test_root_euid_in_helper_evidence_is_not_the_release_namespace(self):
        publication = self.sources["PLEBIAN_OS_REF"]

        def helper(requested):
            self._write_helper_evidence(publication, requested, facts=self._release_facts(euid=0))
            return 0

        status = self._production(self._ok_runner(), helper, publication)
        payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertIn("isolation", (self.evidence / "a3" / "release-gate.log").read_text())
        suite = next(row for row in payload["gates"] if row["id"] == "A3" and row["name"] == "suite")
        self.assertFalse(suite["passed"])
        self.assertEqual(suite["euid"], 0)

    def test_release_stays_closed_when_workflow_evidence_fails(self):
        publication = self.sources["PLEBIAN_OS_REF"]

        def runner(command, cwd, log, env):
            log.parent.mkdir(parents=True, exist_ok=True)
            if command and command[0] == "bash":
                log.write_text("workflow failed\n")
                return 1, log.read_text()
            log.write_text("Ran 1 test in 0.001s\nOK\n")
            return 0, log.read_text()

        def helper(requested):
            self._write_helper_evidence(publication, requested)
            return 0

        status = self._production(runner, helper, publication)
        payload, release = self._release_row()
        self.assertEqual(status, 1)
        self.assertFalse(release["passed"])
        self.assertFalse(release["root_namespace"])
        self.assertIn("workflow evidence failed", (self.evidence / "a3" / "release-gate.log").read_text())
        suite = next(row for row in payload["gates"] if row["id"] == "A3" and row["name"] == "suite")
        self.assertTrue(suite["passed"])
        for name in ("closure", "syntax"):
            row = next(item for item in payload["gates"] if item["id"] == "A3" and item["name"] == name)
            self.assertFalse(row["passed"], name)

    def test_systemd_argv_targets_one_unit(self):
        cwd = self.root / "service-cwd"
        cwd.mkdir()
        env = {"PATH": "/usr/bin:/bin", "QUAL_COMMIT": "abc", "QUAL_CONTEXT": "clean-console"}
        argv = systemd_user_argv("unit-one", ["python3", "-c", "raise SystemExit(0)"], cwd, env)
        self.assertEqual(
            argv[:6],
            ["systemd-run", "--user", "--wait", "--collect", "--quiet", "--pipe"],
        )
        self.assertIn(f"--working-directory={cwd.resolve()}", argv)
        self.assertIn("--unit=unit-one", argv)
        self.assertIn("--setenv=QUAL_COMMIT=abc", argv)
        self.assertIn("--setenv=QUAL_CONTEXT=clean-console", argv)
        self.assertIn("--setenv=PATH=/usr/bin:/bin", argv)
        self.assertIn("UMask=0022", argv)
        split = argv.index("--")
        self.assertLess(argv.index("--pipe"), split)
        self.assertLess(argv.index("--expand-environment=no"), split)
        self.assertLess(argv.index(f"--working-directory={cwd.resolve()}"), split)
        self.assertEqual(
            argv[split + 1 :],
            [
                "/usr/bin/env",
                "-i",
                "--",
                "PATH=/usr/bin:/bin",
                "QUAL_COMMIT=abc",
                "QUAL_CONTEXT=clean-console",
                "python3",
                "-c",
                "raise SystemExit(0)",
            ],
        )

    def test_transient_command_starts_from_the_supplied_environment_only(self):
        cwd = self.root / "private-cwd"
        cwd.mkdir()
        env = {
            "PATH": "/usr/local/bin:/usr/bin:/bin",
            "LANG": "C.UTF-8",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_ASKPASS": "/bin/true",
            "QUAL_CONTEXT": "clean-console",
            "PLEBIAN_QUAL_PRIVATE": "scratch",
        }
        argv = systemd_user_argv("unit-private", ["python3", "-c", "raise SystemExit(0)"], cwd, env)
        split = argv.index("--")
        self.assertEqual(
            argv[split + 1 :],
            [
                "/usr/bin/env",
                "-i",
                "--",
                *[f"{key}={value}" for key, value in env.items()],
                "python3",
                "-c",
                "raise SystemExit(0)",
            ],
        )
        client = argv[:split]
        for key, value in env.items():
            self.assertIn(f"--setenv={key}={value}", client)
        self.assertFalse(any(item.startswith("--setenv=DISPLAY=") for item in client))
        self.assertFalse(any(item.startswith("--setenv=SSH_AUTH_SOCK=") for item in client))
        with self.assertRaises(SystemExit):
            systemd_user_argv("unit-bad", ["FOO=bar"], cwd, env)

    def test_job_env_finds_runtime_dir_without_inventing_a_session_bus(self):
        saved = {key: os.environ.get(key) for key in ("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS")}
        try:
            os.environ.pop("XDG_RUNTIME_DIR", None)
            os.environ.pop("DBUS_SESSION_BUS_ADDRESS", None)
            bare = _job_env({"QUAL_COMMIT": "abc", "QUAL_CONTEXT": "live"})
            self.assertNotIn("DBUS_SESSION_BUS_ADDRESS", bare)
            self.assertEqual(bare["QUAL_COMMIT"], "abc")
            self.assertEqual(bare["PATH"], "/usr/local/bin:/usr/bin:/bin")
            runtime = Path("/run/user") / str(os.getuid())
            if (runtime / "systemd" / "private").exists() or (runtime / "bus").exists():
                self.assertEqual(bare["XDG_RUNTIME_DIR"], str(runtime))
            else:
                self.assertNotIn("XDG_RUNTIME_DIR", bare)
            os.environ["XDG_RUNTIME_DIR"] = str(runtime)
            os.environ["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={runtime}/bus"
            filled = _job_env({"QUAL_CONTEXT": "clean-console"})
            self.assertEqual(filled["XDG_RUNTIME_DIR"], str(runtime))
            self.assertEqual(filled["DBUS_SESSION_BUS_ADDRESS"], f"unix:path={runtime}/bus")
            self.assertEqual(filled["QUAL_CONTEXT"], "clean-console")
            self.assertNotIn("HOME", filled)
        finally:
            for key, value in saved.items():
                if value is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = value

    def test_real_user_unit_delivers_cwd_env_streams_and_nonzero_exit(self):
        os.environ.pop("PLEBIAN_QUAL_SYSTEMD_RUN", None)
        os.environ.pop("PLEBIAN_QUAL_FIXTURE", None)
        saved = {key: os.environ.get(key) for key in ("XDG_RUNTIME_DIR", "DBUS_SESSION_BUS_ADDRESS")}
        os.environ.pop("XDG_RUNTIME_DIR", None)
        os.environ.pop("DBUS_SESSION_BUS_ADDRESS", None)
        self.addCleanup(_restore_env, saved)
        # The user manager runs outside A3 and cannot see its private /tmp.
        directory = tempfile.TemporaryDirectory(
            dir=os.environ.get(rootns.SUITE_SCRATCH), prefix="systemd-cwd-",
        )
        self.addCleanup(directory.cleanup)
        work = Path(directory.name)
        self.assertNotEqual(work.resolve(), Path("/home/pleb"))
        env = _job_env({"QUAL_COMMIT": "abc123", "QUAL_CONTEXT": "clean-console"})
        self.assertEqual(env["QUAL_COMMIT"], "abc123")
        self.assertEqual(env["QUAL_CONTEXT"], "clean-console")
        self.assertNotIn("HOME", env)
        self.assertNotIn("DBUS_SESSION_BUS_ADDRESS", env)
        runtime = Path("/run/user") / str(os.getuid())
        manager = (runtime / "systemd" / "private").exists() or (runtime / "bus").exists()
        if manager:
            self.assertEqual(env["XDG_RUNTIME_DIR"], str(runtime))
        script = (
            "import os, sys\n"
            "expected = set(sys.argv[1].split(','))\n"
            "keys = set(os.environ)\n"
            "desktop = [name for name in ('DISPLAY', 'SSH_AUTH_SOCK', 'WAYLAND_DISPLAY', 'XAUTHORITY', 'DESKTOP_SESSION') if name in keys]\n"
            "sys.stdout.write('stdout-marker\\n')\n"
            "sys.stdout.write('cwd=' + os.getcwd() + '\\n')\n"
            "sys.stdout.write('QUAL_COMMIT=' + os.environ.get('QUAL_COMMIT', '') + '\\n')\n"
            "sys.stdout.write('QUAL_CONTEXT=' + os.environ.get('QUAL_CONTEXT', '') + '\\n')\n"
            "sys.stdout.write('PATH=' + os.environ.get('PATH', '') + '\\n')\n"
            "sys.stdout.write('desktop_keys_present=' + ','.join(desktop) + '\\n')\n"
            "sys.stdout.write('env_exact=' + str(keys == expected) + '\\n')\n"
            "sys.stdout.write('missing=' + ','.join(sorted(expected - keys)) + '\\n')\n"
            "sys.stdout.write('extra=' + ','.join(sorted(keys - expected)) + '\\n')\n"
            "sys.stderr.write('stderr-marker\\n')\n"
        )
        token = self.root.name
        argv = systemd_user_argv(
            f"plebian-qual-a2-cwd-{token}",
            ["python3", "-c", script, ",".join(env)],
            work,
            env,
        )
        self.assertEqual(argv[0], "systemd-run")
        self.assertIn("--pipe", argv)
        self.assertIn(f"--working-directory={work.resolve()}", argv)
        self.assertIn("--setenv=QUAL_COMMIT=abc123", argv)
        self.assertIn("--setenv=QUAL_CONTEXT=clean-console", argv)
        log = self.root / "unit.log"
        try:
            status, text = _run(argv, work, log, env)
        except FileNotFoundError as error:
            if error.filename == "systemd-run":
                self.skipTest(str(error))
            raise
        if not manager and status != 0 and "stdout-marker" not in text and _user_bus_unreachable(text):
            self.skipTest(text.strip() or f"user bus unreachable, exit {status}")
        self.assertEqual(status, 0, text)
        self.assertGreater(log.stat().st_size, 0)
        self.assertEqual(log.read_text(errors="replace"), text)
        cwd_lines = [line for line in text.splitlines() if line.startswith("cwd=")]
        self.assertEqual(cwd_lines, [f"cwd={work.resolve()}"])
        self.assertIn("stdout-marker", text)
        self.assertIn("stderr-marker", text)
        self.assertIn("QUAL_COMMIT=abc123", text)
        self.assertIn("QUAL_CONTEXT=clean-console", text)
        self.assertIn("PATH=/usr/local/bin:/usr/bin:/bin", text)
        self.assertIn("desktop_keys_present=\n", text)
        self.assertIn("env_exact=True", text)
        self.assertIn("missing=\n", text)
        self.assertIn("extra=\n", text)
        self.assertIn("/usr/bin/env", argv)
        self.assertIn("-i", argv)
        fail_log = self.root / "fail.log"
        fail_argv = systemd_user_argv(
            f"plebian-qual-a2-fail-{token}",
            [
                "python3",
                "-c",
                "import sys; sys.stdout.write('fail-stdout\\n'); sys.stderr.write('fail-stderr\\n'); raise SystemExit(23)",
            ],
            work,
            env,
        )
        fail_status, fail_text = _run(fail_argv, work, fail_log, env)
        self.assertEqual(fail_status, 23, fail_text)
        self.assertGreater(fail_log.stat().st_size, 0)
        self.assertIn("fail-stdout", fail_text)
        self.assertIn("fail-stderr", fail_text)
        self.assertEqual(fail_log.read_text(errors="replace"), fail_text)

    def _scanner(self, directory: Path) -> Path:
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / "hygiene-scan"
        path.write_text("#!/bin/sh\nexit 0\n")
        path.chmod(path.stat().st_mode | stat.S_IXUSR)
        return path.resolve()

    def _restore_path(self, saved: str | None) -> None:
        if saved is None:
            os.environ.pop("PATH", None)
        else:
            os.environ["PATH"] = saved

    def test_a6_resolves_parent_scanner_without_widening_job_path(self):
        scanner = self._scanner(self.root / "parent-bin")
        saved = os.environ.get("PATH")
        os.environ["PATH"] = f"{scanner.parent}:/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)
        os.environ["HYGIENE_ALLOW"] = str(self.root / "allow.tsv")
        os.environ["NOT_FOR_THE_RUNNER"] = "no"
        self.addCleanup(os.environ.pop, "HYGIENE_ALLOW", None)
        self.addCleanup(os.environ.pop, "NOT_FOR_THE_RUNNER", None)
        repo = self.root / "tree"
        repo.mkdir()
        seen = []

        def runner(command, cwd, log, env):
            seen.append((list(command), dict(env)))
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text("hygiene: passed (0 submodule(s) + superproject, every arm exit 1)\n")
            return 0, log.read_text()

        rows = _a6({"PLEBIAN_OS_REF": repo}, self.evidence, None, runner)
        self.assertEqual(seen[0][0], [str(scanner), "--recurse"])
        self.assertEqual(seen[0][1]["PATH"], "/usr/local/bin:/usr/bin:/bin")
        self.assertNotIn(str(scanner.parent), seen[0][1]["PATH"])
        self.assertEqual(seen[0][1]["HOME"], os.environ["HOME"])
        self.assertEqual(seen[0][1]["HYGIENE_ALLOW"], str(self.root / "allow.tsv"))
        self.assertNotIn("NOT_FOR_THE_RUNNER", seen[0][1])
        self.assertTrue(rows[0]["passed"])
        self.assertEqual(rows[0]["scanner"], str(scanner))
        self.assertEqual(_job_env({})["PATH"], "/usr/local/bin:/usr/bin:/bin")
        self.assertNotIn("HOME", _job_env({}))

    def test_scanner_env_uses_the_account_home_when_home_is_unset(self):
        saved = os.environ.pop("HOME", None)
        self.addCleanup(_restore_env, {"HOME": saved})
        for key in ("HYGIENE_ALLOW", "HYGIENE_VENDORED_FORK", "HYGIENE_SUBMODULE_ALLOW", "HYGIENE_PUBLICATION_ROOT"):
            os.environ.pop(key, None)
        env = _scanner_env()
        self.assertEqual(env["HOME"], str(Path.home()))
        self.assertEqual(env["PATH"], "/usr/local/bin:/usr/bin:/bin")
        self.assertNotIn("/home/pleb/bin", env["PATH"])

    def test_a6_records_missing_home_without_running(self):
        scanner = self._scanner(self.root / "parent-bin")
        saved = os.environ.get("PATH")
        os.environ["PATH"] = f"{scanner.parent}:/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)
        saved_env = qualify_run._scanner_env
        qualify_run._scanner_env = lambda: _job_env({})
        self.addCleanup(setattr, qualify_run, "_scanner_env", saved_env)
        repo = self.root / "tree"
        repo.mkdir()

        def runner(command, cwd, log, env):
            raise AssertionError(command)

        rows = _a6({"PLEBIAN_OS_REF": repo}, self.evidence, None, runner)
        text = (self.evidence / "a6" / "PLEBIAN_OS_REF.log").read_text()
        self.assertEqual(rows[0]["exit_status"], 2)
        self.assertFalse(rows[0]["passed"])
        self.assertIn("HOME is not set", text)
        self.assertIn("A6 did not run", text)

    def test_authoritative_scanner_beats_an_earlier_parent_path_entry(self):
        trusted = self._scanner(self.root / "trusted")
        parent = self._scanner(self.root / "parent-bin")
        saved_scanners = qualify_run._TRUSTED_HYGIENE_SCANNERS
        qualify_run._TRUSTED_HYGIENE_SCANNERS = (trusted,)
        self.addCleanup(setattr, qualify_run, "_TRUSTED_HYGIENE_SCANNERS", saved_scanners)
        saved = os.environ.get("PATH")
        os.environ["PATH"] = f"{parent.parent}:/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)
        self.assertEqual(_resolve_hygiene_scan(os.environ["PATH"]), trusted)
        repo = self.root / "tree"
        repo.mkdir()
        seen = []

        def runner(command, cwd, log, env):
            seen.append(command[0])
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text("ok\n")
            return 0, log.read_text()

        rows = _a6({"KILIX_REF": repo}, self.evidence, None, runner)
        self.assertEqual(seen, [str(trusted)])
        self.assertNotEqual(rows[0]["scanner"], str(parent))

    def test_a6_refuses_a_scanner_inside_the_tree_under_test(self):
        repo = self.root / "tree"
        scanner = self._scanner(repo)
        saved = os.environ.get("PATH")
        os.environ["PATH"] = f"{repo}:/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)

        def runner(command, cwd, log, env):
            raise AssertionError(command)

        rows = _a6({"PLEBIAN_OS_REF": repo}, self.evidence, None, runner)
        text = (self.evidence / "a6" / "PLEBIAN_OS_REF.log").read_text()
        self.assertEqual(rows[0]["exit_status"], 2)
        self.assertFalse(rows[0]["passed"])
        self.assertIn("refusing", text)
        self.assertIn(str(scanner), text)
        self.assertIn("A6 did not run", text)

    def test_a6_records_a_missing_scanner_without_running_it(self):
        saved = os.environ.get("PATH")
        os.environ["PATH"] = "/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)
        self.assertIsNone(_resolve_hygiene_scan(os.environ["PATH"]))
        repo = self.root / "tree"
        repo.mkdir()

        def runner(command, cwd, log, env):
            raise AssertionError(command)

        rows = _a6({"PLEBIAN_OS_REF": repo}, self.evidence, None, runner)
        text = (self.evidence / "a6" / "PLEBIAN_OS_REF.log").read_text()
        self.assertEqual(rows[0]["exit_status"], 2)
        self.assertFalse(rows[0]["passed"])
        self.assertIn("hygiene-scan: not found", text)
        self.assertIn("checked /usr/local/bin/hygiene-scan", text)
        self.assertIn("checked /usr/bin/hygiene-scan", text)
        self.assertIn("parent PATH", text)
        self.assertNotIn("scanner", rows[0])

    def test_a6_records_file_not_found_from_the_runner(self):
        scanner = self._scanner(self.root / "parent-bin")
        saved = os.environ.get("PATH")
        os.environ["PATH"] = f"{scanner.parent}:/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)
        repo = self.root / "tree"
        repo.mkdir()

        def runner(command, cwd, log, env):
            raise FileNotFoundError(2, "No such file or directory", command[0])

        rows = _a6({"PLEBIAN_OS_REF": repo}, self.evidence, None, runner)
        text = (self.evidence / "a6" / "PLEBIAN_OS_REF.log").read_text()
        self.assertEqual(rows[0]["exit_status"], 2)
        self.assertFalse(rows[0]["passed"])
        self.assertIn("hygiene-scan: not found", text)
        self.assertIn("A6 did not run", text)
        self.assertEqual(rows[0]["scanner"], str(scanner))

    def test_missing_scanner_is_failed_evidence_in_gates_json(self):
        saved = os.environ.get("PATH")
        os.environ["PATH"] = "/usr/bin:/bin"
        self.addCleanup(self._restore_path, saved)

        def runner(command, cwd, log, env):
            self.assertNotEqual(Path(command[0]).name, "hygiene-scan")
            log.parent.mkdir(parents=True, exist_ok=True)
            log.write_text("Ran 1 test in 0.001s\nOK\n")
            return 0, log.read_text()

        def probe():
            return {
                "root_writable": False,
                "root_errno": 30,
                "tmp_writable": True,
                "tmp_mode": "1777",
                "session_env_exists": False,
                "local_hidden": True,
                "euid": 0,
                "uid_map": "0 0 1",
                "exit_status": 0,
            }

        os.environ.pop("PLEBIAN_QUAL_FIXTURE", None)
        status = qualify("fixture", self.root, self.evidence, self.sources, runner=runner, probe=probe)
        payload = json.loads((self.evidence / "GATES.json").read_text())
        a6 = [row for row in payload["gates"] if row["id"] == "A6"]
        self.assertEqual(status, 1)
        self.assertTrue(a6)
        self.assertTrue(all(row["passed"] is False and row["exit_status"] == 2 for row in a6))
        sample = Path(a6[0]["log"]).read_text()
        self.assertIn("hygiene-scan: not found", sample)
        self.assertIn("A6 did not run", sample)
        self.assertFalse(payload["release_evidence"])

    def test_restrictive_caller_checkout_and_subprocess_keep_normal_modes(self):
        source = self.root / "mode-src"
        source.mkdir()
        git(source, "init", "-q", "-b", "main")
        git(source, "config", "user.email", "itsmygithubacct@users.noreply.github.com")
        git(source, "config", "user.name", "itsmygithubacct")
        tool = source / "tool"
        tool.write_text("#!/bin/sh\nexit 0\n")
        tool.chmod(0o755)
        plain = source / "plain"
        plain.write_text("text\n")
        plain.chmod(0o644)
        git(source, "add", "tool", "plain")
        git(source, "commit", "-q", "-m", "init")
        commit = subprocess.run(
            ["git", "-C", str(source), "rev-parse", "HEAD"],
            check=True,
            capture_output=True,
            text=True,
        ).stdout.strip()
        saved = os.umask(0o077)
        self.addCleanup(os.umask, saved)
        evidence = self.root / "priv-evidence"
        dest = evidence / "scratch" / "lane"
        scratch_clone(source, dest, commit)
        self.assertEqual(stat.S_IMODE(evidence.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((evidence / "scratch").stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE((dest / "tool").stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE((dest / "plain").stat().st_mode), 0o644)
        log = evidence / "made.log"
        status, text = _run(
            [
                "python3",
                "-c",
                "import os, stat; fd = os.open('made', os.O_CREAT | os.O_WRONLY, 0o777); os.close(fd); print(format(stat.S_IMODE(os.stat('made').st_mode), 'o'))",
            ],
            dest,
            log,
            _job_env({}),
        )
        self.assertEqual(status, 0, text)
        self.assertIn("755", text.split())
        self.assertEqual(stat.S_IMODE((dest / "made").stat().st_mode), 0o755)
        self.assertEqual(stat.S_IMODE(evidence.stat().st_mode), 0o700)
        current = os.umask(0o077)
        os.umask(current)
        self.assertEqual(current, 0o077)

    def test_workflow_extractor_reads_the_checkout_steps(self):
        text = (ROOT / ".github" / "workflows" / "test.yml").read_text()
        closure = lanes.workflow_run(text, "F120 authority profile tests")
        syntax = lanes.workflow_run(text, "Parse and lint scripts")
        self.assertIn("tools/closure/tests", closure)
        self.assertIn("shellcheck", syntax)
        self.assertIn("qual/qualify", syntax)


if __name__ == "__main__":
    unittest.main()
