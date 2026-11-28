"""Identity, publication path, and read-only isolation for the A3 helper."""

import errno
import importlib.machinery
import importlib.util
import json
import os
import runpy
import shlex
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from qual import rootns

ROOT = Path(__file__).resolve().parents[1]
COMMIT = "0123456789abcdef0123456789abcdef01234567"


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


class PublicationTests(unittest.TestCase):
    def test_root_ignores_the_caller_environment(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        etc = Path(tmp.name) / "publication"
        etc.write_text("/srv/publication\n")
        chosen = rootns.publication_path(0, {"PLEBIAN_QUAL_PUBLICATION": "/tmp/from-the-user"}, str(etc))
        self.assertEqual(chosen, Path("/srv/publication"))

    def test_unprivileged_invocation_requires_its_own_path(self):
        with self.assertRaises(SystemExit):
            rootns.publication_path(1000, {}, "/no/such/file")
        self.assertEqual(
            rootns.publication_path(1000, {"PLEBIAN_QUAL_PUBLICATION": "/tmp/qual-pub"}),
            Path("/tmp/qual-pub"),
        )

    def test_namespace_command_uses_the_root_chosen_path(self):
        shell = rootns.namespace_shell(
            Path("/usr/local/libexec/plebian-qual-rootns"),
            COMMIT,
            "/home/pleb/.local",
            Path("/srv/publication"),
        )
        self.assertIn("mount --make-rslave /", shell)
        self.assertIn("mount -o remount,bind,ro /", shell)
        self.assertIn("mount -t tmpfs -o mode=1777 tmpfs /tmp", shell)
        self.assertIn("mount -t tmpfs tmpfs /etc/pleb", shell)
        self.assertIn("mount -t tmpfs tmpfs /home/pleb/.local", shell)
        self.assertIn("runuser -u pleb", shell)
        self.assertIn("PLEBIAN_QUAL_INSIDE=1", shell)
        self.assertIn("PLEBIAN_QUAL_PUBLICATION=/srv/publication", shell)
        self.assertNotIn("/tmp/from-the-user", shell)
        self.assertIn(COMMIT, shell)
        bind = "mount --bind /srv/qual/gates /srv/qual/gates"
        self.assertIn("/usr/sbin/runuser -u pleb -- /bin/mkdir -p /srv/qual/gates", shell)
        self.assertIn(bind, shell)
        self.assertLess(shell.index(bind), shell.index("mount -o remount,bind,ro /"))

    def test_namespace_refuses_a_path_the_tmpfs_mounts_would_hide(self):
        script = Path("/usr/local/libexec/plebian-qual-rootns")
        for publication in (
            Path("/tmp/publication"),
            Path("/home/pleb/.local/publication"),
            Path("/etc/pleb/publication"),
        ):
            with self.assertRaises(SystemExit) as raised:
                rootns.namespace_shell(script, COMMIT, "/home/pleb/.local", publication)
            self.assertIn("hides", str(raised.exception))


class IdentityTests(unittest.TestCase):
    def test_identity_rejects_a_dirty_tree_and_a_wrong_head(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        repo = Path(tmp.name) / "publication"
        tip = init_repo(repo)
        ok, _detail = rootns.identity(repo, tip)
        self.assertTrue(ok)
        bad, detail = rootns.identity(repo, COMMIT)
        self.assertFalse(bad)
        self.assertIn("!=", detail)
        (repo / "dirty").write_text("x\n")
        dirty, detail = rootns.identity(repo, tip)
        self.assertFalse(dirty)
        self.assertIn("not clean", detail)
        malformed, detail = rootns.identity(repo, "abc")
        self.assertFalse(malformed)
        self.assertIn("40 hex", detail)


class IsolationTests(unittest.TestCase):
    def test_permission_denied_on_the_host_root_is_not_the_release_namespace(self):
        facts = {
            "root_writable": False,
            "root_errno": errno.EACCES,
            "tmp_writable": True,
            "tmp_mode": "1777",
            "session_env_exists": False,
            "local_hidden": True,
            "euid": 1000,
            "uid_map": rootns.host_uid_map(),
        }
        self.assertFalse(rootns.mount_shape_ok(facts))
        self.assertFalse(rootns.release_isolation_ok(facts, rootns.host_uid_map()))

    def test_user_namespace_probe_is_not_a_passed_release_gate(self):
        facts = rootns.probe_mount_shape()
        if facts["exit_status"] != 0:
            self.assertFalse(rootns.mount_shape_ok(facts))
            self.assertFalse(rootns.release_isolation_ok(facts, rootns.host_uid_map()))
            return
        self.assertTrue(rootns.mount_shape_ok(facts))
        self.assertEqual(facts["euid"], 0)
        self.assertFalse(rootns.release_isolation_ok(facts, rootns.host_uid_map()))

    def test_sudoers_line_is_the_reviewed_command(self):
        text = (ROOT / "qual" / "sudoers.d" / "plebian-qual").read_text().splitlines()
        commands = [line for line in text if line and not line.startswith("#")]
        self.assertEqual(commands, ["pleb ALL=(root) NOPASSWD: /usr/local/libexec/plebian-qual-rootns"])


class HelperScriptTests(unittest.TestCase):
    def test_the_helper_refuses_any_other_argument(self):
        script = ROOT / "qual" / "plebian-qual-rootns"
        for args in ([], ["abc"], [COMMIT, COMMIT]):
            completed = subprocess.run(
                ["python3", str(script), *args],
                check=False,
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(completed.returncode, 0, args)
            self.assertIn("exactly one 40-hex commit", completed.stderr)

    def test_unprivileged_outer_invocation_does_not_build_a_namespace(self):
        script = ROOT / "qual" / "plebian-qual-rootns"
        completed = subprocess.run(
            ["python3", str(script), COMMIT],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(completed.returncode, 0)
        self.assertIn("installed root helper", completed.stderr)
        self.assertNotIn("unshare", completed.stdout)

    def test_inside_mode_on_the_host_does_not_pass(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        repo = Path(tmp.name) / "publication"
        tip = init_repo(repo)
        script = ROOT / "qual" / "plebian-qual-rootns"
        env = os.environ.copy()
        env["PLEBIAN_QUAL_INSIDE"] = "1"
        env["PLEBIAN_QUAL_PUBLICATION"] = str(repo)
        completed = subprocess.run(
            ["python3", str(script), tip],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )
        self.assertNotEqual(completed.returncode, 0, completed.stderr)
        gate = repo.parent / "qual" / "gates" / tip
        payload = json.loads((gate / "a3-helper.json").read_text())
        self.assertFalse(payload["passed"])
        self.assertFalse(payload["suite_ran"])
        self.assertFalse(payload["isolation_ok"])
        self.assertTrue(payload["identity_ok"])
        self.assertFalse((gate / "suite.log").exists())

    def test_suite_user_rejects_a_dirty_tree_before_the_suite(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        repo = Path(tmp.name) / "publication"
        tip = init_repo(repo)
        (repo / "dirty").write_text("x\n")
        script = ROOT / "qual" / "plebian-qual-rootns"
        env = os.environ.copy()
        env["PLEBIAN_QUAL_INSIDE"] = "1"
        env["PLEBIAN_QUAL_PUBLICATION"] = str(repo)
        completed = subprocess.run(
            ["python3", str(script), tip],
            check=False,
            capture_output=True,
            text=True,
            env=env,
        )
        self.assertNotEqual(completed.returncode, 0, completed.stderr)
        gate = repo.parent / "qual" / "gates" / tip
        payload = json.loads((gate / "a3-helper.json").read_text())
        self.assertFalse(payload["identity_ok"])
        self.assertIn("not clean", payload["identity"])
        self.assertFalse(payload["suite_ran"])
        self.assertFalse((gate / "suite.log").exists())

    def test_suite_does_not_inherit_the_helper_dispatch_variables(self):
        with tempfile.TemporaryDirectory() as temporary:
            repo = Path(temporary) / "publication"
            tip = init_repo(repo)
            inside = runpy.run_path(str(ROOT / "qual" / "plebian-qual-rootns"))["inside"]
            with (
                mock.patch.dict(os.environ, {
                    rootns.INSIDE: "1",
                    "PLEBIAN_QUAL_PUBLICATION": str(repo),
                    "HOME": temporary,
                }),
                mock.patch.object(rootns, "identity", return_value=(True, "identity ok")),
                mock.patch.object(rootns, "current_mount_facts", return_value={}),
                mock.patch.object(rootns, "release_isolation_ok", return_value=True),
                mock.patch.dict(inside.__globals__, {"rev_parse": mock.Mock(return_value=tip)}),
                mock.patch("subprocess.run", return_value=subprocess.CompletedProcess([], 0)) as run,
            ):
                self.assertEqual(inside(tip), 0)
            options = run.call_args.kwargs
            self.assertEqual(options["env"]["HOME"], temporary)
            self.assertNotIn(rootns.INSIDE, options["env"])
            self.assertNotIn("PLEBIAN_QUAL_PUBLICATION", options["env"])
            work = Path(options["env"][rootns.SUITE_SCRATCH])
            self.assertEqual(work, repo.parent / "qual" / "gates" / tip / "work")
            self.assertTrue(work.is_dir())
            self.assertEqual(options["stdin"], subprocess.DEVNULL)
            self.assertTrue(options["start_new_session"])

    def test_privileged_setup_never_runs_repository_git(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        repo = Path(tmp.name) / "publication"
        tip = init_repo(repo)
        script = ROOT / "qual" / "plebian-qual-rootns"
        loader = importlib.machinery.SourceFileLoader("plebian_qual_rootns_priv_setup", str(script))
        spec = importlib.util.spec_from_loader(loader.name, loader)
        assert spec is not None
        module = importlib.util.module_from_spec(spec)
        loader.exec_module(module)
        calls: list[list[str]] = []

        def fake_run(argv, *args, **kwargs):
            recorded = [str(part) for part in argv]
            calls.append(recorded)
            if recorded and (recorded[0] == "git" or recorded[0].endswith("/git")):
                raise AssertionError(f"privileged setup ran repository git: {recorded}")
            return subprocess.CompletedProcess(argv, 0)

        with (
            mock.patch.object(module.os, "geteuid", return_value=0),
            mock.patch.object(module.rootns, "publication_path", return_value=Path("/srv/publication")),
            mock.patch("subprocess.run", side_effect=fake_run),
        ):
            status = module.main(["plebian-qual-rootns", tip])
        self.assertEqual(status, 0)
        self.assertEqual(len(calls), 1)
        argv = calls[0]
        self.assertEqual(argv[0], "unshare")
        self.assertNotIn("git", argv)
        shell = argv[argv.index("-c") + 1]
        self.assertNotIn("git ", shell)
        self.assertIn("runuser -u pleb", shell)
        self.assertIn("PLEBIAN_QUAL_INSIDE=1", shell)
        self.assertIn(tip, shell)
        self.assertIn("mount --bind /srv/qual/gates /srv/qual/gates", shell)
        self.assertLess(
            shell.index("mount --bind /srv/qual/gates /srv/qual/gates"),
            shell.index("mount -o remount,bind,ro /"),
        )

    def test_bound_evidence_survives_and_tmpfs_and_root_writes_do_not(self):
        outer_work = os.environ.get(rootns.SUITE_SCRATCH)
        cache = Path(outer_work) if outer_work else Path.home() / ".cache"
        self.assertTrue(cache.is_dir(), cache)
        if not outer_work:
            self.assertEqual(cache.stat().st_dev, Path("/").stat().st_dev)
        tmp = tempfile.TemporaryDirectory(dir=cache, prefix="a3-evidence-")
        self.addCleanup(tmp.cleanup)
        base = Path(tmp.name)
        publication = base / "publication"
        publication.mkdir()
        (publication / "tree").write_text("one\n")
        evidence = base / "qual" / "gates"
        marker = f"/tmp/a3-qual-vanish-{os.getpid()}"
        script = base / "probe.py"
        script.write_text(
            "import pathlib\n"
            f"evidence = pathlib.Path({str(evidence)!r})\n"
            f"tree = pathlib.Path({str(publication / 'dirty')!r})\n"
            "try:\n"
            "    (evidence / 'inside.txt').write_text('survived\\n')\n"
            "    print('EVIDENCE_OK')\n"
            "except OSError as error:\n"
            "    print(f'EVIDENCE_FAIL {error.errno}')\n"
            "try:\n"
            "    tree.write_text('x\\n')\n"
            "    print('TREE_OK')\n"
            "except OSError as error:\n"
            "    print(f'TREE_FAIL {error.errno}')\n"
            f"pathlib.Path({marker!r}).write_text('x\\n')\n"
            "print('TMP_OK')\n"
        )
        ev = shlex.quote(str(evidence))
        local = shlex.quote(str(Path.home() / ".local"))
        publication_mount = ""
        if outer_work:
            # The outer helper bound this scratch area read-write. Isolate
            # the nested publication within it before exercising the mount.
            pub = shlex.quote(str(publication))
            publication_mount = f"mount --bind {pub} {pub}\nmount -o remount,bind,ro {pub}\n"
        shell = (
            "set -eu\n"
            f"mkdir -p {ev}\n"
            f"mount --bind {ev} {ev}\n"
            "mount --make-rslave /\n"
            f"{publication_mount}"
            "mount -o remount,bind,ro /\n"
            "mount -t tmpfs -o mode=1777 tmpfs /tmp\n"
            "mount -t tmpfs tmpfs /etc/pleb\n"
            f"mount -t tmpfs tmpfs {local}\n"
            f"python3 {shlex.quote(str(script))}\n"
        )
        completed = subprocess.run(
            ["unshare", "--user", "--map-root-user", "--mount", "--propagation", "private", "bash", "-c", shell],
            check=False,
            capture_output=True,
            text=True,
        )
        self.assertEqual(completed.returncode, 0, completed.stderr + completed.stdout)
        self.assertIn("EVIDENCE_OK", completed.stdout)
        self.assertIn(f"TREE_FAIL {errno.EROFS}", completed.stdout)
        self.assertIn("TMP_OK", completed.stdout)
        self.assertEqual((evidence / "inside.txt").read_text(), "survived\n")
        self.assertFalse((publication / "dirty").exists())
        self.assertFalse(Path(marker).exists())


if __name__ == "__main__":
    unittest.main()
