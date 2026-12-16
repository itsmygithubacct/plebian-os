"""Offline apt stays on the pinned disc. Online apt also sees Debian updates.

The network install captured on the BIOS guest failed because late_command apt
saw only the disc, whose libc6-dev requires libc6 2.41-12+deb13u4, while the
installed libc6 was 2.41-12+deb13u5. These tests run the preseed branch and
the source-list helper. They do not boot a guest.

An enabled http, https, or ftp entry is kept, including an operator mirror.
A configured operator mirror does not add public Debian hosts.
"""
import hashlib
import os
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
PRESEED = ROOT / "preseed" / "preseed.cfg"
HELPER = ROOT / "provision" / "plebian-os-installer-apt"
REMASTER = ROOT / "build" / "remaster-iso.sh"
PACKAGES = [
    "plebian-os-release",
    "plebian-os-tools",
    "plebian-os-firstboot",
    "plebian-desktop-base",
    "plebian-archive-keyring",
    "pleb-desktop",
    "task-pleb-desktop",
]
DISC_LINE = (
    "deb [signed-by=/etc/apt/keyrings/plebian-os-installer.gpg] "
    "file:/mnt/cdrom/plebian-os/apt trixie main"
)
PRODUCTION = "https://itsmygithubacct.github.io/plebian-apt"
LIBC_OLD = "2.41-12+deb13u4"
LIBC_NEW = "2.41-12+deb13u5"


def apt_snippet(preseed):
    late = preseed.split("d-i preseed/late_command string", 1)[1]
    start = late.index("image_profile_hash=")
    end = late.index("\n    fi;", start)
    return late[start:end] + "\n    fi"


def install_package_lists(preseed):
    late = preseed.split("d-i preseed/late_command string", 1)[1]
    found = []
    marker = "in-target apt-get install -y --no-install-recommends "
    for line in late.splitlines():
        if marker not in line:
            continue
        body = line.split(marker, 1)[1].split(";", 1)[0].strip()
        if not body.endswith("|| exit 1"):
            raise AssertionError(body)
        names = body[: -len("|| exit 1")].strip()
        names = names[names.index("plebian-os-release"):].split()
        found.append(names)
    return found


def package_stanza(name, version, depends=""):
    payload = f"{name} {version}\n".encode()
    fields = [
        f"Package: {name}",
        f"Version: {version}",
        "Architecture: amd64",
        "Maintainer: Plebian-OS test <test@example.invalid>",
        f"Filename: pool/{name}_{version}_amd64.deb",
        "Size: 1",
        f"MD5sum: {hashlib.md5(payload).hexdigest()}",
        f"SHA256: {hashlib.sha256(payload).hexdigest()}",
        "Description: fixture",
        " fixture package",
    ]
    if depends:
        fields.insert(4, f"Depends: {depends}")
    return "\n".join(fields) + "\n"


def publish_suite(root, suite, packages):
    binary = root / "dists" / suite / "main" / "binary-amd64"
    binary.mkdir(parents=True)
    text = "\n".join(packages)
    if text and not text.endswith("\n"):
        text += "\n"
    (binary / "Packages").write_text(text)
    release = subprocess.run(
        ["apt-ftparchive", "release", f"dists/{suite}"],
        cwd=root, check=True, capture_output=True, text=True,
    )
    (root / "dists" / suite / "Release").write_text(release.stdout)


def apt_root(base):
    root = base / "apt"
    for relative in (
        "var/lib/apt/lists/partial",
        "var/cache/apt/archives/partial",
        "var/lib/dpkg",
        "etc/apt/preferences.d",
        "etc/apt/apt.conf.d",
    ):
        (root / relative).mkdir(parents=True)
    (root / "var/lib/dpkg/status").write_text(textwrap.dedent(f"""\
        Package: libc6
        Status: install ok installed
        Priority: required
        Section: libs
        Installed-Size: 1
        Maintainer: Plebian-OS test <test@example.invalid>
        Architecture: amd64
        Version: {LIBC_NEW}
        Description: libc

        """))
    return root


def apt_command(root, sourcelist, sourceparts, action, packages=()):
    command = [
        "apt-get",
        "-o", f"Dir={root}",
        "-o", f"Dir::Etc::sourcelist={sourcelist}",
        "-o", f"Dir::Etc::sourceparts={sourceparts}",
        "-o", "APT::Get::List-Cleanup=false",
        "-o", "Acquire::Languages=none",
        action,
    ]
    if action == "install":
        command[1:1] = ["-s"]
        command.extend(["-y", "--no-install-recommends", *packages])
    return command


def simulate_sources(product_list):
    """Keep the URIs the helper wrote and skip signature checks in the solver."""
    text = product_list.read_text()
    if "trusted=yes" in text:
        raise AssertionError(text)
    return text.replace("signed-by=/etc/apt/keyrings/plebian-os-installer.gpg", "trusted=yes") \
        .replace("signed-by=/usr/share/keyrings/debian-archive-keyring.gpg", "trusted=yes")


class SourceSelectionTests(unittest.TestCase):
    def test_media_carries_the_helper_once(self):
        self.assertTrue(HELPER.is_file())
        self.assertTrue(os.access(HELPER, os.X_OK))
        copies = [
            line for line in REMASTER.read_text().splitlines()
            if line.startswith("cp ") and "plebian-os-installer-apt" in line
        ]
        self.assertEqual(
            copies,
            ['cp "$HERE/provision/plebian-os-installer-apt" "$EXTRACT/plebian-os/"'],
        )
        self.assertNotIn(PRODUCTION, HELPER.read_text())
        self.assertNotIn(PRODUCTION, PRESEED.read_text())

    def test_both_install_lines_list_the_same_packages_and_fail_fast(self):
        preseed = PRESEED.read_text()
        lists = install_package_lists(preseed)
        self.assertEqual(lists, [PACKAGES + ["$image_pkg"], PACKAGES + ["$image_pkg"]])
        late = preseed.split("d-i preseed/late_command string", 1)[1]
        offline, online = late.split("else", 1)
        self.assertIn("Dir::Etc::sourceparts=/var/empty", offline)
        self.assertIn(DISC_LINE, preseed)
        self.assertNotIn("plebian-os-installer-apt", offline)
        self.assertIn("/bin/sh /cdrom/plebian-os/plebian-os-installer-apt prepare || exit 1", online)
        self.assertIn("plebian-os-installer-online.list", online)
        self.assertIn("trixie-updates", HELPER.read_text())
        self.assertIn("trixie-security", HELPER.read_text())
        self.assertNotIn("Dir::Etc::sourceparts=/var/empty", online.split("fi", 1)[0])
        self.assertNotIn("|| true", late)
        self.assertEqual(late.count("-o APT::Update::Error-Mode=any || exit 1"), 3)
        self.assertEqual(late.count("apt-get install -y --no-install-recommends"), 2)
        self.assertEqual(late.count("prepare || exit 1"), 1)

    def test_offline_branch_uses_only_the_pinned_disc_and_stops_on_apt_failure(self):
        self._run_branch(offline=True, update_rc=0, install_rc=0, succeeds=True)
        self._run_branch(offline=True, update_rc=0, install_rc=100, succeeds=False)
        update_failed = self._run_branch(offline=True, update_rc=100, install_rc=0, succeeds=False)
        self.assertNotIn("apt-get install", update_failed["log"])

    def test_offline_upgrade_is_disc_only_and_required_after_install(self):
        args = (
            "apt-get upgrade -y --no-remove -o APT::Get::Upgrade-Allow-New=false "
            "--no-install-recommends "
            "-o Dir::Etc::sourcelist=/etc/apt/sources.list.d/plebian-os-installer.list "
            "-o Dir::Etc::sourceparts=/var/empty"
        )
        for rc in (0, 100):
            with self.subTest(upgrade_rc=rc):
                result = self._run_branch(
                    offline=True, update_rc=0, install_rc=0, upgrade_rc=rc, succeeds=rc == 0,
                )
                commands = result["log"].splitlines()
                self.assertEqual(commands[-1], args)
                self.assertEqual(commands.count(args), 1)
                self.assertTrue(commands[-2].startswith("apt-get install "))

        failed = self._run_branch(
            offline=True, update_rc=0, install_rc=100, succeeds=False,
        )
        self.assertNotIn("apt-get upgrade", failed["log"])
        online = self._run_branch(
            offline=False, update_rc=0, install_rc=0, succeeds=True,
        )
        self.assertNotIn("apt-get upgrade", online["log"])

    def test_disc_profile_mismatch_exits_before_apt(self):
        preseed = PRESEED.read_text()
        late = preseed.split("d-i preseed/late_command string", 1)[1]
        copied = (
            "cp /cdrom/plebian-os/identity-profile "
            "/target/etc/plebian-os/identity-profile || exit 1"
        )
        hashed = "sha256sum -- /cdrom/plebian-os/identity-profile | awk '{print $1}'"
        compared = '[ "$image_profile_hash" = "$target_profile_hash" ] || exit 1'
        self.assertLess(late.index(copied), late.index(hashed))
        self.assertLess(late.index(hashed), late.index(compared))
        self.assertLess(late.index(compared), late.index("apt-get install -y"))
        missing = self._run_branch(
            offline=True, update_rc=0, install_rc=0, succeeds=False, disc_bytes=None,
        )
        self.assertNotIn("apt-get", missing["log"])
        self.assertEqual(missing["online"], "")
        stale = self._run_branch(
            offline=True, update_rc=0, install_rc=0, succeeds=False,
            target_bytes=b"stale-profile\n",
        )
        self.assertNotIn("apt-get", stale["log"])
        self.assertEqual(stale["online"], "")
        online_stale = self._run_branch(
            offline=False, update_rc=0, install_rc=0, succeeds=False,
            target_bytes=b"stale-profile\n",
        )
        self.assertNotIn("apt-get", online_stale["log"])
        self.assertEqual(online_stale["online"], "")

    def test_online_branch_adds_debian_updates_and_stops_on_apt_failure(self):
        ok = self._run_branch(offline=False, update_rc=0, install_rc=0, succeeds=True)
        self.assertIn("deb.debian.org/debian trixie-updates", ok["online"])
        self.assertIn("security.debian.org/debian-security trixie-security", ok["online"])
        self.assertIn("file:/mnt/cdrom/plebian-os/apt trixie main", ok["online"])
        self.assertNotIn(PRODUCTION, ok["online"])
        self.assertNotIn("sourceparts=/var/empty", ok["log"])
        failed = self._run_branch(offline=False, update_rc=0, install_rc=100, succeeds=False)
        self.assertFalse(failed["sentinel"])
        prepare_failed = self._run_branch(
            offline=False, update_rc=0, install_rc=0, succeeds=False, prepare_rc=1,
        )
        self.assertEqual(prepare_failed["log"], "")

    def test_retired_source_files_do_not_disable_debian_fallback(self):
        with tempfile.TemporaryDirectory() as td:
            parts = Path(td) / "etc/apt/sources.list.d"
            parts.mkdir(parents=True)
            for name in ("removed.list.save", "bad name.list", "old.list~", ".hidden.list"):
                (parts / name).write_text("deb https://retired.invalid/debian trixie main\n")
            (parts / "current-1.list").write_text("deb https://deb.debian.org/debian trixie main\n")
            subprocess.run([str(HELPER), "prepare"], env={**os.environ, "TARGET": td}, check=True)
            online = (parts / "plebian-os-installer-online.list").read_text()
            self.assertNotIn("retired.invalid", online)
            self.assertIn("https://deb.debian.org/debian trixie main", online)
            self.assertIn("trixie-updates", online)

    def test_configured_debian_sources_are_kept_and_the_production_suite_is_not(self):
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            target = Path(td)
            debian = target / "etc/apt/sources.list.d"
            debian.mkdir(parents=True)
            kept = textwrap.dedent("""\
                Types: deb
                URIs: http://snapshot.debian.org/archive/debian/20260727T000000Z
                Suites: trixie trixie-updates
                Components: main contrib non-free non-free-firmware
                Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
                """)
            security = textwrap.dedent("""\
                Types: deb
                URIs: http://snapshot.debian.org/archive/debian-security/20260727T000000Z
                Suites: trixie-security
                Components: main contrib non-free non-free-firmware
                Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
                """)
            # file: is not an http, https, or ftp archive, so it is not an
            # operator mirror and must not be copied with the Debian stanzas.
            (debian / "debian.sources").write_text(
                kept + "\n" + security + "\n" + textwrap.dedent("""\
                    Types: deb
                    URIs: file:/srv/example.invalid/unrelated
                    Suites: stable
                    Components: main
                    """)
            )
            (debian / "production.list").write_text(
                f"deb {PRODUCTION} trixie main\n"
            )
            (debian / "mixed.list").write_text(
                "deb http://deb.debian.org/debian trixie-updates main\n"
                f"deb {PRODUCTION} trixie main\n"
            )
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={**os.environ, "TARGET": str(target)},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online = (debian / "plebian-os-installer-online.list").read_text()
            copied = (debian / "plebian-os-installer-online.parts" / "debian.sources").read_text()
            self.assertEqual(copied, kept + "\n" + security)
            self.assertIn("Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg", copied)
            self.assertNotIn("example.invalid", copied)
            self.assertIn("deb http://deb.debian.org/debian trixie-updates main\n", online)
            self.assertNotIn("non-free-firmware", online)
            self.assertNotIn(PRODUCTION, online)
            self.assertNotIn(PRODUCTION, copied)
            self.assertFalse((debian / "plebian-os-installer-online.parts" / "production.list").exists())
            self.assertFalse((debian / "plebian-os-installer-online.parts" / "mixed.list").exists())

    def test_cdrom_line_keeps_the_selected_debian_snapshot(self):
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            target = Path(td)
            apt = target / "etc/apt"
            apt.mkdir(parents=True)
            # Reproduced from installer-source-review: one cdrom line must not
            # discard the snapshot line, and must not be replaced by live suites.
            (apt / "sources.list").write_text(
                "deb cdrom:[Debian]/ trixie main\n"
                "deb http://deb.debian.org/debian trixie main\n"
                "deb http://snapshot.debian.org/archive/debian/20261101T000000Z "
                "trixie-updates main\n"
            )
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={**os.environ, "TARGET": str(target)},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online = (apt / "sources.list.d/plebian-os-installer-online.list").read_text()
            self.assertEqual(
                online,
                DISC_LINE + "\n"
                "deb http://deb.debian.org/debian trixie main\n"
                "deb http://snapshot.debian.org/archive/debian/20261101T000000Z "
                "trixie-updates main\n",
            )
            self.assertNotIn("cdrom:", online)
            self.assertNotIn("non-free-firmware", online)
            parts = apt / "sources.list.d/plebian-os-installer-online.parts"
            self.assertEqual(list(parts.iterdir()), [])

    def test_unrelated_entries_are_dropped_and_options_are_kept(self):
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            target = Path(td)
            debian = target / "etc/apt/sources.list.d"
            debian.mkdir(parents=True)
            snapshot_line = (
                "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg "
                "check-valid-until=no] "
                "http://snapshot.debian.org/archive/debian/20261101T000000Z trixie main"
            )
            source_line = (
                "deb-src [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] "
                "http://snapshot.debian.org/archive/debian/20261101T000000Z trixie main"
            )
            security_line = (
                "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] "
                "http://security.debian.org/debian-security trixie-security main"
            )
            (debian / "plain.list").write_text(
                "deb file:/srv/example.invalid/unrelated stable main\n"
                f"{snapshot_line}\n"
                "# deb http://deb.debian.org/debian trixie-security main\n"
                f"deb {PRODUCTION} trixie main\n"
                f"{source_line}\n"
                f"{security_line}\n"
            )
            stanza = textwrap.dedent("""\
                Types: deb
                URIs: http://deb.debian.org/debian
                Suites: trixie
                Components: main
                Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
                Snapshot: 20261101T000000Z
                """)
            (debian / "mixed.sources").write_text(
                stanza + "\n" + textwrap.dedent("""\
                    Types: deb
                    URIs: file:/srv/example.invalid/unrelated
                    Suites: stable
                    Components: main

                    Types: deb
                    URIs: http://security.debian.org/debian-security
                    Suites: trixie-security
                    Components: main
                    Enabled: no
                    Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
                    """)
            )
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={**os.environ, "TARGET": str(target)},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online = (debian / "plebian-os-installer-online.list").read_text()
            self.assertEqual(
                online,
                "\n".join([DISC_LINE, snapshot_line, source_line, security_line, ""]),
            )
            copied = (debian / "plebian-os-installer-online.parts" / "mixed.sources").read_text()
            self.assertEqual(copied, stanza)
            self.assertIn("Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg", copied)
            self.assertIn("Snapshot: 20261101T000000Z", copied)
            self.assertNotIn("example.invalid", online)
            self.assertNotIn("example.invalid", copied)
            self.assertNotIn(PRODUCTION, online)
            self.assertNotIn("Enabled: no", copied)
            self.assertNotIn("non-free-firmware", online)

    def test_folded_deb822_fields_stay_with_their_stanza(self):
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            target = Path(td)
            debian = target / "etc/apt/sources.list.d"
            debian.mkdir(parents=True)
            cdrom = textwrap.dedent("""\
                Types: deb
                URIs: cdrom:[Debian]/
                Suites: trixie
                Components: main
                """)
            kept = textwrap.dedent("""\
                Types: deb
                URIs:
                 http://snapshot.debian.org/archive/debian/20261101T000000Z
                Suites: trixie-updates
                Components: main
                Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
                Snapshot: 20261101T000000Z
                """)
            disabled = textwrap.dedent("""\
                Types: deb
                URIs:
                 http://deb.debian.org/debian
                Suites: trixie
                Components: main
                Enabled:
                 no
                Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
                """)
            (debian / "folded.sources").write_text(cdrom + "\n" + kept + "\n" + disabled)
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={**os.environ, "TARGET": str(target)},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online = (debian / "plebian-os-installer-online.list").read_text()
            copied = (debian / "plebian-os-installer-online.parts" / "folded.sources").read_text()
            self.assertEqual(online, DISC_LINE + "\n")
            self.assertEqual(copied, kept)
            self.assertIn("Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg", copied)
            self.assertIn("Snapshot: 20261101T000000Z", copied)
            self.assertNotIn("cdrom:", copied)
            self.assertNotIn("Enabled:", copied)
            self.assertNotIn("non-free-firmware", online)

    def test_cdrom_and_unrelated_entries_do_not_suppress_debian_updates(self):
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            target = Path(td)
            apt = target / "etc/apt"
            (apt / "sources.list.d").mkdir(parents=True)
            (apt / "sources.list").write_text("deb cdrom:[Debian]/ trixie main\n")
            (apt / "sources.list.d/other.list").write_text(
                "deb file:/srv/example.invalid/unrelated stable main\n"
            )
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={**os.environ, "TARGET": str(target)},
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online = (apt / "sources.list.d/plebian-os-installer-online.list").read_text()
            self.assertIn("deb.debian.org/debian trixie-updates", online)
            self.assertIn("security.debian.org/debian-security trixie-security", online)
            self.assertIn(DISC_LINE, online)
            self.assertNotIn("cdrom:", online)
            self.assertNotIn("example.invalid", online)

    def test_disabled_updates_do_not_suppress_fallback_or_index_targets(self):
        review = (
            "Types: deb\n"
            "URIs: http://deb.debian.org/debian\n"
            "Suites: trixie-updates\n"
            "Components: main\n"
            "Enabled: no\n"
        )
        self.assertEqual(len(review.encode()), 98)
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            base = Path(td)
            disc = base / "disc"
            mirror = base / "mirror"
            security = base / "security"
            for repo, suites in (
                (disc, ("trixie",)),
                (mirror, ("trixie", "trixie-updates")),
                (security, ("trixie-security",)),
            ):
                for suite in suites:
                    publish_suite(repo, suite, [package_stanza("placeholder", "1")])
                    named = subprocess.run(
                        [
                            "apt-ftparchive",
                            "-o", f"APT::FTPArchive::Release::Codename={suite}",
                            "-o", f"APT::FTPArchive::Release::Suite={suite}",
                            "release", f"dists/{suite}",
                        ],
                        cwd=repo, check=True, capture_output=True, text=True,
                    )
                    (repo / "dists" / suite / "Release").write_text(named.stdout)
            target = base / "target"
            debian = target / "etc/apt/sources.list.d"
            debian.mkdir(parents=True)
            (target / "etc/apt/sources.list").write_text(
                "# deb http://snapshot.debian.org/archive/debian/20261101T000000Z "
                "trixie-updates main\n"
                "# deb http://deb.debian.org/debian trixie-security main\n"
            )
            (debian / "disabled.sources").write_text(review)
            (debian / "spellings.sources").write_text(
                "Types: deb\n"
                "URIs: http://snapshot.debian.org/archive/debian/20261101T000000Z\n"
                "Suites: trixie\n"
                "Components: main\n"
                "Enabled:no\n"
                "\n"
                "Types: deb\n"
                "URIs: http://security.debian.org/debian-security\n"
                "Suites: trixie-security\n"
                "Components: main\n"
                "Enabled : no\n"
            )
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={
                    **os.environ,
                    "TARGET": str(target),
                    "DISC_APT_URI": f"file:{disc}",
                    "DEBIAN_MIRROR_URI": f"file:{mirror}",
                    "DEBIAN_SECURITY_URI": f"file:{security}",
                },
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online_path = debian / "plebian-os-installer-online.list"
            online = online_path.read_text()
            key = "/usr/share/keyrings/debian-archive-keyring.gpg"
            self.assertEqual(
                online,
                "\n".join([
                    "deb [signed-by=/etc/apt/keyrings/plebian-os-installer.gpg] "
                    f"file:{disc} trixie main",
                    f"deb [signed-by={key}] file:{mirror} trixie main "
                    "contrib non-free non-free-firmware",
                    f"deb [signed-by={key}] file:{mirror} trixie-updates main "
                    "contrib non-free non-free-firmware",
                    f"deb [signed-by={key}] file:{security} trixie-security main "
                    "contrib non-free non-free-firmware",
                    "",
                ]),
            )
            parts = debian / "plebian-os-installer-online.parts"
            self.assertEqual(list(parts.iterdir()), [])
            self.assertNotIn("Enabled", online)
            self.assertNotIn("deb.debian.org", online)
            self.assertNotIn("snapshot.debian.org", online)
            root = apt_root(base)
            simulation = root / "etc/apt/sources.list"
            simulation.write_text(simulate_sources(online_path))
            empty_parts = root / "etc/apt/empty-parts"
            empty_parts.mkdir()
            update = subprocess.run(
                apt_command(root, simulation, empty_parts, "update"),
                capture_output=True, text=True,
            )
            self.assertEqual(update.returncode, 0, update.stderr)
            targets = subprocess.run(
                [
                    "apt-get",
                    "-o", f"Dir={root}",
                    "-o", f"Dir::Etc::sourcelist={simulation}",
                    "-o", f"Dir::Etc::sourceparts={empty_parts}",
                    "indextargets",
                    "--format", "$(SITE)",
                ],
                capture_output=True, text=True, check=True,
            )
            sites = {
                line.strip().rstrip("/")
                for line in targets.stdout.splitlines()
                if line.strip()
            }
            self.assertEqual(
                sites,
                {f"file:{disc}", f"file:{mirror}", f"file:{security}"},
            )

    def test_operator_lan_mirror_is_kept_without_public_egress(self):
        # Pkgsel counts this indented ftp line as a network source. The LAN
        # stanza is the only archive apt is allowed to index besides the disc.
        ftp_line = "  deb ftp://ftp.example.org/debian trixie main"
        ftp_options = (
            "deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg "
            "check-valid-until=no] ftp://ftp.example.org/debian trixie main"
        )
        ftp_src = "deb-src ftp://ftp.example.org/debian trixie main"
        lan = textwrap.dedent("""\
            Types: deb
            URIs: http://mirror.lan/debian
            Suites: trixie
            Components: main
            Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
            """)
        disabled = textwrap.dedent("""\
            Types: deb
            URIs: http://deb.debian.org/debian
            Suites: trixie-updates
            Components: main
            Enabled: no
            """)
        with tempfile.TemporaryDirectory(prefix="installer-apt-") as td:
            base = Path(td)
            disc = base / "disc"
            mirror = base / "lan"
            for repo in (disc, mirror):
                publish_suite(repo, "trixie", [package_stanza("placeholder", "1")])
                named = subprocess.run(
                    [
                        "apt-ftparchive",
                        "-o", "APT::FTPArchive::Release::Codename=trixie",
                        "-o", "APT::FTPArchive::Release::Suite=trixie",
                        "release", "dists/trixie",
                    ],
                    cwd=repo, check=True, capture_output=True, text=True,
                )
                (repo / "dists" / "trixie" / "Release").write_text(named.stdout)
            target = base / "target"
            debian = target / "etc/apt/sources.list.d"
            debian.mkdir(parents=True)
            (target / "etc/apt/sources.list").write_text(
                "deb cdrom:[Debian]/ trixie main\n"
                "deb file:/srv/example.invalid/unrelated trixie main\n"
                f"{ftp_line}\n"
                f"{ftp_options}\n"
                f"{ftp_src}\n"
                f"deb {PRODUCTION} trixie main\n"
                "# deb http://deb.debian.org/debian trixie-updates main\n"
            )
            (debian / "lan.sources").write_text(lan + "\n" + disabled)
            (debian / "mixed.sources").write_text(textwrap.dedent("""\
                Types: deb
                URIs: http://mirror.lan/debian file:/srv/unrelated
                Suites: trixie
                Components: main
                """))
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={
                    **os.environ,
                    "TARGET": str(target),
                    "DISC_APT_URI": f"file:{disc}",
                },
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            online_path = debian / "plebian-os-installer-online.list"
            online = online_path.read_text()
            disc_line = (
                "deb [signed-by=/etc/apt/keyrings/plebian-os-installer.gpg] "
                f"file:{disc} trixie main"
            )
            self.assertEqual(
                online,
                "\n".join([disc_line, ftp_line, ftp_options, ftp_src, ""]),
            )
            parts = debian / "plebian-os-installer-online.parts"
            copied = (parts / "lan.sources").read_text()
            self.assertEqual(copied, lan)
            self.assertIn("Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg", copied)
            self.assertFalse((parts / "mixed.sources").exists())
            for text in (online, copied):
                self.assertNotIn("deb.debian.org", text)
                self.assertNotIn("security.debian.org", text)
                self.assertNotIn("snapshot.debian.org", text)
                self.assertNotIn("non-free-firmware", text)
                self.assertNotIn("cdrom:", text)
                self.assertNotIn("example.invalid", text)
                self.assertNotIn(PRODUCTION, text)
                self.assertNotIn("trusted=yes", text)
                self.assertNotIn("Enabled", text)
            self.assertIn("check-valid-until=no", online)
            self.assertIn("ftp://ftp.example.org/debian", online)

            def local_only(text):
                kept_lines = []
                for line in text.splitlines(keepends=True):
                    if "ftp://" in line:
                        continue
                    line = line.replace("http://mirror.lan/debian", f"file:{mirror}")
                    line = line.replace(
                        "signed-by=/etc/apt/keyrings/plebian-os-installer.gpg",
                        "trusted=yes",
                    )
                    line = line.replace(
                        "Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg",
                        "Trusted: yes",
                    )
                    kept_lines.append(line)
                return "".join(kept_lines)

            root = apt_root(base)
            simulation = root / "etc/apt/sources.list"
            simulation.write_text(local_only(online))
            sim_parts = root / "etc/apt/lan-parts"
            sim_parts.mkdir()
            (sim_parts / "lan.sources").write_text(local_only(copied))
            simulated = simulation.read_text() + (sim_parts / "lan.sources").read_text()
            for scheme in ("http://", "https://", "ftp://"):
                self.assertNotIn(scheme, simulated)
            self.assertNotIn("deb.debian.org", simulated)
            self.assertNotIn("mirror.lan", simulated)
            self.assertNotIn("ftp.example.org", simulated)
            update = subprocess.run(
                apt_command(root, simulation, sim_parts, "update"),
                capture_output=True, text=True,
            )
            self.assertEqual(update.returncode, 0, update.stderr)
            targets = subprocess.run(
                [
                    "apt-get",
                    "-o", f"Dir={root}",
                    "-o", f"Dir::Etc::sourcelist={simulation}",
                    "-o", f"Dir::Etc::sourceparts={sim_parts}",
                    "indextargets",
                    "--format", "$(SITE)",
                ],
                capture_output=True, text=True, check=True,
            )
            sites = {
                line.strip().rstrip("/")
                for line in targets.stdout.splitlines()
                if line.strip()
            }
            self.assertEqual(sites, {f"file:{disc}", f"file:{mirror}"})

    def test_offline_solver_rejects_u4_dev_against_installed_u5(self):
        with tempfile.TemporaryDirectory(prefix="installer-solver-") as td:
            base = Path(td)
            disc = base / "disc"
            self._publish_fixtures(disc, base / "debian")
            root = apt_root(base)
            sourcelist = base / "disc.list"
            parts = base / "empty"
            parts.mkdir()
            sourcelist.write_text(f"deb [trusted=yes] file:{disc} trixie main\n")
            update = subprocess.run(
                apt_command(root, sourcelist, parts, "update"),
                capture_output=True, text=True,
            )
            self.assertEqual(update.returncode, 0, update.stderr)
            install = subprocess.run(
                apt_command(root, sourcelist, parts, "install", ["pleb-desktop"]),
                capture_output=True, text=True,
            )
            self.assertNotEqual(install.returncode, 0)
            combined = install.stderr + install.stdout
            self.assertIn(
                f"libc6-dev : Depends: libc6 (= {LIBC_OLD}) but {LIBC_NEW} is to be installed",
                combined,
            )
            self.assertNotIn(f"Inst libc6-dev ({LIBC_NEW}", install.stdout)
            policy = subprocess.run(
                [
                    "apt-cache",
                    "-o", f"Dir={root}",
                    "-o", f"Dir::Etc::sourcelist={sourcelist}",
                    "-o", f"Dir::Etc::sourceparts={parts}",
                    "policy", "libc6",
                ],
                capture_output=True, text=True, check=True,
            )
            self.assertIn(f"Installed: {LIBC_NEW}", policy.stdout)
            self.assertNotIn(f"Inst libc6-dev ({LIBC_NEW}", install.stdout)

    def test_online_solver_selects_libc6_dev_matching_the_installed_libc6(self):
        with tempfile.TemporaryDirectory(prefix="installer-solver-") as td:
            base = Path(td)
            disc = base / "disc"
            debian_repo = base / "debian"
            self._publish_fixtures(disc, debian_repo)
            target = base / "target"
            (target / "etc/apt/sources.list.d").mkdir(parents=True)
            result = subprocess.run(
                [str(HELPER), "prepare"],
                env={
                    **os.environ,
                    "TARGET": str(target),
                    "DISC_APT_URI": f"file:{disc}",
                    "DEBIAN_MIRROR_URI": f"file:{debian_repo}",
                    "DEBIAN_SECURITY_URI": f"file:{debian_repo}",
                },
                capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            product = target / "etc/apt/sources.list.d/plebian-os-installer-online.list"
            product_text = product.read_text()
            self.assertIn(f"file:{disc} trixie main", product_text)
            self.assertIn(f"file:{debian_repo} trixie-updates", product_text)
            self.assertIn(f"file:{debian_repo} trixie-security", product_text)
            self.assertIn("signed-by=", product_text)
            self.assertNotIn(PRODUCTION, product_text)
            simulation = base / "simulation.list"
            simulation.write_text(simulate_sources(product))
            root = apt_root(base)
            parts = target / "etc/apt/sources.list.d/plebian-os-installer-online.parts"
            update = subprocess.run(
                apt_command(root, simulation, parts, "update"),
                capture_output=True, text=True,
            )
            self.assertEqual(update.returncode, 0, update.stderr)
            install = subprocess.run(
                apt_command(root, simulation, parts, "install", ["pleb-desktop"]),
                capture_output=True, text=True,
            )
            self.assertEqual(install.returncode, 0, install.stderr)
            self.assertIn(f"Inst libc6-dev ({LIBC_NEW}", install.stdout)
            self.assertNotIn(f"Conf libc6 ({LIBC_OLD}", install.stdout)

    def _publish_fixtures(self, disc, debian_repo):
        publish_suite(disc, "trixie", [
            package_stanza("libc6", LIBC_OLD),
            package_stanza("libc6-dev", LIBC_OLD, f"libc6 (= {LIBC_OLD})"),
            package_stanza("pleb-desktop", "0.2.4~alpha3+ask8", "libc6-dev"),
        ])
        publish_suite(debian_repo, "trixie", [])
        publish_suite(debian_repo, "trixie-updates", [])
        publish_suite(debian_repo, "trixie-security", [
            package_stanza("libc6", LIBC_NEW),
            package_stanza("libc6-dev", LIBC_NEW, f"libc6 (= {LIBC_NEW})"),
        ])

    def _run_branch(
        self, *, offline, update_rc, install_rc, succeeds, prepare_rc=0, upgrade_rc=0,
        disc_bytes=b"interactive-v1\n", target_bytes=b"interactive-v1\n",
    ):
        with tempfile.TemporaryDirectory(prefix="installer-branch-") as td:
            base = Path(td)
            target = base / "target"
            (target / "etc/plebian-os").mkdir(parents=True)
            (target / "etc/apt/sources.list.d").mkdir(parents=True)
            (target / "var/empty").mkdir(parents=True)
            disc_profile = base / "disc-identity-profile"
            if disc_bytes is not None:
                disc_profile.write_bytes(disc_bytes)
            if target_bytes is not None:
                (target / "etc/plebian-os/identity-profile").write_bytes(target_bytes)
            exact = "plebian-os-image-files+" + hashlib.sha256(
                disc_bytes if disc_bytes is not None else b"").hexdigest()
            if offline:
                (target / "etc/plebian-os/offline-install").write_text(
                    "PLEBIAN_OS_OFFLINE_INSTALL=1\n"
                )
            log = base / "apt.log"
            sentinel = base / "after-apt"
            bindir = base / "bin"
            bindir.mkdir()
            stub = bindir / "in-target"
            stub.write_text(textwrap.dedent(f"""\
                #!/bin/sh
                printf '%s\\n' "$*" >> {log}
                case "$1 $2" in
                    "apt-get update") exit {update_rc} ;;
                    "apt-get install") exit {install_rc} ;;
                    "apt-get upgrade") exit {upgrade_rc} ;;
                esac
                exit 0
                """))
            stub.chmod(0o755)
            helper = HELPER
            if prepare_rc:
                helper = base / "prepare-fails"
                helper.write_text("#!/bin/sh\nexit 1\n")
                helper.chmod(0o755)
            snippet = apt_snippet(PRESEED.read_text())
            snippet = snippet.replace(
                "/cdrom/plebian-os/identity-profile", str(disc_profile),
            )
            snippet = snippet.replace(
                "/cdrom/plebian-os/plebian-os-installer-apt", str(helper),
            )
            snippet = snippet.replace("/target", str(target))
            script = base / "run.sh"
            script.write_text("set -eu\n" + snippet + f"\ntouch {sentinel}\n")
            result = subprocess.run(
                ["/bin/sh", str(script)],
                env={**os.environ, "PATH": f"{bindir}:{os.environ['PATH']}", "TARGET": str(target)},
                capture_output=True, text=True,
            )
            recorded = log.read_text() if log.exists() else ""
            online_path = target / "etc/apt/sources.list.d/plebian-os-installer-online.list"
            online = online_path.read_text() if online_path.exists() else ""
            if succeeds:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue(sentinel.exists())
                self.assertIn(" ".join([*PACKAGES, exact]), recorded)
                self.assertNotRegex(recorded, r"plebian-os-image-files( |$)")
            else:
                self.assertNotEqual(result.returncode, 0, recorded or result.stderr)
                self.assertFalse(sentinel.exists())
            if offline and succeeds:
                self.assertIn("Dir::Etc::sourceparts=/var/empty", recorded)
                self.assertIn(
                    "Dir::Etc::sourcelist=/etc/apt/sources.list.d/plebian-os-installer.list",
                    recorded,
                )
                self.assertFalse(online_path.exists())
                self.assertNotIn(PRODUCTION, recorded)
            return {
                "log": recorded,
                "online": online,
                "sentinel": sentinel.exists(),
                "install_before_failure": recorded,
            }


if __name__ == "__main__":
    unittest.main()
