import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def _readme_and_docs():
    """README.md plus the docs/*.md explainers it links to."""
    paths = [ROOT / "README.md", *sorted((ROOT / "docs").glob("*.md"))]
    return "\n".join(path.read_text() for path in paths)


class ProvisionPlumbingTests(unittest.TestCase):
    def test_shell_scripts_parse(self):
        scripts = [
            "bootstrap.sh",
            *[str(p.relative_to(ROOT)) for p in sorted((ROOT / "build").glob("*.sh"))],
            *[str(p.relative_to(ROOT)) for p in sorted((ROOT / "provision").glob("*.sh"))],
        ]
        subprocess.run(["bash", "-n", *scripts], cwd=ROOT, check=True)

    def test_fresh_provision_defaults_to_kilix_95_in_first_page(self):
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        update = (ROOT / "provision" / "plebian-os-update.sh").read_text()
        self.assertIn('DESKTOP="${PLEBIAN_OS_DESKTOP:-1}"', provision)
        self.assertIn('--desktop) DESKTOP=1', provision)
        self.assertIn('PLEB_INSTALL_KILIX95=0', provision)
        self.assertIn('desktop_provider_needs_kilix95', provision)
        self.assertIn('"PLEB_INSTALL_KILIX95=$PLEB_INSTALL_KILIX95"', provision)
        for source in (provision, update):
            self.assertIn('KILIX_DESKTOP_FLAVOR="${KILIX_DESKTOP_FLAVOR:-95}"',
                          source)

    def test_provision_and_update_pass_generic_desktop_knobs(self):
        required = [
            "GPU_TERMINAL_SOURCE_HOME",
            "GPU_TERMINAL_HOME",
            "GPU_TERMINAL_SETTINGS_FILE",
            "PLEBIAN_OS_MANAGED_INSTALL",
            "PLEB_DIR",
            "PLEB_STORAGE_HOME",
            "PLEB_CONFIG_HOME",
            "PLEB_STATE_HOME",
            "PLEB_CACHE_HOME",
            "PLEB_SESSION_HOME",
            "PLEB_DATA_HOME",
            "PLEB_REPO",
            "PLEB_BRANCH",
            "PLEB_REF",
            "KILIX_REPO",
            "KILIX_STORAGE_HOME",
            "KILIX_CONFIG_HOME",
            "KILIX_STATE_DIRECTORY",
            "KILIX_CACHE_HOME",
            "KILIX_SESSION_HOME",
            "KILIX_BUILD_DIRECTORY",
            "KILIX_DATA_HOME",
            "KILIX_DESKTOP_DIR",
            "KILIX_PREBUILT_HOME",
            "KILIX_BRANCH",
            "KILIX_REF",
            "KILIX_PREBUILT_VERSION",
            "KILIX_PREBUILT_SHA256",
            "PLEBIAN_OS_BUILD_KILIX_FORK",
            "PLEBIAN_OS_KILIX_GO_MIN_VERSION",
            "KILIX_DESKTOP_PROVIDER",
            "KILIX_DESKTOP_COMMAND",
            "KILIX_DESKTOP_NAME",
            "KILIX_DESKTOP_FLAVOR",
            "KILIX_CAP_AUTO_INSTALL",
            "KILIX_CAP_DIR",
            "KILIX_CAP_REPO",
            "KILIX_CAP_REF",
            "KILIX_CAP_TRUST_EXISTING_CHECKOUT",
            "KILIX_CAP_ALLOW_MUTABLE_REF",
            "KILIX_TUI_UTILS_AUTO_INSTALL",
            "KILIX_TUI_UTILS_DIR",
            "KILIX_TUI_UTILS_REPO",
            "KILIX_TUI_UTILS_REF",
            "KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT",
            "KILIX_TUI_UTILS_ALLOW_MUTABLE_REF",
            "KILIX_LAND_DESKTOP_AUTO_INSTALL",
            "KILIX_LAND_DESKTOP_DIR",
            "KILIX_LAND_DESKTOP_REPO",
            "KILIX_LAND_DESKTOP_REF",
            "KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT",
            "KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF",
            "KILIX_LAND_DESKTOP_ASSETS",
            "KILIX_LAND_DESKTOP_CONFIG_HOME",
            "KILIX_LAND_DESKTOP_EXTERNAL_APPS",
            "KILIX_LAND_DESKTOP_AUDIO",
            "KILIX95_AUTO_INSTALL",
            "KILIX95_DIR",
            "KILIX95_STORAGE_HOME",
            "KILIX95_CONFIG_HOME",
            "KILIX95_STATE_HOME",
            "KILIX95_CACHE_HOME",
            "KILIX95_SESSION_HOME",
            "KILIX95_DATA_HOME",
            "KILIX95_REF",
        ]
        for path in [
            ROOT / "provision" / "plebian-os-provision.sh",
            ROOT / "provision" / "plebian-os-update.sh",
        ]:
            text = path.read_text()
            with self.subTest(path=path.name):
                for key in required:
                    self.assertIn(key, text)

    def test_fresh_install_uses_sibling_source_and_data_roots(self):
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        update = (ROOT / "provision" / "plebian-os-update.sh").read_text()
        for source, source_default in (
            (provision, 'GPU_TERMINAL_SOURCE_HOME="${GPU_TERMINAL_SOURCE_HOME:-$USER_HOME/.local/gpu_terminal/sources}"'),
            (update, 'GPU_TERMINAL_SOURCE_HOME="${GPU_TERMINAL_SOURCE_HOME:-$HOME/.local/gpu_terminal/sources}"'),
        ):
            for contract in (
                source_default,
                '$GPU_TERMINAL_SOURCE_HOME/pleb',
                '$GPU_TERMINAL_SOURCE_HOME/kilix',
                '$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95',
                '$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-cap',
                '$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-tui-utils',
                '$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-land-desktop',
                '$GPU_TERMINAL_SOURCE_HOME/plebian-os',
                '$GPU_TERMINAL_HOME/pleb',
                '$GPU_TERMINAL_HOME/kilix',
                '$GPU_TERMINAL_HOME/kilix-95',
                '$GPU_TERMINAL_HOME/plebian-os',
            ):
                self.assertIn(contract, source)
        self.assertNotIn('PLEB_DIR="$USER_HOME/pleb"', provision)
        for source in (provision, update):
            self.assertIn('"PLEBIAN_OS_MANAGED_INSTALL=1"', source)

        sys.path.insert(0, str(ROOT / "build"))
        import build_vm_image as vm
        cfg = vm.Config(
            name="fresh", username="pleb", fullname="Plebian User",
            password="unused", hostname="fresh", ram_mb=4096, cpus=2,
            vram_mb=128, accelerate_3d=False, firmware="bios", disk_gb=20,
            desktop=True,
            kiosk=False, nopasswd_sudo=False, ssh_port=2222, gui=False,
            wait=False,
        )
        env = vm.runtime_build_env(cfg)
        self.assertEqual(
            env["PLEBIAN_OS_TARGET_SOURCE_HOME"],
            "/home/pleb/.local/gpu_terminal/sources",
        )
        self.assertEqual(
            env["PLEBIAN_OS_TARGET_GPU_TERMINAL_HOME"],
            "/home/pleb/.local/gpu_terminal",
        )
        for host_or_guest_key in (
            "GPU_TERMINAL_SOURCE_HOME", "GPU_TERMINAL_HOME",
            "PLEBIAN_OS_DIR", "PLEB_DIR", "KILIX_DIR", "KILIX95_DIR",
            "KILIX_CAP_DIR", "KILIX_TUI_UTILS_DIR",
            "KILIX_LAND_DESKTOP_DIR",
            "PLEB_STORAGE_HOME", "KILIX_STORAGE_HOME",
            "KILIX95_STORAGE_HOME", "PLEBIAN_OS_STORAGE_HOME",
        ):
            self.assertNotIn(host_or_guest_key, env)

    def test_source_and_data_layout_reaches_media_and_session_provenance(self):
        remaster = (ROOT / "build" / "remaster-iso.sh").read_text()
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        keys = (
            "GPU_TERMINAL_SOURCE_HOME", "GPU_TERMINAL_HOME",
            "GPU_TERMINAL_SETTINGS_FILE",
            "PLEBIAN_OS_DIR", "PLEBIAN_OS_STORAGE_HOME",
            "PLEB_DIR", "PLEB_STORAGE_HOME", "PLEB_CONFIG_HOME",
            "PLEB_STATE_HOME", "PLEB_CACHE_HOME", "PLEB_SESSION_HOME",
            "PLEB_DATA_HOME",
            "KILIX_DIR", "KILIX_STORAGE_HOME", "KILIX_CONFIG_HOME",
            "KILIX_STATE_DIRECTORY", "KILIX_CACHE_HOME",
            "KILIX_SESSION_HOME", "KILIX_BUILD_DIRECTORY",
            "KILIX_DATA_HOME", "KILIX_DESKTOP_DIR", "KILIX_PREBUILT_HOME",
            "KILIX_CAP_DIR", "KILIX_TUI_UTILS_DIR",
            "KILIX_LAND_DESKTOP_DIR",
            "KILIX95_DIR", "KILIX95_STORAGE_HOME", "KILIX95_CONFIG_HOME",
            "KILIX95_STATE_HOME", "KILIX95_CACHE_HOME",
            "KILIX95_SESSION_HOME", "KILIX95_DATA_HOME",
        )
        for key in keys:
            with self.subTest(key=key):
                self.assertIn(f"manifest_kv {key}", remaster)
                self.assertIn(f"env_kv {key}", remaster)
                self.assertIn(f"write_session_default {key}", provision)
                self.assertIn(f"provenance_kv {key}", provision)

    def test_shared_chrome_settings_and_widget_tools_ship_with_the_os(self):
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        update = (ROOT / "provision" / "plebian-os-update.sh").read_text()
        deps = (ROOT / "provision" / "install-deps.sh").read_text()
        preseed = (ROOT / "preseed" / "preseed.cfg").read_text()
        readme = _readme_and_docs()

        self.assertIn('$GPU_TERMINAL_HOME/settings.conf', provision)
        self.assertIn('"GPU_TERMINAL_SETTINGS_FILE=$GPU_TERMINAL_SETTINGS_FILE"',
                      provision)
        self.assertIn('shared Kilix settings were not safely initialized',
                      provision)
        self.assertIn('KILIX_SETTINGS_LINK="${KILIX_SETTINGS_LINK:-/usr/local/bin/kilix-settings}"',
                      update)
        self.assertGreaterEqual(
            update.count('/usr/local/bin/kilix-settings'), 3,
            "the settings command must be validated, snapshotted, and restored",
        )
        self.assertIn(
            'Pleb did not install the unified Temps/Memory utilities',
            provision)
        self.assertIn('$USER_HOME/.local/bin/kilix-memory', provision)
        self.assertNotIn(
            '$USER_HOME/.local/lib/kilix-temps/libsoft-raster.so',
            provision)
        self.assertIn('KILIX_TEMPS_LINK="${KILIX_TEMPS_LINK:-/usr/local/bin/kilix-temps}"',
                      update)
        self.assertGreaterEqual(
            update.count('/usr/local/bin/kilix-temps'), 3,
            "the dashboard command must be validated, snapshotted, and restored",
        )
        self.assertIn(
            "Pleb did not install Tmux Manager and publish tmux-cli's tb alias",
            provision,
        )
        self.assertIn(
            "Pleb did not build Kilix's pinned persistent PTY manager",
            provision,
        )
        self.assertIn("PLEB_DEFER_PTY_BROKER=1", update)
        self.assertIn(
            'TMUX_TUI_LINK="${TMUX_TUI_LINK:-/usr/local/bin/tmux-tui}"',
            update,
        )
        self.assertIn(
            'TMUX_CLI_LINK="${TMUX_CLI_LINK:-/usr/local/bin/tb}"',
            update,
        )
        self.assertGreaterEqual(
            update.count('/usr/local/bin/tmux-tui'), 3,
            "the tmux manager command must be validated, snapshotted, and restored",
        )
        self.assertGreaterEqual(
            update.count('/usr/local/bin/tb'), 3,
            "the tmux-cli alias must be validated, snapshotted, and restored",
        )
        for variable, key in (
            ("TMUX_TUI_BIN", "tmux-tui-bin"),
            ("TMUX_CLI_BIN", "tmux-cli-bin"),
            ("TMUX_TUI_STAMP", "tmux-tui-stamp"),
        ):
            self.assertIn(f'snapshot_stack_path "${variable}" {key}', update)
            self.assertIn(
                f'restore_stack_path "${variable}" {key} file', update
            )
        self.assertIn("record_kilix_submodule_tree", update)
        self.assertIn("restore_recorded_kilix_submodules", update)
        self.assertIn(
            'snapshot_stack_path "$KILIX_PTY_BROKER_BUILD" '
            "kilix-pty-broker-build",
            update,
        )
        self.assertIn(
            'restore_stack_path \\\n'
            '        "$KILIX_PTY_BROKER_BUILD" kilix-pty-broker-build',
            update,
        )
        self.assertIn('network-manager', deps)
        self.assertIn('network-manager', preseed)
        self.assertIn('pulsemixer', deps)
        self.assertIn('pulsemixer', preseed)
        self.assertIn("default-off thermometer", readme)
        self.assertIn("kilix settings --set temperature=on", readme)
        self.assertIn("kilix-temps", readme)
        self.assertIn("Tmux Manager", readme)
        self.assertIn("PTY Sessions", readme)
        self.assertIn("`tb.py` as the `tb` command", readme)
        self.assertIn("without a developer checkout", readme)

    def test_voice_closure_reaches_media_session_update_and_rollback(self):
        remaster = (ROOT / "build" / "remaster-iso.sh").read_text()
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        update = (ROOT / "provision" / "plebian-os-update.sh").read_text()
        pins = (
            "KILIX_VOICE_REF",
            "KILIX_VOICE_LIB_VERSION",
            "KILIX_VOICE_LIB_URL",
            "KILIX_VOICE_LIB_SHA256",
            "KILIX_VOICE_MODEL_URL",
            "KILIX_VOICE_MODEL_SHA256",
        )
        for key in pins:
            with self.subTest(key=key):
                self.assertIn(f"manifest_kv {key}", remaster)
                self.assertIn(f"env_kv {key}", remaster)
                self.assertIn(f'"{key}=${key}"', provision)
                self.assertIn(f"write_session_default {key}", provision)
                self.assertIn(f"provenance_kv {key}", provision)
                self.assertIn(f'"{key}=${key}"', update)

        policy = "PLEBIAN_OS_INSTALL_VOICE_MODEL"
        self.assertIn(f"manifest_kv {policy}", remaster)
        self.assertIn(f"env_kv {policy}", remaster)
        self.assertIn(
            f'write_session_default {policy} "$INSTALL_VOICE_MODEL"',
            provision,
        )
        self.assertIn(
            f'provenance_kv {policy} "$INSTALL_VOICE_MODEL"', provision
        )
        # OD-BB: the policy flag still reaches session.env and the provenance
        # record, because it is the release's advertisement of a first-use
        # pull. It must NOT reach `pleb`'s installer switch, which means
        # "download and install the dictation closure now". Both entrypoints
        # hand over a literal 0, so no provisioning path can fetch weights.
        self.assertIn(
            '"PLEB_INSTALL_VOICE_MODEL=$PROVISION_VOICE_WEIGHTS"', provision
        )
        self.assertIn("readonly PROVISION_VOICE_WEIGHTS=0", provision)
        self.assertNotIn(
            '"PLEB_INSTALL_VOICE_MODEL=$INSTALL_VOICE_MODEL"', provision
        )
        self.assertIn('"PLEB_INSTALL_VOICE_MODEL=0"', update)
        self.assertNotIn(
            '"PLEB_INSTALL_VOICE_MODEL=$PLEBIAN_OS_INSTALL_VOICE_MODEL"',
            update,
        )
        self.assertGreaterEqual(
            remaster.count('${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}'), 2)
        self.assertNotIn('${PLEBIAN_OS_INSTALL_VOICE_MODEL:-1}', remaster)
        self.assertIn(
            'INSTALL_VOICE_MODEL="${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}"',
            provision,
        )
        self.assertIn(
            'PLEBIAN_OS_INSTALL_VOICE_MODEL="${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}"',
            update,
        )

        for path in (
            "/usr/local/bin/kilix-tts",
            "/usr/local/bin/kilix-stt",
        ):
            self.assertGreaterEqual(
                update.count(path),
                3,
                f"{path} must be validated, snapshotted, and restored",
            )
        for variable, key in (
            ("KILIX_VOICE_TTS_BIN", "kilix-voice-tts-bin"),
            ("KILIX_VOICE_STT_BIN", "kilix-voice-stt-bin"),
            ("KILIX_VOICE_DAEMON_BIN", "kilix-voice-daemon-bin"),
            ("KILIX_VOICE_RUNTIME_LINK", "kilix-voice-runtime"),
            ("KILIX_VOICE_STAMP", "kilix-voice-stamp"),
            ("KILIX_VOICE_LIBRARY_LINK", "kilix-voice-library"),
            ("KILIX_VOICE_MODEL_LINK", "kilix-voice-model"),
        ):
            self.assertIn(f'snapshot_stack_path "${variable}" {key}', update)
            self.assertIn(
                f'restore_stack_path "${variable}" {key} file', update
            )

    def test_session_env_writer_uses_shell_escaped_defaults(self):
        text = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        self.assertIn("write_session_default", text)
        self.assertIn("printf 'if [ -z", text)
        self.assertIn(
            "export KILIX_CONFIG_HOME KILIX_STATE_DIRECTORY KILIX_CACHE_HOME "
            "KILIX_SESSION_HOME KILIX_PREBUILT_HOME",
            text,
        )
        self.assertNotIn(': "\\${KILIX_DIR:=', text)

    def test_main_session_exports_pinned_desktop_selection(self):
        text = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        self.assertIn(
            "export KILIX_DESKTOP_PROVIDER KILIX_DESKTOP_COMMAND "
            "KILIX_DESKTOP_NAME KILIX_DESKTOP_FLAVOR KILIX_RUN_ALIASES",
            text,
        )
        self.assertIn(
            "export KILIX95_AUTO_INSTALL KILIX95_DIR KILIX95_REPO "
            "KILIX95_BRANCH KILIX95_REF",
            text,
        )

    def test_env_forwarding_uses_arrays_not_optional_word_splitting(self):
        for path in [
            ROOT / "provision" / "plebian-os-provision.sh",
            ROOT / "provision" / "plebian-os-update.sh",
        ]:
            text = path.read_text()
            with self.subTest(path=path.name):
                self.assertIn("env \"${", text)
                self.assertNotIn("${KILIX_BRANCH:+", text)
                self.assertNotIn("${KILIX95_BRANCH:+", text)
                self.assertNotIn("${KILIX_REF:+", text)
                self.assertNotIn("${KILIX95_REF:+", text)

    def test_firstboot_allocates_and_records_plebian_os_checkout(self):
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        self.assertIn("ensure_plebian_os_checkout()", provision)
        self.assertIn(
            'remote="$(as_target_readonly git -C "$dir" config --get remote.origin.url',
            provision,
        )
        self.assertIn(
            'as_user git clone "${clone_args[@]}" "$PLEBIAN_OS_REPO" "$PLEBIAN_OS_DIR"',
            provision,
        )
        self.assertLess(
            provision.rindex("\nensure_plebian_os_checkout\n"),
            provision.index(
                'as_user env "${install_env[@]}" "$PLEB_DIR/bin/pleb" install'
            ),
        )
        for key in (
            "PLEBIAN_OS_REPO", "PLEBIAN_OS_BRANCH", "PLEBIAN_OS_REF",
            "PLEBIAN_OS_COMMIT",
        ):
            self.assertIn(f"provenance_kv {key}", provision)

    def test_reset_env_runtime_calls_receive_coordinated_storage(self):
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        for invocation in (
            'as_user env "${install_env[@]}" "$KILIX_DIR/kilix" --build',
            'as_user env "${install_env[@]}" "$KILIX_DIR/kilix" --which',
            'as_user env "${install_env[@]}" "$PLEB_DIR/bin/pleb" autologin',
        ):
            self.assertIn(invocation, provision)

    def test_privileged_dependency_staging_never_uses_user_session_state(self):
        deps = (ROOT / "provision" / "install-deps.sh").read_text()
        self.assertNotIn("PLEBIAN_OS_SESSION_HOME", deps)
        self.assertIn("PLEBIAN_OS_ROOT_SESSION_HOME", deps)
        self.assertIn("/var/lib/plebian-os/session", deps)
        self.assertIn("root:root mode 0700", deps)
        self.assertIn('readlink -m -- "$PLEBIAN_OS_ROOT_SESSION_HOME"', deps)

    def test_update_honors_pinned_pleb_ref(self):
        text = (ROOT / "provision" / "plebian-os-update.sh").read_text()
        self.assertIn("PLEB_REF", text)
        self.assertIn('checkout_pinned_ref "$PLEB_DIR" "$PLEB_REF" "pleb"', text)
        self.assertIn("FETCH_HEAD^{commit}", text)
        self.assertIn("require_clean_pinned_checkout", text)
        self.assertIn('[ "$actual" = "$resolved" ]', text)
        self.assertIn("validate_checkout_origin \"$PLEB_DIR\" \"$PLEB_REPO\"", text)

    def test_existing_pleb_checkout_honors_explicit_branch(self):
        for path in [
            ROOT / "provision" / "plebian-os-provision.sh",
            ROOT / "provision" / "plebian-os-update.sh",
        ]:
            text = path.read_text()
            with self.subTest(path=path.name):
                self.assertIn('checkout "$PLEB_BRANCH"', text)
                self.assertIn('checkout --track -b "$PLEB_BRANCH"', text)
                self.assertIn('merge --ff-only "origin/$PLEB_BRANCH"', text)
                if path.name == "plebian-os-provision.sh":
                    self.assertIn(
                        'current="$(as_target_readonly git -C "$PLEB_DIR"',
                        text,
                    )

    def test_preseed_copies_build_manifest(self):
        text = (ROOT / "preseed" / "preseed.cfg").read_text()
        self.assertIn("/target/etc/plebian-os", text)
        self.assertIn("build-info.env", text)
        self.assertIn("firstboot.env", text)
        self.assertIn("/target/etc/default/plebian-os", text)

    def test_remaster_writes_build_manifest_and_firstboot_env(self):
        text = (ROOT / "build" / "remaster-iso.sh").read_text()
        for key in [
            "PLEBIAN_OS_SOURCE_ISO_SHA256",
            "PLEBIAN_OS_NETINST_SHA256",
            "PLEBIAN_OS_RELEASE_MODE",
            "PLEB_REF",
            "KILIX_REF",
            "KILIX_PREBUILT_SHA256",
            "PLEBIAN_OS_BUILD_KILIX_FORK",
            "PLEBIAN_OS_KILIX_GO_MIN_VERSION",
            "KILIX95_REF",
        ]:
            self.assertIn(key, text)
        self.assertIn("write_firstboot_env", text)
        self.assertIn("firstboot.env", text)
        self.assertIn("release_mode_check", text)

    def test_release_mode_requires_all_pins(self):
        text = (ROOT / "build" / "remaster-iso.sh").read_text()
        self.assertIn("PLEBIAN_OS_RELEASE_MODE", text)
        self.assertIn("PLEBIAN_OS_NETINST_SHA256", text)
        for key in [
            "PLEB_REF",
            "KILIX_REF",
            "KILIX95_REF",
            "KILIX_PREBUILT_VERSION",
            "KILIX_PREBUILT_SHA256",
        ]:
            self.assertIn(key, text)

    def test_firstboot_retries_transient_failures(self):
        text = (ROOT / "provision" / "plebian-os-firstboot.service").read_text()
        self.assertIn(
            "ExecStart=/usr/sbin/plebian-os-firstboot-attempt run "
            "/usr/sbin/plebian-os-provision",
            text,
        )
        self.assertIn("TimeoutStartSec=5h45min", text)
        self.assertNotIn("Restart=", text)
        runner = (ROOT / "provision" / "plebian-os-firstboot-attempt").read_text()
        self.assertIn("PLEBIAN_OS_FIRSTBOOT_STALL_TIMEOUT:-1200", runner)
        self.assertIn("PLEBIAN_OS_FIRSTBOOT_RETRY_DELAY:-60", runner)
        self.assertIn("recover_package_state", runner)

    def test_firstboot_builds_and_verifies_kilix_fork(self):
        text = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        self.assertIn("build_kilix_fork", text)
        self.assertIn("verify_kilix_fork_build", text)
        self.assertIn("submodule update --init --recursive", text)
        self.assertIn("scripts/install-go.sh", text)
        self.assertIn('"$KILIX_DIR/kilix" --build', text)
        self.assertIn("src/kitty/launcher/kitty", text)
        self.assertIn("src/kitty/launcher/kitten", text)
        self.assertIn("generations/build", text)
        self.assertIn("current/source-id", text)
        self.assertIn('"$KILIX_STATE_DIRECTORY/fork-built-ref"', text)
        self.assertIn('"$KILIX_DIR/kilix" --which', text)
        self.assertIn('probe_kilix_launcher "$kitten"', text)
        self.assertIn('timeout 15 "$1" --version', text)
        self.assertIn("cmp -s", text)
        self.assertNotIn('"$PLEB_STATE_HOME/kilix-fork-built-ref"', text)

    def test_provision_disables_kernel_speaker_beeps(self):
        text = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        self.assertIn("plebian-os-no-beep.conf", text)
        self.assertIn("blacklist pcspkr", text)
        self.assertIn("blacklist snd_pcsp", text)
        self.assertIn("modprobe -r snd_pcsp pcspkr", text)

    def test_provision_as_user_does_not_open_logind_sessions(self):
        text = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        self.assertIn("setpriv --reuid", text)
        self.assertIn("--reset-env", text)
        self.assertNotIn("runuser -u", text)

    def test_console_status_spam_is_disabled(self):
        provision = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
        preseed = (ROOT / "preseed" / "preseed.cfg").read_text()
        firstboot = (ROOT / "provision" / "plebian-os-firstboot.service").read_text()

        packaged = (ROOT / "debian" / "desktop" / "50-plebian-os-quiet-console.conf").read_text()
        self.assertIn("50-plebian-os-quiet-console.conf", provision)
        self.assertIn("ShowStatus=no", provision)
        self.assertNotIn("50-plebian-os-quiet-console.conf", preseed)
        self.assertIn("ShowStatus=no", packaged)
        self.assertIn("StandardOutput=journal", firstboot)
        self.assertIn("StandardError=journal", firstboot)
        self.assertNotIn("journal+console", firstboot)

    def test_netinst_fetch_retries_with_debian_cd_signing_key(self):
        text = (ROOT / "build" / "lib.sh").read_text()
        self.assertIn("PLEBIAN_OS_DEBIAN_CD_KEY_URL", text)
        self.assertIn("key-DA87E80D6294BE9B.txt", text)
        self.assertIn("debian-cd-signing-key.gpg", text)
        self.assertIn("_fetch_debian_cd_keyring", text)
        self.assertIn("_download_sums_pair refresh", text)

    def test_make_usb_rebuilds_unless_reuse_is_explicit(self):
        text = (ROOT / "build" / "make-usb.sh").read_text()
        self.assertNotIn("iso_is_fresh", text)
        self.assertNotIn("baked_env_overrides_present", text)
        self.assertIn("ISO_EXPLICIT", text)
        self.assertIn("REUSE_ISO", text)
        self.assertIn("--reuse-iso", text)
        self.assertIn("Default to a fresh build", text)


if __name__ == "__main__":
    unittest.main()
