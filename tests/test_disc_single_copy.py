"""The disc carries each file once, and equal packages share their data."""
from pathlib import Path
import re
import runpy
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
REMASTER = (ROOT / "build/remaster-iso.sh").read_text()
LINK = runpy.run_path(str(ROOT / "build/link-repeated-files.py"))["link_repeated"]


class SingleCopyTests(unittest.TestCase):
    def test_every_packaged_payload_loses_its_loose_copy(self):
        built = REMASTER.index('\n"${image_cmd[@]}"\n')
        packaged = set(re.findall(r'--(?:payload|file) "\$EXTRACT/plebian-os/([^":]+\.(?:tar|gz|xz)):',
                                  REMASTER[:built]))
        self.assertEqual(len(packaged), 8)
        loop = REMASTER[built:]
        loop = loop[loop.index("for packaged_file in "):loop.index("; do")]
        removed = set(loop.removeprefix("for packaged_file in ").replace("\\\n", " ").split())
        self.assertEqual(removed, packaged)
        preseed = (ROOT / "preseed/preseed.cfg").read_text()
        for name in packaged:
            self.assertNotIn(name, preseed)

    def test_equal_files_are_linked_and_others_are_left_alone(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            files = {"pool/a_1.deb": b"same", "firmware/a_1.deb": b"same", "apt/a_1.deb": b"same",
                     "pool/b_1.deb": b"diff", "one/vmlinuz": b"kernel", "two/vmlinuz": b"kernel",
                     "x/notes.txt": b"same", "y/notes.txt": b"same", "pool/empty.deb": b"",
                     "firmware/empty.deb": b""}
            for name, data in files.items():
                path = root / name
                path.parent.mkdir(exist_ok=True)
                path.write_bytes(data)
            (root / "pool/link.deb").symlink_to("a_1.deb")
            self.assertEqual(LINK(root), (3, 4 + 4 + 6))
            for name, data in files.items():
                self.assertEqual((root / name).read_bytes(), data)
            same = [(root / name).stat().st_ino for name in ("pool/a_1.deb", "firmware/a_1.deb", "apt/a_1.deb")]
            self.assertEqual(len(set(same)), 1)
            self.assertNotIn((root / "pool/b_1.deb").stat().st_ino, same)
            self.assertFalse((root / "x/notes.txt").samefile(root / "y/notes.txt"))
            self.assertTrue((root / "pool/link.deb").is_symlink())
            self.assertFalse(list(root.rglob("*.link")))
            self.assertEqual(LINK(root), (0, 0))

    def test_linking_runs_after_the_last_package_and_before_the_checksums(self):
        order = [REMASTER.index(text) for text in (
            '"$HERE/build/write-disc-apt.sh"', '"$HERE/build/link-repeated-files.py"',
            'refresh-md5 "$EXTRACT"', 'xorriso -as mkisofs')]
        self.assertEqual(order, sorted(order))


if __name__ == "__main__":
    unittest.main()
