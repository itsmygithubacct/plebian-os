"""Behavioral checks for the packaged release, update, and install guards.

These are the shipped replacements for the retired closure selector. Each
test fails when the corresponding guard is removed.
"""

import stat
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
UPDATER = ROOT / "provision/plebian-os-update.sh"
PROVISION = ROOT / "provision/plebian-os-provision.sh"
PACKAGES = ("task-pleb-desktop", "pleb-desktop", "pleb", "kilix")
RECOVERY = "dpkg --configure -a"

STUB = r"""#!/bin/sh
set -eu
name=${0##*/}
case "$name" in
    dpkg-query)
        [ "$#" = 4 ] && [ "$1" = -W ] && [ "$2" = -f ] && [ "$3" = '${db:Status-Status}' ] || exit 90
        case " $INSTALLED " in
            *" $4 "*) printf installed ;;
            *) [ "$4" = "${RESIDUAL:-}" ] || exit 1; printf config-files ;;
        esac
        exit 0 ;;
    id)
        if [ "$*" = -u ] && [ -n "${TEST_UID:-}" ]; then echo "$TEST_UID"; exit 0; fi
        exec /usr/bin/id "$@" ;;
    systemd-run) echo systemd-run >> "$CALLS"; exit 0 ;;
esac
echo "$name $*" >> "$CALLS"
case "$name" in
    sudo) [ "$1" = apt-get ] || exit 91; exec "$@" ;;
    apt-get) [ "$1" != "${FAIL_APT:-}" ] || exit 42 ;;
    apt-cache)
        [ "$1" = policy ] || exit 92
        [ "${FAIL_APT:-}" != policy ] || exit 42
        shift
        for package do
            printf '%s:\n  Installed: 0.2.4-1\n  Candidate: 0.2.5-1\n' "$package"
        done ;;
    *) exit 93 ;;
esac
"""

PROVISION_PRELUDE = r'''
source "$1"
PLEBIAN_OS_BINDIR="$2/dest-bin"
PLEBIAN_OS_DIR="$2/os"
KILIX_DIR="$2/kilix"
SELF_DIR="$(cd "$(dirname "$1")" && pwd)"
mkdir -p "$PLEBIAN_OS_BINDIR"
'''


class CurrentReleaseGuardTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.stubs = self.root / "bin"
        self.stubs.mkdir()
        for command in ("dpkg-query", "id", "sudo", "apt-get", "apt-cache", "git", "systemd-run"):
            path = self.stubs / command
            path.write_text(STUB)
            path.chmod(0o755)
        selector = self.stubs / "plebian-os-select-closure"
        selector.write_text('#!/bin/sh\necho "selector $*" >> "$CALLS"\nexit 0\n')
        selector.chmod(0o755)
        self.home = self.root / "home"
        self.home.mkdir()
        self.checkout = self.root / "sources/pleb"
        (self.checkout / "bin").mkdir(parents=True)
        self.data = self.home / ".local/gpu_terminal"
        self.calls = self.root / "calls"
        (self.root / "plebian-os-source-carrier").write_text(
            'raise SystemExit("checkout source carrier reached")\n')

    def update(self, *args, installed=PACKAGES, **extra):
        self.calls.unlink(missing_ok=True)
        script = self.root / "plebian-os-update"
        script.write_bytes(UPDATER.read_bytes())
        script.chmod(script.stat().st_mode | stat.S_IXUSR)
        env = {
            "PATH": f"{self.stubs}:/usr/bin:/bin",
            "HOME": str(self.home),
            "TMPDIR": str(self.root),
            "PYTHONDONTWRITEBYTECODE": "1",
            "CALLS": str(self.calls),
            "INSTALLED": " ".join(installed),
            "PLEB_DIR": str(self.checkout),
            "GPU_TERMINAL_HOME": str(self.data),
            "KILIX_SOURCE_CARRIER_MANIFEST": str(self.root / "manifest.json"),
            "TEST_UID": "0",
        }
        env.update(extra)
        return subprocess.run(
            ["bash", str(script), *args],
            env=env,
            text=True,
            capture_output=True,
            stdin=subprocess.DEVNULL,
            timeout=10,
        )

    def recorded_calls(self):
        return self.calls.read_text().splitlines() if self.calls.exists() else []

    def provision(self, body):
        return subprocess.run(
            ["/bin/bash", "-c", PROVISION_PRELUDE + body, "current-a4", str(PROVISION), str(self.root)],
            env={
                "PATH": "/usr/bin:/bin",
                "HOME": str(self.home),
                "TMPDIR": str(self.root),
                "PLEBIAN_OS_PROVISION_LIB_ONLY": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            },
            text=True,
            capture_output=True,
            stdin=subprocess.DEVNULL,
            timeout=30,
        )

    def test_packaged_update_does_not_continue_into_the_checkout(self):
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("checkout source carrier reached", result.stderr)
        self.assertTrue(any(line == "apt-get update" for line in self.recorded_calls()))

    def test_packaged_update_refuses_a_release_target(self):
        result = self.update("--to", "0.2.4")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("Unsupported packaged update options", result.stderr)
        self.assertEqual(self.recorded_calls(), [])

    def test_packaged_update_refuses_rollback(self):
        result = self.update("--rollback")
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertIn("unknown packaged update option", result.stderr)
        self.assertEqual(self.recorded_calls(), [])
        self.assertNotIn("frozen suite", result.stdout + result.stderr)

    def test_interrupted_recovery_does_not_run_a_package_command(self):
        result = self.update("--recover-interrupted")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(RECOVERY, result.stderr)
        self.assertEqual(self.recorded_calls(), [])

    def test_source_check_does_not_upgrade(self):
        result = self.update("--check-source-checkouts")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("apt owns updates", result.stdout)
        self.assertEqual(self.recorded_calls(), [])

    def test_revalidate_current_is_refused_when_packaged(self):
        result = self.update("--revalidate-current")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("requires a checkout installation", result.stderr)
        self.assertEqual(self.recorded_calls(), [])

    def test_upgrade_uses_only_upgrade(self):
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stderr)
        names = " ".join(PACKAGES)
        self.assertEqual(
            [line for line in self.recorded_calls() if line.startswith("apt-get upgrade")],
            [f"apt-get upgrade --only-upgrade {names}"],
        )

    def test_upgrade_failure_is_returned(self):
        result = self.update(FAIL_APT="upgrade")
        self.assertEqual(result.returncode, 42, result.stdout + result.stderr)
        self.assertNotIn("apt remove", result.stdout)

    def test_update_failure_stops_the_upgrade(self):
        result = self.update(FAIL_APT="update")
        self.assertEqual(result.returncode, 42, result.stdout + result.stderr)
        self.assertEqual(self.recorded_calls(), ["apt-get update"])

    def test_policy_failure_stops_the_upgrade(self):
        result = self.update(FAIL_APT="policy")
        self.assertEqual(result.returncode, 42, result.stdout + result.stderr)
        self.assertTrue(any(line.startswith("apt-cache policy") for line in self.recorded_calls()))
        self.assertFalse(any("upgrade" in line for line in self.recorded_calls()))

    def test_success_names_apt_recovery(self):
        result = self.update()
        text = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("apt remove", result.stdout)
        self.assertIn(RECOVERY, result.stdout)
        self.assertNotIn("frozen suite", text)
        self.assertNotIn("roll back", text)

    def test_bare_update_does_not_restart_the_display_manager(self):
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("systemd-run", self.recorded_calls())

    def test_restart_option_restarts_the_display_manager(self):
        result = self.update("--restart")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.recorded_calls()[-1], "systemd-run")

    def test_upgrade_names_only_installed_members(self):
        installed = ("task-pleb-desktop", "pleb")
        result = self.update(installed=installed)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            [line for line in self.recorded_calls() if line.startswith("apt-get upgrade")],
            ["apt-get upgrade --only-upgrade task-pleb-desktop pleb"],
        )

    def test_residual_task_package_stays_on_the_checkout_path(self):
        result = self.update(
            installed=("pleb-desktop", "pleb", "kilix"),
            RESIDUAL="task-pleb-desktop",
        )
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("checkout source carrier reached", result.stderr)
        self.assertEqual(self.recorded_calls(), [])

    def test_packaged_update_does_not_call_the_selector(self):
        result = self.update()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(any("selector" in line for line in self.recorded_calls()))

    def test_packaged_help_does_not_offer_rollback(self):
        result = self.update("--help")
        text = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("apt remove", result.stdout)
        self.assertNotIn("rollback", text)
        self.assertNotIn("release-hop", text)
        self.assertEqual(self.recorded_calls(), [])

    def test_packaged_provision_does_not_install_the_selector(self):
        result = self.provision(r'''
dpkg-query() {
    case "$4" in pleb|kilix) printf installed ;; *) return 1 ;; esac
}
install_closure_selector
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("packaged install does not install the closure selector", result.stdout)
        self.assertFalse((self.root / "dest-bin/plebian-os-select-closure").exists())

    def test_checkout_provision_installs_the_selector(self):
        result = self.provision(r'''
dpkg-query() {
    case "$4" in
        pleb) printf installed ;;
        kilix) printf config-files ;;
        *) return 1 ;;
    esac
}
install_closure_selector
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        selector = self.root / "dest-bin/plebian-os-select-closure"
        self.assertTrue(selector.is_file(), result.stdout + result.stderr)
        self.assertEqual(selector.stat().st_mode & 0o777, 0o755)
        self.assertEqual(selector.read_bytes(), (PROVISION.parent / "plebian-os-select-closure.sh").read_bytes())
        self.assertNotIn("does not install the closure selector", result.stdout)

    def test_config_files_is_not_an_installed_package(self):
        result = self.provision(r'''
dpkg-query() { printf config-files; }
package_is_installed pleb
''')
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_checkout_preview_is_not_a_packaged_install(self):
        result = self.provision(r'''
dpkg-query() {
    case "$4" in pleb|kilix) printf installed ;; *) return 1 ;; esac
}
DRY_RUN=1
packages_provide_pleb_and_kilix
''')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "")

    def test_residual_kilix_is_not_a_packaged_install(self):
        result = self.provision(r'''
dpkg-query() {
    case "$4" in
        pleb) printf installed ;;
        kilix) printf config-files ;;
        *) return 1 ;;
    esac
}
DRY_RUN=0
packages_provide_pleb_and_kilix
''')
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "")

    def test_packaged_provision_does_not_clone_os_source(self):
        result = self.provision(r'''
dpkg-query() {
    case "$4" in pleb|kilix) printf installed ;; *) return 1 ;; esac
}
as_user() { printf 'as_user %s\n' "$*"; }
ensure_plebian_os_checkout
''')
        text = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, text)
        self.assertIn("packaged install does not clone plebian-os source", result.stdout)
        self.assertNotIn("git clone", text)

    def test_pleb_version_must_match_the_release(self):
        result = self.provision(r'''
PLEBIAN_OS_VERSION=0.2.4
validate_component_versions "pleb 0.2.3" "0.2.4"
''')
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("expected exactly 'pleb 0.2.4'", result.stderr)

    def test_kilix_version_must_match_the_release(self):
        result = self.provision(r'''
PLEBIAN_OS_VERSION=0.2.4
validate_component_versions "pleb 0.2.4" "0.2.3"
''')
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("kilix reports '0.2.3'", result.stderr)
        self.assertIn("expected exactly '0.2.4'", result.stderr)

    def test_tools_package_does_not_ship_the_selector(self):
        text = (ROOT / "debian/install-map").read_text()
        self.assertNotIn("plebian-os-select-closure", text)
        destinations = [
            line.split()[-1]
            for line in text.splitlines()
            if line and not line.startswith("#")
        ]
        self.assertNotIn("/usr/bin/plebian-os-select-closure", destinations)

    def test_installer_image_does_not_carry_the_selector(self):
        text = (ROOT / "build/remaster-iso.sh").read_text()
        self.assertNotIn("plebian-os-select-closure", text)
        self.assertIn("does not carry the closure selector", text)

    def test_historical_selector_runner_remains_available(self):
        historical = (ROOT / "tests/run_f109_guard_mutations.py").read_text()
        self.assertIn('Path("provision/plebian-os-select-closure.sh")', historical)
        self.assertIn("F109 selector mutations killed:", historical)
        qualifier = (ROOT / "qual/qualify_run.py").read_text()
        self.assertIn('["python3", "tests/run_current_a4_mutations.py"]', qualifier)
        self.assertNotIn('["python3", "tests/run_f109_guard_mutations.py"]', qualifier)


if __name__ == "__main__":
    unittest.main()
