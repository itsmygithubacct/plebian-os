"""Check both first-boot paths using the provisioner's shell and a temporary root."""
from pathlib import Path
import subprocess
import tempfile
import unittest


PROVISION = Path(__file__).resolve().parents[1] / "provision/plebian-os-provision.sh"
SOURCE = PROVISION.read_text()


def section(start, end):
    begin = SOURCE.index("\n" + start) + 1
    return SOURCE[begin:SOURCE.index("\n" + end, begin)] + "\n"


INSTALL = section('PLEB_LAUNCHER="$PLEB_DIR/bin/pleb"', "disable_audio_holding_user_units\n")
CHECKS_AND_ENGINE = section('if [ "$DRY_RUN" != 1 ] && [ "$PACKAGED_PLEB" = 0 ]; then',
                            "seed_selected_desktop_wallpaper_state\n")
AUTOLOGIN = section('if [ "$PACKAGED_PLEB" = 1 ]; then\n    # This command edits', "# Passwordless sudo for the owner.")
SETUP = r'''
source "$1"
APT_ETC_ROOT="$2/etc"
PLEBIAN_OS_DATADIR="$2/share/plebian-os"
PLEBIAN_OS_BINDIR="$2/bin"
PLEBIAN_OS_LIBEXECDIR="$2/libexec"
PACKAGED_KILIX_HOME="$2/share/kilix"
PLEB_DIR="$2/pleb"
KILIX_DIR="$2/kilix"
PLEBIAN_OS_DIR="$2/os"
KILIX_DATA_HOME="$2/data"
KILIX_STATE_DIRECTORY="$2/state"
USER_HOME="$2/user"
SUDOERS="$2/sudoers"
TARGET_USER=desktop
PLEB_REF=test-pin
DRY_RUN="$TEST_DRY_RUN"
install_env=(TEST_ENV=shared)
dpkg-query() {
    [ "$1" = -W ] && [ "$2" = -f ] && [ "$3" = '${db:Status-Status}' ] || return 1
    case "$4" in
        pleb) printf '%s' "$PLEB_STATUS" ;;
        kilix) printf '%s' "$KILIX_STATUS" ;;
        kilix-needle) printf '%s' "$NEEDLE_STATUS" ;;
        *) return 1 ;;
    esac
}
as_user() { printf 'as_user %s\n' "$*"; }
update_pleb_checkout() { echo update_pleb_checkout; }
checkout_pinned_ref() { echo checkout_pinned_ref; }
visudo() { [ -s "$SUDOERS" ]; }
install_kilix_needle() { echo needle-called; }
install_kilix_claudex() { echo claudex-called; }
install_kilix_llm() { echo llm-called; }
install_neuronte() { echo neuronte-called; }
build_kilix_fork() { echo checkout-build-called; }
pin_remembered_session() { echo pin-session; }
'''


class PackagedFirstbootTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        for name in ("bin/pleb", "bin/kilix"):
            path = self.root / name
            path.parent.mkdir(exist_ok=True)
            path.write_text('#!/bin/sh\ncase "$1" in\n'
                            '    --version) echo "pleb 0.2.3" ;;\n'
                            '    --kilix-version) echo "0.2.3" ;;\n'
                            '    *) printf "package command %s\\n" "$*" ;;\n'
                            'esac\n')
            path.chmod(0o755)
        stage = self.root / "os/provision/install-image-models.py"
        stage.parent.mkdir(parents=True)
        stage.write_text('import sys\nprint("Paradee stage", *sys.argv[1:])\n')
        installed = self.root / "libexec/image-models/install-image-models.py"
        installed.parent.mkdir(parents=True)
        installed.write_text(stage.read_text())
        installed.with_name("install-default-models.py").touch()
        packaged_models = self.root / "share/kilix/config/default_models.py"
        packaged_models.parent.mkdir(parents=True)
        packaged_models.touch()

    def shell(self, body, *, pleb="installed", kilix="installed", needle="installed", dry=False):
        return subprocess.run(
            ["/bin/bash", "-c", SETUP + body, "test-packaged-firstboot", str(PROVISION), str(self.root)],
            env={"PATH": "/usr/bin:/bin", "TMPDIR": str(self.root), "PLEBIAN_OS_PROVISION_LIB_ONLY": "1",
                 "PLEB_STATUS": pleb, "KILIX_STATUS": kilix, "NEEDLE_STATUS": needle,
                 "TEST_DRY_RUN": str(int(dry)),
                 "PYTHONDONTWRITEBYTECODE": "1"}, capture_output=True, text=True, timeout=20)

    def test_source_preserves_package_detection_and_checkout_commands(self):
        self.assertIn("record_voice_dictation_census\nif packages_provide_pleb_and_kilix; then", INSTALL)
        self.assertLess(SOURCE.index("\ninstall_env=("), SOURCE.index("\nrecord_voice_dictation_census\n"))
        packaged, checkout = INSTALL.split("\nelse\n", 1)
        self.assertIn("packaged pleb and kilix are installed", packaged)
        self.assertIn("as_user git clone", checkout)
        self.assertIn('checkout_pinned_ref "$PLEB_DIR"', checkout)
        install = 'as_user env "${install_env[@]}" "$PLEB_DIR/bin/pleb" install'
        self.assertIn(install, checkout)
        self.assertLess(INSTALL.index("packaged pleb and kilix are installed"), INSTALL.index(install))
        self.assertIn('as_user env "${install_env[@]}" "$KILIX_DIR/kilix" --build', SOURCE)
        self.assertLess(INSTALL.index('default_models.py" verify'), INSTALL.index("\ninstall_neuronte\n"))
        self.assertLess(SOURCE.index("    build_kilix_fork\n"), SOURCE.index("\nprepare_kilix95_caches\n"))

    def test_dpkg_status_missing_query_and_dry_run(self):
        for pleb, kilix, dry, expected in (("installed", "installed", False, 0), ("config-files", "installed", False, 1),
                                          ("installed", "unpacked", False, 1), ("installed", "installed", True, 1)):
            with self.subTest(pleb=pleb, kilix=kilix, dry=dry):
                result = self.shell("packages_provide_pleb_and_kilix", pleb=pleb, kilix=kilix, dry=dry)
                self.assertEqual(result.returncode, expected, result.stderr)
        missing = self.shell('unset -f dpkg-query\nPATH="$2/bin"\npackages_provide_pleb_and_kilix')
        self.assertNotEqual(missing.returncode, 0)

    def test_deployed_preview_selects_packages_without_calling_autologin(self):
        deployed = 'SELF_DIR="$PLEBIAN_OS_SBINDIR"\n'
        for kiosk, plan in ((0, "off"), (1, "on desktop")):
            with self.subTest(kiosk=kiosk):
                result = self.shell(deployed + INSTALL + CHECKS_AND_ENGINE +
                                    f"KIOSK={kiosk}\n" + AUTOLOGIN, dry=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("packaged pleb and kilix are installed", result.stdout)
                self.assertIn(f"+ {self.root}/bin/pleb autologin {plan}", result.stdout)
                self.assertNotIn("package command autologin", result.stdout)
                self.assertNotIn("as_user git clone", result.stdout)
                self.assertNotIn("checkout-build-called", result.stdout)
                self.assertFalse((self.root / "sudoers").exists())
        incomplete = self.shell(deployed + "packages_provide_pleb_and_kilix", kilix="unpacked", dry=True)
        self.assertNotEqual(incomplete.returncode, 0)

    def voice_settings(self, **changes):
        values = dict(REF="a" * 40, LIB_VERSION="1.2.3",
                      LIB_URL="https://example.invalid/library.whl", LIB_SHA256="b" * 64,
                      MODEL_URL="https://example.invalid/model.zip", MODEL_SHA256="c" * 64)
        values.update(changes)
        return ("INSTALL_VOICE_MODEL=1\n" +
                "".join(f"KILIX_VOICE_{name}='{value}'\n" for name, value in values.items()))

    def test_packaged_voice_preflight_precedes_storage_and_apt(self):
        call = SOURCE.index("\npreflight_packaged_voice\n")
        self.assertLess(SOURCE.index("\n    restore_installed_closure\n"), call)
        for step in ("restore_persisted_policy", "validate_release_inputs", "validate_target_user"):
            self.assertLess(SOURCE.index(f"\n{step}\n"), call)
        self.assertLess(SOURCE.index("\n    reconcile_apt_sources_and_exit\n"), call)
        for step in ("allocate_coordinated_private_storage", "acquire_provision_lock", "configure_apt_snapshot"):
            self.assertLess(call, SOURCE.index(f"\n{step}\n"))
        self.assertIn("\n    verify_kilix_voice_install\n", SOURCE)

    def test_packaged_voice_preflight_refuses_each_missing_pin(self):
        for key in ("REF", "LIB_VERSION", "LIB_URL", "LIB_SHA256", "MODEL_URL", "MODEL_SHA256"):
            with self.subTest(key=key):
                result = self.shell(self.voice_settings(**{key: ""}) +
                                    "preflight_packaged_voice\necho entered-apt\n")
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Stopping before package changes", result.stderr)
                self.assertIn("missing KILIX_VOICE_" + key, result.stderr)
                self.assertNotIn("entered-apt", result.stdout)

    def test_packaged_voice_preflight_uses_the_final_model_checks(self):
        for name, value, reason in (("MODEL_URL", "file:///model", "HTTPS upstream URL"),
                                    ("MODEL_SHA256", "short", "a full SHA-256")):
            with self.subTest(name=name):
                setup = self.voice_settings(**{name: value})
                early = self.shell(setup + "preflight_packaged_voice")
                self.assertEqual(early.returncode, 1, early.stderr)
                self.assertIn(reason, early.stderr)
                late = self.shell(setup + "PACKAGED_PLEB=1\nverify_kilix_voice_install")
                self.assertEqual(late.returncode, 1, late.stderr)
                self.assertIn(reason, late.stderr)

    def test_packaged_voice_preview_warns_but_does_not_apply(self):
        setup = self.voice_settings(REF="") + 'SELF_DIR="$PLEBIAN_OS_SBINDIR"\n'
        result = self.shell(setup + "preflight_packaged_voice\necho preview-continues", dry=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Install would stop before package changes", result.stderr)
        self.assertIn("missing KILIX_VOICE_REF", result.stderr)
        self.assertIn("preview-continues", result.stdout)

    def test_packaged_voice_preflight_preserves_other_installations(self):
        for title, setup, options in (
                ("complete", self.voice_settings(), {}),
                ("disabled", "INSTALL_VOICE_MODEL=0\n", {}),
                ("checkout", self.voice_settings(REF=""), {"pleb": "config-files"}),
                ("incomplete pair", self.voice_settings(REF=""), {"kilix": "unpacked"}),
                ("source preview", self.voice_settings(REF=""), {"dry": True})):
            with self.subTest(case=title):
                result = self.shell(setup + "preflight_packaged_voice\necho continue", **options)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("continue", result.stdout)
                self.assertNotIn("before package changes", result.stderr)

    def test_packaged_voice_rejects_malformed_source_and_library_settings(self):
        for key, value in (("REF", "a" * 39), ("LIB_VERSION", "two words"),
                           ("LIB_URL", "http://example.invalid/voice.whl"), ("LIB_SHA256", "b" * 61)):
            with self.subTest(key=key):
                settings = self.voice_settings(**{key: value})
                result = self.shell(settings + "preflight_packaged_voice\necho entered-apt\n")
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(f"KILIX_VOICE_{key}", result.stderr)
                self.assertNotIn("entered-apt", result.stdout)

    def test_image_voice_source_clones_only_the_pin_and_preserves_origin(self):
        builder = (PROVISION.parents[1] / "build/remaster-iso.sh").read_text()
        function = builder[builder.index("package_voice_source() {"):builder.index("write_build_info() {")]
        setup = self.voice_settings() + function + r'''
export HOME="$2/user" GIT_ALLOW_PROTOCOL=file GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
mkdir -p "$HOME" "$APT_ETC_ROOT/plebian-os"
url=https://github.com/itsmygithubacct/kilix-voice.git
git init -q -b main "$2/source"
echo licence >"$2/source/LICENSE"
git -C "$2/source" add LICENSE
repo="$2/source"
commit() { git -C "$repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm "$1"; }
commit original
KILIX_VOICE_REF="$(git -C "$2/source" rev-parse HEAD)"
echo later >>"$2/source/LICENSE"
git -C "$2/source" add LICENSE
commit later
git -C "$2/source" tag other
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$2/source.insteadOf" GIT_CONFIG_VALUE_0="$url"
package_voice_source "$PLEBIAN_OS_DATADIR" "$KILIX_VOICE_REF"
export GIT_CONFIG_COUNT=0
test "$(cat "$PLEBIAN_OS_DATADIR/LICENSE")" = licence
info="$APT_ETC_ROOT/plebian-os/build-info.env"
{
    echo PLEBIAN_OS_VERSION=0.2.4
    for key in KILIX_VOICE_REF KILIX_VOICE_LIB_VERSION KILIX_VOICE_LIB_URL \
            KILIX_VOICE_LIB_SHA256 KILIX_VOICE_MODEL_URL KILIX_VOICE_MODEL_SHA256; do
        printf '%s=%q\n' "$key" "${!key}"
    done
    echo KILIX_VOICE_BUNDLE_SHA256="$(sha256sum < "$PLEBIAN_OS_DATADIR/kilix-voice.bundle" | cut -d' ' -f1)"
} >"$info"
preflight_packaged_voice
PACKAGED_PLEB=1
KILIX_LAUNCHER="$PLEBIAN_OS_BINDIR/kilix"
GPU_TERMINAL_SOURCE_HOME="$2/local"
install_env=("KILIX_VOICE_REF=$KILIX_VOICE_REF" "GPU_TERMINAL_SOURCE_HOME=$GPU_TERMINAL_SOURCE_HOME")
as_user() { "$@"; }
cat >"$KILIX_LAUNCHER" <<'END'
#!/bin/bash
set -eu
test "$GIT_ALLOW_PROTOCOL" = file
d="$GPU_TERMINAL_SOURCE_HOME/.kilix-voice-sources/kilix-voice-$KILIX_VOICE_REF"
if [ ! -d "$d" ]; then
    test "$*" = "voice install --without-dictation --force"
    git clone --no-checkout -- "$KILIX_VOICE_REPO" "$d"
    git -C "$d" checkout -q --detach "$KILIX_VOICE_REF"
fi
test "$(git -C "$d" rev-parse HEAD)" = "$KILIX_VOICE_REF"
test "$(git -C "$d" rev-list --all --count)" = 1
test -z "$(git -C "$d" tag)"
test "$(git -C "$d" config --get remote.origin.url)" = "$KILIX_VOICE_REPO"
if [ "$GIT_CONFIG_COUNT" = 0 ]; then
    test "$*" = "voice install --without-dictation"
    test "$(git -C "$d" remote get-url origin)" = "$KILIX_VOICE_REPO"
    echo repaired
fi
END
install_packaged_voice
install_packaged_voice
d="$GPU_TERMINAL_SOURCE_HOME/.kilix-voice-sources/kilix-voice-$KILIX_VOICE_REF"
mv "$d" "$2/original"
install_packaged_voice
cmp "$2/original/.git/HEAD" "$d/.git/HEAD"
git -C "$d" remote set-url origin https://example.invalid/other.git
if (install_packaged_voice); then exit 1; fi
test "$(git -C "$d" remote get-url origin)" = https://example.invalid/other.git
git -C "$d" remote set-url origin "$url"
echo changed >>"$d/LICENSE"
if (install_packaged_voice); then exit 1; fi
grep -qx changed "$d/LICENSE"
printf '%s' "$KILIX_VOICE_REF" >"$2/pin"
'''
        result = self.shell(setup)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("repaired", result.stdout)
        self.assertIn("unexpected origin", result.stderr)
        self.assertIn("cannot verify a clean", result.stderr)
        pin = (self.root / "pin").read_text()
        settings = self.voice_settings(REF=pin)
        info = self.root / "etc/plebian-os/build-info.env"
        record = info.read_text()
        bundle = self.root / "share/plebian-os/kilix-voice.bundle"
        original = bundle.read_bytes()
        for case in ("missing", "changed", "link", "missing digest", "duplicate digest",
                     "wrong commit", "different wheel", "different model"):
            with self.subTest(case=case):
                info.write_text(record)
                bundle.unlink(missing_ok=True)
                bundle.write_bytes(original)
                changed = settings
                if case == "missing":
                    bundle.unlink()
                elif case == "changed":
                    bundle.write_bytes(original + b"extra")
                elif case == "link":
                    bundle.rename(self.root / "other")
                    bundle.symlink_to(self.root / "other")
                elif case == "missing digest":
                    info.write_text(record.split("KILIX_VOICE_BUNDLE_SHA256=")[0])
                elif case == "duplicate digest":
                    info.write_text(record + record.splitlines()[-1] + "\n")
                elif case == "wrong commit":
                    changed = self.voice_settings(REF="e" * 40)
                elif case == "different wheel":
                    changed = self.voice_settings(REF=pin, LIB_VERSION="1.2.4")
                else:
                    changed = self.voice_settings(REF=pin, MODEL_SHA256="d" * 64)
                result = self.shell(changed + "preflight_packaged_voice\necho entered-apt\n")
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("Stopping before package changes", result.stderr)
                self.assertNotIn("entered-apt", result.stdout)

    def test_earlier_image_keeps_its_setup_and_checks_the_six_values(self):
        info = self.root / "etc/plebian-os/build-info.env"
        info.parent.mkdir(parents=True)
        pins = self.voice_settings()
        info.write_text("PLEBIAN_OS_VERSION=0.2.4\n" + pins.split("\n", 1)[1].replace("'", ""))
        result = self.shell(pins + "preflight_packaged_voice\n"
                            'PACKAGED_PLEB=1\ninstall_packaged_voice\necho complete\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("no offline Kilix Voice source", result.stderr)
        self.assertNotIn("voice install", result.stdout)
        self.assertIn("complete", result.stdout)
        preview = self.shell(self.voice_settings(LIB_SHA256="c" * 64)
                             + 'SELF_DIR="$PLEBIAN_OS_SBINDIR"\npreflight_packaged_voice', dry=True)
        self.assertEqual(preview.returncode, 0, preview.stderr)
        self.assertIn("KILIX_VOICE_LIB_SHA256 differs from the installed image", preview.stderr)

    def test_packaged_without_checkouts_runs_shared_steps_and_uses_installed_commands(self):
        checkout = self.shell("ensure_plebian_os_checkout")
        self.assertEqual(checkout.returncode, 0, checkout.stderr)
        self.assertIn("packaged install does not clone plebian-os source", checkout.stdout)
        self.assertNotIn("as_user git clone", checkout.stdout)
        result = self.shell(INSTALL + CHECKS_AND_ENGINE + AUTOLOGIN +
                            'echo "census=$PROVISION_VOICE_CENSUS_TAKEN models=$PROVISION_DEFAULT_MODELS_VERIFIED"\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        for message in ("using the packaged Needle runtime", "packaged install has no kilix checkout", "neuronte-called", "Paradee stage --install-paradee-runtime --offline",
                        "packaged kilix-engine", "package command autologin off", "census=1 models=1",
                        f"{self.root}/libexec/image-models/install-default-models.py --kilix {self.root}/share/kilix --offline",
                        f"{self.root}/libexec/image-models/install-image-models.py --kilix {self.root}/share/kilix --offline",
                        f"{self.root}/share/kilix/config/default_models.py verify"):
            self.assertIn(message, result.stdout)
        for action in ("as_user git clone", "checkout-build-called", "needle-called", "claudex-called",
                       "llm-called", f"--kilix {self.root}/kilix"):
            self.assertNotIn(action, result.stdout)
        self.assertFalse((self.root / "sudoers").exists())
        self.assertFalse((self.root / "pleb").exists())
        self.assertFalse((self.root / "kilix").exists())

    def test_packaged_install_stops_when_a_model_installer_is_missing(self):
        for name in ("share/kilix/config/default_models.py", "libexec/image-models/install-default-models.py",
                     "libexec/image-models/install-image-models.py"):
            with self.subTest(name=name):
                path = self.root / name
                content = path.read_text()
                path.unlink()
                result = self.shell(INSTALL + 'echo "models=$PROVISION_DEFAULT_MODELS_VERIFIED"\n')
                path.write_text(content)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"installed model installer is missing: {path}", result.stdout + result.stderr)
                self.assertNotIn("models=1", result.stdout)

    def test_existing_kilix_checkout_keeps_the_source_only_model_helpers(self):
        launcher = self.root / "kilix/kilix"
        launcher.parent.mkdir()
        launcher.touch(mode=0o755)
        result = self.shell('PLEBIAN_OS_DIR="$2/os-checkout"\nensure_plebian_os_checkout')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("as_user git clone", result.stdout)

    def test_packaged_with_checkouts_runs_checkout_extras_without_updating_pleb_or_building(self):
        (self.root / "pleb/.git").mkdir(parents=True)
        launcher = self.root / "kilix/kilix"
        launcher.parent.mkdir()
        launcher.touch(mode=0o755)
        result = self.shell(INSTALL + CHECKS_AND_ENGINE + 'KIOSK=1\n' + AUTOLOGIN)
        self.assertEqual(result.returncode, 0, result.stderr)
        for action in ("using the packaged Needle runtime", "claudex-called", "llm-called", "neuronte-called",
                       "install-default-models.py --kilix", "install-image-models.py --kilix",
                       "default_models.py verify", "package command autologin on desktop", "pin-session"):
            self.assertIn(action, result.stdout)
        for action in ("needle-called", "update_pleb_checkout", "as_user git clone", "checkout-build-called"):
            self.assertNotIn(action, result.stdout)
        self.assertFalse((self.root / "sudoers").exists())

    def test_older_packaged_install_uses_checkout_needle_when_available(self):
        result = self.shell(INSTALL, needle="config-files")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Install the kilix-needle package", result.stderr)
        self.assertNotIn("using the packaged Needle", result.stdout)
        self.assertNotIn("needle-called", result.stdout)

        launcher = self.root / "kilix/kilix"
        launcher.parent.mkdir()
        launcher.touch(mode=0o755)
        result = self.shell(INSTALL, needle="config-files")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("needle-called", result.stdout)
        self.assertNotIn("using the packaged Needle", result.stdout)

    def test_packaged_missing_or_nonexecutable_command_fails_before_checkout(self):
        for name in ("pleb", "kilix"):
            with self.subTest(name=name):
                path = self.root / "bin" / name
                if name == "pleb":
                    path.unlink()
                else:
                    path.chmod(0o644)
                result = self.shell(INSTALL)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(str(path), result.stderr)
                self.assertNotIn("as_user git clone", result.stdout)
                self.assertFalse((self.root / "sudoers").exists())
                path.touch()
                path.chmod(0o755)

    def test_one_missing_package_clones_or_updates_and_writes_the_temporary_grant(self):
        for existing in (False, True):
            with self.subTest(existing=existing):
                if existing:
                    (self.root / "pleb/.git").mkdir(parents=True)
                result = self.shell(INSTALL, kilix="config-files")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("update_pleb_checkout" if existing else "as_user git clone", result.stdout)
                if not existing:
                    self.assertIn("checkout_pinned_ref", result.stdout)
                self.assertIn(f"as_user env TEST_ENV=shared {self.root}/pleb/bin/pleb install", result.stdout)
                for step in ("needle-called", "claudex-called", "llm-called", "neuronte-called"):
                    self.assertIn(step, result.stdout)
                sudoers = self.root / "sudoers"
                self.assertEqual(sudoers.read_text(), "desktop ALL=(ALL) NOPASSWD:ALL\n")
                self.assertEqual(sudoers.stat().st_mode & 0o777, 0o440)
                sudoers.unlink()

    def test_dry_run_keeps_checkout_build_and_writes_no_grant(self):
        result = self.shell(INSTALL + CHECKS_AND_ENGINE, dry=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("as_user git clone", result.stdout)
        self.assertIn("checkout-build-called", result.stdout)
        self.assertFalse((self.root / "sudoers").exists())

    def test_packaged_census_still_detects_weights_added_after_selection(self):
        result = self.shell(INSTALL + '''
PLEBIAN_OS_RELEASE_MODE=1
mkdir -p "$KILIX_DATA_HOME/voice/models/whistle"
verify_kilix_voice_install
''')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("provisioning installed speech-model dictation assets during this run", result.stderr)

    def test_packaged_provision_leaves_the_selector_uninstalled(self):
        for dry in (False, True):
            with self.subTest(dry=dry):
                result = self.shell("install_closure_selector", dry=dry)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("packaged install does not install the closure selector", result.stdout)
                self.assertNotIn("install -m 0755", result.stdout)
                self.assertFalse((self.root / "bin/plebian-os-select-closure").exists())

    def test_checkout_provision_still_installs_the_selector(self):
        body = 'SELF_DIR="$(cd "$(dirname "$1")" && pwd)"\ninstall_closure_selector'
        planned = self.shell(body, kilix="config-files", dry=True)
        self.assertEqual(planned.returncode, 0, planned.stderr)
        self.assertIn("install -m 0755", planned.stdout)
        self.assertIn("plebian-os-select-closure", planned.stdout)
        self.assertNotIn("does not install the closure selector", planned.stdout)
        self.assertFalse((self.root / "bin/plebian-os-select-closure").exists())
        installed = self.shell(body, kilix="config-files")
        self.assertEqual(installed.returncode, 0, installed.stderr)
        selector = self.root / "bin/plebian-os-select-closure"
        self.assertTrue(selector.is_file())
        self.assertEqual(selector.stat().st_mode & 0o777, 0o755)
        self.assertEqual(selector.read_bytes(), (PROVISION.parent / "plebian-os-select-closure.sh").read_bytes())

    def test_packaged_release_checks_installed_versions_without_checkout_commits(self):
        commits = section('    if [ "$PACKAGED_PLEB" = 0 ]; then\n        plebian_os_commit=', '    kilix95_commit=')
        versions = section('    pleb_version="$(as_user env ', '    if [ -f "$KILIX95_DIR/main.py" ]; then')
        # From the release gate's first check, so a check added before the
        # packaged branch runs here too.
        gate = section('        require_release_apt_provenance "$sources_tmp" "$versions_tmp"\n',
                       '        if [ "$INSTALL_UV" = 1 ]; then')
        for release, success in (("0.2.3", True), ("0.2.4", False)):
            with self.subTest(release=release):
                result = self.shell(INSTALL + '''
as_user() {
    if [ "$1" = git ]; then echo "unexpected Git probe" >&2; return 1; fi
    "$@"
}
''' + f'PLEBIAN_OS_VERSION={release}\n'
                    + 'plebian_os_commit="" sources_tmp="" versions_tmp=""\nPLEBIAN_OS_REF=' + 'a' * 40 + '\n'
                    + 'require_release_apt_provenance() { :; }\n' + commits + versions + gate)
                self.assertEqual(result.returncode == 0, success, result.stderr)
                self.assertNotIn("unexpected Git probe", result.stderr)
                if not success:
                    self.assertIn("expected exactly 'pleb 0.2.4'", result.stderr)

    def test_optional_voicebox_logs_its_missing_checkout(self):
        result = self.shell(INSTALL + 'KILIX_VOICEBOX_PACKAGE="$2/offline-package"\n'
                            + 'KILIX_VOICEBOX_PACKAGE_SHA256=' + "a" * 64 + '\ninstall_optional_voicebox\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Skipping the optional Voicebox checkout installer", result.stdout)


if __name__ == "__main__":
    unittest.main()
