"""The 0.2.4 manifest must select the generation the image package installs."""
from pathlib import Path
import re
import subprocess
import unittest

from test_ollama_reprovision import carrier_identity_functions

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "releases/0.2.4.env"
PROVISION = ROOT / "provision/plebian-os-provision.sh"
INSTALLER = ROOT / "provision/plebian-os-install-kilix-ollama-runtime"


def generation(manifest: Path) -> str:
    script = carrier_identity_functions(PROVISION.read_text())
    script += '\nollama_carrier_generation_from_manifest "$1"\n'
    result = subprocess.run(["bash", "-c", script, "bash", str(manifest)],
                            text=True, capture_output=True, timeout=15, check=True)
    return result.stdout.strip()


class Ollama024GenerationTests(unittest.TestCase):
    def test_manifest_selects_the_packaged_generation(self):
        packaged = re.search(r'^PACKAGED_GENERATION_NAME = "([^"]+)"$', INSTALLER.read_text(), re.M).group(1)
        self.assertEqual(generation(MANIFEST), packaged)
        self.assertNotIn("cuda", packaged)

    def test_a_manifest_without_the_url_falls_back_to_the_old_runtime(self):
        # Control: the defect this file guards against.
        import tempfile
        text = "".join(line for line in MANIFEST.read_text().splitlines(keepends=True)
                       if not line.startswith("PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL="))
        with tempfile.TemporaryDirectory() as directory:
            stripped = Path(directory) / "0.2.4.env"
            stripped.write_text(text)
            self.assertEqual(generation(stripped), "ollama-0.32.14-kilix-unix-vulkan-r1")


if __name__ == "__main__":
    unittest.main()
