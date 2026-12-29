"""Exercise the one-way converter in a temporary root with inert curl, apt and systemd."""
from contextlib import redirect_stderr, redirect_stdout
from importlib.machinery import SourceFileLoader
from importlib.util import module_from_spec, spec_from_loader
import errno
import hashlib
import io
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import unittest
from unittest.mock import patch


REPO = Path(__file__).resolve().parents[1]
SCRIPT = REPO / "provision/plebian-os-convert-0.2.3"
loader = SourceFileLoader("convert_023", str(SCRIPT))
converter = module_from_spec(spec_from_loader(loader.name, loader))
loader.exec_module(converter)
KEY = (REPO / "debian/keyring/plebian-archive-keyring.gpg").read_bytes()
MARKER = "usr/local/share/plebian-os/VERSION"
UPDATER = "usr/local/bin/plebian-os-update"
SOURCE = "etc/apt/sources.list.d/plebian.sources"


class Convert023Tests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.write(MARKER, b"0.2.3\n")
        self.write(UPDATER, b"old updater")
        self.calls = []
        self.download = KEY
        self.fail = None

    def write(self, relative, data):
        path = self.root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        path.chmod(0o644)
        return path

    def run_command(self, argv, **kwargs):
        self.assertTrue(kwargs["check"])
        self.calls.append(argv)
        if argv[0] == "/usr/bin/curl":
            self.assertEqual(argv[-1], "https://itsmygithubacct.github.io/plebian-apt/plebian-archive-keyring.gpg")
            return subprocess.CompletedProcess(argv, 0, stdout=self.download)
        if argv[0] == "/usr/bin/apt-get":
            self.assertEqual((self.root / UPDATER).read_bytes(), b"old updater")
            self.assertEqual((self.root / converter.KEY).read_bytes(), KEY)
            source = (self.root / SOURCE).read_text().splitlines()
            self.assertIn("URIs: https://itsmygithubacct.github.io/plebian-apt", source)
            release = (SCRIPT.parents[1] / "VERSION").read_text().strip()
            packaged_source = SCRIPT.parents[1] / "debian" / f"plebian-{release}.sources"
            self.assertEqual(source, packaged_source.read_text().splitlines())
            self.assertIn(f"Suites: {release}", source)
            self.assertIn("Components: main", source)
            self.assertIn("Signed-By: /usr/share/keyrings/plebian-archive-keyring.gpg", source)
            if self.fail in argv:
                raise subprocess.CalledProcessError(100, argv)
        else:
            self.assertEqual(argv, ["/usr/bin/systemctl", "daemon-reload"])
        return subprocess.CompletedProcess(argv, 0)

    def test_cli_requires_explicit_backup_acknowledgement_before_access(self):
        for argv in ([], ["--acknowledge"]):
            with self.subTest(argv=argv), patch.object(converter, "convert") as convert:
                output = io.StringIO()
                with redirect_stderr(output), patch.object(converter.os, "geteuid") as uid:
                    with self.assertRaises(SystemExit) as caught:
                        converter.main(argv)
                self.assertEqual(caught.exception.code, 2)
                uid.assert_not_called()
                convert.assert_not_called()
                if not argv:
                    for text in ("backup or VM snapshot", "no transactional rollback", "--acknowledge-backup"):
                        self.assertIn(text, output.getvalue())

    def test_acknowledged_cli_requires_root(self):
        with redirect_stderr(io.StringIO()), patch.object(converter.os, "geteuid", return_value=1000):
            with patch.object(converter, "convert") as convert, self.assertRaises(SystemExit) as caught:
                converter.main(["--acknowledge-backup"])
            self.assertEqual(caught.exception.code, 1)
            convert.assert_not_called()

    def test_install_then_retire_only_repository_files(self):
        owned = (UPDATER, "usr/local/bin/plebian-os-select-closure", "usr/local/bin/plebian-os-nvidia-driver",
                 "usr/local/sbin/plebian-os-source-carrier", "usr/local/sbin/plebian-os-provision",
                 "usr/local/libexec/plebian-os/native_runtime.py", "usr/local/share/plebian-os/ollama-release.env",
                 "usr/local/share/plebian-os/wallpapers/plebian-os.png",
                 "usr/local/share/doc/plebian-os/installer/ATTRIBUTION.md")
        for name in owned[1:]:
            self.write(name, b"old OS copy")
        preserved = ("home/pleb/.config/pleb/settings", "home/pleb/.local/share/kilix/apps/demo",
                     "home/pleb/.local/gpu_terminal/plebian-os/.git/HEAD",
                     "srv/old-checkout/.git/config", "etc/pleb/session.env",
                     "etc/apt/preferences.d/plebian-os-qt-runtime", "etc/systemd/system/plebian-os-firstboot.service",
                     "usr/local/bin/plebian-os-custom", "usr/local/bin/zell",
                     "usr/local/share/plebian-os/default-models.tar.xz", "usr/local/share/kilix-zell/app",
                     "usr/local/share/doc/plebian-os/installer/operator-note", "usr/local/libexec/plebian-os/custom.py")
        for name in preserved:
            self.write(name, name.encode()).chmod(0o640)
        linked = self.root / "usr/local/sbin/plebian-os-passwd"
        linked.symlink_to(self.root / preserved[0])
        helper = b"stock 0.2.3 Zell helper"
        self.write("usr/local/sbin/install-zell-runtime.py", helper).chmod(0o755)
        self.write("usr/local/share/plebian-os/zell-runtime.json", b"release pin")
        self.write("usr/local/share/doc/plebian-os/espeak-ng/espeakng-loader-0.2.4-LICENSE", b"retain licence")

        with patch.object(converter, "ZELL_SHA256", hashlib.sha256(helper).hexdigest()):
            converter.convert(self.root, self.run_command)

        self.assertEqual([call[0] for call in self.calls], ["/usr/bin/curl", "/usr/bin/apt-get", "/usr/bin/apt-get"])
        self.assertEqual(self.calls[1][-1], "update")
        for arg in ("install", "--no-remove", "plebian-archive-keyring", "plebian-os-firstboot",
                    "plebian-os-tools", "task-pleb-desktop"):
            self.assertIn(arg, self.calls[2])
        for name in (*owned, MARKER, linked, "usr/local/sbin/install-zell-runtime.py",
                     "usr/local/share/plebian-os/zell-runtime.json",
                     "usr/local/share/doc/plebian-os/espeak-ng/espeakng-loader-0.2.4-LICENSE"):
            self.assertFalse(os.path.lexists(self.root / name), name)
        for name in preserved:
            path = self.root / name
            self.assertEqual(path.read_bytes(), name.encode())
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o640)
        self.assertEqual((self.root / "usr/sbin/install-zell-runtime.py").read_bytes(), helper)
        self.assertEqual(stat.S_IMODE((self.root / "usr/sbin/install-zell-runtime.py").stat().st_mode), 0o755)
        self.assertEqual((self.root / "usr/share/plebian-os/zell-runtime.json").read_bytes(), b"release pin")
        self.assertEqual((self.root / "usr/share/plebian-os/notices/espeak-ng/espeakng-loader-0.2.4-LICENSE").read_bytes(),
                         b"retain licence")
        self.assertEqual(stat.S_IMODE((self.root / "usr/share/plebian-os/notices/espeak-ng").stat().st_mode), 0o755)

    def checkout_install(self):
        """The parts of a 0.2.3 checkout installation that outrank its packages."""
        home = self.root / "home/pleb"
        source = home / ".local/gpu_terminal/sources"
        for name in converter.CHECKOUTS:
            self.write((source / name / "main.py").relative_to(self.root), name.encode())
        self.write("home/pleb/.local/gpu_terminal/sources/kilix-desktops/kilix-land-desktop/main.py", b"no package")
        commands = {"kilix-temps": f"#!/bin/sh\n# Generated\nexec python3 '{source}/kilix-desktops/kilix-tui-utils/t.py' \"$@\"\n",
                    "kilix-llm": f"#!/bin/sh\nexec '{home}/.local/gpu_terminal/kilix/sources/kilix-llm/kilix-llm' \"$@\"\n",
                    "my-script": f"#!/bin/sh\n# mine\ncd /tmp\necho one\n{source}/kilix/kilix --version\n"}
        for name, text in commands.items():
            self.write(f"home/pleb/.local/bin/{name}", text.encode())
        bin_ = home / ".local/bin"
        (bin_ / "tb").symlink_to(source / ".tmux-tui-sources/main.py")
        (bin_ / "kilix-tts").symlink_to(home / ".local/gpu_terminal/kilix/data/voice/kilix-tts")
        self.write("home/pleb/.local/gpu_terminal/kilix/build/current/kitty", b"0.2.3 engine")
        self.write("home/pleb/.local/gpu_terminal/kilix/state/fork-built-ref", f"{source}/kilix\tabc123\n".encode())
        for name in converter.CHECKOUT_COPIES:
            self.write(name, b"0.2.3 copy")
        local = self.root / "usr/local/bin"
        for name, target in {"kilix": source / "kilix/kilix", "pleb": source / "pleb/bin/pleb",
                             "tb": bin_ / "tb", "tmux-tui": "/opt/operator/tmux-tui",
                             "kilix-tts": bin_ / "kilix-tts"}.items():
            (local / name).symlink_to(target)
        self.write("usr/local/bin/ollama",
                   b'#!/bin/sh\nset -eu\nexec /usr/lib/plebian-os/ollama/ollama-0.32.14/usr/bin/ollama "$@"\n')
        wants = self.root / converter.SECRETS_WANTS
        wants.parent.mkdir(parents=True)
        wants.symlink_to("/usr/local/lib/systemd/user/kilix-secrets.socket")
        self.settings = "".join(
            f'if [ -z "${{{name}+x}}" ]; then {name}={value}; fi\n' for name, value in (
                ("GPU_TERMINAL_SOURCE_HOME", source), ("PLEB_DIR", source / "pleb"),
                ("KILIX_DIR", source / "kilix"), ("KILIX", source / "kilix/kilix")))
        self.settings += "PLEBIAN_UPGRADE_SENTINEL=keep-me\n"
        self.write(converter.SESSION_ENV, self.settings.encode())
        self.write(converter.CLOSURE_ENV, b"KILIX_REF=old\n")
        return home, source

    def convert_as_user(self, home):
        """Convert, running the user's own step in this process with HOME set."""
        def run(argv, **kwargs):
            if argv[0] != "/usr/sbin/runuser":
                return self.run_command(argv, **kwargs)
            self.assertTrue(kwargs["check"])
            self.assertEqual(argv[1:5], ["-u", converter.pwd.getpwuid(os.getuid()).pw_name, "--", "/usr/bin/python3"])
            self.assertEqual(argv[6], str(SCRIPT))
            with patch.dict(os.environ, HOME=str(home)), redirect_stdout(io.StringIO()):
                converter.main(argv[7:])
            return subprocess.CompletedProcess(argv, 0)

        account = converter.pwd.getpwuid(os.getuid())
        entry = converter.pwd.struct_passwd((account.pw_name, "x", 1000, 1000, "", str(home), "/bin/bash"))
        with patch.object(converter.pwd, "getpwuid", return_value=entry):
            converter.convert(self.root, run)

    def test_packages_replace_the_checkout_installation(self):
        home, source = self.checkout_install()
        self.convert_as_user(home)
        gone = (*converter.CHECKOUT_COPIES, converter.SECRETS_WANTS, converter.CLOSURE_ENV, converter.OLLAMA,
                *(f"usr/local/bin/{name}" for name in ("kilix", "pleb", "tb")))
        for name in gone:
            self.assertFalse(os.path.lexists(self.root / name), name)
        # Links to something else, and the voice runtime, are not ours to remove.
        for name in ("tmux-tui", "kilix-tts"):
            self.assertTrue((self.root / "usr/local/bin" / name).is_symlink(), name)
        settings = self.root / converter.SESSION_ENV
        self.assertEqual(settings.read_text(),
                         self.settings.replace(f"KILIX={source}/kilix/kilix;", "KILIX=/usr/bin/kilix;"))
        self.assertEqual(stat.S_IMODE(settings.stat().st_mode), 0o644)
        self.assertEqual((self.root / "etc/pleb/closure.env.0.2.3").read_bytes(), b"KILIX_REF=old\n")

        aside = source.with_name("sources-0.2.3")
        for name in converter.CHECKOUTS:
            self.assertFalse((source / name).exists(), name)
            self.assertEqual((aside / name / "main.py").read_text(), name)
        self.assertFalse((home / ".local/gpu_terminal/kilix/build").exists())
        self.assertEqual((aside / "kilix-build/current/kitty").read_bytes(), b"0.2.3 engine")
        self.assertTrue((source / "kilix-desktops/kilix-land-desktop/main.py").is_file())
        self.assertEqual(sorted(path.name for path in (aside / "local-bin").iterdir()), ["kilix-temps", "tb"])
        self.assertEqual(sorted(path.name for path in (home / ".local/bin").iterdir()),
                         ["kilix-llm", "kilix-tts", "my-script"])

    def test_stock_settings_move_to_the_package_and_edited_ones_stay(self):
        pin, greeter, portals = converter.STOCK_SETTINGS
        stock = (b"Package: libqt5gui5t64\nPin: version 5.15.15+dfsg-6+deb13u1+plebianrc6.1\nPin-Priority: 1001\n\n"
                 b"Package: libqt6gui6\nPin: version 6.8.2+dfsg-9+deb13u2+plebianrc6.1\nPin-Priority: 1001\n\n")
        self.write(converter.QT_HOOK, converter.QT_HOOK_BYTES)
        self.write(pin, stock)
        self.write(greeter, b"edited by the operator")
        self.write(portals, b"stock, without a new version")
        for name in (pin, greeter):
            self.write(f"{name}.dpkg-dist", b"packaged")
        with patch.dict(converter.STOCK_SETTINGS, {portals: hashlib.sha256(b"stock, without a new version").hexdigest()}):
            converter.convert(self.root, self.run_command)
        self.assertFalse((self.root / converter.QT_HOOK).exists())
        self.assertEqual((self.root / pin).read_bytes(), b"packaged")
        self.assertFalse((self.root / f"{pin}.dpkg-dist").exists())
        self.assertEqual((self.root / greeter).read_bytes(), b"edited by the operator")
        self.assertTrue((self.root / f"{greeter}.dpkg-dist").exists())
        self.assertEqual((self.root / portals).read_bytes(), b"stock, without a new version")

    def test_an_edited_apt_hook_is_kept(self):
        self.write(converter.QT_HOOK, b"# operator\n" + converter.QT_HOOK_BYTES)
        with redirect_stderr(io.StringIO()) as said:
            converter.convert(self.root, self.run_command)
        self.assertIn("93plebian-os-qt-runtime was edited", said.getvalue())
        self.assertTrue((self.root / converter.QT_HOOK).exists())

    def test_operator_choices_outside_the_checkouts_are_kept(self):
        home, source = self.checkout_install()
        own = self.settings.replace(f"KILIX={source}/kilix/kilix;", "KILIX=/opt/kilix/kilix;")
        self.write(converter.SESSION_ENV, own.encode())
        self.write(converter.OLLAMA, b"\x7fELF an operator's own Ollama")
        self.write("home/pleb/.local/gpu_terminal/kilix/state/fork-built-ref", b"/srv/my-kilix\tabc123\n")
        self.convert_as_user(home)
        self.assertTrue((home / ".local/gpu_terminal/kilix/build/current/kitty").is_file())
        self.assertEqual((self.root / converter.SESSION_ENV).read_text(), own)
        self.assertTrue((self.root / converter.OLLAMA).is_file())

    def test_checkouts_already_set_aside_are_not_overwritten(self):
        home, source = self.checkout_install()
        kept = self.write("home/pleb/.local/gpu_terminal/sources-0.2.3/kilix/main.py", b"earlier copy")
        with self.assertRaisesRegex(ValueError, "already exists"):
            self.convert_as_user(home)
        self.assertEqual(kept.read_bytes(), b"earlier copy")
        self.assertEqual((source / "kilix/main.py").read_bytes(), b"kilix")
        self.assertTrue((self.root / MARKER).is_file())

    def two_file_systems(self):
        """Refuse a rename into another folder, as the kernel does between file systems."""
        rename = Path.rename

        def across(old, new):
            if old.parent != Path(new).parent:
                raise OSError(errno.EXDEV, "Invalid cross-device link")
            return rename(old, new)
        return patch.object(Path, "rename", across)

    def test_a_home_on_two_file_systems_converts_the_same_way(self):
        home, source = self.checkout_install()
        module = self.write("home/pleb/.local/gpu_terminal/kilix/build/go/mod/file.go", b"read-only module").parent
        module.chmod(0o555)
        self.addCleanup(lambda: [path.chmod(0o755) for path in self.root.rglob("mod")])
        with self.two_file_systems():
            self.convert_as_user(home)
        aside = source.with_name("sources-0.2.3")
        for name in converter.CHECKOUTS:
            self.assertFalse((source / name).exists(), name)
            self.assertEqual((aside / name / "main.py").read_text(), name)
        self.assertEqual((aside / "kilix-build/go/mod/file.go").read_bytes(), b"read-only module")
        self.assertEqual(os.readlink(aside / "local-bin/tb"), str(source / ".tmux-tui-sources/main.py"))
        self.assertEqual(sorted(path.name for path in (home / ".local/bin").iterdir()),
                         ["kilix-llm", "kilix-tts", "my-script"])
        self.assertEqual([path for path in home.rglob("*") if path.name.endswith((".part", ".moved"))], [])
        self.assertFalse((self.root / MARKER).exists())

    def test_a_workspace_linked_from_another_drive(self):
        """0.2.3 then wrote the drive's own path into the commands and links it made."""
        home, source = self.checkout_install()
        workspace, drive = home / ".local/gpu_terminal", self.root / "drive/gpu_terminal"
        drive.parent.mkdir()
        workspace.rename(drive)
        workspace.symlink_to(drive)
        real = drive / "sources"
        for command in (home / ".local/bin/kilix-temps", drive / "kilix/state/fork-built-ref"):
            command.write_text(command.read_text().replace(str(source), str(real)))
        for link, target in ((self.root / "usr/local/bin/kilix", real / "kilix/kilix"),
                             (self.root / "usr/local/bin/pleb", real / "pleb/bin/pleb"),
                             (home / ".local/bin/tb", real / ".tmux-tui-sources/main.py")):
            link.unlink()
            link.symlink_to(target)
        (home / ".local/bin/kilix-relative").symlink_to("../gpu_terminal/sources/kilix/kilix")
        with self.two_file_systems():
            self.convert_as_user(home)
        for name in ("kilix", "pleb", "tb"):
            self.assertFalse(os.path.lexists(self.root / "usr/local/bin" / name), name)
        self.assertIn("KILIX=/usr/bin/kilix;", (self.root / converter.SESSION_ENV).read_text())
        aside = drive / "sources-0.2.3"
        self.assertEqual((aside / "kilix/main.py").read_text(), "kilix")
        self.assertEqual((aside / "kilix-build/current/kitty").read_bytes(), b"0.2.3 engine")
        self.assertEqual(sorted(path.name for path in (aside / "local-bin").iterdir()),
                         ["kilix-relative", "kilix-temps", "tb"])

    def test_a_link_to_another_users_folder_is_refused(self):
        self.checkout_install()
        stat_of = os.stat

        def other_owner(path, **kwargs):
            info = stat_of(path, **kwargs)
            if not str(path).endswith("gpu_terminal/sources"):
                return info
            return os.stat_result((*info[:4], info.st_uid + 1, *info[5:10]))
        with patch.object(converter.os, "stat", other_owner), self.assertRaisesRegex(ValueError, "different users"):
            converter.convert(self.root, self.run_command)
        self.assertEqual(self.calls, [])

    def test_an_interrupted_copy_between_file_systems_can_be_repeated(self):
        home, source = self.checkout_install()
        copytree = converter.shutil.copytree

        def full_disk(old, new, **kwargs):
            copytree(old, new, **kwargs)
            raise OSError(errno.ENOSPC, "No space left on device")
        with self.two_file_systems():
            with patch.object(converter.shutil, "copytree", full_disk), self.assertRaisesRegex(OSError, "No space"):
                self.convert_as_user(home)
            self.assertEqual((source / "kilix/main.py").read_bytes(), b"kilix")
            self.assertFalse((source.with_name("sources-0.2.3") / "kilix").exists())
            self.assertTrue((self.root / MARKER).is_file())
            self.write(UPDATER, b"old updater")  # the fixture's apt looks for it; the first run removed it
            self.convert_as_user(home)
        self.assertEqual((source.with_name("sources-0.2.3") / "kilix/main.py").read_bytes(), b"kilix")
        self.assertFalse((self.root / MARKER).exists())

    def test_replaced_local_copies_are_kept_for_the_owner(self):
        home, _source = self.checkout_install()
        edited = "usr/local/share/pleb/openbox/rc.xml"
        self.write(edited, b"my own key bindings")
        (self.root / "usr/local/bin/pleb-session").chmod(0o755)
        self.convert_as_user(home)
        kept = self.root / converter.KEPT_COPIES
        self.assertFalse((self.root / edited).exists())
        self.assertEqual((kept / edited).read_bytes(), b"my own key bindings")
        self.assertEqual(stat.S_IMODE((kept / "usr/local/bin/pleb-session").stat().st_mode), 0o755)

    def test_session_settings_it_cannot_change_are_refused_before_apt(self):
        home, source = self.checkout_install()
        name = "GPU_TERMINAL_SOURCE_HOME"
        managed = f'if [ -z "${{{name}+x}}" ]; then {name}={source}; fi'
        for text in (self.settings + f"KILIX={source}/kilix/kilix\n", self.settings + f"export KILIX={source}/kilix/kilix\n",
                     self.settings.replace(managed, f"{name}={source}")):
            with self.subTest(text=text[-120:]):
                self.write(converter.SESSION_ENV, text.encode())
                with self.assertRaisesRegex(ValueError, "in a way this program cannot change"):
                    self.convert_as_user(home)
                self.assertEqual(self.calls, [])
                self.assertTrue((source / "kilix/main.py").is_file())
        self.write(converter.SESSION_ENV, (self.settings + "# KILIX=/my/note\n").encode())
        self.convert_as_user(home)
        self.assertFalse((self.root / MARKER).exists())

    def test_conversion_keeps_the_helper_installed_by_apt(self):
        legacy = self.write(converter.ZELL_HELPER, b"stock 0.2.3 Zell helper")
        packaged = converter.ISO_COPIES[converter.ZELL_HELPER]
        packaged_bytes = (REPO / "provision/install-zell-runtime.py").read_bytes()

        def apt_install(argv, **kwargs):
            result = self.run_command(argv, **kwargs)
            if argv[0] == "/usr/bin/apt-get" and "install" in argv:
                self.write(packaged, packaged_bytes).chmod(0o755)
            return result

        legacy_digest = hashlib.sha256(legacy.read_bytes()).hexdigest()
        with patch.object(converter, "ZELL_SHA256", legacy_digest):
            converter.convert(self.root, apt_install)

        self.assertFalse(legacy.exists())
        self.assertEqual((self.root / packaged).read_bytes(), packaged_bytes)
        self.assertEqual(stat.S_IMODE((self.root / packaged).stat().st_mode), 0o755)

    def test_conversion_preserves_a_custom_legacy_zell_helper(self):
        legacy = self.write(converter.ZELL_HELPER, b"operator helper")
        packaged = self.write(converter.ISO_COPIES[converter.ZELL_HELPER], b"new helper")
        with self.assertRaisesRegex(ValueError, "differs from the shipped helper"):
            converter.convert(self.root, self.run_command)
        self.assertEqual(legacy.read_bytes(), b"operator helper")
        self.assertEqual(packaged.read_bytes(), b"new helper")
        self.assertTrue((self.root / MARKER).is_file())

    def test_package_failure_preserves_legacy_files_and_acknowledged_retry_works(self):
        for phase in ("update", "install"):
            self.calls.clear()
            self.fail = phase
            with self.subTest(phase=phase), self.assertRaises(subprocess.CalledProcessError):
                converter.convert(self.root, self.run_command)
            self.assertEqual((self.root / UPDATER).read_bytes(), b"old updater")
            self.assertEqual((self.root / MARKER).read_bytes(), b"0.2.3\n")
            if phase == "update":
                self.assertFalse(any("install" in call for call in self.calls))
        self.calls.clear()
        self.fail = None
        converter.convert(self.root, self.run_command)
        self.assertEqual(self.calls[0][0], "/usr/bin/apt-get")
        self.assertFalse((self.root / UPDATER).exists())

    def test_foreign_version_and_wrong_key_are_refused_before_apt(self):
        self.write(MARKER, b"0.2.2\n")
        with self.assertRaisesRegex(ValueError, "0.2.3"):
            converter.convert(self.root, self.run_command)
        self.assertEqual(self.calls, [])
        self.write(MARKER, b"0.2.3\n")
        self.download = b"wrong signing key"
        with self.assertRaisesRegex(ValueError, "pinned release key"):
            converter.convert(self.root, self.run_command)
        self.assertEqual([call[0] for call in self.calls], ["/usr/bin/curl"])
        self.assertFalse((self.root / converter.KEY).exists())
        self.assertFalse((self.root / SOURCE).exists())
        self.assertTrue((self.root / UPDATER).exists())

    def test_existing_apt_source_and_symlink_targets_are_preserved(self):
        outside = self.write("home/pleb/source", b"operator configuration")
        existing = self.write(SOURCE, b"operator configuration")
        for is_link in (False, True):
            if is_link:
                existing.unlink()
                existing.symlink_to(outside)
            with self.subTest(is_link=is_link), self.assertRaises((OSError, ValueError)):
                converter.convert(self.root, self.run_command)
            self.assertEqual(existing.read_bytes(), b"operator configuration")
            self.assertEqual(existing.is_symlink(), is_link)
            self.assertFalse(any(call[0] == "/usr/bin/apt-get" for call in self.calls))
            self.assertTrue((self.root / UPDATER).exists())

    def test_stock_unit_keeps_enablement_and_retries_failed_daemon_reload(self):
        stock = b"[Service]\nExecStart=/usr/local/sbin/plebian-os-firstboot-attempt\n"
        unit = self.write(converter.FIRSTBOOT, stock)
        wants = unit.parent / "multi-user.target.wants" / unit.name
        wants.parent.mkdir()
        wants.symlink_to("../" + unit.name)

        def fail_reload(argv, **kwargs):
            result = self.run_command(argv, **kwargs)
            if argv[0] == "/usr/bin/systemctl":
                raise subprocess.CalledProcessError(1, argv)
            return result

        with patch.object(converter, "STOCK_FIRSTBOOT_SHA256", hashlib.sha256(stock).hexdigest()):
            with self.assertRaises(subprocess.CalledProcessError):
                converter.convert(self.root, fail_reload)
            self.assertEqual(os.readlink(unit), "/usr/lib/systemd/system/plebian-os-firstboot.service")
            self.assertEqual(os.readlink(wants), "../" + unit.name)
            self.assertTrue((self.root / MARKER).is_file())
            self.calls.clear()
            converter.convert(self.root, self.run_command)
        self.assertEqual(self.calls[-1], ["/usr/bin/systemctl", "daemon-reload"])
        self.assertFalse((self.root / MARKER).exists())

    def test_admin_firstboot_mask_is_preserved(self):
        unit = self.root / converter.FIRSTBOOT
        unit.parent.mkdir(parents=True)
        unit.symlink_to("/dev/null")
        converter.convert(self.root, self.run_command)
        self.assertEqual(os.readlink(unit), "/dev/null")
        self.assertFalse(any(call[0] == "/usr/bin/systemctl" for call in self.calls))

    def test_conflicting_iso_destination_keeps_both_copies(self):
        source = self.write("usr/local/share/plebian-os/zell-runtime.json", b"old release pin")
        target = self.write("usr/share/plebian-os/zell-runtime.json", b"operator pin")
        with self.assertRaisesRegex(ValueError, "preserving"):
            converter.convert(self.root, self.run_command)
        self.assertEqual(target.read_bytes(), b"operator pin")
        self.assertEqual(source.read_bytes(), b"old release pin")
        self.assertTrue((self.root / MARKER).exists())

    def test_foreign_tree_inside_a_legacy_path_is_preserved(self):
        leaf = self.write("home/pleb/tree/plebian-os-provision", b"operator copy")
        (self.root / "usr/local/sbin").symlink_to(leaf.parent, target_is_directory=True)
        with self.assertRaises(OSError):
            converter.convert(self.root, self.run_command)
        self.assertEqual(leaf.read_bytes(), b"operator copy")
        self.assertTrue((self.root / MARKER).exists())
        (self.root / "usr/local/sbin").unlink()
        child = self.write("usr/local/sbin/plebian-os-provision/child", b"directory contents")
        with self.assertRaisesRegex(ValueError, "preserving"):
            converter.convert(self.root, self.run_command)
        self.assertEqual(child.read_bytes(), b"directory contents")
        self.assertTrue((self.root / MARKER).exists())

    def test_package_map_installs_the_executable_in_sbin(self):
        rows = [line.split() for line in (REPO / "debian/install-map").read_text().splitlines()
                if line.startswith("plebian-os-tools") and SCRIPT.name in line]
        self.assertEqual(rows, [["plebian-os-tools", "0755", "provision/" + SCRIPT.name, "/usr/sbin/" + SCRIPT.name]])
        self.assertTrue(SCRIPT.stat().st_mode & stat.S_IXUSR)


if __name__ == "__main__":
    unittest.main()
