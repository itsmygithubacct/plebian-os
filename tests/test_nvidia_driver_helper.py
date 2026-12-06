"""The optional NVIDIA driver helper.

Plebian-OS ships nouveau and installs this helper without ever running it. The
tests below hold that line — it stays optional, it stays reachable, and it
refuses rather than installing a driver that cannot drive the card it found.
"""
import os
import shutil
import subprocess
import tempfile

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HELPER = ROOT / "provision" / "plebian-os-nvidia-driver"
PROVISION = ROOT / "provision" / "plebian-os-provision.sh"


class HelperShipsAsAnOptionalTool(unittest.TestCase):
    def test_iso_and_late_command_deliver_the_executable(self):
        """Stage the media copy. The installed copy comes from the tools package."""
        name = "plebian-os-nvidia-driver"
        remaster = (ROOT / "build/remaster-iso.sh").read_text()
        media_commands = [line for line in remaster.splitlines()
                          if line.startswith("cp ") and name in line]
        self.assertEqual(len(media_commands), 1)
        preseed = (ROOT / "preseed/preseed.cfg").read_text()
        late = preseed.split("d-i preseed/late_command string", 1)[1]
        self.assertNotIn(f"cp /cdrom/plebian-os/{name}", late)
        installed = late.split(
            "in-target apt-get install -y --no-install-recommends", 1
        )[1].split(";", 1)[0]
        self.assertIn("plebian-os-tools", installed)
        row = None
        for line in (ROOT / "debian/install-map").read_text().splitlines():
            if not line.strip() or line.startswith("#"):
                continue
            package, mode, _source, destination = line.split()
            if destination == "/usr/bin/" + name:
                row = (package, mode)
        self.assertEqual(row, ("plebian-os-tools", "0755"))
        with tempfile.TemporaryDirectory() as td:
            media = Path(td) / "media"
            (media / "plebian-os").mkdir(parents=True)
            script = "\n".join(media_commands)
            script = script.replace("/cdrom/", '"$EXTRACT"/')
            subprocess.run(["bash", "-euc", script], check=True,
                           env={**os.environ, "HERE": str(ROOT),
                                "EXTRACT": str(media)})
            staged = media / "plebian-os" / name
            self.assertEqual(staged.read_bytes(), HELPER.read_bytes())

    def test_helper_exists_and_is_executable(self):
        self.assertTrue(HELPER.is_file(), f"{HELPER} is missing")
        self.assertTrue(os.access(HELPER, os.X_OK), f"{HELPER} is not executable")

    def test_helper_is_a_bash_script_with_strict_mode(self):
        text = HELPER.read_text()
        self.assertTrue(text.startswith("#!/usr/bin/env bash"))
        self.assertIn("set -euo pipefail", text)

    def test_provisioner_installs_it_onto_path(self):
        text = PROVISION.read_text()
        self.assertIn("$PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver", text)
        self.assertIn('install -m 0755 "$NVIDIA_SRC"', text)

    def test_provisioner_never_runs_it(self):
        """Installed, not invoked. The image must stay on nouveau by default."""
        text = PROVISION.read_text()
        for line in text.splitlines():
            stripped = line.strip()
            if stripped.startswith("#"):
                continue
            # Any occurrence must be the install/probe plumbing, never a call
            # with one of the acting modes.
            if "plebian-os-nvidia-driver" in stripped:
                self.assertNotIn("--install", stripped)
                self.assertNotIn("--rollback", stripped)

    def test_firstboot_unit_does_not_reference_it(self):
        unit = (ROOT / "provision" / "plebian-os-firstboot.service").read_text()
        self.assertNotIn("nvidia", unit.lower())

    def test_not_listed_as_an_installed_dependency(self):
        """The driver is never pulled in by the image's package groups."""
        deps = (ROOT / "provision" / "install-deps.sh").read_text()
        for token in ("nvidia-driver", "nvidia-detect", "nvidia-legacy"):
            self.assertNotIn(token, deps)


class HelperUsage(unittest.TestCase):
    def test_help_prints_usage_and_exits_zero(self):
        result = subprocess.run(
            ["bash", str(HELPER), "--help"],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Usage: plebian-os-nvidia-driver", result.stdout)
        for mode in ("--check", "--status", "--install", "--rollback"):
            self.assertIn(mode, result.stdout)

    def test_unknown_option_is_rejected(self):
        result = subprocess.run(
            ["bash", str(HELPER), "--wat"],
            capture_output=True, text=True, check=False,
        )
        self.assertNotEqual(result.returncode, 0)

    def test_no_mode_is_rejected(self):
        result = subprocess.run(
            ["bash", str(HELPER)],
            capture_output=True, text=True, check=False,
        )
        self.assertNotEqual(result.returncode, 0)

    @unittest.skipUnless(shutil.which("shellcheck"), "shellcheck not installed")
    def test_shellcheck_clean(self):
        result = subprocess.run(
            ["shellcheck", "-S", "warning", str(HELPER)],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout)


class RollbackFirmwareTests(unittest.TestCase):
    def test_rollback_installs_firmware_before_purge_and_autoremove(self):
        source = HELPER.read_text()
        start = source.index("do_rollback() {")
        function = source[start:source.index("\n}\n", start) + 3]
        # Run only the package phase; no real APT, devices or modprobe paths.
        function = function[:function.index("  # Purging the driver")] + "}\n"
        with tempfile.TemporaryDirectory() as td:
            script = """
set -euo pipefail
need_root() { :; }; head_() { :; }; say() { :; }; confirm() { :; }; ok() { :; }
dpkg() { printf 'ii  nvidia-driver 1 amd64\n'; }
apt-get() { printf '%s\n' "$*" >> "$LOG"; }
""" + function + "\ndo_rollback\n"
            log = Path(td) / "apt.log"
            result = subprocess.run(["bash", "-c", script],
                                    env={**os.environ, "LOG": str(log)},
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            calls = log.read_text().splitlines()
            # A missing firmware candidate must stop before any removal.
            log.unlink()
            failed = subprocess.run(
                ["bash", "-c", script.replace('>> "$LOG";', '>> "$LOG"; return 1;')],
                env={**os.environ, "LOG": str(log)}, capture_output=True, text=True)
            self.assertNotEqual(failed.returncode, 0)
            self.assertEqual(log.read_text().splitlines(),
                             ["install -y firmware-nvidia-graphics"])
            self.assertEqual(calls[0], "install -y firmware-nvidia-graphics")
            self.assertEqual(calls[2], "autoremove -y --purge")
            patterns = calls[1].split()[2:]
            for package in ("firmware-nvidia-graphics", "firmware-misc-nonfree"):
                self.assertFalse(any(re.search(p[2:], package) for p in patterns))
            for package in ("nvidia-driver", "libnvidia-glcore", "libcuda1",
                            "xserver-xorg-video-nvidia"):
                self.assertTrue(any(re.search(p[2:], package) for p in patterns))


def _resolve(detect_output, candidates):
    """Drive the helper's resolve_driver_package() with a synthetic card.

    `candidates` maps a package name to the version apt would offer, so a
    retired legacy series is expressed by simply leaving it out.
    """
    policy_cases = "\n".join(
        f'    {name}) echo "  Candidate: {version}" ;;'
        for name, version in candidates.items()
    )
    # apt_candidate() calls `apt-cache policy <pkg>`, so inside the stub the
    # package name is $2 ($1 is the "policy" subcommand).
    script = f"""
set -euo pipefail
apt-cache() {{
  case "$2" in
{policy_cases}
    *) echo "  Candidate: (none)" ;;
  esac
}}
{_helper_functions()}
legacy=$(legacy_series_of "$1")
if pkg=$(resolve_driver_package "$1"); then
  echo "OK:$pkg:$legacy"
else
  echo "REFUSE:$pkg"
fi
"""
    return subprocess.run(
        ["bash", "-c", script, "bash", detect_output],
        capture_output=True, text=True, check=False,
    )


def _helper_functions():
    """Extract the two resolver functions from the helper, verbatim."""
    text = HELPER.read_text()
    start = text.index("# Candidate version apt would install")
    end = text.index("preflight() {")
    return text[start:end]


class HardwareAgeGate(unittest.TestCase):
    """It must refuse when the card is older than any shipped driver supports."""

    SUPPORTED = (
        "Checking card:  NVIDIA Corporation TU106GLM\n"
        "Your card is supported by all driver versions.\n"
        "It is recommended to install the\n"
        "    nvidia-driver\n"
        "package.\n"
    )
    LEGACY_PACKAGED = (
        "Checking card:  NVIDIA Corporation GF119M\n"
        "Your card is only supported by the legacy 390xx drivers series.\n"
        "It is recommended to install the\n"
        "    nvidia-legacy-390xx-driver\n"
        "package.\n"
    )
    LEGACY_RETIRED = (
        "Checking card:  NVIDIA Corporation G96M\n"
        "Your card is only supported by the legacy 340xx drivers series.\n"
        "It is recommended to install the\n"
        "    nvidia-legacy-340xx-driver\n"
        "package.\n"
    )
    UNSUPPORTED = (
        "Checking card:  NVIDIA Corporation NV44\n"
        "Your card is no longer supported by any driver series.\n"
    )
    NOTHING = "Checking card:  NVIDIA Corporation Something\n"

    def test_current_card_resolves_to_the_default_driver(self):
        out = _resolve(self.SUPPORTED, {"nvidia-driver": "550.163.01-2"})
        self.assertTrue(out.stdout.startswith("OK:nvidia-driver:"), out.stdout)

    def test_packaged_legacy_series_is_allowed_but_flagged(self):
        out = _resolve(
            self.LEGACY_PACKAGED, {"nvidia-legacy-390xx-driver": "390.157-1"}
        )
        self.assertIn("OK:nvidia-legacy-390xx-driver:", out.stdout)
        self.assertIn("legacy 390xx", out.stdout.lower())

    def test_retired_legacy_series_is_refused(self):
        """Recommended by nvidia-detect, but no longer in the archive."""
        out = _resolve(self.LEGACY_RETIRED, {"nvidia-driver": "550.163.01-2"})
        self.assertTrue(out.stdout.startswith("REFUSE:"), out.stdout)
        self.assertIn("nvidia-legacy-340xx-driver", out.stdout)

    def test_card_with_no_supported_series_is_refused(self):
        out = _resolve(self.UNSUPPORTED, {"nvidia-driver": "550.163.01-2"})
        self.assertEqual(out.stdout.strip(), "REFUSE:UNSUPPORTED")

    def test_no_recommendation_is_refused_rather_than_guessed(self):
        out = _resolve(self.NOTHING, {"nvidia-driver": "550.163.01-2"})
        self.assertEqual(out.stdout.strip(), "REFUSE:NORECOMMENDATION")


def _icd(package):
    script = f"""
set -euo pipefail
apt-cache() {{ echo "  Candidate: (none)"; }}
{_helper_functions()}
if icd=$(vulkan_icd_package "$1"); then echo "ICD:$icd"; else echo "NONE"; fi
"""
    return subprocess.run(["bash", "-c", script, "bash", package],
                          capture_output=True, text=True, check=False)


class VulkanDriverIsInstalledExplicitly(unittest.TestCase):
    """Plebian-OS installs without Recommends; the Vulkan ICD is one."""

    def test_each_driver_series_maps_to_its_vulkan_icd(self):
        for driver, icd in (("nvidia-driver", "nvidia-vulkan-icd"),
                            ("nvidia-legacy-390xx-driver", "nvidia-legacy-390xx-vulkan-icd"),
                            ("nvidia-tesla-535-driver", "nvidia-tesla-535-vulkan-icd")):
            with self.subTest(driver=driver):
                out = _icd(driver)
                self.assertEqual(out.returncode, 0, out.stderr)
                self.assertEqual(out.stdout.strip(), f"ICD:{icd}")
        for other in ("nouveau", "firmware-nvidia-graphics", ""):
            with self.subTest(other=other):
                self.assertEqual(_icd(other).stdout.strip(), "NONE")

    def _install(self, candidates):
        source = HELPER.read_text()
        start = source.index("do_install() {")
        function = source[start:source.index("\n}\n", start) + 3]
        cases = "\n".join(f'    {name}) echo "  Candidate: {v}" ;;' for name, v in candidates.items())
        script = f"""
set -euo pipefail
need_root() {{ :; }}; preflight() {{ :; }}; driver_available() {{ :; }}; confirm() {{ :; }}
head_() {{ :; }}; say() {{ :; }}; ok() {{ :; }}; info() {{ :; }}
warn() {{ printf 'WARN %s\\n' "$*" >> "$LOG"; }}
apt-get() {{ printf 'apt-get %s\\n' "$*" >> "$LOG"; }}
apt-cache() {{
  case "$2" in
{cases}
    *) echo "  Candidate: (none)" ;;
  esac
}}
nvidia-detect() {{ printf '%s' "$DETECT"; }}
WARNINGS=0; FORCE=1; NEWEST_KERNEL=""; RUNNING_KERNEL=""; SCRIPT_NAME=helper
{_helper_functions()}
{function}
do_install
"""
        with tempfile.TemporaryDirectory() as td:
            log = Path(td) / "calls.log"
            result = subprocess.run(
                ["bash", "-c", script],
                env={**os.environ, "LOG": str(log), "DETECT": HardwareAgeGate.SUPPORTED,
                     "PATH": "/usr/bin:/bin"},
                capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            return log.read_text().splitlines()

    def test_install_adds_the_vulkan_icd_after_the_driver(self):
        calls = self._install({"nvidia-driver": "550.163.01-2",
                               "nvidia-vulkan-icd": "550.163.01-2"})
        installs = [c for c in calls if c.startswith("apt-get install")]
        self.assertEqual(installs[-2:], ["apt-get install -y nvidia-driver",
                                         "apt-get install -y nvidia-vulkan-icd"])
        self.assertFalse([c for c in calls if c.startswith("WARN") and "Vulkan" in c])

    def test_a_driver_without_a_packaged_icd_warns_instead(self):
        calls = self._install({"nvidia-driver": "550.163.01-2"})
        self.assertNotIn("apt-get install -y nvidia-vulkan-icd", calls)
        self.assertIn("apt-get install -y nvidia-driver", calls)
        self.assertTrue([c for c in calls if c.startswith("WARN") and "Vulkan" in c], calls)


class NeverUsesTheUpstreamRunInstaller(unittest.TestCase):
    def test_no_run_installer_download(self):
        text = HELPER.read_text().lower()
        self.assertNotIn("nvidia-linux-x86_64", text.replace(" ", ""))
        for token in ("wget", "curl -o", "download.nvidia.com"):
            self.assertNotIn(token, text)

    def test_uses_dkms_and_detect(self):
        text = HELPER.read_text()
        self.assertIn("nvidia-detect", text)
        self.assertIn("dkms", text)
        self.assertIn("linux-headers-amd64", text)

    def test_does_not_edit_apt_sources(self):
        """Sources belong to the provisioner; the helper only reads apt."""
        text = HELPER.read_text()
        for token in ("sources.list.d/", "sed -i", "tee /etc/apt"):
            if token in text:
                # Mentioning the path in guidance text is fine; writing is not.
                for line in text.splitlines():
                    if token in line and not line.strip().startswith(("#", "info", "say")):
                        self.fail(f"helper appears to write apt sources: {line}")


if __name__ == "__main__":
    unittest.main()
