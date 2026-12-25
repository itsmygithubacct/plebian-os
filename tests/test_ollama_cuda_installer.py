"""plebian-os-install-ollama-cuda: the optional CUDA download."""
import json
import os
from pathlib import Path
import runpy
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
COMMAND = ROOT / "provision/plebian-os-install-ollama-cuda"
RUNTIME = runpy.run_path(str(ROOT / "provision/plebian-os-install-kilix-ollama-runtime"))


class OllamaCudaTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.top = Path(temporary.name)
        self.root = self.top / "ollama-cuda"
        self.root.mkdir()
        self.command = runpy.run_path(str(COMMAND))
        self.space = self.command["install"].__globals__
        self.calls = []

        def extract(archive, size, digest, destination):
            self.calls.append(("extract", archive, size, digest))
            destination.mkdir(mode=0o700)
            (destination / "ollama").write_text("new")

        def verify(generation):
            self.calls.append(("verify", generation.name))
            if (generation / "ollama").read_text() != "new":
                raise self.space["RUNTIME"]["InstallFailure"]("bad file")

        runtime = dict(self.space["RUNTIME"], extract_pinned_carrier=extract)
        self.space.update(
            ROOT=self.root, RUNTIME=runtime, verify=verify,
            download=lambda archive: self.calls.append(("download", archive.name)),
            restart_service=lambda: self.calls.append(("restart",)))
        self.generation = self.root / self.space["NAME"]

    def names(self):
        return [call[0] for call in self.calls]

    def test_dry_run_names_the_pinned_release_file(self):
        result = subprocess.run([str(COMMAND), "--dry-run"], text=True, capture_output=True, check=True)
        self.assertIn("releases/download/v0.2.4/ollama-0.40.16-kilix-unix-cuda-vulkan-amd64-r1.tar.xz", result.stdout)
        self.assertIn("bytes=606746364 sha256=af111a89a22ba348ea77ff3a7a810afd127b1862c090c886242b44bf6fe00ee1",
                      result.stdout)

    def test_it_changes_nothing_without_root(self):
        if os.geteuid() == 0:
            self.skipTest("runs as root")
        result = subprocess.run([str(COMMAND)], text=True, capture_output=True, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("with sudo", result.stderr)

    def test_install_downloads_once_and_then_only_verifies(self):
        self.command["install"](None)
        self.assertEqual(self.names(), ["download", "extract", "verify", "restart"])
        self.assertEqual(self.calls[1][2:], RUNTIME["CUDA_CARRIER_PIN"])
        self.assertEqual(self.generation.stat().st_mode & 0o777, 0o755)
        self.calls.clear()
        self.command["install"](None)
        self.assertEqual(self.names(), ["verify"])
        self.assertEqual(list(self.root.iterdir()), [self.generation])

    def test_a_local_archive_is_used_without_a_download(self):
        self.command["install"](Path("/media/copy.tar.xz"))
        self.assertEqual(self.names(), ["extract", "verify", "restart"])
        self.assertEqual(self.calls[0][1], Path("/media/copy.tar.xz"))

    def test_a_damaged_runtime_is_replaced_and_a_failed_download_keeps_it(self):
        self.generation.mkdir()
        (self.generation / "ollama").write_text("old")
        good = self.space["download"]

        def broken(archive):
            raise subprocess.CalledProcessError(22, "curl")

        self.space["download"] = broken
        with self.assertRaises(subprocess.CalledProcessError):
            self.command["install"](None)
        self.assertEqual((self.generation / "ollama").read_text(), "old")
        self.space["download"] = good
        self.command["install"](None)
        self.assertEqual((self.generation / "ollama").read_text(), "new")
        self.assertEqual(list(self.root.iterdir()), [self.generation])

    def test_too_little_space_stops_before_the_download(self):
        with mock.patch("shutil.disk_usage", return_value=mock.Mock(free=2_499_999_999)):
            with self.assertRaises(self.space["RUNTIME"]["InstallFailure"]):
                self.command["install"](None)
        self.assertEqual(self.calls, [])

    def test_remove_restores_the_packaged_runtime(self):
        self.command["install"](None)
        self.calls.clear()
        self.command["remove"]()
        self.assertEqual(self.names(), ["restart"])
        self.assertEqual(list(self.root.iterdir()), [])
        self.command["remove"]()
        self.assertEqual(self.names(), ["restart"])

    def test_launcher_uses_cuda_only_with_the_runtime_and_the_driver(self):
        top = self.top / "usr"
        source = RUNTIME["PACKAGED_WRAPPER_SOURCE"].replace("/usr/lib/", f"{top}/lib/")
        launcher = self.top / "ollama-current"
        launcher.write_text(source)
        packaged = top / "lib/plebian-os/ollama" / RUNTIME["PACKAGED_GENERATION_NAME"] / "usr/bin/ollama"
        cuda = top / "lib/plebian-os/ollama-cuda" / RUNTIME["CUDA_GENERATION_NAME"] / "usr/bin/ollama"
        driver = top / "lib/x86_64-linux-gnu/libcuda.so.1"

        def program(path, name):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(f'#!/bin/sh\necho "{name} [$OLLAMA_VULKAN] $*"\n')
            path.chmod(0o755)

        def run():
            return subprocess.run(["sh", str(launcher), "serve", "a b"], text=True, capture_output=True, check=True,
                                  env={"PATH": "/usr/bin:/bin", "OLLAMA_VULKAN": "1"}).stdout.strip()

        program(packaged, "packaged")
        self.assertEqual(run(), "packaged [1] serve a b")
        program(cuda, "cuda")
        self.assertEqual(run(), "packaged [1] serve a b")
        driver.parent.mkdir(parents=True)
        driver.write_text("")
        self.assertEqual(run(), "cuda [] serve a b")

    def test_the_two_archives_hold_the_same_ollama(self):
        read = lambda name: json.loads((ROOT / "provision/ollama" / name).read_text())
        vulkan, cuda = read("vulkan-carrier-layout.json"), read("cuda-carrier-layout.json")
        extra = {name for name in cuda["runtime_files"] if name.startswith("usr/lib/ollama/cuda_v13/")}
        self.assertEqual(len(extra), 4)
        self.assertEqual(vulkan["runtime_files"],
                         {name: value for name, value in cuda["runtime_files"].items() if name not in extra})
        self.assertEqual(vulkan["runtime_links"], cuda["runtime_links"])
        self.assertEqual(cuda["notice_count"] - vulkan["notice_count"], 4)


if __name__ == "__main__":
    unittest.main()
