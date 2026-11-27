"""The image package owns per-image bytes without putting them in git.

The builder is exercised on tiny fixtures. It does not download models and it
does not run the remaster.
"""
import hashlib
import os
import stat
import subprocess
import tarfile
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
BUILDER = ROOT / "build" / "package-owned-image.sh"
REMASTER = ROOT / "build" / "remaster-iso.sh"
PRESEED = ROOT / "preseed" / "preseed.cfg"
PATH = "/usr/local/sbin:/usr/sbin:/sbin:/usr/bin:/bin"


def run(args, **kwargs):
    return subprocess.run(
        [str(BUILDER), *args],
        check=False,
        capture_output=True,
        text=True,
        env={**os.environ, "PATH": PATH},
        **kwargs,
    )


class OwnedImagePackage(unittest.TestCase):
    def test_builder_is_executable(self):
        self.assertTrue(BUILDER.is_file())
        self.assertTrue(os.access(BUILDER, os.X_OK))

    def test_package_owns_records_payloads_and_archive_members(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record = root / "build-info.env"
            record.write_text("PLEBIAN_OS_VERSION=test\n")
            payload = root / "model.tar"
            payload.write_bytes(b"model-bytes\n")
            wheel = root / "wheels" / "demo.whl"
            wheel.parent.mkdir()
            wheel.write_bytes(b"wheel\n")
            archive = root / "paradee.tar"
            with tarfile.open(archive, "w") as tar:
                for name, body in (
                    ("onnx/paradee_int8.onnx", b"onnx\n"),
                    ("config.json", b"{}\n"),
                    ("notices/LICENSE-apache-2.0.txt", b"license\n"),
                    ("skipped.bin", b"nope\n"),
                ):
                    info = tarfile.TarInfo(name)
                    info.size = len(body)
                    info.mode = 0o600
                    tar.addfile(info, __import__("io").BytesIO(body))
            link = root / "linked.tar"
            link.symlink_to(payload)
            output = root / "out" / "plebian-os-image-files_9_amd64.deb"
            missing = root / "missing-optional.tar"
            completed = run([
                "--version", "0.2.4~test",
                "--output", str(output),
                "--record", f"{record}:/etc/plebian-os/build-info.env",
                "--payload", f"{payload}:model.tar",
                "--payload-if", f"{missing}:optional.tar",
                "--payload-dir", f"{wheel.parent}:paradee-wheels",
                "--file", f"{archive}:/usr/share/plebian-os/notices/espeak-ng/source.tar",
                "--untar",
                f"{archive}:/usr/lib/kilix/paradee:"
                "onnx/paradee_int8.onnx,config.json,notices/LICENSE-apache-2.0.txt",
            ])
            self.assertEqual(completed.returncode, 0, completed.stderr)
            self.assertTrue(output.is_file())
            listed = subprocess.run(
                ["dpkg-deb", "-c", str(output)],
                check=True, capture_output=True, text=True,
            ).stdout
            for path in (
                "./etc/plebian-os/build-info.env",
                "./var/lib/plebian-os/payloads/model.tar",
                "./var/lib/plebian-os/payloads/paradee-wheels/demo.whl",
                "./usr/share/plebian-os/notices/espeak-ng/source.tar",
                "./usr/lib/kilix/paradee/onnx/paradee_int8.onnx",
                "./usr/lib/kilix/paradee/config.json",
                "./usr/lib/kilix/paradee/notices/LICENSE-apache-2.0.txt",
            ):
                self.assertIn(path, listed)
            self.assertNotIn("optional.tar", listed)
            self.assertNotIn("skipped.bin", listed)
            self.assertNotIn(link.name, listed)
            conffiles = subprocess.run(
                ["dpkg-deb", "-I", str(output), "conffiles"],
                check=True, capture_output=True, text=True,
            ).stdout
            self.assertEqual(conffiles, "/etc/plebian-os/build-info.env\n")
            md5 = subprocess.run(
                ["dpkg-deb", "-I", str(output), "md5sums"],
                check=True, capture_output=True, text=True,
            ).stdout
            digest = hashlib.md5(b"PLEBIAN_OS_VERSION=test\n").hexdigest()
            self.assertIn(f"{digest}  etc/plebian-os/build-info.env", md5)
            control = subprocess.run(
                ["dpkg-deb", "-f", str(output)],
                check=True, capture_output=True, text=True,
            ).stdout
            self.assertIn("Package: plebian-os-image-files\n", control)
            self.assertIn("Version: 0.2.4~test\n", control)
            self.assertIn(
                "Maintainer: itsmygithubacct <itsmygithubacct@users.noreply.github.com>\n",
                control,
            )

            installed = root / "installed"
            for rel, body in (
                ("etc/plebian-os/build-info.env", b"PLEBIAN_OS_VERSION=test\n"),
                ("var/lib/plebian-os/payloads/model.tar", b"model-bytes\n"),
                ("usr/lib/kilix/paradee/config.json", b"{}\n"),
            ):
                path = installed / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(body)
            admin = installed / "var/lib/dpkg"
            (admin / "updates").mkdir(parents=True)
            (admin / "info").mkdir()
            (admin / "status").write_text("")
            (admin / "available").write_text("")
            install = subprocess.run(
                ["dpkg", f"--root={installed}", "--force-not-root",
                 "--force-script-chrootless", "--install", str(output)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(install.returncode, 0, install.stderr)
            verify = subprocess.run(
                ["dpkg", f"--root={installed}", f"--admindir={admin}",
                 "--verify", "--verify-format=rpm"],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(verify.returncode, 0, verify.stderr)
            self.assertEqual(verify.stdout, "")
            query = subprocess.run(
                ["dpkg-query", f"--root={installed}", "-S",
                 "/etc/plebian-os/build-info.env",
                 "/var/lib/plebian-os/payloads/model.tar",
                 "/usr/lib/kilix/paradee/onnx/paradee_int8.onnx"],
                check=True, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            ).stdout
            self.assertEqual(query.count("plebian-os-image-files:"), 3)
            mode = stat.S_IMODE((installed / "usr/lib/kilix/paradee/config.json").stat().st_mode)
            self.assertEqual(mode, 0o644)

    def test_refuses_usr_local_symlinks_and_missing_members(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / "file"
            source.write_text("x\n")
            output = root / "out.deb"
            refused = run([
                "--version", "1", "--output", str(output),
                "--file", f"{source}:/usr/local/share/plebian-os/file",
            ])
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn("/usr/local", refused.stderr)
            self.assertFalse(output.exists())

            linked = root / "link"
            linked.symlink_to(source)
            refused = run([
                "--version", "1", "--output", str(output),
                "--payload", f"{linked}:file",
            ])
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn("not a regular file", refused.stderr)

            archive = root / "archive.tar"
            with tarfile.open(archive, "w") as tar:
                info = tarfile.TarInfo("outside")
                info.type = tarfile.SYMTYPE
                info.linkname = "/tmp/outside"
                tar.addfile(info)
            refused = run([
                "--version", "1", "--output", str(output),
                "--untar", f"{archive}:/usr/lib/kilix/paradee:../secret",
            ])
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn("unsafe archive member", refused.stderr)

            refused = run([
                "--version", "1", "--output", str(output),
                "--payload", f"{root / 'absent'}:file",
            ])
            self.assertNotEqual(refused.returncode, 0)
            skipped = run([
                "--version", "1", "--output", str(output),
                "--record", f"{source}:/etc/plebian-os/identity-profile",
                "--payload-if", f"{root / 'absent'}:file",
            ])
            self.assertEqual(skipped.returncode, 0, skipped.stderr)

    def test_tree_owns_modules_and_leaves_bytecode_unpackaged(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tree = root / "venv"
            module = tree / "lib/python3.13/site-packages/onnxruntime"
            pip = tree / "lib/python3.13/site-packages/pip"
            module.mkdir(parents=True)
            pip.mkdir(parents=True)
            (module / "__init__.py").write_text("__version__ = '1'\n")
            (pip / "__init__.py").write_text("def main():\n    return 0\n")
            cache = pip / "__pycache__"
            cache.mkdir()
            (cache / "__init__.cpython-313.pyc").write_bytes(b"pyc")
            (module / "__init__.pyc").write_bytes(b"legacy")
            binary = tree / "bin/python"
            binary.parent.mkdir()
            binary.write_bytes(b"#!/usr/bin/python3.13\n")
            binary.chmod(0o755)
            script = tree / "bin/pip"
            script.write_text("#!/usr/lib/kilix/pd/bin/python\n")
            script.chmod(0o755)
            (tree / "pyvenv.cfg").write_text("home = /usr/bin\n")
            (tree / "lib64").symlink_to("lib")
            outside = tree / "bin/escape"
            outside.symlink_to("/tmp/outside")
            output = root / "owned.deb"
            refused = run([
                "--version", "1", "--output", str(output),
                "--tree", f"{tree}:/usr/lib/kilix/pd",
            ])
            self.assertNotEqual(refused.returncode, 0, refused.stderr)
            self.assertIn("refusing symlink target outside /usr", refused.stderr)
            outside.unlink()
            local = tree / "lib/escape"
            local.symlink_to("../../../../tmp/outside")
            refused = run([
                "--version", "1", "--output", str(output),
                "--tree", f"{tree}:/usr/lib/kilix/pd",
            ])
            self.assertNotEqual(refused.returncode, 0, refused.stderr)
            self.assertIn("refusing symlink target", refused.stderr)
            local.unlink()
            completed = run([
                "--version", "1", "--output", str(output),
                "--tree", f"{tree}:/usr/lib/kilix/pd",
            ])
            self.assertEqual(completed.returncode, 0, completed.stderr)
            listed = subprocess.run(
                ["dpkg-deb", "-c", str(output)],
                check=True, capture_output=True, text=True,
            ).stdout
            self.assertIn("./usr/lib/kilix/pd/lib/python3.13/site-packages/pip/__init__.py", listed)
            self.assertIn(
                "./usr/lib/kilix/pd/lib/python3.13/site-packages/onnxruntime/__init__.py",
                listed,
            )
            self.assertIn("./usr/lib/kilix/pd/bin/pip", listed)
            self.assertIn("./usr/lib/kilix/pd/bin/python", listed)
            self.assertIn("./usr/lib/kilix/pd/lib64 -> lib", listed)
            self.assertNotIn(".pyc", listed)
            self.assertNotIn("__pycache__", listed)
            python_row = next(
                line for line in listed.splitlines()
                if line.endswith("./usr/lib/kilix/pd/bin/python")
            )
            self.assertIn("rwxr-xr-x", python_row)
            module_row = next(
                line for line in listed.splitlines()
                if line.endswith("site-packages/onnxruntime/__init__.py")
            )
            self.assertIn("rw-r--r--", module_row)
            md5 = subprocess.run(
                ["dpkg-deb", "-I", str(output), "md5sums"],
                check=True, capture_output=True, text=True,
            ).stdout
            self.assertIn("usr/lib/kilix/pd/lib/python3.13/site-packages/pip/__init__.py", md5)
            self.assertNotIn(".pyc", md5)
            installed = root / "installed"
            admin = installed / "var/lib/dpkg"
            (admin / "updates").mkdir(parents=True)
            (admin / "info").mkdir()
            (admin / "status").write_text("")
            (admin / "available").write_text("")
            install = subprocess.run(
                ["dpkg", f"--root={installed}", "--force-not-root",
                 "--force-script-chrootless", "--install", str(output)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(install.returncode, 0, install.stderr)
            verify = subprocess.run(
                ["dpkg", f"--root={installed}", f"--admindir={admin}",
                 "--verify", "--verify-format=rpm"],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(verify.returncode, 0, verify.stderr)
            self.assertEqual(verify.stdout, "")
            query = subprocess.run(
                ["dpkg-query", f"--root={installed}", "-S",
                 "/usr/lib/kilix/pd/lib/python3.13/site-packages/pip/__init__.py",
                 "/usr/lib/kilix/pd/lib/python3.13/site-packages/onnxruntime/__init__.py",
                 "/usr/lib/kilix/pd/bin/python"],
                check=True, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            ).stdout
            self.assertEqual(query.count("plebian-os-image-files:"), 3)
            self.assertFalse((installed / "usr/lib/kilix/pd/lib/python3.13/site-packages/pip/__pycache__").exists())

    def test_remaster_builds_the_image_package_before_the_disc_repository(self):
        remaster = REMASTER.read_text()
        preseed = PRESEED.read_text()
        build = remaster.index('"$HERE/build/build-debs.sh" "$pkg_debs"')
        package = remaster.index('"$HERE/build/package-owned-image.sh"')
        fetch = remaster.index('"$HERE/build/fetch-disc-closure.sh" "$pkg_debs"')
        sign = remaster.index('"$HERE/build/write-disc-apt.sh" "$pkg_debs"')
        self.assertLess(build, package)
        self.assertLess(package, fetch)
        self.assertLess(fetch, sign)
        for argument in (
            '--record "$EXTRACT/plebian-os/build-info.env:/etc/plebian-os/build-info.env"',
            '--record "$EXTRACT/plebian-os/identity-profile:/etc/plebian-os/identity-profile"',
            '--record "$EXTRACT/plebian-os/firstboot.env:/etc/default/plebian-os"',
            '--payload "$EXTRACT/plebian-os/default-models.tar.xz:default-models.tar.xz"',
            '--payload "$EXTRACT/plebian-os/paradee-8m-v1.2.tar:paradee-8m-v1.2.tar"',
            '--payload "$EXTRACT/plebian-os/zell-0.1.1-x86_64.tar.xz:zell-0.1.1-x86_64.tar.xz"',
            '--payload-dir "$EXTRACT/plebian-os/paradee-wheels:paradee-wheels"',
            '--payload-dir-if "$EXTRACT/plebian-os/source-carrier:source-carrier"',
            '--payload-if "$EXTRACT/plebian-os/ollama-runtime-carrier.tar.xz:ollama-runtime-carrier.tar.xz"',
            '--file "$EXTRACT/plebian-os/espeak-ng-1.52.0.tar.gz:/usr/share/plebian-os/notices/espeak-ng/espeak-ng-1.52.0.tar.gz"',
            '--untar "$EXTRACT/plebian-os/paradee-8m-v1.2.tar:/usr/lib/kilix/paradee:'
            'onnx/paradee_int8.onnx,config.json,notices/LICENSE-apache-2.0.txt"',
            'neuronte-*.tar.xz',
            '--materialize-paradee-venv "$WORK/paradee-venv"',
            '--tree "$WORK/paradee-venv:/usr/lib/kilix/pd"',
        ):
            self.assertIn(argument, remaster)
        materialize = remaster.index('--materialize-paradee-venv "$WORK/paradee-venv"')
        tree = remaster.index('--tree "$WORK/paradee-venv:/usr/lib/kilix/pd"')
        invoke = remaster.index('"${image_cmd[@]}"')
        self.assertLess(package, materialize)
        self.assertLess(materialize, tree)
        self.assertLess(tree, invoke)
        self.assertIn("plebian-os-image-files", preseed)
        self.assertIn(
            "cp /cdrom/plebian-os/paradee-8m-v1.2.tar "
            "/target/var/lib/plebian-os/payloads/paradee-8m-v1.2.tar",
            preseed,
        )
        self.assertIn(
            "cp /cdrom/plebian-os/identity-profile /target/etc/plebian-os/identity-profile",
            preseed,
        )


if __name__ == "__main__":
    unittest.main()
