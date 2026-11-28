"""The image package owns per-image bytes without putting them in git.

The builder is exercised on tiny fixtures. It does not download models and it
does not run the remaster.
"""
import hashlib
import io
import os
import re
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


def image_pin(package, version):
    return (
        f"Package: {package}\n"
        f"Pin: version {version}\n"
        f"Pin-Priority: 990\n"
    )


PYTHON_STATUS = (
    "Package: python3\nStatus: install ok installed\nArchitecture: all\n"
    "Version: 3.13\nMaintainer: Fixture <fixture@example.invalid>\n"
    "Description: Installed interpreter in the target fixture\n\n"
)


def changelog_version():
    """The image package version is the tools package version from the changelog.

    build/remaster-iso.sh passes that version to package-owned-image.sh.
    A fixture that names an older revision would no longer match assembly.
    """
    first = (ROOT / "debian/changelog").read_text().splitlines()[0]
    return first.split("(", 1)[1].split(")", 1)[0]


def run(args, **kwargs):
    return subprocess.run(
        [str(BUILDER), *args],
        check=False,
        capture_output=True,
        text=True,
        env={**os.environ, "PATH": PATH, "SOURCE_DATE_EPOCH": "1700000000"},
        **kwargs,
    )


class OwnedImagePackage(unittest.TestCase):
    def _check_host_image_repository(self):
        host = Path("/var/lib/plebian-os/image-package")

        def snapshot():
            try:
                root = host.lstat()
            except FileNotFoundError:
                return None
            entries = {str(host): root}
            if host.is_dir() and not host.is_symlink():
                entries.update((str(path), path.lstat()) for path in host.rglob("*"))
            return {
                path: (entry.st_dev, entry.st_ino, entry.st_mode, entry.st_uid,
                       entry.st_gid, entry.st_size, entry.st_mtime_ns, entry.st_ctime_ns)
                for path, entry in entries.items()
            }

        before = snapshot()
        self.addCleanup(lambda: self.assertEqual(snapshot(), before))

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
            self.assertEqual(
                conffiles,
                "/etc/apt/preferences.d/plebian-os-image-files\n"
                "/etc/apt/sources.list.d/plebian-os-image-files.list\n"
                "/etc/plebian-os/build-info.env\n",
            )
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
            self.assertRegex(
                control,
                r"(?m)^Version: 0\.2\.4~test\+image\.[0-9a-f]{64}\n",
            )
            version = next(
                line.split(": ", 1)[1]
                for line in control.splitlines()
                if line.startswith("Version: ")
            )
            pin = image_pin("plebian-os-image-files", version)
            self.assertEqual(
                self._data_file(output, "etc/apt/preferences.d/plebian-os-image-files"),
                pin,
            )
            pref_digest = hashlib.md5(pin.encode()).hexdigest()
            self.assertIn(
                f"{pref_digest}  etc/apt/preferences.d/plebian-os-image-files",
                md5,
            )
            self.assertIn(
                "Maintainer: itsmygithubacct <itsmygithubacct@users.noreply.github.com>\n",
                control,
            )
            self.assertIn("Depends: python3\n", control)
            self.assertNotIn("util-linux", control)
            self.assertNotIn("\nReplaces:", control)
            self.assertNotIn("\nBreaks:", control)

            installed = root / "installed"
            for rel, body in (
                ("etc/plebian-os/build-info.env", b"PLEBIAN_OS_VERSION=test\n"),
                ("var/lib/plebian-os/payloads/model.tar", b"model-bytes\n"),
                ("usr/lib/kilix/paradee/config.json", b"{}\n"),
            ):
                path = installed / rel
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(body)
            bare = root / "bare"
            bare_admin = bare / "var/lib/dpkg"
            (bare_admin / "updates").mkdir(parents=True)
            (bare_admin / "info").mkdir()
            (bare_admin / "status").write_text("")
            (bare_admin / "available").write_text("")
            unmet = subprocess.run(
                ["dpkg", f"--root={bare}", "--force-not-root",
                 "--force-script-chrootless", "--install", str(output)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertNotEqual(unmet.returncode, 0)
            self.assertIn("depends on python3", unmet.stderr)
            admin = installed / "var/lib/dpkg"
            (admin / "updates").mkdir(parents=True)
            (admin / "info").mkdir()
            (admin / "status").write_text(PYTHON_STATUS)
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
                 "/etc/apt/preferences.d/plebian-os-image-files",
                 "/var/lib/plebian-os/payloads/model.tar",
                 "/usr/lib/kilix/paradee/onnx/paradee_int8.onnx"],
                check=True, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            ).stdout
            self.assertEqual(query.count("plebian-os-image-files:"), 4)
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
            (admin / "status").write_text(PYTHON_STATUS)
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

    def _identity_deb(self, root, profile, name, extra=None):
        source = root / f"{name}.profile"
        source.write_text(profile + "\n")
        output = root / name
        args = [
            "--version", changelog_version(),
            "--output", str(output),
            "--record", f"{source}:/etc/plebian-os/identity-profile",
        ]
        if extra is not None:
            extra_path = root / f"{name}.extra"
            extra_path.write_text(extra)
            args += ["--record", f"{extra_path}:/etc/plebian-os/build-info.env"]
        completed = run(args)
        self.assertEqual(completed.returncode, 0, completed.stderr)
        return output

    def _profile_package(self, profile):
        digest = hashlib.sha256((profile + "\n").encode()).hexdigest()
        return f"plebian-os-image-files+{digest}"

    def _field(self, deb, name):
        return subprocess.run(
            ["dpkg-deb", "-f", str(deb), name],
            check=True, capture_output=True, text=True,
        ).stdout.strip()

    def _pool_relative(self, deb):
        package = self._field(deb, "Package")
        version = self._field(deb, "Version")
        architecture = self._field(deb, "Architecture")
        filename = f"{package}_{version}_{architecture}.deb"
        return Path("pool/main") / package[0] / package / filename

    def _data_file(self, deb, rel):
        with tempfile.TemporaryDirectory() as dest:
            subprocess.run(["dpkg-deb", "-x", str(deb), dest], check=True)
            return (Path(dest) / rel).read_text()

    def _publish_suite(self, tree, deb, suite):
        dest = tree / self._pool_relative(deb)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(deb.read_bytes())
        binary = tree / "dists" / suite / "main" / "binary-amd64"
        binary.mkdir(parents=True)
        packages = subprocess.run(
            ["apt-ftparchive", "packages", "pool"],
            check=True, capture_output=True, text=True, cwd=tree,
        )
        (binary / "Packages").write_text(packages.stdout)
        release = subprocess.run(
            [
                "apt-ftparchive",
                "-o", "APT::FTPArchive::Release::Origin=Plebian-OS",
                "-o", "APT::FTPArchive::Release::Label=Plebian-OS",
                "-o", f"APT::FTPArchive::Release::Suite={suite}",
                "-o", f"APT::FTPArchive::Release::Codename={suite}",
                "-o", "APT::FTPArchive::Release::Architectures=amd64",
                "-o", "APT::FTPArchive::Release::Components=main",
                "release", f"dists/{suite}",
            ],
            check=True, capture_output=True, text=True, cwd=tree,
        )
        (tree / "dists" / suite / "Release").write_text(release.stdout)
        self.assertIn(f"Codename: {suite}\n", release.stdout)
        self.assertIn(f"Suite: {suite}\n", release.stdout)

    def _publish_flat(self, tree, debs):
        tree.mkdir(parents=True, exist_ok=True)
        names = []
        for deb in debs:
            filename = self._pool_relative(deb).name
            (tree / filename).write_bytes(deb.read_bytes())
            names.append(filename)
        packages = subprocess.run(
            ["apt-ftparchive", "packages", "."],
            check=True, capture_output=True, text=True, cwd=tree,
        )
        (tree / "Packages").write_text(packages.stdout)
        for filename in names:
            self.assertIn("Filename: ./" + filename, packages.stdout)
        return packages.stdout

    def _apt(self, installed, argv):
        # sourceparts is empty so apt does not read the packaged
        # file:/var/lib/plebian-os/image-package list. That path is the host.
        empty = installed / "var/empty"
        empty.mkdir(parents=True, exist_ok=True)
        (installed / "var/lib/apt/lists/partial").mkdir(parents=True, exist_ok=True)
        (installed / "var/cache/apt/archives/partial").mkdir(parents=True, exist_ok=True)
        return subprocess.run(
            [
                argv[0],
                f"-o", f"Dir={installed}",
                f"-o", f"Dir::Etc::sourceparts={empty}",
                "-o", "Acquire::Languages=none",
                "-o", "APT::Color=false",
                *argv[1:],
            ],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        )

    def test_payload_identity_is_reproducible_and_profiles_do_not_collide(self):
        self._check_host_image_repository()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            minimal = self._identity_deb(root, "minimal", "minimal.deb")
            repeat = self._identity_deb(root, "minimal", "minimal-repeat.deb")
            workstation = self._identity_deb(root, "workstation", "workstation.deb")
            revised = self._identity_deb(root, "minimal", "revised.deb", extra="revised\n")
            minimal_hash = hashlib.sha256(minimal.read_bytes()).hexdigest()
            self.assertEqual(minimal_hash, hashlib.sha256(repeat.read_bytes()).hexdigest())
            self.assertEqual(self._field(minimal, "Version"), self._field(repeat, "Version"))
            workstation_hash = hashlib.sha256(workstation.read_bytes()).hexdigest()
            self.assertNotEqual(minimal_hash, workstation_hash)
            minimal_version = self._field(minimal, "Version")
            workstation_version = self._field(workstation, "Version")
            revised_version = self._field(revised, "Version")
            self.assertNotEqual(minimal_version, workstation_version)
            self.assertNotEqual(minimal_version, revised_version)
            minimal_package = self._profile_package("minimal")
            workstation_package = self._profile_package("workstation")
            self.assertNotEqual(minimal_package, workstation_package)
            pins = {}
            for deb in (minimal, repeat, workstation, revised):
                deb_package = self._field(deb, "Package")
                deb_version = self._field(deb, "Version")
                pin = image_pin(deb_package, deb_version)
                self.assertEqual(
                    self._data_file(deb, "etc/apt/preferences.d/plebian-os-image-files"),
                    pin,
                )
                self.assertIn("+image.", pin)
                self.assertNotIn("\nPin-Priority: -1\n", pin)
                pins[deb.name] = pin
            self.assertEqual(pins["minimal.deb"], pins["minimal-repeat.deb"])
            self.assertNotEqual(pins["minimal.deb"], pins["workstation.deb"])
            self.assertNotEqual(pins["minimal.deb"], pins["revised.deb"])
            minimal_md5 = subprocess.run(
                ["dpkg-deb", "-I", str(minimal), "md5sums"],
                check=True, capture_output=True, text=True,
            ).stdout
            self.assertIn(
                hashlib.md5(pins["minimal.deb"].encode()).hexdigest()
                + "  etc/apt/preferences.d/plebian-os-image-files",
                minimal_md5,
            )
            self.assertEqual(self._field(minimal, "Package"), minimal_package)
            self.assertEqual(self._field(repeat, "Package"), minimal_package)
            self.assertEqual(self._field(revised, "Package"), minimal_package)
            self.assertEqual(self._field(workstation, "Package"), workstation_package)
            for deb in (minimal, workstation, revised):
                self.assertEqual(self._field(deb, "Provides"), "plebian-os-image-files")
                self.assertEqual(
                    self._field(deb, "Breaks"), "plebian-os-image-files (>= 0)")
                self.assertEqual(
                    self._field(deb, "Replaces"), "plebian-os-image-files (>= 0)")
                self.assertEqual(self._field(deb, "Architecture"), "amd64")
                version = self._field(deb, "Version")
                self.assertTrue(version.startswith(changelog_version() + "+image."))
                self.assertEqual(len(version.split("+image.", 1)[1]), 64)
            minimal_pool = self._pool_relative(minimal)
            workstation_pool = self._pool_relative(workstation)
            self.assertNotEqual(minimal_pool, workstation_pool)
            archive = root / "archive"
            for deb, relative in ((minimal, minimal_pool), (workstation, workstation_pool)):
                dest = archive / relative
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(deb.read_bytes())
            self.assertNotEqual(
                (archive / minimal_pool).read_bytes(),
                (archive / workstation_pool).read_bytes(),
            )
            listed = subprocess.run(
                ["apt-ftparchive", "packages", "pool"],
                check=True, capture_output=True, text=True, cwd=archive,
            ).stdout
            self.assertIn("Version: " + minimal_version, listed)
            self.assertIn("Version: " + workstation_version, listed)
            # The coordinator indexed pool/minimal and pool/workstation with
            # dpkg-scanpackages and no --multiversion. Distinct directories
            # are one tree. Different package names are what keeps both.
            combined = root / "combined"
            for label, deb in (("minimal", minimal), ("workstation", workstation)):
                filename = self._pool_relative(deb).name
                dest = combined / "pool" / label / filename
                dest.parent.mkdir(parents=True)
                dest.write_bytes(deb.read_bytes())
            scanned = subprocess.run(
                ["dpkg-scanpackages", "pool", "/dev/null"],
                check=False, capture_output=True, text=True, cwd=combined,
            )
            self.assertEqual(scanned.returncode, 0, scanned.stderr)
            self.assertIn("Wrote 2 entries to output Packages file.", scanned.stderr)
            self.assertNotIn("is repeat", scanned.stderr)
            self.assertIn("Package: " + minimal_package, scanned.stdout)
            self.assertIn("Package: " + workstation_package, scanned.stdout)
            self.assertIn("Version: " + minimal_version, scanned.stdout)
            self.assertIn("Version: " + workstation_version, scanned.stdout)
            self.assertIn("Filename: pool/minimal/", scanned.stdout)
            self.assertIn("Filename: pool/workstation/", scanned.stdout)

            # Debian version order is not Python string order once a digit run
            # follows a letter. dpkg decides which build of one profile is newer.
            revised_is_newer = subprocess.run(
                ["dpkg", "--compare-versions", minimal_version, "lt", revised_version],
                check=False,
            ).returncode == 0
            if revised_is_newer:
                lower_version, lower_deb = minimal_version, minimal
                higher_version, higher_deb = revised_version, revised
            else:
                lower_version, lower_deb = revised_version, revised
                higher_version, higher_deb = minimal_version, minimal
            installed = root / "installed"
            admin = installed / "var/lib/dpkg"
            (admin / "updates").mkdir(parents=True)
            (admin / "info").mkdir()
            (admin / "status").write_text(PYTHON_STATUS)
            (admin / "available").write_text("")

            def install(deb):
                result = subprocess.run(
                    ["dpkg", f"--root={installed}", "--force-not-root",
                     "--force-script-chrootless", "--install", str(deb)],
                    check=False, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                return result

            install(lower_deb)
            identity = installed / "etc/plebian-os/identity-profile"
            self.assertEqual(identity.read_text(), "minimal\n")
            self.assertEqual(
                subprocess.run(
                    ["dpkg-query", f"--root={installed}", "-W", "-f=${Version}",
                     minimal_package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout,
                lower_version,
            )
            install(higher_deb)
            self.assertEqual(identity.read_text(), "minimal\n")
            self.assertEqual(
                subprocess.run(
                    ["dpkg-query", f"--root={installed}", "-W", "-f=${Version}",
                     minimal_package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout,
                higher_version,
            )
            if higher_deb == revised:
                self.assertEqual(
                    (installed / "etc/plebian-os/build-info.env").read_text(),
                    "revised\n",
                )
            install(higher_deb)
            self.assertEqual(identity.read_text(), "minimal\n")

            conflict = root / "conflict"
            conflict_admin = conflict / "var/lib/dpkg"
            (conflict_admin / "updates").mkdir(parents=True)
            (conflict_admin / "info").mkdir()
            (conflict_admin / "status").write_text(PYTHON_STATUS)
            (conflict_admin / "available").write_text("")
            first = subprocess.run(
                ["dpkg", f"--root={conflict}", "--force-not-root",
                 "--force-script-chrootless", "--install", str(minimal)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(first.returncode, 0, first.stderr)
            second = subprocess.run(
                ["dpkg", f"--root={conflict}", "--force-not-root",
                 "--force-script-chrootless", "--install", str(workstation)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertNotEqual(second.returncode, 0, second.stdout)
            self.assertIn("overwrite", second.stderr)
            self.assertEqual(
                (conflict / "etc/plebian-os/identity-profile").read_text(),
                "minimal\n",
            )

            disc = root / "disc-apt"
            pooled = disc / self._pool_relative(higher_deb)
            pooled.parent.mkdir(parents=True)
            pooled.write_bytes(higher_deb.read_bytes())
            retained = subprocess.run(
                [str(ROOT / "build" / "retain-image-package"), str(disc)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH, "PLEBIAN_OS_IMAGE_ROOT": str(installed)},
            )
            self.assertEqual(retained.returncode, 0, retained.stderr)
            state = installed / "var/lib/plebian-os/image-package"
            kept = state / pooled.name
            self.assertEqual(kept.read_bytes(), higher_deb.read_bytes())
            packages = (state / "Packages").read_text()
            self.assertIn("Depends: python3\n", packages)
            self.assertIn("Package: " + minimal_package, packages)
            self.assertIn("Provides: plebian-os-image-files", packages)
            self.assertIn("Version: " + higher_version, packages)
            self.assertIn("Filename: " + pooled.name, packages)
            self.assertNotIn(lower_version, packages)
            self.assertEqual(
                retained.stdout,
                f"retain-image-package: kept {pooled.name}\n",
            )
            selection = subprocess.run(
                ["dpkg", f"--root={installed}", "--get-selections"],
                check=True, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            ).stdout
            selected = [line.split() for line in selection.splitlines()]
            self.assertIn([minimal_package, "install"], selected)
            self.assertNotIn([minimal_package, "hold"], selected)

            # The installed image is the lower one. Its preference pins that
            # exact version at 990, so a higher version in suite 0.2.4 or
            # suite 0.2.5 stays at the archive priority.
            apt_root = root / "apt-root"
            apt_admin = apt_root / "var/lib/dpkg"
            (apt_admin / "updates").mkdir(parents=True)
            (apt_admin / "info").mkdir()
            (apt_admin / "status").write_text(PYTHON_STATUS)
            (apt_admin / "available").write_text("")
            apt_install = subprocess.run(
                ["dpkg", f"--root={apt_root}", "--force-not-root",
                 "--force-script-chrootless", "--install", str(lower_deb)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(apt_install.returncode, 0, apt_install.stderr)
            self.assertEqual(
                (apt_root / "etc/apt/preferences.d/plebian-os-image-files").read_text(),
                image_pin(minimal_package, lower_version),
            )
            packaged_list = apt_root / "etc/apt/sources.list.d/plebian-os-image-files.list"
            self.assertEqual(
                packaged_list.read_text(),
                "deb [trusted=yes] file:/var/lib/plebian-os/image-package ./\n",
            )
            apt_disc = root / "apt-disc"
            apt_pooled = apt_disc / self._pool_relative(lower_deb)
            apt_pooled.parent.mkdir(parents=True)
            apt_pooled.write_bytes(lower_deb.read_bytes())
            apt_retained = subprocess.run(
                [str(ROOT / "build" / "retain-image-package"), str(apt_disc)],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH, "PLEBIAN_OS_IMAGE_ROOT": str(apt_root)},
            )
            self.assertEqual(apt_retained.returncode, 0, apt_retained.stderr)
            local_repo = apt_root / "var/lib/plebian-os/image-package"
            public = root / "public-0.2.4"
            later = root / "public-0.2.5"
            self._publish_suite(public, higher_deb, "0.2.4")
            self._publish_suite(later, higher_deb, "0.2.5")

            def use_sources(tree, suite):
                (apt_root / "etc/apt/sources.list").write_text(
                    f"deb [trusted=yes] file:{local_repo} ./\n"
                    f"deb [trusted=yes] file:{tree} {suite} main\n"
                )
                updated = self._apt(apt_root, ["apt-get", "update"])
                self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)

            def policy():
                result = self._apt(apt_root, ["apt-cache", "policy", minimal_package])
                self.assertEqual(result.returncode, 0, result.stderr)
                return result.stdout

            def queried_version():
                return subprocess.run(
                    ["dpkg-query", f"--root={apt_root}", "-W", "-f=${Version}",
                     minimal_package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout

            use_sources(public, "0.2.4")
            pinned = policy()
            self.assertIn("Candidate: " + lower_version, pinned)
            self.assertIn(lower_version + " 990", pinned)
            self.assertIn(higher_version + " 500", pinned)
            self.assertNotIn(higher_version + " 990", pinned)
            self.assertNotIn(" -1\n", pinned)
            upgrade = self._apt(apt_root, ["apt-get", "-s", "upgrade"])
            self.assertEqual(upgrade.returncode, 0, upgrade.stderr)
            self.assertIn(
                "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.",
                upgrade.stdout,
            )
            self.assertNotIn(higher_version, upgrade.stdout)
            reinstall = self._apt(
                apt_root, ["apt-get", "-s", "install", "--reinstall", "plebian-os-image-files"])
            self.assertEqual(reinstall.returncode, 0, reinstall.stderr)
            self.assertIn(
                "0 upgraded, 0 newly installed, 1 reinstalled, 0 to remove and 0 not upgraded.",
                reinstall.stdout,
            )
            self.assertIn(lower_version, reinstall.stdout)
            self.assertNotIn(higher_version, reinstall.stdout)
            self.assertNotIn("Plebian-OS:0.2.4", reinstall.stdout)
            self.assertEqual(queried_version(), lower_version)

            use_sources(later, "0.2.5")
            opened = policy()
            self.assertIn("Candidate: " + lower_version, opened)
            self.assertIn(lower_version + " 990", opened)
            self.assertIn(higher_version + " 500", opened)
            self.assertNotIn(higher_version + " 990", opened)
            later_upgrade = self._apt(apt_root, ["apt-get", "-s", "upgrade"])
            self.assertEqual(later_upgrade.returncode, 0, later_upgrade.stderr)
            self.assertIn(
                "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.",
                later_upgrade.stdout,
            )
            self.assertNotIn("Plebian-OS:0.2.5", later_upgrade.stdout)
            self.assertNotIn(higher_version, later_upgrade.stdout)
            # -s is a simulation. The installed package stays the lower image.
            self.assertEqual(queried_version(), lower_version)

            refused = subprocess.run(
                [str(BUILDER), "--version", "1", "--output", str(root / "no-epoch.deb"),
                 "--record", f"{root / 'minimal.profile'}:/etc/plebian-os/identity-profile"],
                check=False, capture_output=True, text=True,
                env={key: value for key, value in os.environ.items()
                     if key != "SOURCE_DATE_EPOCH"} | {"PATH": PATH},
            )
            self.assertNotEqual(refused.returncode, 0, refused.stderr)
            self.assertIn("SOURCE_DATE_EPOCH", refused.stderr)

    def _build_at_epoch(self, root, name, epoch, record, archive=None):
        output = root / name
        args = [
            "--version", "0.2.4~alpha3+ask8",
            "--output", str(output),
            "--record", f"{record}:/etc/plebian-os/identity-profile",
        ]
        if archive is not None:
            args += ["--untar", f"{archive}:/usr/lib/kilix/paradee:config.json"]
        completed = subprocess.run(
            [str(BUILDER), *args],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH, "SOURCE_DATE_EPOCH": epoch},
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)
        return output

    def test_archive_epoch_changes_the_version_and_staging_time_does_not(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            record = root / "profile"
            record.write_text("minimal\n")
            first = self._build_at_epoch(root, "epoch-0.deb", "1700000000", record)
            second = self._build_at_epoch(root, "epoch-1.deb", "1700000001", record)
            self.assertEqual(self._field(first, "Package"), self._profile_package("minimal"))
            self.assertEqual(self._field(second, "Package"), self._field(first, "Package"))
            self.assertNotEqual(self._field(first, "Version"), self._field(second, "Version"))
            self.assertNotEqual(
                hashlib.sha256(first.read_bytes()).hexdigest(),
                hashlib.sha256(second.read_bytes()).hexdigest(),
            )
            self.assertIn(
                "dpkg-deb --root-owner-group --uniform-compression "
                "--threads-max=2 -Zxz -z6",
                BUILDER.read_text(),
            )
            members = subprocess.run(
                ["ar", "t", str(first)],
                check=True, capture_output=True, text=True,
            ).stdout
            self.assertIn("control.tar.xz\n", members)
            self.assertIn("data.tar.xz\n", members)
            self.assertNotIn(".gz", members)

            def archive_at(path, mtime):
                body = b"{}\n"
                info = tarfile.TarInfo("config.json")
                info.size = len(body)
                info.mtime = mtime
                info.mode = 0o644
                with tarfile.open(path, "w") as tar:
                    tar.addfile(info, io.BytesIO(body))

            early_tar = root / "early.tar"
            late_tar = root / "late.tar"
            archive_at(early_tar, 1000000000)
            archive_at(late_tar, 1600000000)
            os.utime(record, (1000000000, 1000000000))
            early = self._build_at_epoch(
                root, "early.deb", "1700000000", record, early_tar)
            os.utime(record, (1690000000, 1690000000))
            late = self._build_at_epoch(
                root, "late.deb", "1700000000", record, late_tar)
            self.assertEqual(self._field(early, "Version"), self._field(late, "Version"))
            self.assertEqual(self._field(early, "Package"), self._field(late, "Package"))
            self.assertEqual(
                hashlib.sha256(early.read_bytes()).hexdigest(),
                hashlib.sha256(late.read_bytes()).hexdigest(),
            )
            self.assertNotEqual(self._field(early, "Version"), self._field(first, "Version"))

    def _install_image(self, root, deb):
        admin = root / "var/lib/dpkg"
        (admin / "updates").mkdir(parents=True)
        (admin / "info").mkdir()
        (admin / "status").write_text(PYTHON_STATUS)
        (admin / "available").write_text("")
        installed = subprocess.run(
            ["dpkg", f"--root={root}", "--force-not-root",
             "--force-script-chrootless", "--install", str(deb)],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        )
        self.assertEqual(installed.returncode, 0, installed.stderr)

    def _retain(self, root, disc, path=PATH):
        return subprocess.run(
            [str(ROOT / "build" / "retain-image-package"), str(disc)],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": path, "PLEBIAN_OS_IMAGE_ROOT": str(root)},
        )

    def test_retain_keeps_the_published_index_when_refresh_fails(self):
        script = (ROOT / "build" / "retain-image-package").read_text()
        self.assertNotIn("read_bytes", script)
        self.assertIn("handle.read(1024 * 1024)", script)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            deb = self._identity_deb(root, "minimal", "minimal.deb")
            installed = root / "installed"
            self._install_image(installed, deb)
            disc = root / "disc"
            pooled = disc / self._pool_relative(deb)
            pooled.parent.mkdir(parents=True)
            pooled.write_bytes(deb.read_bytes())
            state = installed / "var/lib/plebian-os/image-package"
            first = self._retain(installed, disc)
            self.assertEqual(first.returncode, 0, first.stderr)
            self.assertEqual(first.stdout, f"retain-image-package: kept {pooled.name}\n")
            published = state / pooled.name
            self.assertEqual(published.read_bytes(), deb.read_bytes())
            packages = (state / "Packages").read_bytes()
            self.assertIn(b"Filename: " + pooled.name.encode(), packages)
            self.assertIn(b"SHA256: ", packages)
            self.assertIn(b"Depends: python3\n", packages)
            published_inode = published.stat().st_ino
            leftover = state / "previous.deb"
            leftover.write_bytes(b"previous-deb\n")
            stale_index = state / "Packages.gz"
            stale_index.write_bytes(b"stale-index\n")

            fake = root / "fake-bin"
            fake.mkdir()
            (fake / "python3").write_text("#!/bin/sh\nexit 1\n")
            os.chmod(fake / "python3", 0o755)
            failed = self._retain(installed, disc, f"{fake}:{PATH}")
            self.assertNotEqual(failed.returncode, 0)
            self.assertEqual((state / "Packages").read_bytes(), packages)
            self.assertEqual(published.read_bytes(), deb.read_bytes())
            self.assertEqual(published.stat().st_ino, published_inode)
            self.assertEqual(leftover.read_bytes(), b"previous-deb\n")
            self.assertEqual(stale_index.read_bytes(), b"stale-index\n")
            self.assertFalse(any(state.glob(".stage.*")))
            self.assertFalse((state / ".incoming").exists())

            retried = self._retain(installed, disc)
            self.assertEqual(retried.returncode, 0, retried.stderr)
            self.assertEqual((state / "Packages").read_bytes(), packages)
            self.assertEqual(published.stat().st_ino, published_inode)
            self.assertFalse(leftover.exists())
            self.assertFalse(stale_index.exists())
            names = sorted(path.name for path in state.iterdir())
            self.assertEqual(names, [".lock", "Packages", pooled.name])

            published.write_bytes(published.read_bytes() + b"\n")
            refused = self._retain(installed, disc)
            self.assertNotEqual(refused.returncode, 0)
            self.assertIn("published deb differs", refused.stderr)
            self.assertEqual((state / "Packages").read_bytes(), packages)
            self.assertTrue(published.read_bytes().endswith(b"\n"))
            published.write_bytes(deb.read_bytes())

            first_run = self._retain(installed, disc)
            second_run = subprocess.Popen(
                [str(ROOT / "build" / "retain-image-package"), str(disc)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                env={**os.environ, "PATH": PATH, "PLEBIAN_OS_IMAGE_ROOT": str(installed)},
            )
            third_run = subprocess.Popen(
                [str(ROOT / "build" / "retain-image-package"), str(disc)],
                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                env={**os.environ, "PATH": PATH, "PLEBIAN_OS_IMAGE_ROOT": str(installed)},
            )
            self.assertEqual(first_run.returncode, 0, first_run.stderr)
            second_out, second_err = second_run.communicate()
            third_out, third_err = third_run.communicate()
            self.assertEqual(second_run.returncode, 0, second_err)
            self.assertEqual(third_run.returncode, 0, third_err)
            self.assertEqual(second_out, first_run.stdout)
            self.assertEqual(third_out, first_run.stdout)
            self.assertEqual((state / "Packages").read_bytes(), packages)
            self.assertEqual(published.read_bytes(), deb.read_bytes())
            self.assertFalse(any(state.glob(".stage.*")))

    def _set_selection(self, root, package, selection):
        completed = subprocess.run(
            ["dpkg", f"--root={root}", "--force-not-root", "--set-selections"],
            input=f"{package} {selection}\n",
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        )
        self.assertEqual(completed.returncode, 0, completed.stderr)

    def _selection(self, root, package):
        text = subprocess.run(
            ["dpkg", f"--root={root}", "--get-selections", package],
            check=True, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        ).stdout
        return [line.split() for line in text.splitlines()]

    def _status(self, root, package):
        return subprocess.run(
            ["dpkg-query", f"--root={root}", "-W", "-f=${Status}", package],
            check=True, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        ).stdout

    def _apt_change(self, installed, args):
        # Dir= does not pass --root to dpkg. These options keep the change
        # inside the private root and skip host apt hooks.
        (installed / "var/log/apt").mkdir(parents=True, exist_ok=True)
        conf = installed / "apt-local.conf"
        conf.write_text(
            "#clear DPkg::Pre-Invoke;\n"
            "#clear DPkg::Post-Invoke;\n"
            "#clear DPkg::Pre-Install-Pkgs;\n"
            "#clear APT::Update::Pre-Invoke;\n"
            "#clear APT::Update::Post-Invoke;\n"
            'DPkg::Options {"--root=%s"; "--force-not-root"; '
            '"--force-script-chrootless"; "--log=%s";};\n'
            % (installed, installed / "var/log/dpkg.log")
        )
        return subprocess.run(
            [
                "apt-get", "-c", str(conf),
                "-o", f"Dir={installed}",
                "-o", f"Dir::Etc::sourceparts={installed / 'var/empty'}",
                "-o", "Acquire::Languages=none",
                "-o", "APT::Color=false",
                "-o", "APT::Sandbox::User=root",
                *args,
            ],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH, "DEBIAN_FRONTEND": "noninteractive"},
        )

    def test_remove_keeps_the_source_conffile_and_reinstalls_offline(self):
        self._check_host_image_repository()
        script = (ROOT / "build" / "retain-image-package").read_text()
        self.assertNotIn("apt-mark", script)
        self.assertIn("printf '%s install\\n' \"$package\"", script)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            plain = self._identity_deb(root, "minimal", "plain.deb")
            revised = self._identity_deb(root, "minimal", "revised.deb", extra="revised\n")
            plain_version = self._field(plain, "Version")
            revised_version = self._field(revised, "Version")
            order = subprocess.run(
                ["dpkg", "--compare-versions", plain_version, "lt", revised_version],
                check=False,
            )
            if order.returncode == 0:
                lower, higher = plain, revised
                lower_version, higher_version = plain_version, revised_version
            else:
                lower, higher = revised, plain
                lower_version, higher_version = revised_version, plain_version
            package = self._field(lower, "Package")
            installed = root / "installed"
            self._install_image(installed, lower)
            disc = root / "disc"
            pooled = disc / self._pool_relative(lower)
            pooled.parent.mkdir(parents=True)
            pooled.write_bytes(lower.read_bytes())
            self._set_selection(installed, package, "hold")
            retained = self._retain(installed, disc)
            self.assertEqual(retained.returncode, 0, retained.stderr)
            self.assertEqual(self._selection(installed, package), [[package, "install"]])
            local_repo = installed / "var/lib/plebian-os/image-package"
            public = root / "public-0.2.4"
            self._publish_suite(public, higher, "0.2.4")
            (installed / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{local_repo} ./\n"
                f"deb [trusted=yes] file:{public} 0.2.4 main\n"
            )
            updated = self._apt(installed, ["apt-get", "update"])
            self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)
            policy = self._apt(installed, ["apt-cache", "policy", package])
            self.assertEqual(policy.returncode, 0, policy.stderr)
            self.assertIn("Candidate: " + lower_version, policy.stdout)
            self.assertIn(lower_version + " 990", policy.stdout)
            self.assertIn(higher_version + " 500", policy.stdout)
            self.assertNotIn(" -1\n", policy.stdout)

            source = installed / "etc/apt/sources.list.d/plebian-os-image-files.list"
            preference = installed / "etc/apt/preferences.d/plebian-os-image-files"
            identity = installed / "etc/plebian-os/identity-profile"
            source_bytes = source.read_bytes()
            preference_bytes = preference.read_bytes()
            identity_bytes = identity.read_bytes()
            self.assertEqual(
                source_bytes,
                b"deb [trusted=yes] file:/var/lib/plebian-os/image-package ./\n",
            )
            self.assertEqual(
                preference_bytes, image_pin(package, lower_version).encode())

            reinstall = self._apt_change(
                installed, ["-y", "install", "--reinstall", "plebian-os-image-files"])
            self.assertEqual(reinstall.returncode, 0, reinstall.stderr + reinstall.stdout)
            self.assertIn(
                "0 upgraded, 0 newly installed, 1 reinstalled, 0 to remove and 0 not upgraded.",
                reinstall.stdout,
            )
            self.assertIn("Get:1 file:", reinstall.stdout)
            self.assertIn(lower_version, reinstall.stdout)
            self.assertNotIn(higher_version, reinstall.stdout)
            self.assertEqual(self._status(installed, package), "install ok installed")

            # Apt 3.0.4 does not remove a package through its Provides name:
            # apt-get -y remove plebian-os-image-files reports 0 to remove.
            # The explicit remove is the installed package name.
            virtual = self._apt_change(
                installed, ["-y", "remove", "plebian-os-image-files"])
            self.assertEqual(virtual.returncode, 0, virtual.stderr + virtual.stdout)
            self.assertIn(
                "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.",
                virtual.stdout,
            )
            self.assertEqual(self._status(installed, package), "install ok installed")
            removed = self._apt_change(
                installed, ["-y", "remove", package])
            self.assertEqual(removed.returncode, 0, removed.stderr + removed.stdout)
            self.assertIn(
                "0 upgraded, 0 newly installed, 1 to remove and 0 not upgraded.",
                removed.stdout,
            )
            self.assertNotIn("Held packages were changed", removed.stdout)
            self.assertNotIn("Held packages were changed", removed.stderr)
            self.assertEqual(self._status(installed, package), "deinstall ok config-files")
            self.assertEqual(source.read_bytes(), source_bytes)
            self.assertEqual(preference.read_bytes(), preference_bytes)
            self.assertEqual(identity.read_bytes(), identity_bytes)
            self.assertFalse(
                (installed / "usr/libexec/plebian-os/retain-image-package").exists()
            )

            again = self._apt_change(
                installed, ["-y", "install", "plebian-os-image-files"])
            self.assertEqual(again.returncode, 0, again.stderr + again.stdout)
            self.assertIn(
                "0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.",
                again.stdout,
            )
            self.assertIn("Get:1 file:", again.stdout)
            self.assertIn(lower_version, again.stdout)
            self.assertNotIn(higher_version, again.stdout)
            self.assertEqual(self._status(installed, package), "install ok installed")
            self.assertEqual(self._selection(installed, package), [[package, "install"]])
            self.assertEqual(
                subprocess.run(
                    ["dpkg-query", f"--root={installed}", "-W", "-f=${Version}", package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout,
                lower_version,
            )

            self._set_selection(installed, package, "hold")
            held = self._apt_change(
                installed, ["-y", "remove", package])
            self.assertEqual(held.returncode, 100, held.stdout + held.stderr)
            self.assertIn("Held packages were changed", held.stderr + held.stdout)
            self.assertEqual(self._status(installed, package), "hold ok installed")

    def test_reinstall_leaves_a_deleted_conffile_removed(self):
        # offline-reinstall-q8QPyd: the retained archive reinstalled the same
        # version after the disc was gone, and dpkg left identity-profile
        # deleted. Ordinary reinstall restores a removed regular file.
        self._check_host_image_repository()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            deb = self._identity_deb(root, "minimal", "minimal.deb")
            package = self._field(deb, "Package")
            version = self._field(deb, "Version")
            self.assertEqual(self._field(deb, "Depends"), "python3")
            installed = root / "installed"
            self._install_image(installed, deb)
            identity = installed / "etc/plebian-os/identity-profile"
            helper = installed / "usr/libexec/plebian-os/retain-image-package"
            self.assertEqual(identity.read_bytes(), b"minimal\n")
            helper_bytes = helper.read_bytes()
            disc = root / "disc"
            pooled = disc / self._pool_relative(deb)
            pooled.parent.mkdir(parents=True)
            pooled.write_bytes(deb.read_bytes())
            retained = self._retain(installed, disc)
            self.assertEqual(retained.returncode, 0, retained.stderr)
            local_repo = installed / "var/lib/plebian-os/image-package"
            self.assertIn(b"Depends: python3\n", (local_repo / "Packages").read_bytes())
            (installed / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{local_repo} ./\n"
            )
            updated = self._apt(installed, ["apt-get", "update"])
            self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)
            identity.unlink()
            reinstall = self._apt_change(
                installed, ["-y", "install", "--reinstall", package])
            self.assertEqual(reinstall.returncode, 0, reinstall.stderr + reinstall.stdout)
            self.assertIn("1 reinstalled", reinstall.stdout)
            self.assertIn("Get:1 file:", reinstall.stdout)
            self.assertIn(local_repo.name, reinstall.stdout)
            self.assertFalse(identity.exists())
            self.assertEqual(
                subprocess.run(
                    ["dpkg-query", f"--root={installed}", "-W", "-f=${Version}", package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout,
                version,
            )
            helper.unlink()
            restored = self._apt_change(
                installed, ["-y", "install", "--reinstall", package])
            self.assertEqual(restored.returncode, 0, restored.stderr + restored.stdout)
            self.assertEqual(helper.read_bytes(), helper_bytes)
            self.assertFalse(identity.exists())

    def test_flock_comes_from_an_essential_package(self):
        builder = BUILDER.read_text()
        depends_at = builder.index("printf 'depends %s\\n' \"$dependencies\"")
        digest_at = builder.index('digest="$(sha256sum -- "$manifest"')
        self.assertLess(depends_at, digest_at)
        self.assertIn("\ndependencies=python3\n", builder)
        flock = subprocess.run(
            ["sh", "-c", "command -v flock"],
            check=True, capture_output=True, text=True,
        ).stdout.strip()
        owner = subprocess.run(
            ["dpkg-query", "-S", flock],
            check=True, capture_output=True, text=True,
        ).stdout.split(":", 1)[0]
        essential = subprocess.run(
            ["dpkg-query", "-W", "-f=${Essential}", owner],
            check=True, capture_output=True, text=True,
        ).stdout
        self.assertEqual(essential, "yes", owner)
        python_essential = subprocess.run(
            ["dpkg-query", "-W", "-f=${Essential}", "python3"],
            check=True, capture_output=True, text=True,
        ).stdout
        self.assertEqual(python_essential, "no")

    def test_recorded_version_is_preferred_over_the_alternate_profile(self):
        # Two flat archives, as in the verified preference check. The recorded
        # deb's own preference pins its version at 990. The other version of
        # that package, and the other profile, stay at 500. Nothing is held.
        self._check_host_image_repository()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            recorded = self._identity_deb(root, "minimal", "recorded.deb")
            other = self._identity_deb(root, "minimal", "other.deb", extra="other\n")
            alternate = self._identity_deb(root, "workstation", "alternate.deb")
            recorded_version = self._field(recorded, "Version")
            other_version = self._field(other, "Version")
            alternate_version = self._field(alternate, "Version")
            recorded_package = self._field(recorded, "Package")
            alternate_package = self._field(alternate, "Package")
            self.assertEqual(self._field(other, "Package"), recorded_package)
            self.assertNotEqual(alternate_package, recorded_package)
            self.assertNotEqual(recorded_version, other_version)
            self.assertNotEqual(recorded_version, alternate_version)
            pin = image_pin(recorded_package, recorded_version)
            self.assertEqual(
                self._data_file(recorded, "etc/apt/preferences.d/plebian-os-image-files"),
                pin,
            )

            installed = root / "installed"
            self._install_image(installed, other)
            self.assertEqual(
                self._selection(installed, recorded_package),
                [[recorded_package, "install"]],
            )
            self.assertNotIn(
                [recorded_package, "hold"],
                self._selection(installed, recorded_package),
            )
            preference = installed / "etc/apt/preferences.d/plebian-os-image-files"
            preference.write_text(pin)
            self.assertEqual(preference.read_text(), pin)

            recorded_repo = root / "recorded"
            alternate_repo = root / "alternate"
            self._publish_flat(recorded_repo, [recorded])
            self._publish_flat(alternate_repo, [other, alternate])
            (installed / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{recorded_repo} ./\n"
                f"deb [trusted=yes] file:{alternate_repo} ./\n"
            )
            updated = self._apt(installed, ["apt-get", "update"])
            self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)

            recorded_policy = self._apt(
                installed, ["apt-cache", "policy", recorded_package])
            self.assertEqual(recorded_policy.returncode, 0, recorded_policy.stderr)
            # Priority 990 selects the recorded build after removal. While a
            # newer build is installed, APT will not automatically downgrade.
            newer_installed = subprocess.run(
                ["dpkg", "--compare-versions", other_version, "gt", recorded_version],
            ).returncode == 0
            expected_candidate = other_version if newer_installed else recorded_version
            self.assertIn("Candidate: " + expected_candidate, recorded_policy.stdout)
            self.assertIn(recorded_version + " 990", recorded_policy.stdout)
            self.assertIn(other_version + " 500", recorded_policy.stdout)
            self.assertNotIn(other_version + " 990", recorded_policy.stdout)
            alternate_policy = self._apt(
                installed, ["apt-cache", "policy", alternate_package])
            self.assertEqual(alternate_policy.returncode, 0, alternate_policy.stderr)
            self.assertIn(alternate_version + " 500", alternate_policy.stdout)
            self.assertNotIn(alternate_version + " 990", alternate_policy.stdout)
            self.assertNotIn(" -1\n", recorded_policy.stdout + alternate_policy.stdout)
            self.assertEqual(
                subprocess.run(
                    ["dpkg-query", f"--root={installed}", "-W", "-f=${Version}",
                     recorded_package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout,
                other_version,
            )

            removed = self._apt_change(
                installed, ["-y", "remove", recorded_package])
            self.assertEqual(removed.returncode, 0, removed.stderr + removed.stdout)
            self.assertIn(
                "0 upgraded, 0 newly installed, 1 to remove and 0 not upgraded.",
                removed.stdout,
            )
            self.assertIn(recorded_package, removed.stdout)
            self.assertNotIn("Held packages were changed", removed.stdout + removed.stderr)
            self.assertEqual(
                self._status(installed, recorded_package), "deinstall ok config-files")
            self.assertEqual(preference.read_text(), pin)
            self.assertEqual(
                (installed / "etc/plebian-os/identity-profile").read_bytes(),
                b"minimal\n",
            )

            # Apt 3.0.4 does not choose among Provides. A second profile in
            # the cache makes the virtual name have no candidate. The version
            # pin selects the recorded payload of the real package name.
            virtual = self._apt_change(
                installed, ["-y", "install", "plebian-os-image-files"])
            self.assertEqual(virtual.returncode, 100, virtual.stderr + virtual.stdout)
            self.assertIn("has no installation candidate", virtual.stderr + virtual.stdout)
            self.assertEqual(
                self._status(installed, recorded_package), "deinstall ok config-files")

            again = self._apt_change(
                installed, ["-y", "install", recorded_package])
            self.assertEqual(again.returncode, 0, again.stderr + again.stdout)
            self.assertIn(
                "0 upgraded, 1 newly installed, 0 to remove and 0 not upgraded.",
                again.stdout,
            )
            self.assertIn("Get:1 file:", again.stdout)
            self.assertIn(recorded_repo.name, again.stdout)
            self.assertNotIn(alternate_version, again.stdout)
            self.assertEqual(self._status(installed, recorded_package), "install ok installed")
            self.assertEqual(
                subprocess.run(
                    ["dpkg-query", f"--root={installed}", "-W", "-f=${Version}",
                     recorded_package],
                    check=True, capture_output=True, text=True,
                    env={**os.environ, "PATH": PATH},
                ).stdout,
                recorded_version,
            )
            self.assertEqual(
                (installed / "etc/plebian-os/identity-profile").read_bytes(),
                b"minimal\n",
            )
            self.assertEqual(preference.read_bytes(), pin.encode())
            self.assertEqual(
                self._selection(installed, recorded_package),
                [[recorded_package, "install"]],
            )
            absent = subprocess.run(
                ["dpkg-query", f"--root={installed}", "-W", alternate_package],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertNotEqual(absent.returncode, 0, absent.stdout)
            self.assertNotIn("install ok installed", absent.stdout)
            verify = subprocess.run(
                ["dpkg", f"--root={installed}",
                 f"--admindir={installed / 'var/lib/dpkg'}",
                 "--verify", "--verify-format=rpm", recorded_package],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(verify.returncode, 0, verify.stderr)
            self.assertEqual(verify.stdout, "")

    def _changelog_version(self):
        completed = subprocess.run(
            ["dpkg-parsechangelog", "-l", str(ROOT / "debian" / "changelog"),
             "-S", "Version"],
            check=True, capture_output=True, text=True,
        )
        version = completed.stdout.strip()
        self.assertNotIn("+image.", version)
        return version

    def _accepted_profiles(self, path):
        found = re.findall(
            r"^\s+([A-Za-z0-9._-]+(?:\|[A-Za-z0-9._-]+)+)\)",
            path.read_text(),
            flags=re.MULTILINE,
        )
        arms = [set(arm.split("|")) for arm in found if "interactive-v1" in arm]
        self.assertEqual(len(arms), 1, path)
        return arms[0]

    def _control_dependency_names(self):
        text = (ROOT / "debian" / "control").read_text()
        ours = set(re.findall(r"^Package: (\S+)$", text, flags=re.MULTILINE))
        names = set()
        for field in re.findall(
            r"^Depends:((?:.*\n(?:[ \t].*\n)*))", text, flags=re.MULTILINE
        ):
            for item in field.replace("\n", " ").split(","):
                item = item.strip()
                if not item or item.startswith("${"):
                    continue
                self.assertNotIn("|", item)
                name = re.sub(r"\s*\(.*\)$", "", item).split(":")[0]
                if name not in ours:
                    names.add(name)
        return ours, names

    def _lock_names(self, path):
        names = set()
        asked = None
        for line in path.read_text().splitlines():
            if line.startswith("# for:"):
                asked = set(line.split()[2:])
            elif line and not line.startswith("#"):
                names.add(line.split(" ", 1)[0].split("_", 1)[0])
        return names, asked

    def _status_rows(self, root):
        result = subprocess.run(
            ["dpkg-query", f"--root={root}", "-W",
             "-f=${Package}\t${db:Status-Status}\n", "plebian-os-image-files*"],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        )
        rows = {}
        for line in result.stdout.splitlines():
            name, status = line.split("\t", 1)
            rows[name] = status
        return rows

    def _legacy_unsuffixed(self, root):
        tree = root / "legacy-root"
        debian = tree / "DEBIAN"
        debian.mkdir(parents=True)
        version = "0.2.4~alpha3+ask8+image." + ("ab" * 32)
        files = {
            "etc/plebian-os/identity-profile": b"legacy-profile\n",
            "etc/apt/preferences.d/plebian-os-image-files": (
                "Package: plebian-os-image-files\n"
                f"Pin: version {version}\n"
                "Pin-Priority: 990\n"
            ).encode(),
            "etc/apt/sources.list.d/plebian-os-image-files.list": (
                b"deb [trusted=yes] file:/var/lib/plebian-os/image-package ./\n"
            ),
            "usr/libexec/plebian-os/retain-image-package": b"#!/bin/sh\nexit 9\n",
            "var/lib/plebian-os/payloads/shared.bin": b"old-bytes\n",
            "var/lib/plebian-os/payloads/legacy-only.bin": b"legacy-only\n",
        }
        conffiles = []
        md5_lines = []
        for rel, body in files.items():
            path = tree / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(body)
            mode = 0o755 if rel.endswith("retain-image-package") else 0o644
            path.chmod(mode)
            if rel.startswith("etc/"):
                conffiles.append("/" + rel)
            md5_lines.append(f"{hashlib.md5(body).hexdigest()}  {rel}")
        (debian / "control").write_text(
            "Package: plebian-os-image-files\n"
            f"Version: {version}\n"
            "Architecture: amd64\n"
            "Maintainer: itsmygithubacct <itsmygithubacct@users.noreply.github.com>\n"
            "Depends: python3\n"
            "Section: misc\n"
            "Priority: optional\n"
            "Description: legacy unsuffixed image package\n"
            " Installed by an older image.\n"
        )
        (debian / "conffiles").write_text("".join(path + "\n" for path in sorted(conffiles)))
        (debian / "md5sums").write_text("".join(line + "\n" for line in sorted(md5_lines)))
        debian.chmod(0o755)
        output = root / "legacy.deb"
        built = subprocess.run(
            ["dpkg-deb", "--root-owner-group", "--build", str(tree), str(output)],
            check=False, capture_output=True, text=True,
        )
        self.assertEqual(built.returncode, 0, built.stderr)
        return output

    def _owners(self, root, path):
        result = subprocess.run(
            ["dpkg-query", f"--root={root}", "-S", path],
            check=False, capture_output=True, text=True,
            env={**os.environ, "PATH": PATH},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def test_unsuffixed_package_upgrades_to_the_disc_profile_name(self):
        # Requirement 5: install, remove, and reinstall name the real package.
        # The virtual name is not a chooser when two profiles share an index,
        # and it is not an upgrade from the older unsuffixed package.
        preseed = PRESEED.read_text().replace("\\\n", "\n")
        named = re.search(
            r"image_profile_hash=.*\n(?:.*\n)*?\s*image_pkg="
            r"\"plebian-os-image-files\+\$image_profile_hash\";",
            preseed,
        )
        self.assertIsNotNone(named)
        self.assertIn("/cdrom/plebian-os/identity-profile", named.group(0))
        self.assertIn(
            '[ "$image_profile_hash" = "$target_profile_hash" ]', named.group(0))
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            profiles = {}
            built = {}
            for profile, payload in (
                ("interactive-v1", b"new-bytes\n"),
                ("automated-v1", b"other-bytes\n"),
            ):
                source = root / f"{profile}.profile"
                source.write_text(profile + "\n")
                extra = root / f"{profile}.bin"
                extra.write_bytes(payload)
                output = root / f"{profile}.deb"
                completed = run([
                    "--version", self._changelog_version(),
                    "--output", str(output),
                    "--record", f"{source}:/etc/plebian-os/identity-profile",
                    "--file", f"{extra}:/var/lib/plebian-os/payloads/shared.bin",
                ])
                self.assertEqual(completed.returncode, 0, completed.stderr)
                profiles[profile] = source
                built[profile] = output
            formula = named.group(0).replace(
                "/cdrom/plebian-os/identity-profile",
                str(profiles["interactive-v1"]),
            ).replace(
                "/target/etc/plebian-os/identity-profile",
                str(profiles["interactive-v1"]),
            )
            selected = subprocess.run(
                ["/bin/sh", "-eu", "-c", formula + "\nprintf '%s\\n' \"$image_pkg\"\n"],
                check=False, capture_output=True, text=True,
            )
            self.assertEqual(selected.returncode, 0, selected.stderr)
            package = selected.stdout.strip()
            self.assertEqual(package, self._field(built["interactive-v1"], "Package"))
            self.assertEqual(package, self._profile_package("interactive-v1"))
            other = self._field(built["automated-v1"], "Package")
            self.assertNotEqual(package, other)
            for deb in built.values():
                self.assertEqual(
                    self._field(deb, "Breaks"), "plebian-os-image-files (>= 0)")
                self.assertEqual(
                    self._field(deb, "Replaces"), "plebian-os-image-files (>= 0)")

            legacy = self._legacy_unsuffixed(root)
            installed = root / "installed"
            self._install_image(installed, legacy)
            self.assertEqual(
                (installed / "etc/plebian-os/identity-profile").read_bytes(),
                b"legacy-profile\n",
            )
            self.assertEqual(
                (installed / "var/lib/plebian-os/payloads/shared.bin").read_bytes(),
                b"old-bytes\n",
            )
            archive = root / "both"
            self._publish_flat(archive, list(built.values()))
            (installed / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{archive} ./\n"
            )
            updated = self._apt(installed, ["apt-get", "update"])
            self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)
            virtual = self._apt(
                installed, ["apt-get", "-s", "install", "plebian-os-image-files"])
            self.assertNotIn(package, virtual.stdout)
            self.assertEqual(
                self._status(installed, "plebian-os-image-files"),
                "install ok installed",
            )

            upgrade = self._apt_change(installed, ["-y", "install", package])
            self.assertEqual(upgrade.returncode, 0, upgrade.stderr + upgrade.stdout)
            self.assertIn(package, upgrade.stdout)
            self.assertIn("1 newly installed", upgrade.stdout)
            self.assertIn("1 to remove", upgrade.stdout)
            rows = self._status_rows(installed)
            self.assertEqual(rows.get(package), "installed")
            self.assertNotEqual(rows.get("plebian-os-image-files"), "installed")
            self.assertNotIn(other, rows)
            self.assertEqual(
                (installed / "etc/plebian-os/identity-profile").read_bytes(),
                b"interactive-v1\n",
            )
            self.assertEqual(
                (installed / "var/lib/plebian-os/payloads/shared.bin").read_bytes(),
                b"new-bytes\n",
            )
            self.assertFalse(
                (installed / "var/lib/plebian-os/payloads/legacy-only.bin").exists()
            )
            retained_script = (
                installed / "usr/libexec/plebian-os/retain-image-package"
            )
            self.assertIn("db:Status-Status", retained_script.read_text())
            self.assertNotEqual(retained_script.read_text(), "#!/bin/sh\nexit 9\n")
            preference = (
                installed / "etc/apt/preferences.d/plebian-os-image-files"
            ).read_text()
            self.assertEqual(
                preference,
                image_pin(package, self._field(built["interactive-v1"], "Version")),
            )
            for path in (
                "/etc/plebian-os/identity-profile",
                "/var/lib/plebian-os/payloads/shared.bin",
                "/etc/apt/preferences.d/plebian-os-image-files",
                "/etc/apt/sources.list.d/plebian-os-image-files.list",
                "/usr/libexec/plebian-os/retain-image-package",
            ):
                owned = self._owners(installed, path)
                self.assertIn(package + ":", owned)
                self.assertNotIn(
                    "plebian-os-image-files:", owned.replace(package, "TAKEN"))
            self.assertEqual(
                self._selection(installed, package), [[package, "install"]])

            disc = root / "disc"
            for deb in built.values():
                dest = disc / self._pool_relative(deb)
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(deb.read_bytes())
            retained = self._retain(installed, disc)
            self.assertEqual(retained.returncode, 0, retained.stderr)
            state = installed / "var/lib/plebian-os/image-package"
            kept = list(state.glob("*.deb"))
            self.assertEqual([path.name for path in kept], [
                self._pool_relative(built["interactive-v1"]).name,
            ])
            packages_index = (state / "Packages").read_text()
            self.assertIn("Package: " + package, packages_index)
            self.assertIn("Breaks: plebian-os-image-files (>= 0)\n", packages_index)
            self.assertIn("Replaces: plebian-os-image-files (>= 0)\n", packages_index)
            self.assertNotIn("Package: " + other, packages_index)
            self.assertNotIn("Package: plebian-os-image-files\n", packages_index)

            reinstall = self._apt_change(
                installed, ["-y", "install", "--reinstall", package])
            self.assertEqual(reinstall.returncode, 0, reinstall.stderr + reinstall.stdout)
            self.assertIn(
                "0 upgraded, 0 newly installed, 1 reinstalled, 0 to remove and 0 not upgraded.",
                reinstall.stdout,
            )
            self.assertIn(package, reinstall.stdout)
            self.assertEqual(
                (installed / "var/lib/plebian-os/payloads/shared.bin").read_bytes(),
                b"new-bytes\n",
            )
            self.assertEqual(self._status(installed, package), "install ok installed")

            copied = root / "other-profile"
            subprocess.run(["cp", "-a", str(installed), str(copied)], check=True)
            (copied / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{archive} ./\n"
            )
            hostile = self._apt_change(copied, ["-y", "install", other])
            self.assertNotEqual(hostile.returncode, 0, hostile.stdout)
            self.assertIn("overwrite", hostile.stderr + hostile.stdout)
            self.assertEqual(
                (copied / "etc/plebian-os/identity-profile").read_bytes(),
                b"interactive-v1\n",
            )
            self.assertEqual(
                (copied / "var/lib/plebian-os/payloads/shared.bin").read_bytes(),
                b"new-bytes\n",
            )
            self.assertNotEqual(self._status_rows(copied).get(other), "installed")

            removed = self._apt_change(installed, ["-y", "remove", package])
            self.assertEqual(removed.returncode, 0, removed.stderr + removed.stdout)
            self.assertIn(
                "0 upgraded, 0 newly installed, 1 to remove and 0 not upgraded.",
                removed.stdout,
            )
            self.assertNotIn("Held packages were changed", removed.stdout + removed.stderr)
            self.assertEqual(
                self._status(installed, package), "deinstall ok config-files")
            self.assertFalse(retained_script.exists())

    def test_shipped_profiles_are_selected_and_requested_names_are_available(self):
        # Profile strings come from the remaster, not from the fixture names
        # used above. Provision and update accept that same set and no other.
        assigned = set(re.findall(
            r"(?m)^[ \t]*PLEBIAN_OS_IDENTITY_PROFILE=([A-Za-z0-9][A-Za-z0-9._-]*)$",
            REMASTER.read_text(),
        ))
        self.assertEqual(assigned, {"interactive-v1", "automated-v1"})
        self.assertEqual(
            self._accepted_profiles(ROOT / "provision" / "plebian-os-provision.sh"),
            assigned,
        )
        self.assertEqual(
            self._accepted_profiles(ROOT / "provision" / "plebian-os-update.sh"),
            assigned,
        )

        base = self._changelog_version()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            built = {}
            for profile in sorted(assigned):
                source = root / f"{profile}.profile"
                source.write_text(profile + "\n")
                output = root / f"{profile}.deb"
                completed = run([
                    "--version", base,
                    "--output", str(output),
                    "--record", f"{source}:/etc/plebian-os/identity-profile",
                ])
                self.assertEqual(completed.returncode, 0, completed.stderr)
                built[profile] = output
            packages = {profile: self._field(deb, "Package") for profile, deb in built.items()}
            versions = {profile: self._field(deb, "Version") for profile, deb in built.items()}
            self.assertEqual(len(set(packages.values())), len(assigned))
            self.assertEqual(len(set(versions.values())), len(assigned))
            archive = root / "archive"
            for profile, deb in built.items():
                self.assertEqual(self._field(deb, "Provides"), "plebian-os-image-files")
                self.assertTrue(versions[profile].startswith(base + "+image."))
                self.assertEqual(len(versions[profile].split("+image.", 1)[1]), 64)
                self.assertEqual(packages[profile], self._profile_package(profile))
                dest = archive / self._pool_relative(deb)
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(deb.read_bytes())
            scanned = subprocess.run(
                ["dpkg-scanpackages", "pool", "/dev/null"],
                check=False, capture_output=True, text=True, cwd=archive,
            )
            self.assertEqual(scanned.returncode, 0, scanned.stderr)
            self.assertNotIn("is repeat", scanned.stderr)
            self.assertIn("Wrote 2 entries", scanned.stderr)
            for profile in assigned:
                self.assertIn("Package: " + packages[profile], scanned.stdout)
                self.assertIn("Version: " + versions[profile], scanned.stdout)
                self.assertIn("Provides: plebian-os-image-files", scanned.stdout)

            # One profile on the disc: the name preseed installs has a candidate.
            single = root / "single"
            self._publish_flat(single, [built["interactive-v1"]])
            chooser = root / "chooser"
            self._install_image(chooser, built["interactive-v1"])
            # The installed preference pins this version. Replace the sources
            # with the single-profile archive and ask apt for the virtual name.
            (chooser / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{single} ./\n"
            )
            updated = self._apt(chooser, ["apt-get", "update"])
            self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)
            # apt-cache policy of the Provides name stays "Candidate: (none)".
            # The solver still selects that one provider for install.
            policy = self._apt(chooser, ["apt-cache", "policy", packages["interactive-v1"]])
            self.assertEqual(policy.returncode, 0, policy.stderr)
            self.assertIn("Candidate: " + versions["interactive-v1"], policy.stdout)
            self.assertIn(versions["interactive-v1"] + " 990", policy.stdout)
            reinstall = self._apt(
                chooser, ["apt-get", "-s", "install", "--reinstall",
                          "plebian-os-image-files"])
            self.assertEqual(reinstall.returncode, 0, reinstall.stderr + reinstall.stdout)
            self.assertIn("1 reinstalled", reinstall.stdout)
            self.assertIn(packages["interactive-v1"], reinstall.stdout)
            self.assertIn(versions["interactive-v1"], reinstall.stdout)

            # Both profiles published, and the image package not installed:
            # apt 3.0.4 will not choose between two Provides. Each real name
            # still has one candidate. After interactive-v1 is installed, its
            # preference keeps that version at 990 and the other profile at 500.
            both = root / "both"
            self._publish_flat(both, list(built.values()))
            empty = root / "empty"
            self._install_image(empty, built["interactive-v1"])
            removed = subprocess.run(
                ["dpkg", f"--root={empty}", "--force-not-root",
                 "--force-script-chrootless", "--remove",
                 packages["interactive-v1"]],
                check=False, capture_output=True, text=True,
                env={**os.environ, "PATH": PATH},
            )
            self.assertEqual(removed.returncode, 0, removed.stderr)
            (empty / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{both} ./\n"
            )
            opened = self._apt(empty, ["apt-get", "update"])
            self.assertEqual(opened.returncode, 0, opened.stderr + opened.stdout)
            virtual = self._apt(
                empty, ["apt-get", "-s", "install", "plebian-os-image-files"])
            self.assertNotEqual(virtual.returncode, 0, virtual.stdout)
            self.assertIn(
                "has no installation candidate", virtual.stderr + virtual.stdout)
            for profile in assigned:
                named = self._apt(
                    empty, ["apt-get", "-s", "install", packages[profile]])
                self.assertEqual(named.returncode, 0, named.stderr + named.stdout)
                self.assertIn(packages[profile], named.stdout)
                self.assertIn(versions[profile], named.stdout)
            (chooser / "etc/apt/sources.list").write_text(
                f"deb [trusted=yes] file:{both} ./\n"
            )
            updated = self._apt(chooser, ["apt-get", "update"])
            self.assertEqual(updated.returncode, 0, updated.stderr + updated.stdout)
            for profile in assigned:
                selected = self._apt(
                    chooser, ["apt-cache", "policy", packages[profile]])
                self.assertEqual(selected.returncode, 0, selected.stderr)
                self.assertIn("Candidate: " + versions[profile], selected.stdout)
                priority = "990" if profile == "interactive-v1" else "500"
                self.assertIn(versions[profile] + " " + priority, selected.stdout)
            upgrade = self._apt(chooser, ["apt-get", "-s", "upgrade"])
            self.assertEqual(upgrade.returncode, 0, upgrade.stderr)
            self.assertIn(
                "0 upgraded, 0 newly installed, 0 to remove and 0 not upgraded.",
                upgrade.stdout,
            )

        ours, dependencies = self._control_dependency_names()
        debian_names, asked = self._lock_names(ROOT / "build" / "disc-apt-closure.lock")
        project_names, project_asked = self._lock_names(
            ROOT / "build" / "disc-project-debs.lock")
        self.assertIsNone(project_asked)
        self.assertLessEqual(dependencies - project_names, debian_names)
        self.assertLessEqual(dependencies & project_names, project_names)
        self.assertEqual(asked, dependencies - project_names)
        self.assertIn("fprintd", asked)
        self.assertIn("fprintd", debian_names)
        self.assertNotIn("libpam-fprintd", debian_names)
        late = re.search(
            r"in-target apt-get install -y --no-install-recommends "
            r"-o Dir::Etc::sourcelist=/etc/apt/sources\.list\.d/plebian-os-installer\.list "
            r"-o Dir::Etc::sourceparts=/var/empty ([^;|\\]+) \|\| exit 1;",
            PRESEED.read_text(),
        )
        self.assertIsNotNone(late)
        installed = late.group(1).split()
        declared = re.findall(
            r"^Package: (\S+)$",
            (ROOT / "debian" / "control").read_text(),
            flags=re.MULTILINE,
        )
        self.assertEqual(installed, [*declared, "$image_pkg"])
        install_lines = [
            line for line in PRESEED.read_text().splitlines()
            if "apt-get install -y --no-install-recommends" in line
        ]
        self.assertEqual(len(install_lines), 2)
        for line in install_lines:
            self.assertIn("$image_pkg || exit 1;", line)
            self.assertNotIn("plebian-os-image-files ||", line)
        self.assertTrue(set(declared) <= ours)
        preseed_text = PRESEED.read_text().replace("\\\n", " ")
        pkgsel = re.search(
            r"^d-i pkgsel/include string (.+)$", preseed_text, flags=re.MULTILINE)
        self.assertIsNotNone(pkgsel)
        preseed_names = {token.partition("=")[0] for token in pkgsel.group(1).split()}
        deps_text = (ROOT / "provision" / "install-deps.sh").read_text()
        block = re.search(
            r"^DEP_GROUPS=\(\n(.*?)^\)$", deps_text, flags=re.MULTILINE | re.DOTALL)
        self.assertIsNotNone(block)
        checkout_names = set()
        for _label, packages in re.findall(
            r'^[ \t]*"([^"|]+)\|([^"]+)"', block.group(1), flags=re.MULTILINE
        ):
            checkout_names.update(token.partition("=")[0] for token in packages.split())
        self.assertLessEqual(preseed_names, checkout_names)
        self.assertIn("fprintd", preseed_names)
        self.assertNotIn("libpam-fprintd", preseed_names)
        # debhelper is the package build chroot, not an image package.
        self.assertIn("debhelper", (ROOT / "build" / "build-debs.sh").read_text())

    def test_remaster_builds_the_image_package_before_the_disc_repository(self):
        remaster = REMASTER.read_text()
        preseed = PRESEED.read_text()
        build = remaster.index(
            'env -u SOURCE_DATE_EPOCH "$HERE/build/build-debs.sh" "$pkg_debs"'
        )
        package = remaster.index('"$HERE/build/package-owned-image.sh"')
        fetch = remaster.index('"$HERE/build/fetch-disc-closure.sh" "$pkg_debs"')
        sign = remaster.index('"$HERE/build/write-disc-apt.sh" "$pkg_debs"')
        self.assertIn(
            'image_version="$(dpkg-parsechangelog -l "$HERE/debian/changelog" -S Version)"',
            remaster,
        )
        self.assertIn('--version "$image_version"', remaster)
        self.assertLess(build, package)
        self.assertLess(package, fetch)
        self.assertLess(fetch, sign)
        for argument in (
            '--record "$EXTRACT/plebian-os/build-info.env:/etc/plebian-os/build-info.env"',
            '--record "$EXTRACT/plebian-os/identity-profile:/etc/plebian-os/identity-profile"',
            '--record "$EXTRACT/plebian-os/firstboot.env:/etc/default/plebian-os"',
            '--payload "$EXTRACT/plebian-os/default-models.tar.xz:default-models.tar.xz"',
            '--payload "$EXTRACT/plebian-os/paradee-8m-v1.2.tar:paradee-8m-v1.2.tar"',
            '--payload-if "$EXTRACT/plebian-os/zell-0.1.1-x86_64.tar.xz:zell-0.1.1-x86_64.tar.xz"',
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
        renamed = remaster.index('mv -- "$image_deb" "$image_final"')
        self.assertLess(invoke, renamed)
        self.assertLess(renamed, fetch)
        self.assertIn('image_payload_package="$(dpkg-deb -f "$image_deb" Package)"', remaster)
        self.assertIn('image_payload_version="$(dpkg-deb -f "$image_deb" Version)"', remaster)
        self.assertIn(
            'image_final="$pkg_debs/${image_payload_package}_'
            '${image_payload_version}_${image_payload_arch}.deb"',
            remaster,
        )
        self.assertIn("plebian-os-image-files", preseed)
        retain_at = preseed.index(
            "in-target /usr/libexec/plebian-os/retain-image-package "
            "/mnt/cdrom/plebian-os/apt"
        )
        index_update = (
            "in-target apt-get update "
            "-o Dir::Etc::sourcelist=/etc/apt/sources.list.d/plebian-os-image-files.list "
            "-o Dir::Etc::sourceparts=/var/empty -o APT::Get::List-Cleanup=false"
        )
        self.assertLess(retain_at, preseed.index(index_update))
        self.assertLess(
            preseed.index(index_update),
            preseed.index(
                "rm -f /target/etc/apt/sources.list.d/plebian-os-installer.list"
            ),
        )
        self.assertIn(
            "cp /cdrom/plebian-os/paradee-8m-v1.2.tar "
            "/target/var/lib/plebian-os/payloads/paradee-8m-v1.2.tar",
            preseed,
        )
        self.assertIn(
            "cp /cdrom/plebian-os/identity-profile "
            "/target/etc/plebian-os/identity-profile || exit 1",
            preseed,
        )


if __name__ == "__main__":
    unittest.main()
