"""The installer installs the OS packages and desktop task from the signed disc.

These checks are literals: the package names, the copied destinations, the
removal of the disc source, and the temporary directory that holds the
signing key.
"""
import hashlib
import itertools
import os
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest
from email.parser import Parser
from pathlib import Path

import test_debian_packaging


ROOT = Path(__file__).resolve().parents[1]
PRESEED = ROOT / "preseed" / "preseed.cfg"
REMASTER = ROOT / "build" / "remaster-iso.sh"
SIGN = ROOT / "build" / "write-disc-apt.sh"
BUILD = ROOT / "build" / "build-debs.sh"
DISC_ONLY = (
    "-o Dir::Etc::sourcelist=/etc/apt/sources.list.d/plebian-os-installer.list "
    "-o Dir::Etc::sourceparts=/var/empty"
)
INSTALL = "in-target apt-get install -y --no-install-recommends " + DISC_ONLY
LOCK = ROOT / "build" / "disc-apt-closure.lock"
PROJECT_LOCK = ROOT / "build" / "disc-project-debs.lock"
PROJECT_POOL = "https://itsmygithubacct.github.io/plebian-apt/pool/main/"
FETCH = ROOT / "build" / "fetch-disc-closure.sh"
REMOVE = (
    "rm -f /target/etc/apt/sources.list.d/plebian-os-installer.list "
    "/target/etc/apt/sources.list.d/plebian-os-installer-online.list "
    "/target/etc/apt/keyrings/plebian-os-installer.gpg"
)
PARTS_REMOVE = "rm -rf /target/etc/apt/sources.list.d/plebian-os-installer-online.parts"
ENABLE = "in-target systemctl enable plebian-os-firstboot.service"


def control_packages():
    return re.findall(
        r"^Package: (\S+)$",
        (ROOT / "debian" / "control").read_text(),
        flags=re.MULTILINE,
    )


def late_command():
    return PRESEED.read_text().split("d-i preseed/late_command string", 1)[1]


def write_destinations(late):
    """Literal cp/mv destinations and shell output redirections in late_command."""
    shell = shlex.shlex(late.replace("\\\n", " "), posix=True, punctuation_chars=";&|<>")
    shell.whitespace_split = True
    shell.commenters = ""
    command = []
    for token in itertools.chain(shell, [";"]):
        if token in (">", ">>", ">|"):
            yield next(shell)
        elif token in (";", "&&", "||", "|"):
            if "cp" in command or "mv" in command:
                yield command[-1]
            command.clear()
        else:
            command.append(token)


class InstallerPackageTests(unittest.TestCase):
    def test_late_command_installs_exactly_the_declared_packages(self):
        late = late_command()
        match = re.search(
            re.escape(INSTALL) + r" ([^;\\]+)",
            late,
        )
        self.assertIsNotNone(match)
        body = match.group(1).strip()
        self.assertTrue(body.endswith("|| exit 1"), body)
        installed = body[: -len("|| exit 1")].split()
        declared = control_packages()
        image_package = "$image_pkg"
        self.assertEqual(installed, [*declared, image_package])
        self.assertNotIn("plebian-os-image-files", declared)
        online = re.search(
            r"in-target apt-get install -y --no-install-recommends "
            r"-o Dir::Etc::sourcelist=/etc/apt/sources\.list\.d/"
            r"plebian-os-installer-online\.list "
            r"-o Dir::Etc::sourceparts=/etc/apt/sources\.list\.d/"
            r"plebian-os-installer-online\.parts ([^;|\\]+) \|\| exit 1;",
            late,
        )
        self.assertIsNotNone(online, late)
        self.assertEqual(online.group(1).split(), [*declared, image_package])
        self.assertEqual(
            declared,
            [
                "plebian-os-release",
                "plebian-os-tools",
                "plebian-os-firstboot",
                "plebian-desktop-base",
                "plebian-archive-keyring",
                "pleb-desktop",
                "task-pleb-desktop",
            ],
        )

    def test_late_command_leaves_packaged_files_to_dpkg(self):
        late = late_command()
        self.assertNotIn("cp /cdrom/plebian-os/$native_module", late)
        packaged = {"/target" + dst for _, _, _, dst in test_debian_packaging.install_map()}
        self.assertEqual(packaged.intersection(write_destinations(late)), set())

    def test_copy_printf_and_rename_destinations_are_checked(self):
        dst = "/target/etc/systemd/logind.conf.d/50-plebian-lid.conf"
        for command in (f"cp /cdrom/file '{dst}'", f"printf '%s;' value >'{dst}'",
                        f"mv -f /target/staged '{dst}'"):
            with self.subTest(command=command):
                self.assertIn(dst, list(write_destinations(command)))

    def test_optional_source_carrier_is_copied_into_the_payload_directory(self):
        late = late_command()
        carrier = "/target/var/lib/plebian-os/payloads/source-carrier"
        self.assertIn("if [ -d /cdrom/plebian-os/source-carrier ];", late)
        self.assertIn("cp -R /cdrom/plebian-os/source-carrier/. " + carrier + "/", late)
        self.assertIn("chown -R root:root " + carrier, late)
        self.assertIn("chmod -R a+rX,go-w " + carrier, late)
        self.assertNotIn("/target/usr/share/plebian-os/source-carrier", late)

    def test_disc_source_and_key_are_removed_before_firstboot_is_enabled(self):
        preseed = PRESEED.read_text()
        self.assertIn(
            "deb [signed-by=/etc/apt/keyrings/plebian-os-installer.gpg] "
            "file:/mnt/cdrom/plebian-os/apt trixie main",
            preseed,
        )
        self.assertIn(REMOVE, preseed)
        self.assertIn(PARTS_REMOVE, preseed)
        install_at = preseed.index(INSTALL)
        parts_at = preseed.index(PARTS_REMOVE)
        remove_at = preseed.index(REMOVE)
        enable_at = preseed.index(ENABLE)
        self.assertLess(install_at, parts_at)
        self.assertLess(parts_at, remove_at)
        self.assertLess(remove_at, enable_at)
        self.assertLess(preseed.index("umount /target/mnt/cdrom"), enable_at)
        after = preseed[remove_at + len(REMOVE):]
        self.assertNotIn("plebian-os-installer.list", after)
        self.assertNotIn("plebian-os-installer.gpg", after)

    def test_remaster_signs_inside_a_temporary_directory_only(self):
        script = SIGN.read_text()
        self.assertIn("plebian-os-installer-gpg.XXXXXX", script)
        self.assertIn("trap cleanup_signing_key EXIT", script)
        self.assertIn('rm -rf "$GNUPGHOME"', script)
        self.assertNotIn("~/.gnupg", script)
        self.assertNotIn("$HOME/.gnupg", script)
        self.assertNotIn("/home/", script)
        remaster = REMASTER.read_text()
        refresh = remaster.index(
            'python3 "$INSTALLER_BRANDER" refresh-md5 "$EXTRACT"'
        )
        self.assertLess(remaster.index('"$HERE/build/build-debs.sh"'), refresh)
        self.assertLess(remaster.index('"$HERE/build/write-disc-apt.sh"'), refresh)
        self.assertNotRegex(remaster, r"\bgpg\b")
        builder = BUILD.read_text()
        self.assertIn("dpkg-buildpackage -b -us -uc", builder)
        self.assertIn('python3 "$HERE/build/check-debs.py" "$OUTDIR"', builder)
        self.assertIn("plebian-024-build:spike", builder)
        self.assertIn("debian:trixie", builder)

    def test_signing_script_leaves_no_key_outside_its_temporary_directory(self):
        for wrong in (False, True):
            with self.subTest(wrong_key=wrong):
                self._sign_and_check(wrong)

    def _sign_and_check(self, wrong):
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            root = Path(td)
            home = root / "home"
            tmpdir = root / "tmp"
            sentinel = root / "caller-gnupg"
            debs = root / "debs"
            repo = root / "repo"
            for path in (home, tmpdir, sentinel, debs):
                path.mkdir(mode=0o700)
            (sentinel / "marker").write_text("untouched\n")
            self._write_deb(debs)
            env = os.environ.copy()
            env["HOME"] = str(home)
            env["TMPDIR"] = str(tmpdir)
            env["GNUPGHOME"] = str(sentinel)
            if wrong:
                env["PLEBIAN_OS_INSTALLER_APT_WRONG_KEY"] = "1"
            else:
                env.pop("PLEBIAN_OS_INSTALLER_APT_WRONG_KEY", None)
            result = subprocess.run(
                [str(SIGN), str(debs), str(repo)],
                env=env, text=True, capture_output=True, timeout=60,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse((home / ".gnupg").exists())
            self.assertEqual(sorted(p.name for p in sentinel.iterdir()), ["marker"])
            self.assertEqual(list(tmpdir.glob("plebian-os-installer-gpg.*")), [])
            self.assertEqual((repo / ".aptignr").read_bytes(), b"")
            self.assertTrue((repo / "dists/trixie/main/binary-amd64/Packages").is_file())
            self.assertTrue((repo / "dists/trixie/main/binary-amd64/Packages.gz").is_file())
            inrelease = (repo / "dists/trixie/InRelease").read_text()
            self.assertIn("BEGIN PGP SIGNED MESSAGE", inrelease)
            suite = repo / "dists/trixie"
            checksums = Parser().parsestr((suite / "Release").read_text())["SHA256"]
            self.assertTrue(checksums)
            for row in checksums.strip().splitlines():
                digest, size, name = row.split()
                contents = (suite / name).read_bytes()
                self.assertEqual(len(contents), int(size), name)
                self.assertEqual(hashlib.sha256(contents).hexdigest(), digest, name)
            names = {path.name for path in repo.rglob("*")}
            for forbidden in ("private-keys-v1.d", "trustdb.gpg", "pubring.kbx"):
                self.assertNotIn(forbidden, names)
            self.assertEqual(list(repo.rglob("*.key")), [])
            self._verify_published_key(repo, root / "verify-gpg", accepts=not wrong)
            update = self._apt_update(repo, root / "apt")
            if wrong:
                self.assertNotEqual(update.returncode, 0, update.stderr)
                self.assertRegex(update.stderr, r"Missing key|NO_PUBKEY [0-9A-F]+")
            else:
                self.assertEqual(update.returncode, 0, update.stderr)

    def _write_deb(self, debs):
        staging = debs / "staging"
        control_dir = staging / "DEBIAN"
        control_dir.mkdir(parents=True)
        staging.chmod(0o755)
        control_dir.chmod(0o755)
        payload = staging / "usr/share/sample"
        payload.mkdir(parents=True)
        payload.chmod(0o755)
        (payload.parent).chmod(0o755)
        (staging / "usr").chmod(0o755)
        (payload / "file").write_text("sample\n")
        (staging / "DEBIAN/control").write_text(
            "Package: sample-installer-package\n"
            "Version: 1\n"
            "Architecture: all\n"
            "Maintainer: Plebian-OS test <test@example.invalid>\n"
            "Description: sample\n"
            " sample package for the disc repository test\n"
        )
        subprocess.run(
            [
                "dpkg-deb", "--root-owner-group", "-b",
                str(staging), str(debs / "sample-installer-package_1_all.deb"),
            ],
            check=True, capture_output=True, timeout=20,
        )

    def _verify_published_key(self, repo, home, accepts):
        home.mkdir(mode=0o700)
        key = repo / "plebian-os-installer.gpg"
        subprocess.run(
            ["gpg", "--homedir", str(home), "--batch", "--import", str(key)],
            check=True, capture_output=True, timeout=20,
        )
        result = subprocess.run(
            ["gpg", "--homedir", str(home), "--batch", "--verify",
             str(repo / "dists/trixie/InRelease")],
            capture_output=True, text=True, timeout=20,
        )
        if accepts:
            self.assertEqual(result.returncode, 0, result.stderr)
        else:
            self.assertNotEqual(result.returncode, 0, result.stderr)

    def _apt_update(self, repo, root):
        key = root / "etc/apt/keyrings/key.gpg"
        key.parent.mkdir(parents=True)
        shutil.copyfile(repo / "plebian-os-installer.gpg", key)
        src = root / "tmp/src.list"
        src.parent.mkdir(parents=True)
        src.write_text(
            "deb [signed-by=" + str(key) + "] file:" + str(repo) + " trixie main\n"
        )
        empty = root / "var/empty"
        empty.mkdir(parents=True)
        (root / "var/lib/dpkg").mkdir(parents=True)
        (root / "var/lib/dpkg/status").write_text("")
        (root / "var/lib/apt/lists/partial").mkdir(parents=True)
        (root / "var/cache/apt/archives/partial").mkdir(parents=True)
        return subprocess.run(
            [
                "apt-get",
                "-o", "Dir=" + str(root),
                "-o", "Dir::Etc::sourcelist=" + str(src),
                "-o", "Dir::Etc::sourceparts=" + str(empty),
                "-o", "APT::Get::List-Cleanup=false",
                "update",
            ],
            env={**os.environ, "LC_ALL": "C"}, capture_output=True, text=True, timeout=30,
        )


def outside_dependencies():
    text = (ROOT / "debian" / "control").read_text()
    ours = set(control_packages())
    names = set()
    for field in re.findall(r"^Depends:((?:.*\n(?:[ \t].*\n)*))", text, flags=re.M):
        for item in field.replace("\n", " ").split(","):
            item = item.strip()
            if item and not item.startswith("${"):
                names.add(re.sub(r"\s*\(.*\)$", "", item))
    return names - ours


def lock_rows(path=LOCK):
    rows = []
    for line in path.read_text().splitlines():
        if line and not line.startswith("#"):
            rows.append(line.split(" "))
    return rows


class DiscClosureTests(unittest.TestCase):
    def test_locks_cover_debian_and_project_dependencies_separately(self):
        debian = {row[0].split("_", 1)[0] for row in lock_rows()}
        project = {row[0].split("_", 1)[0] for row in lock_rows(PROJECT_LOCK)}
        direct_debian = {
            "accountsservice", "ca-certificates", "curl", "git", "lightdm", "lightdm-gtk-greeter",
            "pulseaudio", "pulseaudio-utils", "python3", "python3-venv", "sudo", "systemd", "xserver-xorg",
            "fprintd", "tmux", "udev", "xdg-utils",
            "build-essential", "cmake", "pkg-config", "rsync", "glslc", "libvulkan-dev", "spirv-headers",
            "mesa-vulkan-drivers", "libopenblas-dev", "ffmpeg", "unzip", "espeak-ng",
            "libavformat-dev", "libavcodec-dev", "libavfilter-dev", "libavutil-dev", "zlib1g-dev",
            "libfreetype-dev", "libfontconfig-dev",
            "libsqlite3-dev", "libssl-dev", "libpng-dev",
        }
        direct_project = {
            "kilix", "kilix-95", "kilix-amp", "kilix-content", "kilix-engine", "kilix-multiplexer",
            "kilix-needle", "kilix-secrets", "pleb", "tmux-cli", "tmux-tui",
        }
        self.assertEqual(outside_dependencies(), direct_debian | direct_project)
        self.assertLessEqual(direct_debian | {"xauth", "xvfb", "libsdl2-image-2.0-0"}, debian)
        self.assertLessEqual({"tmux", "libevent-core-2.1-7t64", "libjemalloc2"}, debian)
        # numpy needs libblas.so.3 and liblapack.so.3. Since the desktop
        # installs OpenBLAS for llama.cpp, OpenBLAS provides both (and would
        # win the alternatives anyway), so reference BLAS is not on the disc.
        # A current trixie apt re-solve can emit libblas3 and liblapack3 beside
        # OpenBLAS; those rows stay off this disc.
        self.assertLessEqual({"python3-numpy", "python3-numpy-dev", "libopenblas0-pthread",
                              "libopenblas-dev", "libgfortran5"}, debian)
        self.assertFalse({"libblas3", "liblapack3"} & debian)
        self.assertLessEqual({"build-essential", "g++", "cmake", "glslc", "libvulkan-dev",
                              "spirv-headers"}, debian)
        # Voice install checks these before it fetches. unzip is the one the
        # fresh guest did not have; the others were already on the disc.
        self.assertLessEqual({
            "git", "make", "python3", "curl", "ca-certificates",
            "build-essential", "unzip",
            "espeak-ng", "espeak-ng-data", "libespeak-ng1", "libpcaudio0", "libsonic0",
        }, debian)
        # ffmpeg is the dictation decoder. Its libraries were already on the
        # disc; these are the binary and the packages apt still has to add.
        self.assertLessEqual({
            "ffmpeg", "libavdevice61", "libcdio19t64", "libcdio-cdda2t64",
            "libcdio-paranoia2t64", "libusb-1.0-0", "libdc1394-25",
            "libopenal-data", "libopenal1",
        }, debian)
        self.assertEqual(
            project,
            direct_project | {
                "kilix-engine", "kilix-ml", "kilix-mpv", "kilix-native", "kilix-transcript-clean",
                "kilix-tui-utils", "kilix-playalong", "python3-kilix-tmux",
                "libkilix-encodec", "libkilix-secrets0", "libonnxruntime1.21", "libonnxruntime-dev",
            },
        )
        self.assertFalse(debian & project)
        self.assertIn("fprintd", debian)
        self.assertIn("libfprint-2-2", debian)
        self.assertNotIn("libpam-fprintd", debian)
        self.assertNotIn("libpam-fprintd", (ROOT / "debian" / "control").read_text())

    def test_refresh_requests_the_openblas_provider_before_resolving_numpy(self):
        refresh = (ROOT / "build" / "refresh-disc-closure.sh").read_text()
        requests = refresh.split('read -ra packages <<< "$WANTED"', 1)[1].split(
            "apt-get install", 1
        )[0]
        self.assertIn('packages=(libopenblas0-pthread "${packages[@]}" /project/*.deb)', requests)

    def test_disc_supplies_startx_for_packaged_pleb_without_recommends(self):
        debian = {row[0].split("_", 1)[0] for row in lock_rows()}
        self.assertLessEqual({"xinit", "xauth", "xserver-xorg"}, debian)

    def test_desktop_upgrades_pleb_to_the_version_that_depends_on_xinit(self):
        desktop = next(
            stanza for stanza in (ROOT / "debian" / "control").read_text().split("\n\n")
            if stanza.startswith("Package: pleb-desktop\n")
        )
        depends = " ".join(Parser().parsestr(desktop)["Depends"].split())
        floor = re.search(r"(?:^|, )pleb \(>= ([^)]+)\)", depends)
        self.assertIsNotNone(floor)
        locked = [name for name, *_ in lock_rows(PROJECT_LOCK) if name.startswith("pleb_")]
        self.assertEqual(len(locked), 1)
        _, version, arch = locked[0].split("_")
        self.assertEqual(arch, "amd64.deb")
        subprocess.run(["dpkg", "--compare-versions", floor.group(1), "gt", "0.2.4"], check=True)
        subprocess.run(["dpkg", "--compare-versions", version, "ge", floor.group(1)], check=True)

    def test_disc_pins_mesa_at_the_packaged_ollama_floor(self):
        control = Parser().parsestr(
            next(
                stanza for stanza in (ROOT / "debian" / "control").read_text().split("\n\n")
                if stanza.startswith("Package: pleb-desktop\n")
            )
        )
        depends = " ".join(control["Depends"].split())
        floor = re.search(r"(?:^|, )mesa-vulkan-drivers \(>= ([^)]+)\)", depends)
        self.assertIsNotNone(floor)
        mesa = [name for name, *_ in lock_rows() if name.startswith("mesa-vulkan-drivers_")]
        self.assertEqual(len(mesa), 1)
        _, version, architecture = mesa[0].split("_")
        self.assertEqual(architecture, "amd64.deb")
        subprocess.run(["dpkg", "--compare-versions", version, "ge", floor.group(1)], check=True)

    def test_project_lock_pins_amd64_or_all_debs_from_the_project_pool(self):
        rows = lock_rows(PROJECT_LOCK)
        for name, digest, size, url in rows:
            self.assertRegex(name, r"^[a-z0-9][a-z0-9.+-]*_[^_/]+_(amd64|all)\.deb$")
            self.assertRegex(digest, r"^[0-9a-f]{64}$")
            self.assertRegex(size, r"^[1-9][0-9]*$")
            self.assertTrue(url.startswith(PROJECT_POOL), url)
            self.assertEqual(url.rsplit("/", 1)[-1], name)
        self.assertEqual(len({row[0].split("_", 1)[0] for row in rows}), len(rows))

    def test_desktop_secrets_package_has_its_exact_library_and_sodium_on_disc(self):
        project = {row[0] for row in lock_rows(PROJECT_LOCK)}
        daemon, = [name for name in project if name.startswith("kilix-secrets_")]
        self.assertIn(daemon.replace("kilix-secrets_", "libkilix-secrets0_"), project)
        self.assertIn("libsodium23", {row[0].split("_", 1)[0] for row in lock_rows()})

    def test_disc_carries_matching_zlib_headers_and_runtime(self):
        files = {row[0] for row in lock_rows()}
        headers = [name for name in files if name.startswith("zlib1g-dev_")]
        self.assertEqual(len(headers), 1)
        self.assertIn(headers[0].replace("zlib1g-dev_", "zlib1g_"), files)

    def test_disc_carries_game_font_headers_and_their_build_dependencies(self):
        files = [row[0] for row in lock_rows()]
        packages = {name.split("_", 1)[0] for name in files}
        self.assertLessEqual({
            "libbrotli-dev", "libbz2-dev", "libexpat1-dev", "libpng-dev", "uuid-dev",
        }, packages)
        for headers, runtime in (("libfreetype-dev", "libfreetype6"),
                                 ("libfontconfig-dev", "libfontconfig1")):
            with self.subTest(headers=headers):
                matches = [name for name in files if name.startswith(headers + "_")]
                self.assertEqual(len(matches), 1)
                self.assertIn(runtime + matches[0][len(headers):], files)

    def test_disc_carries_camera_recorder_headers_and_their_exact_runtimes(self):
        files = [row[0] for row in lock_rows()]
        for headers, runtime in (("libsqlite3-dev", "libsqlite3-0"),
                                 ("libssl-dev", "libssl3t64"),
                                 ("libpng-dev", "libpng16-16t64")):
            with self.subTest(headers=headers):
                matches = [name for name in files if name.startswith(headers + "_")]
                self.assertEqual(len(matches), 1)
                self.assertIn(runtime + matches[0][len(headers):], files)

    def test_lock_rows_are_pinned_to_a_dated_snapshot(self):
        rows = lock_rows()
        self.assertGreater(len(rows), len(outside_dependencies()))
        for row in rows:
            self.assertEqual(len(row), 4, row)
            name, digest, size, url = row
            self.assertRegex(name, r"^[a-z0-9][a-z0-9.+-]*_[^_/]+_(amd64|all)\.deb$")
            self.assertRegex(digest, r"^[0-9a-f]{64}$")
            self.assertRegex(size, r"^[1-9][0-9]*$")
            self.assertRegex(
                url, r"^https://snapshot\.debian\.org/archive/[a-z-]+/\d{8}T\d{6}Z/pool/"
            )
        self.assertEqual(len({row[0] for row in rows}), len(rows))

    def test_remaster_adds_the_closure_before_signing(self):
        remaster = REMASTER.read_text()
        build = remaster.index('"$HERE/build/build-debs.sh" "$pkg_debs"')
        fetch = remaster.index('"$HERE/build/fetch-disc-closure.sh" "$pkg_debs"')
        project = remaster.index('"$HERE/build/fetch-disc-closure.sh" --project "$pkg_debs"')
        sign = remaster.index('"$HERE/build/write-disc-apt.sh" "$pkg_debs"')
        self.assertLess(build, fetch)
        self.assertLess(fetch, project)
        self.assertLess(project, sign)

    def _fetch(self, tmp, content, recorded, project=False):
        tmp = Path(tmp)
        cache, dest = tmp / "cache", tmp / "dest"
        cache.mkdir()
        digest = hashlib.sha256(recorded).hexdigest()
        (cache / (digest + ".deb")).write_bytes(content)
        lock = tmp / "lock"
        pool = PROJECT_POOL if project else "https://snapshot.debian.org/archive/debian/20260101T000000Z/pool/main/"
        lock.write_text(f"demo_1_all.deb {digest} {len(recorded)} {pool}d/demo/demo_1_all.deb\n")
        env = dict(
            os.environ,
            PLEBIAN_OS_DISC_CLOSURE_LOCK=str(lock),
            PLEBIAN_OS_DISC_PROJECT_LOCK=str(lock),
            PLEBIAN_OS_DISC_CLOSURE_CACHE=str(cache),
            PLEBIAN_OS_DISC_CLOSURE_OFFLINE="1",
        )
        args = ["bash", str(FETCH)]
        if project:
            args.append("--project")
        result = subprocess.run(
            [*args, str(dest)],
            env=env, capture_output=True, text=True, timeout=30,
        )
        return result, dest / "demo_1_all.deb"

    def test_fetch_delivers_a_cached_file_that_matches_the_lock(self):
        for project in (False, True):
            with self.subTest(project=project), tempfile.TemporaryDirectory() as tmp:
                result, delivered = self._fetch(tmp, b"right bytes", b"right bytes", project)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(delivered.read_bytes(), b"right bytes")

    def test_fetch_refuses_a_file_that_does_not_match_the_lock(self):
        # Same length, different bytes: only the digest can tell them apart.
        for project in (False, True):
            with self.subTest(project=project), tempfile.TemporaryDirectory() as tmp:
                result, delivered = self._fetch(tmp, b"wrong bytes", b"right bytes", project)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertFalse(delivered.exists())


if __name__ == "__main__":
    unittest.main()
