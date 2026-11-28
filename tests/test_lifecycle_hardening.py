import fcntl
import re
import os
import selectors
import subprocess
import tempfile
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
UPDATE_PATH = ROOT / "provision" / "plebian-os-update.sh"
PROVISION = (ROOT / "provision" / "plebian-os-provision.sh").read_text()
UPDATE = UPDATE_PATH.read_text()
FIRSTBOOT = (ROOT / "provision" / "plebian-os-firstboot.service").read_text()
ATTEMPT = ROOT / "provision" / "plebian-os-firstboot-attempt"


def update_call_site(name, text=None):
    """Offset of the one line of the updater that CALLS `name` — not its text.

    `UPDATE.index("self_update_os_layer\n")` finds the first place the
    identifier ends a line, and a comment that happens to end in it ("...
    before self_update_os_layer") satisfies that first. The ordering assertion
    then measures the comment, so it fails for a correct updater or passes for
    a reordered one. A call is a line that is only the identifier, maybe
    indented; a comment, a definition or a string cannot match that.
    """
    text = UPDATE if text is None else text
    calls = [m.start() for m in re.finditer(
        rf"^[ \t]*{re.escape(name)}[ \t]*$", text, flags=re.MULTILINE)]
    if len(calls) != 1:
        raise AssertionError(
            f"expected exactly one call of {name} in the updater, found "
            f"{len(calls)}; the ordering it guards would be ambiguous")
    return calls[0]


class UpdateLifecycleTests(unittest.TestCase):
    def test_update_is_serialized(self):
        self.assertIn("acquire_update_lock", UPDATE)
        self.assertIn('local lock="$PLEB_STATE_HOME/update.lock"', UPDATE)
        self.assertIn("flock -n 9", UPDATE)
        self.assertIn('"PLEB_UPDATE_LOCK_FD=9"', UPDATE)
        self.assertIn('"PLEB_STATE_HOME=$PLEB_STATE_HOME"', UPDATE)
        self.assertIn("acquire_kilix_transaction_lock", UPDATE)
        self.assertIn("build-update.lock", UPDATE)
        self.assertIn("KILIX_TRANSACTION_LOCK_FD", UPDATE)
        self.assertIn("KILIX_TRANSACTION_LOCK_PATH", UPDATE)
        self.assertIn("release_kilix_transaction_lock", UPDATE)
        self.assertNotIn("PLEBIAN_OS_UPDATE_LOCK", UPDATE)
        self.assertLess(update_call_site("acquire_update_lock"),
                        update_call_site("self_update_os_layer"))

    def test_root_session_config_is_ownership_and_path_validated(self):
        self.assertIn("root_config_safe_to_source", UPDATE)
        self.assertIn('[ ! -L "$cfg" ]', UPDATE)
        self.assertIn("(8#$mode & 8#22)", UPDATE)
        self.assertIn("refusing to source unsafe /etc/pleb/session.env as root", UPDATE)
        self.assertLess(UPDATE.index("root_config_safe_to_source /etc/pleb/session.env"),
                        UPDATE.index(". /etc/pleb/session.env"))

    def test_restart_is_explicit_opt_in(self):
        self.assertIn(
            "Usage: plebian-os-update [--restart] [--revalidate-current]",
            UPDATE,
        )
        self.assertIn("restart_arg=--no-restart", UPDATE)
        self.assertIn("--restart) restart_arg=--restart", UPDATE)
        self.assertIn('pleb" update --no-restart', UPDATE)
        self.assertIn("restart_session_after_commit", UPDATE)
        self.assertLess(update_call_site("commit_stack_transaction"),
                        update_call_site("restart_session_after_commit"))
        # --help is answered before the installed selector is required, so it
        # works on a machine (or CI runner) without /usr/local/bin's selector.
        self.assertLess(UPDATE.index("-h|--help) sed -n"),
                        UPDATE.index('release_keys="$(selected_release_environment_keys)"'))
        with tempfile.TemporaryDirectory() as admindir:
            (Path(admindir) / "status").touch()
            help_result = subprocess.run(
                ["bash", str(UPDATE_PATH), "--help"],
                env={**os.environ, "DPKG_ADMINDIR": admindir},
                text=True,
                capture_output=True,
                check=False,
            )
        self.assertEqual(help_result.returncode, 0, help_result.stderr)
        self.assertIn(
            "Usage: plebian-os-update [--restart] [--revalidate-current]",
            help_result.stdout,
        )

    def test_pinned_checkouts_are_clean_and_fetch_resolved(self):
        self.assertIn("status --porcelain --untracked-files=normal", UPDATE)
        self.assertIn("status --porcelain --untracked-files=normal", PROVISION)
        for source in (UPDATE, PROVISION):
            self.assertIn("FETCH_HEAD^{commit}", source)
            self.assertIn('actual" = "$resolved', source)
            self.assertIn("require_clean_pinned_checkout", source)

    def test_os_layer_is_complete_validated_and_transactional(self):
        for name in (
            "plebian-os-provision",
            "plebian-os-install-deps",
            "plebian-os-passwd",
            "plebian-os-update",
            "plebian-os-select-closure",
            "plebian-os-firstboot.service",
            "plebian-os-firstboot-attempt",
            "VERSION",
        ):
            self.assertIn(name, UPDATE)
        self.assertIn("bash -n", UPDATE)
        self.assertIn("compile(pathlib.Path", UPDATE)
        self.assertIn("staged firstboot unit", UPDATE)
        expected_start = (
            "ExecStart=$PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt run "
            "$PLEBIAN_OS_SBINDIR/plebian-os-provision"
        )
        self.assertEqual(UPDATE.count(expected_start), 2)
        self.assertNotIn(
            "ExecStart=$PLEBIAN_OS_SBINDIR/plebian-os-provision$",
            UPDATE,
        )
        self.assertIn("systemd-analyze verify", UPDATE)
        self.assertIn("backup_paths", UPDATE)
        self.assertIn("rollback()", UPDATE)
        self.assertIn("mv -fT", UPDATE)
        self.assertIn("systemctl daemon-reload", UPDATE)
        self.assertIn("Re-validate the root-owned copies", UPDATE)
        self.assertIn("rollback was incomplete", UPDATE)
        self.assertNotIn("continuing with the pleb/kilix update only", UPDATE)
        self.assertNotIn("failed to update /usr/local", UPDATE)
        self.assertLess(UPDATE.index('deploy_staged_os_layer "$stage"'),
                        UPDATE.index('log "OS layer refreshed'))

    def test_privileged_stage_is_bound_to_pre_sudo_hashes(self):
        self.assertIn('local -a expected_hashes=("$@")', UPDATE)
        self.assertIn('stage_hashes+=("$(sha256sum "$stage/$file"', UPDATE)
        self.assertIn('[ "$actual" = "${expected_hashes[$i]}" ]', UPDATE)
        self.assertLess(
            UPDATE.index('actual="$(sha256sum "${new_paths[$i]}"'),
            UPDATE.index("# Back up the complete old set"),
        )

    def test_root_rollback_cleanup_succeeds_after_staged_paths_move(self):
        restore = UPDATE[
            UPDATE.index("<<'ROOT_RESTORE'"):
            UPDATE.index("\nROOT_RESTORE")
        ]
        cleanup = re.search(
            r"cleanup_new\(\) \{\n.*?\n\}", restore, re.DOTALL
        )
        self.assertIsNotNone(cleanup)
        with tempfile.TemporaryDirectory() as td:
            leftover = Path(td) / "leftover"
            leftover.write_text("staged rollback object")
            result = subprocess.run(
                [
                    "bash", "-c",
                    "set -euo pipefail\n"
                    + cleanup.group(0)
                    + "\nnew_paths=(\"\" \"$1\" \"\")\n"
                    + "cleanup_new\n",
                    "root-rollback-cleanup", str(leftover),
                ],
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertFalse(leftover.exists())
            failed_cleanup = subprocess.run(
                [
                    "bash", "-c",
                    "set -uo pipefail\n"
                    + cleanup.group(0)
                    + "\nrm() { return 1; }\n"
                    + "new_paths=(\"$1\")\n"
                    + "cleanup_new\n",
                    "root-rollback-cleanup", str(leftover),
                ],
                text=True,
                capture_output=True,
                check=False,
            )
            self.assertNotEqual(failed_cleanup.returncode, 0)

    def test_root_snapshot_and_restore_indices_have_identical_layouts(self):
        snapshot = UPDATE[
            UPDATE.index("<<'ROOT_SNAPSHOT'"):
            UPDATE.index("\nROOT_SNAPSHOT")
        ]
        restore = UPDATE[
            UPDATE.index("<<'ROOT_RESTORE'"):
            UPDATE.index("\nROOT_RESTORE")
        ]
        for array_name in ("paths", "managed_dirs"):
            with self.subTest(array=array_name):
                pattern = rf"{array_name}=\(\n(.*?)\n\)"
                snapshot_items = re.search(pattern, snapshot, re.DOTALL)
                restore_items = re.search(pattern, restore, re.DOTALL)
                self.assertIsNotNone(snapshot_items)
                self.assertIsNotNone(restore_items)
                self.assertEqual(
                    snapshot_items.group(1).splitlines(),
                    restore_items.group(1).splitlines(),
                )

    def test_selected_dependencies_and_final_provenance_are_transactional(self):
        production = UPDATE[UPDATE.rindex(
            "# Capture the complete old runtime boundary") :]
        self.assertLess(update_call_site("begin_stack_transaction", production),
                        update_call_site("refresh_os_dependencies", production))
        self.assertLess(update_call_site("refresh_os_dependencies", production),
                        production.index('log "updating pleb'))
        self.assertLess(update_call_site("write_final_provenance", production),
                        update_call_site("commit_stack_transaction", production))
        for path in (
            "/usr/local/bin/uv",
            "/usr/local/bin/uvx",
            "/var/lib/plebian-os/packages.list",
            "/var/lib/plebian-os/versions.env",
            "/var/lib/plebian-os/apt-sources.list",
        ):
            self.assertGreaterEqual(UPDATE.count(path), 2, path)
        for key in (
            "PLEBIAN_OS_INSTALL_UV",
            "PLEBIAN_OS_UV_VERSION",
            "PLEBIAN_OS_UV_INSTALLER_SHA256",
        ):
            self.assertIn(f'"{key}=${key}"', UPDATE)

    def test_update_and_provisioner_emit_the_same_provenance_schema(self):
        provision_manifest = PROVISION[
            PROVISION.index("write_source_tool_manifest() {"):
            PROVISION.index("\n}\n", PROVISION.index(
                "write_source_tool_manifest() {")) + 3
        ]
        update_manifest = UPDATE[
            UPDATE.index("stage_final_provenance() {"):
            UPDATE.index("\n}\n", UPDATE.index(
                "stage_final_provenance() {")) + 3
        ]
        key_pattern = r"(?m)^\s*provenance_kv ([A-Z0-9_]+) "
        self.assertEqual(
            re.findall(key_pattern, update_manifest),
            re.findall(key_pattern, provision_manifest),
        )

    def test_outer_transaction_covers_every_stack_boundary(self):
        for marker in ("os-layer", "dependencies", "pleb-checkout",
                       "pleb-install", "component-update", "provenance"):
            self.assertIn(f"test_fail_after_boundary {marker}", UPDATE)
        for primitive in (
            "begin_stack_transaction",
            "rollback_stack_transaction",
            "restore_root_stack_snapshot",
            'record_stack_checkout "$PLEB_DIR" pleb pleb',
            "record_kilix_submodule_tree",
            "deinit_new_kilix_submodules",
            "restore_recorded_kilix_submodules",
            'snapshot_stack_path "$GPU_TERMINAL_SETTINGS_FILE" shared-settings',
            'restore_stack_path "$GPU_TERMINAL_SETTINGS_FILE" shared-settings file',
            "validate_shared_settings_snapshot_path",
            'snapshot_stack_path "$KILIX_PREBUILT_HOME" kilix-prebuilt',
            'snapshot_stack_path "$KILIX_STATE_DIRECTORY/fork-built-ref" fork-stamp',
            'restore_stack_path "$KILIX_STATE_DIRECTORY/fork-built-ref" fork-stamp file',
            'snapshot_stack_path "$PLEB_STATE_HOME/kilix-fork-built-ref" legacy-fork-stamp',
            'restore_stack_path "$PLEB_STATE_HOME/kilix-fork-built-ref" legacy-fork-stamp file',
            "validate_kilix_fork_stamp_path",
            "restore_kilix_engine_generation",
            "/usr/local/bin/pleb-session",
            "/usr/share/xsessions/pleb.desktop",
            "/usr/local/bin/kilix",
            "/usr/local/bin/kilix-temps",
            "/usr/local/bin/tmux-tui",
            "/usr/local/bin/tb",
            "/usr/local/bin/pleb",
            "/usr/local/share/doc/pleb/RECOVERY.md",
        ):
            self.assertIn(primitive, UPDATE)
        self.assertIn('rm -f -- "$PLEB_STATE_HOME/kilix-fork-built-ref"', UPDATE)
        self.assertIn(
            "PLEB_RECOVERY_DOC_DST:-/usr/local/share/doc/pleb/RECOVERY.md",
            UPDATE,
        )
        self.assertLess(update_call_site("begin_stack_transaction"),
                        update_call_site("self_update_os_layer"))
        self.assertLess(update_call_site("commit_stack_transaction"),
                        UPDATE.index('log "Plebian-OS stack updated."'))

    def test_closed_output_pipe_runs_outer_rollback_to_completion(self):
        """A lost SSH/output pipe is a failure boundary, not an untrapped kill."""
        harness = r'''
set -euo pipefail
script="$1"
work="$2"
export PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY=1
set --
. "$script"
rollback_stack_transaction() {
    printf '%s\n' rolled-back >"$work/rollback-marker"
}
remove_root_stack_snapshot() { :; }
release_kilix_transaction_lock() { :; }
_OS_LAYER_STAGE=""
_STACK_TXN_DIR="$(mktemp -d "$work/stack-rollback.XXXXXX")"
_STACK_ROOT_TXN_DIR=""
_STACK_TXN_ACTIVE=1
_STACK_TXN_COMMITTED=0
_STACK_TXN_RETAIN=0
trap stack_transaction_cleanup EXIT
trap 'exit 141' PIPE
printf 'READY\n'
read -r _
printf 'closed-pipe-trigger\n'
printf 'UNREACHABLE\n'
'''
        with tempfile.TemporaryDirectory() as td:
            process = subprocess.Popen(
                ["bash", "-c", harness, "harness", str(UPDATE_PATH), td],
                text=True,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
            )
            try:
                self.assertEqual(process.stdout.readline(), "READY\n")
                process.stdout.close()
                process.stdin.write("continue\n")
                process.stdin.close()
                returncode = process.wait(timeout=30)
                stderr = process.stderr.read()
                process.stderr.close()
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait(timeout=30)
            self.assertEqual(returncode, 141, stderr)
            self.assertEqual(
                (Path(td) / "rollback-marker").read_text().strip(),
                "rolled-back",
            )
            self.assertEqual(list(Path(td).glob("stack-rollback.*")), [])

    def test_outer_transaction_rejects_multiply_linked_canonical_stamp(self):
        with tempfile.TemporaryDirectory() as td:
            state = Path(td) / "kilix" / "state"
            state.mkdir(parents=True)
            stamp = state / "fork-built-ref"
            stamp.write_text("checkout\tcommit\n")
            stamp.chmod(0o600)
            os.link(stamp, state / "fork-built-ref.alias")
            env = {
                **os.environ,
                "PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY": "1",
                "KILIX_STATE_DIRECTORY": str(state),
            }
            result = subprocess.run(
                ["bash", "-c",
                 'script=$1; set --; . "$script"; validate_kilix_fork_stamp_path',
                 "stamp-test", str(UPDATE_PATH)],
                env=env,
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("exactly one hard link", result.stderr)

    def test_injected_boundary_failures_restore_checkout_and_outputs(self):
        harness = r'''
set -euo pipefail
script="$1"
work="$2"
boundary="$3"
previous_mode="$4"
shift 4
# The update helper sources an installed /etc/pleb/session.env. Override every
# writable root this fixture exercises before sourcing it, so an installed
# machine cannot redirect rollback into its real per-user data.
export HOME="$work/home"
export GPU_TERMINAL_HOME="$work/gpu-terminal"
export GPU_TERMINAL_SETTINGS_FILE="$GPU_TERMINAL_HOME/settings.conf"
export PLEB_STATE_HOME="$work/state"
export PLEB_DIR="$work/pleb"
export PLEBIAN_OS_DIR="$work/os"
export KILIX_DIR="$work/kilix"
export KILIX_STORAGE_HOME="$work/kilix-storage"
export KILIX_STATE_DIRECTORY="$KILIX_STORAGE_HOME/state"
export KILIX_BUILD_DIRECTORY="$KILIX_STORAGE_HOME/build"
export KILIX_DATA_HOME="$KILIX_STORAGE_HOME/data"
export KILIX_PREBUILT_HOME="$KILIX_STORAGE_HOME/prebuilt/kitty.app"
export KILIX95_DIR="$work/kilix95"
export PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY=1
mkdir -p "$HOME" "$GPU_TERMINAL_HOME" "$PLEB_STATE_HOME"
chmod 0700 "$GPU_TERMINAL_HOME"
printf '%s\n' old-settings >"$GPU_TERMINAL_SETTINGS_FILE"
chmod 0600 "$GPU_TERMINAL_SETTINGS_FILE"
printf '%s\n' legacy-stamp >"$PLEB_STATE_HOME/kilix-fork-built-ref"
init_repo() {
    dir="$1"
    git init -q -b main "$dir"
    git -C "$dir" config user.name test
    git -C "$dir" config user.email test@example.invalid
    printf '%s\n' old >"$dir/tracked"
    printf '%s\n' 'kitty.app/' >>"$dir/.gitignore"
    git -C "$dir" add tracked .gitignore
    git -C "$dir" commit -q -m old
}
init_repo "$PLEB_DIR"
init_repo "$PLEBIAN_OS_DIR"
init_repo "$KILIX_DIR"
init_repo "$KILIX95_DIR"
init_repo "$work/presenter-source"
init_repo "$work/content-source"
init_repo "$work/broker-source"
init_repo "$work/multiplexer-source"
init_repo "$work/state-source"
init_repo "$work/telemetry-source"
init_repo "$work/nested-source"
# Like a developer's engine checkout, this submodule keeps its own embedded
# .git directory rather than an absorbed one below .git/modules.
git -c protocol.file.allow=always clone -q "$work/multiplexer-source" \
    "$KILIX_DIR/third_party/kilix-multiplexer"
git -c protocol.file.allow=always -C "$KILIX_DIR" submodule add \
    "$work/multiplexer-source" third_party/kilix-multiplexer >/dev/null
git -c protocol.file.allow=always -C "$KILIX_DIR" submodule add \
    "$work/state-source" third_party/kilix-state >/dev/null
git -C "$KILIX_DIR" commit -q -m old-submodules
# pleb's reconcile_kilix_submodules sets this on every real Kilix checkout,
# and an embedded submodule may carry linked worktrees. Together they
# make a recursive checkout die part-way ("relocate_gitdir ... with more than
# one worktree not supported"), which once left HEAD on the target with
# half the tree rolled back.
git -C "$KILIX_DIR" config --local submodule.recurse true
git -C "$KILIX_DIR/third_party/kilix-multiplexer" worktree add -q --detach \
    "$work/multiplexer-worktree"
mkdir -p "$KILIX_PREBUILT_HOME/bin"
printf '%s\n' old-engine >"$KILIX_PREBUILT_HOME/bin/kitty"
mkdir -p "$KILIX_STATE_DIRECTORY" \
    "$KILIX_BUILD_DIRECTORY/generations/build.OldCurrent" \
    "$KILIX_BUILD_DIRECTORY/libraries/kitty-pty-broker"
mkdir -p "$HOME/.local/bin" \
    "$KILIX_DATA_HOME/voice/runtime/generations/runtime.Old/bin" \
    "$KILIX_DATA_HOME/voice/lib/library.Old" \
    "$KILIX_DATA_HOME/voice/models/model.Old"
chmod 0700 "$KILIX_STORAGE_HOME" "$KILIX_STATE_DIRECTORY" \
    "$KILIX_BUILD_DIRECTORY"
ln -s generations/build.OldCurrent "$KILIX_BUILD_DIRECTORY/current"
if [ "$previous_mode" = present ]; then
    mkdir -p "$KILIX_BUILD_DIRECTORY/generations/build.OldPrevious"
    ln -s generations/build.OldPrevious "$KILIX_BUILD_DIRECTORY/previous"
    printf '%s\n' older-generation \
        >"$KILIX_BUILD_DIRECTORY/previous/sentinel"
fi
printf '%s\n' old-stamp >"$KILIX_STATE_DIRECTORY/fork-built-ref"
chmod 0600 "$KILIX_STATE_DIRECTORY/fork-built-ref"
printf '%s\n' old-source >"$KILIX_BUILD_DIRECTORY/current/source-id"
printf '%s\n' old-built-engine >"$KILIX_BUILD_DIRECTORY/current/engine"
printf '%s\n' old-broker \
    >"$KILIX_BUILD_DIRECTORY/libraries/kitty-pty-broker/marker"
for tool in kilix-tts kilix-stt kilix-voiced; do
    printf 'old-%s\n' "$tool" \
        >"$KILIX_DATA_HOME/voice/runtime/generations/runtime.Old/bin/$tool"
    ln -s "$KILIX_DATA_HOME/voice/runtime/current/bin/$tool" \
        "$HOME/.local/bin/$tool"
done
printf '%s\n' old-voice-stamp \
    >"$KILIX_STATE_DIRECTORY/kilix-voice-install.refs"
ln -s generations/runtime.Old \
    "$KILIX_DATA_HOME/voice/runtime/current"
ln -s library.Old "$KILIX_DATA_HOME/voice/lib/current"
ln -s model.Old "$KILIX_DATA_HOME/voice/models/small-en-us"
printf '%s\n' old-root >"$work/root-output"
cp "$work/root-output" "$work/root-backup"
git -C "$PLEB_DIR" rev-parse HEAD >"$work/old-head"
git -C "$KILIX_DIR" rev-parse HEAD >"$work/old-kilix-head"
git -C "$KILIX_DIR/third_party/kilix-multiplexer" rev-parse HEAD \
    >"$work/old-multiplexer-head"
git -C "$KILIX_DIR/third_party/kilix-state" rev-parse HEAD \
    >"$work/old-state-head"
. "$script"

# Replace only the privileged snapshot functions: checkout/path rollback is the
# production implementation under test, while the root-managed representative
# stays inside the temporary test directory.
restore_root_stack_snapshot() { cp "$work/root-backup" "$work/root-output"; }
remove_root_stack_snapshot() { :; }

_STACK_TXN_DIR="$(mktemp -d "$PLEB_STATE_HOME/stack-rollback.XXXXXX")"
record_stack_checkout "$PLEB_DIR" pleb pleb
record_stack_checkout "$PLEBIAN_OS_DIR" os plebian-os
record_stack_checkout "$KILIX_DIR" kilix kilix
record_kilix_submodule_tree
record_stack_checkout "$KILIX95_DIR" kilix95 "kilix 95"
validate_shared_settings_snapshot_path
snapshot_stack_path "$GPU_TERMINAL_SETTINGS_FILE" shared-settings
snapshot_stack_path "$KILIX_PREBUILT_HOME" kilix-prebuilt
snapshot_kilix_engine_generation
snapshot_stack_path "$KILIX_STATE_DIRECTORY/fork-built-ref" fork-stamp
snapshot_stack_path "$PLEB_STATE_HOME/kilix-fork-built-ref" legacy-fork-stamp
snapshot_stack_path "$KILIX_PTY_BROKER_BUILD" kilix-pty-broker-build
snapshot_stack_path "$KILIX_VOICE_TTS_BIN" kilix-voice-tts-bin
snapshot_stack_path "$KILIX_VOICE_STT_BIN" kilix-voice-stt-bin
snapshot_stack_path "$KILIX_VOICE_DAEMON_BIN" kilix-voice-daemon-bin
snapshot_stack_path "$KILIX_VOICE_RUNTIME_LINK" kilix-voice-runtime
snapshot_stack_path "$KILIX_VOICE_STAMP" kilix-voice-stamp
snapshot_stack_path "$KILIX_VOICE_LIBRARY_LINK" kilix-voice-library
snapshot_stack_path "$KILIX_VOICE_MODEL_LINK" kilix-voice-model
_STACK_ROOT_TXN_DIR=/var/lib/plebian-os/update-rollback.test
_STACK_TXN_ACTIVE=1
_STACK_TXN_COMMITTED=0
begin_kilix_engine_mutation
trap stack_transaction_cleanup EXIT

printf '%s\n' new >"$PLEB_DIR/tracked"
git -C "$PLEB_DIR" add tracked
git -C "$PLEB_DIR" commit -q -m new
printf '%s\n' new-engine >"$KILIX_PREBUILT_HOME/bin/kitty"
printf '%s\n' new-managed-default >>"$GPU_TERMINAL_SETTINGS_FILE"
mv "$KILIX_BUILD_DIRECTORY/current" "$KILIX_BUILD_DIRECTORY/previous"
mkdir -p "$KILIX_BUILD_DIRECTORY/generations/build.NewFailed"
ln -s generations/build.NewFailed "$KILIX_BUILD_DIRECTORY/current"
printf '%s\n' new-source >"$KILIX_BUILD_DIRECTORY/current/source-id"
printf '%s\n' new-built-engine >"$KILIX_BUILD_DIRECTORY/current/engine"
printf '%s\n' new-stamp >"$KILIX_STATE_DIRECTORY/fork-built-ref"
printf '%s\n' new-broker \
    >"$KILIX_BUILD_DIRECTORY/libraries/kitty-pty-broker/marker"
for tool in kilix-tts kilix-stt kilix-voiced; do
    rm -f -- "$HOME/.local/bin/$tool"
    printf 'new-%s\n' "$tool" >"$HOME/.local/bin/$tool"
done
printf '%s\n' new-voice-stamp \
    >"$KILIX_STATE_DIRECTORY/kilix-voice-install.refs"
mkdir -p "$KILIX_DATA_HOME/voice/runtime/generations/runtime.New" \
    "$KILIX_DATA_HOME/voice/lib/library.New" \
    "$KILIX_DATA_HOME/voice/models/model.New"
ln -sfn generations/runtime.New \
    "$KILIX_DATA_HOME/voice/runtime/current"
ln -sfn library.New "$KILIX_DATA_HOME/voice/lib/current"
ln -sfn model.New "$KILIX_DATA_HOME/voice/models/small-en-us"
printf '%s\n' new-root >"$work/root-output"
for module in kilix-multiplexer kilix-state; do
    checkout="$KILIX_DIR/third_party/$module"
    git -C "$checkout" config user.name test
    git -C "$checkout" config user.email test@example.invalid
    printf '%s\n' new >"$checkout/tracked"
    git -C "$checkout" add tracked
    git -C "$checkout" commit -q -m new
    git -C "$KILIX_DIR" add "third_party/$module"
done
git -c protocol.file.allow=always \
    -C "$KILIX_DIR/third_party/kilix-multiplexer" submodule add \
    "$work/nested-source" extensions/new-nested-module >/dev/null
git -C "$KILIX_DIR/third_party/kilix-multiplexer" commit -q \
    -m new-nested-submodule
git -C "$KILIX_DIR" add third_party/kilix-multiplexer
git -c protocol.file.allow=always -C "$KILIX_DIR" submodule add \
    "$work/presenter-source" third_party/kitty-frame-presenter >/dev/null
git -c protocol.file.allow=always -C "$KILIX_DIR" submodule add \
    "$work/content-source" third_party/kilix-content >/dev/null
git -c protocol.file.allow=always -C "$KILIX_DIR" submodule add \
    "$work/broker-source" third_party/kitty-pty-broker >/dev/null
git -c protocol.file.allow=always -C "$KILIX_DIR" submodule add \
    "$work/telemetry-source" third_party/kilix-telemetry >/dev/null
git -C "$KILIX_DIR" commit -q -m submodules
export PLEBIAN_OS_UPDATE_TEST_FAIL_AFTER="$boundary"
test_fail_after_boundary "$boundary"
'''
        for boundary in ("os-layer", "pleb-checkout", "pleb-install",
                         "component-update"):
            for previous_mode in ("present", "absent"):
                with self.subTest(boundary=boundary, previous=previous_mode), \
                        tempfile.TemporaryDirectory() as td:
                    self._assert_injected_boundary_rollback(
                        harness, td, boundary, previous_mode
                    )

    def _assert_injected_boundary_rollback(
            self, harness, td, boundary, previous_mode):
        # A caller/session-provided data root must lose to the fixture's root.
        result = subprocess.run(
            ["bash", "-c", harness, "harness", str(UPDATE_PATH), td,
             boundary, previous_mode],
            env={**os.environ, "KILIX_DATA_HOME": str(Path(td) / "ambient")},
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("restored the pre-update", result.stdout)
        work = Path(td)
        self.assertEqual(
            subprocess.check_output(
                ["git", "-C", str(work / "pleb"), "rev-parse", "HEAD"],
                text=True,
            ).strip(),
            (work / "old-head").read_text().strip(),
        )
        self.assertEqual(
            subprocess.check_output(
                ["git", "-C", str(work / "kilix"), "rev-parse", "HEAD"],
                text=True,
            ).strip(),
            (work / "old-kilix-head").read_text().strip(),
        )
        self.assertEqual(
            subprocess.check_output(
                ["git", "-C", str(work / "kilix"), "status", "--porcelain"],
                text=True,
            ).strip(),
            "",
        )
        self.assertFalse(
            (work / "kilix/third_party/kitty-frame-presenter/tracked").exists()
        )
        self.assertFalse(
            (work / "kilix/third_party/kilix-content/tracked").exists()
        )
        self.assertFalse(
            (work / "kilix/third_party/kitty-pty-broker/tracked").exists()
        )
        self.assertFalse(
            (work / "kilix/third_party/kilix-telemetry/tracked").exists()
        )
        self.assertFalse(
            (work / "kilix/third_party/kilix-multiplexer/extensions" /
             "new-nested-module").exists()
        )
        for module, snapshot in (
                ("kilix-multiplexer", "old-multiplexer-head"),
                ("kilix-state", "old-state-head")):
            self.assertEqual(
                subprocess.check_output(
                    ["git", "-C", str(work / "kilix/third_party" / module),
                     "rev-parse", "HEAD"],
                    text=True,
                ).strip(),
                (work / snapshot).read_text().strip(),
            )
        self.assertEqual(
            (work / "kilix-storage/build/libraries/kitty-pty-broker/marker")
            .read_text().strip(),
            "old-broker",
        )
        voice_data = work / "kilix-storage" / "data" / "voice"
        for name in ("kilix-tts", "kilix-stt", "kilix-voiced"):
            self.assertEqual(
                os.readlink(work / "home" / ".local" / "bin" / name),
                str(voice_data / "runtime" / "current" / "bin" / name),
            )
            self.assertEqual(
                (voice_data / "runtime" / "generations" / "runtime.Old" /
                 "bin" / name).read_text().strip(),
                f"old-{name}",
            )
        self.assertEqual(
            (work / "kilix-storage" / "state" /
             "kilix-voice-install.refs").read_text().strip(),
            "old-voice-stamp",
        )
        for link, expected in (
                (voice_data / "runtime" / "current",
                 "generations/runtime.Old"),
                (voice_data / "lib" / "current", "library.Old"),
                (voice_data / "models" / "small-en-us", "model.Old")):
            self.assertEqual(os.readlink(link), expected)
        self.assertEqual(
            (work / "kilix-storage" / "prebuilt" / "kitty.app" /
             "bin" / "kitty").read_text().strip(),
            "old-engine",
        )
        self.assertEqual((work / "root-output").read_text().strip(),
                         "old-root")
        self.assertEqual(
            (work / "gpu-terminal" / "settings.conf").read_text().strip(),
            "old-settings",
        )
        self.assertEqual(
            (work / "kilix-storage" / "build" / "current" /
             "source-id").read_text().strip(),
            "old-source",
        )
        self.assertEqual(
            (work / "kilix-storage" / "build" / "current" /
             "engine").read_text().strip(),
            "old-built-engine",
        )
        self.assertEqual(
            os.readlink(work / "kilix-storage" / "build" / "current"),
            "generations/build.OldCurrent",
        )
        previous = work / "kilix-storage" / "build" / "previous"
        expected_generations = {"build.OldCurrent"}
        if previous_mode == "present":
            self.assertEqual(
                os.readlink(previous),
                "generations/build.OldPrevious",
            )
            self.assertEqual(
                (previous / "sentinel").read_text().strip(),
                "older-generation",
            )
            expected_generations.add("build.OldPrevious")
        else:
            self.assertFalse(previous.exists() or previous.is_symlink())
        self.assertFalse(
            (work / "kilix-storage" / "build" / "generations" /
             "build.NewFailed").exists()
        )
        self.assertEqual(
            {
                path.name for path in
                (work / "kilix-storage" / "build" /
                 "generations").iterdir()
            },
            expected_generations,
        )
        stamp = work / "kilix-storage" / "state" / "fork-built-ref"
        self.assertEqual(stamp.read_text().strip(), "old-stamp")
        self.assertEqual(stamp.stat().st_mode & 0o777, 0o600)
        self.assertEqual(stamp.stat().st_nlink, 1)
        self.assertTrue(
            (work / "state" / "kilix-fork-built-ref").exists()
        )
        self.assertEqual(
            (work / "state" / "kilix-fork-built-ref").read_text().strip(),
            "legacy-stamp",
        )
        self.assertEqual(
            list((work / "state").glob("stack-rollback.*")), []
        )


class FirstbootBoundTests(unittest.TestCase):
    def test_bounded_attempts_fit_inside_one_ordered_start_job(self):
        self.assertIn("TimeoutStartSec=5h45min", FIRSTBOOT)
        self.assertIn("KillMode=mixed", FIRSTBOOT)
        self.assertNotIn("Restart=", FIRSTBOOT)
        self.assertIn(
            "ExecStart=/usr/sbin/plebian-os-firstboot-attempt run "
            "/usr/sbin/plebian-os-provision",
            FIRSTBOOT,
        )
        runner = ATTEMPT.read_text()
        self.assertIn("PLEBIAN_OS_FIRSTBOOT_STALL_TIMEOUT:-1200", runner)
        self.assertIn("PLEBIAN_OS_FIRSTBOOT_CEILING:-18000", runner)
        self.assertIn("PLEBIAN_OS_FIRSTBOOT_RETRY_DELAY:-60", runner)
        self.assertNotIn("timeout --signal", runner)
        # The five-hour ceiling covers every attempt and delay; the 35-minute
        # dpkg-safe stop sequence after it stays inside the outer timeout.
        self.assertGreater(5 * 3600 + 45 * 60, 18000 + 600 + 900 + 600)
        self.assertIn("ExecStopPost=-/bin/rm -f /etc/sudoers.d/plebian-os-provision",
                      FIRSTBOOT)
        self.assertIn("ExecCondition=/usr/sbin/plebian-os-firstboot-attempt check",
                      FIRSTBOOT)
        marker = FIRSTBOOT.index(
            "ExecStartPost=/usr/bin/install -Dm644 /dev/null /var/lib/plebian-os/provisioned")
        clear = FIRSTBOOT.index(
            "ExecStartPost=/usr/sbin/plebian-os-firstboot-attempt success")
        self.assertLess(marker, clear, "attempt state must not clear before the success marker")

    def test_firstboot_holds_daily_apt_jobs(self):
        self.assertIn("Before=apt-daily.service apt-daily-upgrade.service", FIRSTBOOT)

    def test_retry_runner_stays_in_one_invocation_until_success(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            counter = root / "counter"
            command = root / "eventual-success"
            command.write_text(
                "#!/bin/sh\n"
                "n=$(cat \"$1\" 2>/dev/null || echo 0)\n"
                "n=$((n + 1))\n"
                "printf '%s\\n' \"$n\" >\"$1\"\n"
                "test \"$n\" -ge 3\n"
            )
            command.chmod(0o755)
            env = {
                **os.environ,
                "PLEBIAN_OS_STATE_DIR": str(root / "state"),
                "PLEBIAN_OS_FIRSTBOOT_MAX_ATTEMPTS": "3",
                "PLEBIAN_OS_FIRSTBOOT_STALL_TIMEOUT": "5",
                "PLEBIAN_OS_FIRSTBOOT_POLL_INTERVAL": "0.2",
                "PLEBIAN_OS_FIRSTBOOT_RETRY_DELAY": "0",
                "PLEBIAN_OS_TEMP_SUDOERS": str(root / "temporary-sudoers"),
            }
            result = subprocess.run(
                ["sh", str(ATTEMPT), "run", str(command), str(counter)],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(counter.read_text().strip(), "3")
            self.assertEqual(
                (root / "state" / "firstboot-attempts").read_text().strip(),
                "3",
            )

    def test_retry_runner_stops_at_the_bound_and_cleans_temporary_sudoers(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            counter = root / "counter"
            temporary_sudoers = root / "temporary-sudoers"
            command = root / "always-fails"
            command.write_text(
                "#!/bin/sh\n"
                "n=$(cat \"$1\" 2>/dev/null || echo 0)\n"
                "printf '%s\\n' \"$((n + 1))\" >\"$1\"\n"
                "printf 'temporary grant\\n' >\"$2\"\n"
                "exit 9\n"
            )
            command.chmod(0o755)
            env = {
                **os.environ,
                "PLEBIAN_OS_STATE_DIR": str(root / "state"),
                "PLEBIAN_OS_FIRSTBOOT_MAX_ATTEMPTS": "3",
                "PLEBIAN_OS_FIRSTBOOT_STALL_TIMEOUT": "5",
                "PLEBIAN_OS_FIRSTBOOT_POLL_INTERVAL": "0.2",
                "PLEBIAN_OS_FIRSTBOOT_RETRY_DELAY": "0",
                "PLEBIAN_OS_TEMP_SUDOERS": str(temporary_sudoers),
            }
            result = subprocess.run(
                [
                    "sh", str(ATTEMPT), "run", str(command), str(counter),
                    str(temporary_sudoers),
                ],
                env=env,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 9, result.stderr)
            self.assertEqual(counter.read_text().strip(), "3")
            self.assertFalse(temporary_sudoers.exists())
            self.assertIn("exhausted 3/3", result.stderr)

    def test_retry_runner_stops_each_stalled_attempt(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            admindir = root / "dpkg"
            (admindir / "updates").mkdir(parents=True)
            (admindir / "status").touch()
            counter = root / "counter"
            command = root / "hangs"
            command.write_text(
                "#!/bin/sh\n"
                "n=$(cat \"$1\" 2>/dev/null || echo 0)\n"
                "printf '%s\\n' \"$((n + 1))\" >\"$1\"\n"
                "sleep 30\n"
            )
            command.chmod(0o755)
            env = {
                **os.environ,
                "PLEBIAN_OS_STATE_DIR": str(root / "state"),
                "PLEBIAN_OS_DPKG_ADMINDIR": str(admindir),
                "PLEBIAN_OS_FIRSTBOOT_PACKAGE_COMMS": root.name,
                "PLEBIAN_OS_PROVISION_LOG": str(root / "provision.log"),
                "PLEBIAN_OS_FIRSTBOOT_MAX_ATTEMPTS": "2",
                "PLEBIAN_OS_FIRSTBOOT_STALL_TIMEOUT": "1",
                "PLEBIAN_OS_FIRSTBOOT_POLL_INTERVAL": "0.2",
                "PLEBIAN_OS_FIRSTBOOT_RETRY_DELAY": "0",
                "PLEBIAN_OS_TEMP_SUDOERS": str(root / "temporary-sudoers"),
            }
            result = subprocess.run(
                ["sh", str(ATTEMPT), "run", str(command), str(counter)],
                env=env,
                capture_output=True,
                text=True,
                # Allow both supervised stops to finish even on a busy builder.
                # A missed stop still exceeds this bound on the first sleep.
                timeout=20,
            )
            self.assertEqual(result.returncode, 124, result.stderr)
            self.assertEqual(counter.read_text().strip(), "2")
            self.assertEqual(result.stderr.count("stopped after no progress for 1s"), 2)
            self.assertIn("exhausted 2/2", result.stderr)

    def test_attempt_bound_persists_until_success(self):
        with tempfile.TemporaryDirectory() as td:
            env = {**os.environ, "PLEBIAN_OS_STATE_DIR": td,
                   "PLEBIAN_OS_FIRSTBOOT_MAX_ATTEMPTS": "3"}
            for _ in range(3):
                subprocess.run(["sh", str(ATTEMPT), "check"], env=env, check=True,
                               capture_output=True, text=True)
                subprocess.run(["sh", str(ATTEMPT), "begin"], env=env, check=True,
                               capture_output=True, text=True)
            exhausted = subprocess.run(["sh", str(ATTEMPT), "check"], env=env,
                                       capture_output=True, text=True)
            self.assertNotEqual(exhausted.returncode, 0)
            self.assertIn("exhausted 3/3", exhausted.stderr)
            subprocess.run(["sh", str(ATTEMPT), "success"], env=env, check=True)
            subprocess.run(["sh", str(ATTEMPT), "check"], env=env, check=True)

    def test_vm_waiter_reports_exhausted_inactive_attempts(self):
        source = (ROOT / "build" / "build_vm_image.py").read_text()
        self.assertIn('[ -s /var/lib/plebian-os/firstboot-attempts ]', source)
        self.assertIn('[ \\"$s\\" = inactive ]', source)


class ProvisioningLifecycleTests(unittest.TestCase):
    def test_snapshot_can_restore_live_sources(self):
        self.assertIn("restore_live_apt_sources", PROVISION)
        self.assertIn(".plebian-os-disabled", PROVISION)
        self.assertIn("https://deb.debian.org/debian", PROVISION)
        self.assertIn("https://security.debian.org/debian-security", PROVISION)
        self.assertIn("snapshot\\.debian\\.org", PROVISION)

    def test_release_snapshot_update_fails_closed(self):
        self.assertIn("PLEBIAN_OS_RELEASE_MODE", PROVISION)
        self.assertIn("apt-get update against snapshot", PROVISION)
        self.assertIn("refusing an unpinned/stale package closure", PROVISION)
        self.assertIn("release install closure resolved from an index other than snapshot",
                      PROVISION)

    def test_final_provenance_is_written_after_builds(self):
        package_call = PROVISION.rindex("\nwrite_package_manifest\n")
        source_call = PROVISION.rindex("\nwrite_source_tool_manifest\n")
        build_call = PROVISION.rindex("\n    build_kilix_fork\n")
        self.assertGreater(package_call, build_call)
        self.assertGreater(source_call, package_call)
        for artifact in ("packages.list", "versions.env", "apt-sources.list"):
            self.assertIn(artifact, PROVISION)
        for key in ("PLEBIAN_OS_COMMIT", "PLEB_COMMIT", "KILIX_COMMIT", "KILIX95_COMMIT",
                    "GO_VERSION", "KILIX_ENGINE_VERSION"):
            self.assertIn(key, PROVISION)

    def test_exact_go_pins_reach_install_update_and_session(self):
        keys = (
            "PLEBIAN_OS_KILIX_GO_VERSION",
            "PLEBIAN_OS_KILIX_GO_SHA256_AMD64",
            "PLEBIAN_OS_KILIX_GO_SHA256_ARM64",
        )
        for key in keys:
            self.assertIn(key, PROVISION)
            self.assertIn(key, UPDATE)
            self.assertIn(f"write_session_default {key}", PROVISION)
        self.assertIn('"GO_VERSION=$KILIX_GO_VERSION"', PROVISION)
        self.assertIn('"GO_SHA256=$sha"', PROVISION)


def _shell_function(source: str, name: str) -> str:
    start = source.index(f"\n{name}() {{\n") + 1
    return source[start:source.index("\n}\n", start) + 3]


class ReleaseAptProvenanceTests(unittest.TestCase):
    SNAPSHOT = "20260727T000000Z"

    def _gate(self, lines, phase):
        with tempfile.TemporaryDirectory() as td:
            index = Path(td) / "apt-sources.list"
            index.write_text("".join(f"{line}\n" for line in lines))
            script = (
                "set -euo pipefail\n"
                + _shell_function(PROVISION, "validate_release_apt_provenance")
                + 'validate_release_apt_provenance "$@"\n'
            )
            return subprocess.run(
                ["bash", "-c", script, "gate", str(index), phase, self.SNAPSHOT, "trixie"],
                text=True, capture_output=True, check=False,
            )

    def test_release_apt_provenance_gate_is_identical_in_both_scripts(self):
        self.assertEqual(
            _shell_function(PROVISION, "validate_release_apt_provenance"),
            _shell_function(UPDATE, "validate_release_apt_provenance"),
        )

    def test_release_apt_isolation_helpers_are_identical_in_every_script(self):
        deps = (ROOT / "provision" / "install-deps.sh").read_text()
        for name in (
            "validate_release_apt_provenance",
            "prepare_release_apt_config",
            "release_apt_get",
        ):
            with self.subTest(name=name):
                provision = _shell_function(PROVISION, name)
                self.assertEqual(provision, _shell_function(UPDATE, name))
                self.assertEqual(provision, _shell_function(deps, name))

    def test_release_apt_provenance_gate_rules(self):
        ts = self.SNAPSHOT
        cases = (
            ("install", [
                f"https://snapshot.debian.org/archive/debian/{ts} trixie main amd64",
                f"https://snapshot.debian.org/archive/debian-security/{ts} trixie-security main amd64",
            ], 0),
            ("install", [
                "https://snapshot.debian.org/archive/debian/20260712T000000Z trixie main amd64",
            ], 1),
            ("install", ["https://deb.debian.org/debian trixie main amd64"], 1),
            ("lifetime", [
                "https://deb.debian.org/debian trixie main amd64",
                "https://deb.debian.org/debian trixie-updates main $(ARCHITECTURE)",
                "https://security.debian.org/debian-security trixie-security main amd64",
                f"https://snapshot.debian.org/archive/debian/{ts} trixie main amd64",
            ], 0),
            ("lifetime", ["https://dl.google.com/linux/chrome/deb stable main amd64"], 1),
            ("lifetime", ["https://deb.debian.org/debian sid main amd64"], 1),
            ("lifetime", ["http://deb.debian.org.evil.example/debian trixie main amd64"], 1),
            ("lifetime", ["https://deb.debian.org/debian trixie-backports main amd64"], 0),
            ("lifetime", ["http://deb.debian.org/debian/ trixie-backports main amd64"], 0),
            ("lifetime", ["https://security.debian.org/debian-security trixie-backports main amd64"], 1),
            ("lifetime", ["https://deb.debian.org/debian-security trixie-backports main amd64"], 1),
            ("lifetime", [f"https://snapshot.debian.org/archive/debian/{ts} trixie-backports main amd64"], 1),
            ("lifetime", ["https://deb.debian.org/debian bookworm-backports main amd64"], 1),
            ("lifetime", [], 2),
        )
        for phase, lines, expected in cases:
            with self.subTest(phase=phase, lines=lines):
                result = self._gate(lines, phase)
                self.assertEqual(result.returncode, expected, result.stderr)
                if expected == 1:
                    self.assertIn(lines[0], result.stderr)

    @staticmethod
    def _run_updater_library(home: Path, body: str, path_prefix=None, extra_env=None):
        env = {**os.environ, "HOME": str(home), **(extra_env or {})}
        if path_prefix is not None:
            env["PATH"] = f"{path_prefix}:{os.environ['PATH']}"
        script = (
            "set -euo pipefail\n"
            "export PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY=1\n"
            f"PLEB_STATE_HOME={str(home / 'state')!r}\n"
            f"source {str(UPDATE_PATH)!r}\n"
            + body
        )
        return subprocess.run(
            ["bash", "-c", script], env=env, text=True, capture_output=True, check=False
        )

    def test_updater_reconciles_apt_with_the_provisioner_it_deploys(self):
        helper = re.search(r"^PROVISION_HELPER_DST=(\S+)$", UPDATE, re.M)
        self.assertIsNotNone(helper)
        # The root OS-layer install pairs each staged name with its destination.
        install = UPDATE[UPDATE.index("\nnames=(\n"):]
        names = re.search(r"^names=\(\n(.*?)^\)", install, re.M | re.S)
        dests = re.search(r"^dests=\(\n(.*?)^\)", install, re.M | re.S)
        self.assertIsNotNone(names)
        self.assertIsNotNone(dests)
        installed = dict(zip(names.group(1).split(), dests.group(1).split(), strict=True))
        self.assertEqual(installed["plebian-os-provision"], helper.group(1))
        self.assertIn(
            'install -m 0755 "$prov/plebian-os-provision.sh" "$stage/plebian-os-provision"',
            UPDATE,
        )

    def test_updater_post_commit_reconcile_calls_the_provisioner(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bindir = root / "bin"
            bindir.mkdir()
            calls = root / "calls"
            sudo = bindir / "sudo"
            sudo.write_text(
                f"#!/bin/sh\nprintf 'sudo %s\\n' \"$*\" >> {str(calls)!r}\nexec \"$@\"\n"
            )
            helper = root / "plebian-os-provision"
            helper.write_text(
                f"#!/bin/sh\nprintf 'helper %s\\n' \"$*\" >> {str(calls)!r}\n"
                'exit "${HELPER_RC:-0}"\n'
            )
            for stub in (sudo, helper):
                stub.chmod(0o755)
            body = (
                'PLEBIAN_OS_RELEASE_MODE="$MODE"\n'
                'PROVISION_HELPER_DST="$HELPER"\n'
                "rc=0\nreconcile_release_apt_sources_after_commit || rc=$?\n"
                'printf "rc=%s\\n" "$rc"\n'
            )
            elevated = [] if os.geteuid() == 0 else [f"sudo {helper} --reconcile-apt-sources"]
            live = root / "live.env"
            live.write_text('PLEBIAN_OS_LIVE_SECURITY_UPDATES="1"\n')
            pinned = root / "pinned.env"
            pinned.write_text('PLEBIAN_OS_LIVE_SECURITY_UPDATES="1"\n'
                              'PLEBIAN_OS_LIVE_SECURITY_UPDATES="0"\n')
            absent = str(root / "absent.env")
            cases = (
                ({"MODE": "1", "HELPER": str(helper)}, "rc=0",
                 elevated + ["helper --reconcile-apt-sources"], None),
                ({"MODE": "1", "HELPER": str(helper), "HELPER_RC": "3"}, "rc=1",
                 elevated + ["helper --reconcile-apt-sources"],
                 "apt could not be moved to live Debian security sources"),
                ({"MODE": "1", "HELPER": str(root / "missing")}, "rc=1", [],
                 "is missing or unsafe"),
                ({"MODE": "0", "HELPER": str(helper)}, "rc=0", [], None),
                # A non-release image installed with the release apt lifecycle.
                ({"MODE": "0", "HELPER": str(helper),
                  "PLEBIAN_OS_FIRSTBOOT_ENV": str(live)}, "rc=0",
                 elevated + ["helper --reconcile-apt-sources"], None),
                # Last line wins, as in the provisioner's reader.
                ({"MODE": "0", "HELPER": str(helper),
                  "PLEBIAN_OS_FIRSTBOOT_ENV": str(pinned)}, "rc=0", [], None),
            )
            for extra, status, expected_calls, warning in cases:
                with self.subTest(**extra):
                    calls.unlink(missing_ok=True)
                    extra = {"PLEBIAN_OS_FIRSTBOOT_ENV": absent, **extra}
                    result = self._run_updater_library(root, body, bindir, extra)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn(status, result.stdout)
                    recorded = calls.read_text().splitlines() if calls.exists() else []
                    self.assertEqual(recorded, expected_calls)
                    if warning is not None:
                        self.assertIn(warning, result.stderr)

    def test_updater_gate_accepts_live_debian_indexes_after_install(self):
        codename = subprocess.run(
            ["bash", "-c", '. /etc/os-release 2>/dev/null; printf %s "${VERSION_CODENAME:-trixie}"'],
            text=True, capture_output=True, check=True,
        ).stdout
        self.assertIn('require_lifetime_release_apt_provenance "$stage/apt-sources.list"', UPDATE)
        cases = (
            ([f"http://deb.debian.org/debian {codename} main amd64",
              f"https://deb.debian.org/debian {codename}-updates main amd64",
              f"https://deb.debian.org/debian {codename}-backports main amd64",
              f"https://security.debian.org/debian-security {codename}-security main amd64"],
             None),
            ([f"https://security.debian.org/debian-security {codename}-backports main amd64"],
             "release apt provenance contains an index outside the Debian archive"),
            (["https://dl.google.com/linux/chrome/deb stable main amd64"],
             "release apt provenance contains an index outside the Debian archive"),
            ([], "release apt index provenance is empty"),
        )
        for lines, refusal in cases:
            with self.subTest(lines=lines), tempfile.TemporaryDirectory() as td:
                index = Path(td) / "apt-sources.list"
                index.write_text("".join(f"{line}\n" for line in lines))
                result = self._run_updater_library(
                    Path(td), f"require_lifetime_release_apt_provenance {str(index)!r}\n"
                )
                if refusal is None:
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(refusal, result.stderr)

    def test_updater_reports_apt_reconcile_failure_after_restarting(self):
        start = UPDATE.index("\ncommit_stack_transaction\napt_reconcile_rc=0\n") + 1
        tail = UPDATE[start:]
        self.assertTrue(tail.rstrip().endswith('exit "$apt_reconcile_rc"'))
        for reconcile_rc in (1, 0):
            with self.subTest(reconcile_rc=reconcile_rc), tempfile.TemporaryDirectory() as td:
                calls = Path(td) / "calls"
                script = (
                    "set -euo pipefail\n"
                    f"calls={str(calls)!r}\n"
                    "log() { :; }\nwarn() { :; }\n"
                    'commit_stack_transaction() { echo commit >>"$calls"; }\n'
                    "reconcile_release_apt_sources_after_commit() "
                    f'{{ echo reconcile >>"$calls"; return {reconcile_rc}; }}\n'
                    'seed_desktop_wallpaper_after_commit() { echo wallpaper >>"$calls"; }\n'
                    'prepare_kilix95_caches_update() { echo prepare >>"$calls"; }\n'
                    'restart_session_after_commit() { echo restart >>"$calls"; }\n'
                    "restart_arg=--restart\n"
                    + tail
                )
                result = subprocess.run(
                    ["bash", "-c", script], text=True, capture_output=True, check=False
                )
                self.assertEqual(result.returncode, reconcile_rc, result.stderr)
                self.assertEqual(calls.read_text().split(),
                                 ["commit", "reconcile", "wallpaper", "prepare", "restart"])

    def test_updater_reconciles_apt_sources_only_after_commit(self):
        committed = UPDATE.index("\ncommit_stack_transaction\n")
        reconciled = UPDATE.index(
            "reconcile_release_apt_sources_after_commit || apt_reconcile_rc=1")
        restarted = UPDATE.index("\nrestart_session_after_commit\n")
        self.assertLess(committed, reconciled)
        self.assertLess(reconciled, restarted)
        self.assertIn("--reconcile-apt-sources", UPDATE)
        self.assertIn('exit "$apt_reconcile_rc"', UPDATE)
        # apt sources change only after commit, so the rollback set has no apt.
        start = UPDATE.index("<<'ROOT_SNAPSHOT'\n")
        end = UPDATE.index("\nROOT_SNAPSHOT\n", start)
        self.assertNotIn("/etc/apt/", UPDATE[start:end])


class KilixEngineParkTests(unittest.TestCase):
    """The shape this updater parks the outgoing Kilix generation in.

    It is a contract with the engine's generation collector, which reclaims
    every generation it cannot see a reference to. kilix build.sh recognizes a
    parked generation only as

        $KILIX_BUILD_DIRECTORY/.update-rollback.<suffix>/<name>.entry

    (kilix tests/test_build_behavior.py pins that side). Park anywhere else and
    the nested `kilix --build` this updater runs deletes the generation the
    transaction is holding for its own rollback; the rollback then restores
    `previous` onto a deleted target, and every update path — `pleb update`
    and `plebian-os-update` alike — refuses to run against the result. These
    tests pin this side of the same literal shape, so neither side can move
    alone without a red test.
    """

    HARNESS = r'''
set -euo pipefail
script="$1"
work="$2"
previous_target="$3"
export HOME="$work/home"
export PLEB_STATE_HOME="$work/state"
export KILIX_STORAGE_HOME="$work/kilix-storage"
export KILIX_STATE_DIRECTORY="$KILIX_STORAGE_HOME/state"
export KILIX_BUILD_DIRECTORY="$KILIX_STORAGE_HOME/build"
export PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY=1
mkdir -p "$HOME" "$PLEB_STATE_HOME" "$KILIX_STATE_DIRECTORY" \
    "$KILIX_BUILD_DIRECTORY/generations/build.OldCurrent" \
    "$KILIX_BUILD_DIRECTORY/generations/build.OldPrevious"
chmod 0700 "$KILIX_STORAGE_HOME" "$KILIX_STATE_DIRECTORY" \
    "$KILIX_BUILD_DIRECTORY"
ln -s generations/build.OldCurrent "$KILIX_BUILD_DIRECTORY/current"
ln -s "$previous_target" "$KILIX_BUILD_DIRECTORY/previous"
set --
. "$script"
_STACK_TXN_DIR="$(mktemp -d "$PLEB_STATE_HOME/stack-rollback.XXXXXX")"
'''

    def _run(self, work: str, body: str,
             previous_target: str = "generations/build.OldPrevious"):
        return subprocess.run(
            ["bash", "-c", self.HARNESS + body, "harness", str(UPDATE_PATH),
             work, previous_target],
            text=True, capture_output=True, check=False,
        )

    def test_outgoing_generation_parks_in_the_collector_contract_shape(self):
        with tempfile.TemporaryDirectory() as td:
            result = self._run(td, '''
snapshot_kilix_engine_generation
begin_kilix_engine_mutation
printf 'PARK=%s\\n' "$(cat "$_STACK_TXN_DIR/kilix-engine.park")"
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            park = Path([
                line.split("=", 1)[1] for line in result.stdout.splitlines()
                if line.startswith("PARK=")
            ][0])
            build = Path(td) / "kilix-storage" / "build"

            # The literal shape kilix build.sh protects.
            self.assertEqual(park.parent, build)
            self.assertRegex(park.name, r"^\.update-rollback\.[A-Za-z0-9]+$")
            parked = list(park.iterdir())
            self.assertEqual(len(parked), 1, parked)
            self.assertTrue(parked[0].name.endswith(".entry"), parked[0].name)
            self.assertEqual(
                os.readlink(parked[0]), "generations/build.OldPrevious")
            self.assertFalse((build / "previous").is_symlink())

    def test_parked_generation_is_restored_from_that_shape(self):
        with tempfile.TemporaryDirectory() as td:
            result = self._run(td, '''
snapshot_kilix_engine_generation
begin_kilix_engine_mutation
restore_kilix_engine_generation
printf 'RESTORED\\n'
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("RESTORED", result.stdout)
            build = Path(td) / "kilix-storage" / "build"
            self.assertEqual(
                os.readlink(build / "previous"),
                "generations/build.OldPrevious")
            self.assertEqual(list(build.glob(".update-rollback.*")), [],
                             "the park must not outlive the transaction")

    def test_parked_generation_is_retired_on_commit(self):
        with tempfile.TemporaryDirectory() as td:
            # Exactly what kilix build.sh does when it promotes: `current` is
            # *moved* onto `previous`, so the recorded identity still matches.
            result = self._run(td, '''
snapshot_kilix_engine_generation
begin_kilix_engine_mutation
mkdir -p "$KILIX_BUILD_DIRECTORY/generations/build.New"
mv "$KILIX_BUILD_DIRECTORY/current" "$KILIX_BUILD_DIRECTORY/previous"
ln -s generations/build.New "$KILIX_BUILD_DIRECTORY/current"
commit_kilix_engine_generation
printf 'COMMITTED\\n'
''')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("COMMITTED", result.stdout)
            build = Path(td) / "kilix-storage" / "build"
            self.assertEqual(
                os.readlink(build / "previous"),
                "generations/build.OldCurrent")
            self.assertEqual(list(build.glob(".update-rollback.*")), [])
            self.assertFalse(
                (build / "generations" / "build.OldPrevious").exists())

    def test_a_previous_entry_with_no_generation_left_is_repaired(self):
        # What a pre-fix updater left behind: the collector reclaimed the parked
        # generation, so rollback restored `previous` onto nothing. Every update
        # path refused to start against that, with no way out but hand surgery.
        with tempfile.TemporaryDirectory() as td:
            result = self._run(td, '''
snapshot_kilix_engine_generation
printf 'IDENTITY=%s\\n' \\
    "$(cat "$_STACK_TXN_DIR/kilix-engine.previous.identity")"
''', previous_target="generations/build.Reclaimed")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertNotIn("refusing unsafe Kilix previous", result.stderr)
            self.assertIn("is gone; retiring the stale entry", result.stderr)
            self.assertIn("IDENTITY=absent", result.stdout)
            build = Path(td) / "kilix-storage" / "build"
            self.assertFalse((build / "previous").is_symlink())

    def test_a_previous_entry_outside_the_build_directory_is_still_refused(self):
        # The repair is scoped to entries naming a missing generation of this
        # build directory; anything else is still a refusal, not a deletion.
        with tempfile.TemporaryDirectory() as td:
            result = self._run(td, '''
snapshot_kilix_engine_generation
''', previous_target="../../../etc")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(
                "refusing unsafe Kilix previous generation entry",
                result.stderr)
            build = Path(td) / "kilix-storage" / "build"
            self.assertTrue((build / "previous").is_symlink())


class SourceCheckoutPreflightTests(unittest.TestCase):
    def test_production_query_is_read_only_and_refuses_tracked_and_untracked_changes(self):
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            repos = {name: home / "sources" / name for name in ("pleb", "kilix", "kilix95", "os")}
            for repo in repos.values():
                repo.mkdir(parents=True)
                git = ["git", "-C", str(repo)]
                subprocess.run(git + ["init", "-q"], check=True)
                (repo / "README.md").write_text("release bytes\n")
                subprocess.run(git + ["add", "README.md"], check=True)
                subprocess.run(git + ["-c", "user.name=test", "-c", "user.email=test@example.invalid",
                                      "commit", "-qm", "fixture"], check=True)
            data = home / "not-allocated-data"
            admindir = home / "dpkg"
            admindir.mkdir()
            (admindir / "status").touch()
            env = {"HOME": str(home), "PATH": os.environ["PATH"], "LANG": "C",
                   "DPKG_ADMINDIR": str(admindir),
                   "GPU_TERMINAL_HOME": str(data), "GPU_TERMINAL_SOURCE_HOME": str(home / "sources"),
                   "PLEB_DIR": str(repos["pleb"]), "KILIX_DIR": str(repos["kilix"]),
                   "KILIX95_DIR": str(repos["kilix95"]), "PLEBIAN_OS_DIR": str(repos["os"])}

            def run():
                return subprocess.run(["bash", str(UPDATE_PATH), "--check-source-checkouts"],
                                      env=env, capture_output=True, text=True, timeout=10)

            self.assertEqual(run().returncode, 0)
            self.assertFalse(data.exists(), "read-only preflight allocated persistent storage")
            for name, tracked in (("pleb", True), ("kilix", False), ("kilix95", True), ("os", False)):
                with self.subTest(component=name, tracked=tracked):
                    path = repos[name] / ("README.md" if tracked else "operator.bin")
                    path.write_bytes(b"owner bytes\x00\xff\n")
                    result = run()
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertIn("has local changes; refusing a whole-stack update", result.stderr)
                    self.assertEqual(path.read_bytes(), b"owner bytes\x00\xff\n")
                    self.assertFalse(data.exists())
                    if tracked:
                        path.write_text("release bytes\n")
                    else:
                        path.unlink()
            self.assertEqual(run().returncode, 0)
            self.assertFalse(data.exists())


class UpdateLockHandoffTests(unittest.TestCase):
    def _env(self, home, inherited=None):
        env = {**os.environ, "HOME": str(home),
               "PLEB_STATE_HOME": str(home / "state"),
               "PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY": "1"}
        env.pop("PLEB_UPDATE_LOCK_FD", None)
        if inherited is not None:
            env["PLEB_UPDATE_LOCK_FD"] = str(inherited)
        return env

    def _argv(self, body="acquire_update_lock\n"):
        return ["bash", "-c", "set -euo pipefail\n"
                f"source {str(UPDATE_PATH)!r}\n" + body]

    def test_nested_install_update_and_failure_receive_component_ownership_only(self):
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            packet = home / "stack-env.sh"
            packet.write_text(re.search(r"^stack_env=\(.*?^\)", UPDATE, re.M | re.S).group())
            consumer = home / "consumer"
            consumer.write_text(
                '#!/bin/bash\nset -euo pipefail\n'
                '[ "$PLEB_RELEASE_HOP_APPLY" = 1 ]\n[ "$PLEB_SELF_UPDATE" = 0 ]\n'
                '[ "$PLEB_UPDATE_LOCK_FD" = 9 ]\n'
                'flock -n "$PLEB_UPDATE_LOCK_FD"\nflock -n "$KILIX_TRANSACTION_LOCK_FD"\n'
                'printf "CHILD %s\\n" "$1"\nexit "${CHILD_STATUS:-0}"\n'
            )
            consumer.chmod(0o755)
            body = (
                'acquire_update_lock\n'
                'exec {engine}>"$PLEB_STATE_HOME/engine.lock"\nflock -n "$engine"\n'
                'KILIX_TRANSACTION_LOCK_FD="$engine"\n'
                'KILIX_TRANSACTION_LOCK_PATH="$PLEB_STATE_HOME/engine.lock"\n'
                'unset PLEB_RELEASE_HOP_APPLY PLEB_SELF_UPDATE\n'
                f'source {str(packet)!r}\n'
                '[ -z "${PLEB_RELEASE_HOP_APPLY+x}" ]\n'
                f'env "${{stack_env[@]}}" {str(consumer)!r} install\n'
                f'env "${{stack_env[@]}}" {str(consumer)!r} update --no-restart\n'
                'set +e\n'
                f'env "${{stack_env[@]}}" CHILD_STATUS=7 {str(consumer)!r} update --no-restart\n'
                'status=$?\nset -e\n[ "$status" = 7 ]\n'
                'if flock -n "$PLEB_STATE_HOME/update.lock" true; then exit 91; fi\n'
                'if flock -n "$PLEB_STATE_HOME/engine.lock" true; then exit 92; fi\n'
            )
            result = subprocess.run(self._argv(body), env=self._env(home),
                                    capture_output=True, text=True, timeout=10)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout.splitlines(), ["CHILD install", "CHILD update", "CHILD update"])

    def test_inherited_caller_lock_survives_nested_cleanup_and_excludes_competitor(self):
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            state = home / "state"
            state.mkdir(mode=0o700)
            # The old named-hop caller exports a held descriptor >=10. The
            # updater must share its open file description, not reopen its path.
            original = os.open(state / "update.lock", os.O_RDWR | os.O_CREAT, 0o644)
            os.fchmod(original, 0o644)
            held = fcntl.fcntl(original, fcntl.F_DUPFD_CLOEXEC, 10)
            os.close(original)
            fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
            child = subprocess.Popen(
                self._argv("acquire_update_lock\n"
                           "trap stack_transaction_cleanup EXIT\n"
                           "[ \"$PLEB_UPDATE_LOCK_FD\" = 9 ]\n"
                           "[ \"$(stat -c '%a' \"$PLEB_STATE_HOME/update.lock\")\" = 600 ]\n"
                           "bash -c 'set -euo pipefail; script=\"$1\"; set --; source \"$script\"; "
                           "acquire_update_lock; trap stack_transaction_cleanup EXIT' nested "
                           f"{str(UPDATE_PATH)!r}\n"
                           "[ \"$(stat -Lc '%d:%i' /proc/$$/fd/9)\" = "
                           "\"$(stat -c '%d:%i' \"$PLEB_STATE_HOME/update.lock\")\" ]\n"
                           "printf 'ACQUIRED\\n'\nread -r finish\n"),
                env=self._env(home, held), pass_fds=(held,), text=True,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            try:
                with selectors.DefaultSelector() as ready:
                    ready.register(child.stdout, selectors.EVENT_READ)
                    self.assertTrue(ready.select(10), "inherited lock acquisition timed out")
                    self.assertEqual(child.stdout.readline(), "ACQUIRED\n")
                competitor = subprocess.run(self._argv(), env=self._env(home),
                                            capture_output=True, text=True, timeout=10)
                self.assertNotEqual(competitor.returncode, 0)
                self.assertIn("already running", competitor.stderr)
                _out, error = child.communicate("finish\n", timeout=10)
                self.assertEqual(child.returncode, 0, error)
                competitor_fd = os.open(state / "update.lock", os.O_RDWR)
                try:
                    with self.assertRaises(BlockingIOError):
                        fcntl.flock(competitor_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                finally:
                    os.close(competitor_fd)
                fcntl.flock(held, fcntl.LOCK_UN)
                successor = subprocess.run(self._argv(), env=self._env(home),
                                           capture_output=True, text=True, timeout=10)
                self.assertEqual(successor.returncode, 0, successor.stderr)
            finally:
                if child.poll() is None:
                    child.kill()
                    child.communicate(timeout=10)
                os.close(held)

    def test_inherited_lock_rejects_invalid_closed_and_wrong_path_descriptors(self):
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            state = home / "state"
            state.mkdir(mode=0o700)
            (state / "update.lock").touch(mode=0o600)
            wrong = os.open(home / "other.lock", os.O_RDWR | os.O_CREAT, 0o600)
            try:
                for value, passed, diagnostic in (
                    ("invalid", (), "numeric inherited descriptor"),
                    ("9999", (), "not open in this process"),
                    (str(wrong), (wrong,), "does not refer to"),
                ):
                    with self.subTest(value=value):
                        result = subprocess.run(self._argv(), env=self._env(home, value),
                                                pass_fds=passed, capture_output=True,
                                                text=True, timeout=10)
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn(diagnostic, result.stderr)
            finally:
                os.close(wrong)

    def test_same_path_descriptor_cannot_bypass_another_open_file_description_lock(self):
        with tempfile.TemporaryDirectory() as td:
            home = Path(td)
            state = home / "state"
            state.mkdir(mode=0o700)
            held = os.open(state / "update.lock", os.O_RDWR | os.O_CREAT, 0o600)
            other = os.open(state / "update.lock", os.O_RDWR)
            try:
                fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
                result = subprocess.run(self._argv(), env=self._env(home, other),
                                        pass_fds=(other,), capture_output=True,
                                        text=True, timeout=10)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("already running", result.stderr)
            finally:
                os.close(other)
                os.close(held)


class KilixTransactionLockWaitTests(unittest.TestCase):
    HARNESS = r'''
set -euo pipefail
script="$1"
work="$2"
export HOME="$work/home"
export PLEB_STATE_HOME="$work/state"
export KILIX_STORAGE_HOME="$work/kilix-storage"
export KILIX_STATE_DIRECTORY="$KILIX_STORAGE_HOME/state"
export PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY=1
mkdir -p "$HOME" "$PLEB_STATE_HOME" "$KILIX_STATE_DIRECTORY"
chmod 0700 "$KILIX_STORAGE_HOME" "$KILIX_STATE_DIRECTORY"
set --
. "$script"
acquire_kilix_transaction_lock
printf 'ACQUIRED\n'
'''

    def _argv(self, work: str):
        return ["bash", "-c", self.HARNESS, "harness", str(UPDATE_PATH), work]

    def test_blocking_on_a_held_kilix_lock_says_so_first(self):
        with tempfile.TemporaryDirectory() as td:
            state = Path(td) / "kilix-storage" / "state"
            state.mkdir(parents=True)
            state.chmod(0o700)
            lock_path = state / "build-update.lock"
            lock_fd = os.open(lock_path, os.O_RDWR | os.O_CREAT, 0o600)
            fcntl.flock(lock_fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            waiter = subprocess.Popen(
                self._argv(td), text=True,
                stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            )
            try:
                # The announcement must land *while* the lock is still held:
                # blocking in silence is what reads as a hung command. Poll for
                # it rather than reading, so an unannounced block fails on the
                # deadline instead of hanging the suite.
                selector = selectors.DefaultSelector()
                selector.register(waiter.stdout, selectors.EVENT_READ)
                announced = ""
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline:
                    if selector.select(0.25):
                        announced = waiter.stdout.readline()
                        break
                    if waiter.poll() is not None:
                        break
                selector.close()
                self.assertIn("waiting for the Kilix build/update lock",
                              announced)
                fcntl.flock(lock_fd, fcntl.LOCK_UN)
                out, err = waiter.communicate(timeout=30)
            finally:
                if waiter.poll() is None:
                    waiter.kill()
                    waiter.communicate(timeout=30)
                os.close(lock_fd)
            self.assertEqual(waiter.returncode, 0, err)
            self.assertIn("ACQUIRED", out)

    def test_an_uncontended_kilix_lock_is_taken_without_a_notice(self):
        with tempfile.TemporaryDirectory() as td:
            result = subprocess.run(
                self._argv(td), text=True, capture_output=True, check=False)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("ACQUIRED", result.stdout)
            self.assertNotIn("waiting for the Kilix build/update lock",
                             result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
