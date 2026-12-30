"""First setup and updates on arm64: amd64-only parts are skipped, never fatal."""
import hashlib
import os
import re
import runpy
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
PROVISION = ROOT / "provision/plebian-os-provision.sh"
UPDATE = ROOT / "provision/plebian-os-update.sh"
DEPS = ROOT / "provision/install-deps.sh"
CONVERTER = ROOT / "provision/plebian-os-install-ollama-converter"


def function(path, name):
    return re.search(rf"^{name}\(\) \{{\n.*?^\}}\n", path.read_text(), re.M | re.S).group()


class Arm64SetupTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()

    def script(self, path, text):
        path.write_text("#!/bin/sh\n" + text)
        path.chmod(0o755)

    def architecture(self, name):
        self.script(self.bin / "dpkg", f'[ "$1" = --print-architecture ] && echo {name}\n' if name else "exit 1\n")

    def shell(self, text, **env):
        return subprocess.run(["bash", "-c", text], text=True, capture_output=True, timeout=60,
                              env={"PATH": f"{self.bin}:/usr/bin:/bin", "LC_ALL": "C", **env})

    def packages(self, *arguments):
        result = subprocess.run(["bash", str(DEPS), "--dry-run", *arguments], text=True, capture_output=True,
                                timeout=60, env={"PATH": f"{self.bin}:/usr/bin:/bin", "LC_ALL": "C"})
        self.assertEqual(result.returncode, 0, result.stderr)
        return {word for line in result.stdout.splitlines() if "apt-get install" in line
                for word in line.split() if not word.startswith("-")}

    def test_dependency_lists_differ_only_where_debian_does(self):
        self.architecture("amd64")
        amd64 = self.packages("--vulkan-tts")
        self.architecture("arm64")
        arm64 = self.packages("--vulkan-tts")
        self.assertEqual(amd64 - arm64, {"libquadmath0", "python3-sentencepiece=0.2.0-1+b3"})
        self.assertEqual(arm64 - amd64, {"python3-sentencepiece=0.2.0-1+b4"})
        self.assertLessEqual({"libgomp1", "libgfortran5"}, arm64)

    def test_carried_ollama_runtime_is_for_amd64(self):
        text = function(PROVISION, "ollama_carrier_required") + function(PROVISION, "ollama_carrier_applies") \
            + 'ollama_carrier_applies "$V"\nollama_carrier_applies "$V" && echo yes || echo no\n'
        for arch, version, answer in (("amd64", "0.2.4", "yes"), ("arm64", "0.2.4", "no"), ("amd64", "0.2.1", "no")):
            with self.subTest(arch=arch, version=version):
                self.architecture(arch)
                result = self.shell(text, V=version)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.splitlines()[-1], answer)
                self.assertEqual(result.stdout.count("amd64 only; skipping it on arm64"), int(arch == "arm64"))
        for arch, version in (("", "0.2.4"), ("arm64", "next")):
            with self.subTest(arch=arch, version=version):
                self.architecture(arch)
                result = self.shell(text, V=version)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")

    def test_every_ollama_step_asks_for_the_architecture(self):
        source = PROVISION.read_text()
        self.assertNotIn('ollama_carrier_required "$PLEBIAN_OS_VERSION"', source)
        self.assertEqual(source.count('ollama_carrier_applies "$PLEBIAN_OS_VERSION"'), 4)
        for name in ("preflight_ollama_carrier", "install_ollama_runtime_for_update",
                     "install_ollama_runtime_from_carrier"):
            self.assertEqual(function(PROVISION, name).splitlines()[1].strip(),
                             'ollama_carrier_applies "$PLEBIAN_OS_VERSION" || return 0')

    def test_speaker_converter_is_skipped_only_where_it_is_not_published(self):
        helpers = {n: self.root / f"plebian-os-install-{n}-converter" for n in ("ollama", "diarization")}
        self.script(self.bin / "sudo", 'exec "$@"\n')
        for source in (PROVISION, UPDATE):
            body = function(source, "install_model_setup_software").replace("/usr/bin/sudo", str(self.bin / "sudo"))
            text = 'log() { echo "log: $*"; }\ndie() { echo "$*" >&2; exit 1; }\n' + body \
                + "install_model_setup_software\necho finished\n"
            for arch, dry, ran in (("amd64", "0", ["ollama", "diarization"]), ("arm64", "0", ["ollama"]),
                                   ("arm64", "1", [])):
                with self.subTest(source=source.name, arch=arch, dry=dry):
                    self.architecture(arch)
                    for name, path in helpers.items():
                        self.script(path, f"echo ran {name}\n")
                    result = self.shell(text, PLEBIAN_OS_SBINDIR=str(self.root), DRY_RUN=dry)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    lines = result.stdout.splitlines()
                    self.assertEqual([x[4:] for x in lines if x.startswith("ran ")], ran)
                    self.assertEqual(any("not available for arm64" in x for x in lines), arch == "arm64")
                    self.assertEqual(lines[-1], "finished")
            with self.subTest(source=source.name, failing="ollama"):
                self.architecture("arm64")
                self.script(helpers["ollama"], "exit 3\n")
                result = self.shell(text, PLEBIAN_OS_SBINDIR=str(self.root))
                self.assertEqual(result.returncode, 1)
                self.assertNotIn("finished", result.stdout)

    def test_converter_and_its_runner_pin_the_same_packages_as_the_installer(self):
        # Machines and the disc carry these exact runners. The installer refuses
        # any other, so a new text needs a new converter generation.
        installed = {"amd64": "cca807b64a3bee39f79ce1cfef691b8e67c89d90b7f3eef401bce16150cdcfe5",
                     "arm64": "6e43c17d07240a71b40ccbe30525df9f67b82da0dd61de7cfde96c309a0e9b48"}
        for machine, arch in (("x86_64", "amd64"), ("aarch64", "arm64")):
            with self.subTest(machine=machine):
                self.architecture(arch)
                known = os.uname()
                with mock.patch.object(os, "uname", return_value=mock.Mock(wraps=known, machine=machine)):
                    outer = runpy.run_path(str(CONVERTER))
                    runner = self.root / "runner.py"
                    runner.write_text(outer["RUNNER_SOURCE"])
                    inner = runpy.run_path(str(runner))
                self.assertEqual(hashlib.sha256(runner.read_bytes()).hexdigest(), installed[arch])
                self.assertEqual(outer["PACKAGE_VERSIONS"], inner["PACKAGE_VERSIONS"])
                pins = {f"{name}={version}" for name, version in outer["PACKAGE_VERSIONS"].items()}
                self.assertLessEqual(pins, self.packages("--model-converters"))


if __name__ == "__main__":
    unittest.main()
