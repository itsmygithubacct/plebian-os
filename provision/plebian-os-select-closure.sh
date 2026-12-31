#!/usr/bin/env bash
# plebian-os-select-closure.sh — validate and atomically select one coordinated
# Plebian-OS release closure on an already-installed machine.
#
# Release images keep exact refs in /etc/pleb/session.env.  Beginning with
# 0.2.2, plebian-os-update resolves the newest published stable release and
# bootstraps this selector from that target's immutable tag before refreshing
# the stack.  This tool remains the atomic boundary that validates and selects
# every release-controlled key together; it is also available directly for an
# exact target, dry-run, inspection, and rollback.
#
# Closures written from 0.2.1 onward may use the split layout, in which the
# release-controlled keys live in /etc/pleb/closure.env while the operator's
# own choices stay in /etc/pleb/session.env.  `split_layout_active` detects
# which layout a machine has; either way the whole closure moves atomically.
#
# Usage:
#   plebian-os-select-closure <x.y.z> [--source DIR] [--offline] [--dry-run]
#   plebian-os-select-closure <x.y.z> --development-commit SHA [other options]
#   plebian-os-select-closure --show
#   plebian-os-select-closure --rollback
#
#   <x.y.z>       the target release. Its closure is read from
#                 releases/<x.y.z>.env (or the explicit ARM64 companion
#                 releases/<x.y.z>-arm64.env) inside the published tag, never
#                 from a working tree, so the pins are the immutable ones the
#                 release was accepted with.
#                 0.2.4 requires a fresh installation from its package image.
#   --release-tag TAG
#                 explicitly select v<x.y.z>-rcN (positive N), keeping the numeric
#                 VERSION and manifest filename. Stable v<x.y.z> is the default.
#                 The exact tag object trust and manifest/source checks apply.
#   --development-commit SHA
#                 explicitly select an untagged development source commit for
#                 diagnostics. SHA must be a full lowercase 40-character commit.
#                 Exact manifest, origin, ancestry and target-tool checks still
#                 apply. This is not release or published-image acceptance;
#                 no release tag is created or fetched by this selection.
#   --source DIR  the Plebian-OS source checkout to read the tag from
#                 (default: PLEBIAN_OS_DIR, i.e. the checkout the installed
#                 system already uses). Only its object store is read; the
#                 working tree and HEAD are left exactly where they were, so
#                 the updater's clean-pinned-checkout contract still holds.
#   --offline     require the tag, component commits, and complete ancestry to
#                 be present locally already; do not fetch.
#   --dry-run     validate, compare, and report; write nothing.
#   --show        print the release-controlled keys this machine currently has.
#   --rollback    put the previous closure back when this selector wrote that
#                 recovery record, or when no trusted tag is bound to the
#                 request. A trusted tag with no selection-pending marker and
#                 no same-tag selection-attempt did not start a selection: the
#                 newest older record is left as it is. A selection-attempt for
#                 this trusted tag is an interrupted reselect only when its
#                 target is the release that was already installed before the
#                 attempt and is still installed: clear that marker, restore
#                 nothing, and say so. An attempt is removed once
#                 selection-pending is published, so a finished selection is
#                 not mistaken for that reselect. Do not delete recovery records.
#                 A running plebian-os-update restores its own snapshot of
#                 session.env and these tools when it rolls back, so --rollback
#                 first waits (PLEBIAN_OS_SELECT_UPDATE_WAIT_SECONDS, default
#                 1800) for that update to end; if it does not, exit 13 and
#                 change nothing.
#
# The release-controlled keys move as one unit or not at all: the complete
# session/closure pair is rendered and verified by sourcing it before the
# transaction begins. The exact
# selector and updater from the target release are deployed in the same
# transaction. This bootstraps payloads and update behavior introduced after
# the starting release without asking an older installed updater to know the
# future OS-layer file list or final-provenance contract.
# Operator-controlled choices — session, provider, storage, kiosk, appearance,
# logging, thermal, audio, network, games, wallpaper, and layout — stay in
# session.env and are proven unchanged before the swap. Rollback also
# restores the selector and updater bytes which preceded the selection, or
# either file's absence.
#
# Run as the Pleb user; the bounded writes under /etc, /var/lib, and
# /usr/bin elevate through sudo.
set -euo pipefail

# Each consumer carries the full installed-path table.
# shellcheck disable=SC2034
{
# >>> plebian-os-paths
PLEBIAN_OS_SBINDIR=/usr/sbin
PLEBIAN_OS_BINDIR=/usr/bin
PLEBIAN_OS_LIBEXECDIR=/usr/libexec/plebian-os
PLEBIAN_OS_LIBDIR=/usr/lib/plebian-os
PLEBIAN_OS_DATADIR=/usr/share/plebian-os
PLEBIAN_OS_NOTICEDIR=/usr/share/plebian-os/notices
PLEBIAN_OS_PAYLOADDIR=/var/lib/plebian-os/payloads
PLEBIAN_OS_UNITDIR=/usr/lib/systemd/system
# <<< plebian-os-paths
}

# The published Pleb that starts a hop records `selecting` and then execs this
# selector. If that parent dies, this process must stop with it. Otherwise a
# later recovery can observe a live selector, or this process can finish a
# selection the parent will never record. PR_SET_PDEATHSIG is set in this
# process and kept across the re-exec.
if [ "${PLEBIAN_OS_SELECT_PARENT_WATCH:-}" != 1 ]; then
    command -v python3 >/dev/null 2>&1 \
        || { printf '\033[1;31m[plebian-os] python3 is required so a selection stops when its parent exits\033[0m\n' >&2 || true; exit 1; }
    _parent_stat="$(cat "/proc/${PPID}/stat" 2>/dev/null)" \
        || { printf '\033[1;31m[plebian-os] the selecting parent is not running\033[0m\n' >&2 || true; exit 129; }
    _parent_stat="${_parent_stat##*) }"
    export PLEBIAN_OS_SELECT_PARENT_WATCH=1
    export PLEBIAN_OS_SELECT_PARENT_PID="$PPID"
    PLEBIAN_OS_SELECT_PARENT_START="$(awk '{print $20}' <<<"$_parent_stat")"
    PLEBIAN_OS_SELECT_PARENT_BOOT="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)"
    export BASH PLEBIAN_OS_SELECT_PARENT_START PLEBIAN_OS_SELECT_PARENT_BOOT
    exec python3 -c 'import ctypes, os, signal, sys
# The parent may die before prctl runs and remain visible as a zombie in
# /proc. Bind the signal only while we still have the recorded parent; a
# start-time comparison alone cannot distinguish that zombie from a live one.
parent = int(os.environ["PLEBIAN_OS_SELECT_PARENT_PID"])
if os.getppid() != parent:
    raise SystemExit(129)
libc = ctypes.CDLL(None, use_errno=True)
if libc.prctl(1, int(signal.SIGTERM), 0, 0, 0) != 0:
    raise SystemExit(1)
if os.getppid() != parent:
    raise SystemExit(129)
os.execv(os.environ["BASH"], [os.environ["BASH"], sys.argv[1], *sys.argv[2:]])
' "$0" "$@"
    printf '\033[1;31m[plebian-os] could not arm the selection parent-death stop\033[0m\n' >&2
    exit 1
fi
_parent_stat="$(cat "/proc/${PLEBIAN_OS_SELECT_PARENT_PID}/stat" 2>/dev/null || true)"
_parent_stat="${_parent_stat##*) }"
_parent_now="$(awk '{print $20}' <<<"${_parent_stat:-}")"
if [ "${_parent_now}" != "${PLEBIAN_OS_SELECT_PARENT_START}" ] \
        || [ "${PLEBIAN_OS_SELECT_PARENT_BOOT}" != "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || true)" ]; then
    printf '\033[1;31m[plebian-os] the selecting parent exited before the selection started\033[0m\n' >&2 || true
    exit 129
fi
unset _parent_stat _parent_now

# Keep the installed selector/updater self-contained. Only a stable tag or a
# numbered RC of the same numeric VERSION is a supported release identity.
valid_release_tag() {
    local version="$1" tag="$2" suffix
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 1
    [ "$tag" = "v$version" ] && return 0
    suffix="${tag#"v$version-rc"}"
    [ "$suffix" != "$tag" ] && [[ "$suffix" =~ ^[1-9][0-9]*$ ]]
}


# A hung-up terminal fails every write with EIO. A message that cannot be
# written must not end a rollback that has already restored the closure, or
# keep one from starting.
#
# A rollback's messages are also appended to update.log in the Pleb state
# directory, the file the updater writes its own lines to, because the
# terminal that would show them is often gone when the driver died. The record
# is best effort and never fails the rollback: the directory must be a real one
# owned by this user, update.log a regular file (or absent) that is not a
# symlink and is owned by this user, and a new file is created 0600 as the
# updater creates it. Only --rollback records; a selection is long and its
# report is for the terminal.
SELECTOR_RECORD=0
selector_record() {
    [ "$SELECTOR_RECORD" = 1 ] && [ -n "${PLEB_STATE_HOME:-}" ] || return 0
    (
        dir="$PLEB_STATE_HOME"; path="$PLEB_STATE_HOME/update.log"
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' -- "$dir")" = "$EUID" ] || exit 0
        [ ! -L "$path" ] || exit 0
        if [ -e "$path" ]; then
            [ -f "$path" ] && [ "$(stat -c '%u' -- "$path")" = "$EUID" ] || exit 0
        fi
        umask 077
        printf '%s plebian-os-select-closure: %s\n' \
            "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >>"$path"
    ) 2>/dev/null || true
}
log()  { selector_record "$*"; printf '\033[1;35m[plebian-os]\033[0m %s\n' "$*" || true; }
warn() { selector_record "$*"; printf '\033[1;33m[plebian-os]\033[0m %s\n' "$*" >&2 || true; }
die()  { selector_record "$*"; printf '\033[1;31m[plebian-os] %s\033[0m\n' "$*" >&2 || true; exit 1; }

# Same boundary as the updater: this tool asks for exactly the privilege each
# write needs and no more, so running the whole thing as root is a mistake
# worth refusing rather than tolerating.
require_unprivileged_selector() {
    [ "${1:-$EUID}" -ne 0 ] \
        || die "run plebian-os-select-closure without sudo (it elevates only bounded system steps)"
}
require_unprivileged_selector "$EUID"

# Installed locations.  F109 adds an explicitly injected standalone shape; the
# original rerooted image shape remains the default and retains its exact
# destination contract.
CLOSURE_ROOT="${PLEBIAN_OS_CLOSURE_TEST_ROOT:-}"
case "$CLOSURE_ROOT" in
    ''|/) CLOSURE_ROOT="" ;;
    /*) CLOSURE_ROOT="${CLOSURE_ROOT%/}" ;;
    *) die "PLEBIAN_OS_CLOSURE_TEST_ROOT must be an absolute path" ;;
esac
SELECTOR_MODE="${PLEBIAN_OS_SELECTOR_MODE:-image}"
case "$SELECTOR_MODE" in image|standalone) ;; *) die "invalid selector mode: $SELECTOR_MODE" ;; esac
CLOSURE_LAYOUT="${PLEBIAN_OS_CLOSURE_LAYOUT:-auto}"
case "$CLOSURE_LAYOUT" in auto|legacy|split) ;; *) die "invalid closure layout: $CLOSURE_LAYOUT" ;; esac
SESSION_ENV="${PLEBIAN_OS_SESSION_ENV:-$CLOSURE_ROOT/etc/pleb/session.env}"
CLOSURE_ENV="${PLEBIAN_OS_CLOSURE_ENV:-$CLOSURE_ROOT/etc/pleb/closure.env}"
RECOVERY_BASE="${PLEBIAN_OS_RECOVERY_BASE:-$CLOSURE_ROOT/var/lib/plebian-os}"
SELECTOR_DST="${PLEBIAN_OS_SELECTOR_DST-$CLOSURE_ROOT$PLEBIAN_OS_BINDIR/plebian-os-select-closure}"
UPDATER_DST="${PLEBIAN_OS_UPDATER_DST-$CLOSURE_ROOT$PLEBIAN_OS_BINDIR/plebian-os-update}"
for closure_path in "$SESSION_ENV" "$CLOSURE_ENV" "$RECOVERY_BASE"; do
    case "$closure_path" in /*) ;; *) die "closure path must be absolute: $closure_path" ;; esac
    [[ "$closure_path" != *$'\n'* && "$closure_path" != *$'\r'* ]] \
        || die "closure path contains a line break"
done
closure_elevate() {
    if [ -n "$CLOSURE_ROOT" ] || [ "$(id -u)" = 0 ]; then
        "$@"
    else
        sudo "$@"
    fi
}

# Mirrors the updater's test_fail_after_boundary: a named boundary an induced
# failure can be aimed at, so rollback is provable rather than asserted.
select_test_fail_after() {
    # "interrupt:<boundary>" delivers a real SIGINT there instead of failing.
    [ "${PLEBIAN_OS_SELECT_TEST_FAIL_AFTER:-}" != "interrupt:$1" ] \
        || kill -INT "$$"
    [ "${PLEBIAN_OS_SELECT_TEST_FAIL_AFTER:-}" != "$1" ] \
        || die "injected closure selection failure after $1"
}

# Test hook: block after the parent-death stop is armed and before
# selection-pending exists, so a killed parent is observable in that window.
arm_selection_hold_before_pending() {
    local hold="${PLEBIAN_OS_SELECT_TEST_HOLD_BEFORE_PENDING:-}"
    [ -n "$hold" ] || return 0
    [ -p "$hold" ] || die "PLEBIAN_OS_SELECT_TEST_HOLD_BEFORE_PENDING must be a fifo"
    printf '%s\n' "$$" >"$hold.pid" \
        || die "could not publish the selection pid"
    exec 8<>"$hold" || die "could not open the selection hold"
    read -r -u 8 _ || true
    exec 8<&-
}

# ── what a release controls ─────────────────────────────────────────────────
# UPGRADING.md: "the coordinated version/release mode, the four source refs, the
# Debian snapshot and installer input, the Kilix engine and Go pins, and enabled
# optional-closure pins such as Kilix Voice". These are the keys an installed
# machine persists in /etc/pleb/session.env; they move together or not at all.
RELEASE_CONTROLLED_KEYS=(
    PLEBIAN_OS_VERSION
    PLEBIAN_OS_RELEASE
    PLEBIAN_OS_RELEASE_MODE
    PLEBIAN_OS_REPO
    PLEBIAN_OS_BRANCH
    PLEBIAN_OS_REF
    PLEBIAN_OS_RELEASE_TAG
    PLEBIAN_OS_RELEASE_TAG_OBJECT
    PLEB_REPO
    PLEB_BRANCH
    PLEB_REF
    KILIX_REPO
    KILIX_BRANCH
    KILIX_REF
    KILIX95_REPO
    KILIX95_BRANCH
    KILIX95_REF
    KILIX_SYSTEM_MONITOR_REPO
    KILIX_SYSTEM_MONITOR_BRANCH
    KILIX_SYSTEM_MONITOR_REF
    KILIX_DESKTOP_SDK_REPO
    KILIX_DESKTOP_SDK_BRANCH
    KILIX_DESKTOP_SDK_REF
    KILIX_ICEWM_REPO
    KILIX_ICEWM_BRANCH
    KILIX_ICEWM_REF
    KILIX_MEDIA_SDK_REPO
    KILIX_MEDIA_SDK_BRANCH
    KILIX_MEDIA_SDK_REF
    KILIX_WAYDROID_REPO
    KILIX_WAYDROID_BRANCH
    KILIX_WAYDROID_REF
    KILIX_SECRETS_REPO
    KILIX_SECRETS_BRANCH
    KILIX_SECRETS_REF
    NEURONTE_REPO
    NEURONTE_REF
    PLEBIAN_OS_APT_SNAPSHOT
    PLEBIAN_OS_NATIVE_DEB_URL
    PLEBIAN_OS_NATIVE_DEB_SHA256
    PLEBIAN_OS_NATIVE_DEB_BYTES
    PLEBIAN_OS_NATIVE_SOURCE_REF
    PLEBIAN_OS_NATIVE_CONTENT_REF
    PLEBIAN_OS_QT_RUNTIME_URL
    PLEBIAN_OS_QT_RUNTIME_SHA256
    PLEBIAN_OS_QT_RUNTIME_BYTES
    PLEBIAN_OS_MPV_URL
    PLEBIAN_OS_MPV_SHA256
    PLEBIAN_OS_MPV_BYTES
    PLEBIAN_OS_MPV_VERSION
    PLEBIAN_OS_MPV_SOURCE_REF
    PLEBIAN_OS_MPV_LAUNCHER_REF
    PLEBIAN_OS_INSTALL_UV
    PLEBIAN_OS_UV_VERSION
    PLEBIAN_OS_UV_INSTALLER_SHA256
    PLEBIAN_OS_UV_INSTALLER_MAX_BYTES
    KILIX_PREBUILT_VERSION
    KILIX_PREBUILT_SHA256
    PLEBIAN_OS_BUILD_KILIX_FORK
    PLEBIAN_OS_KILIX_GO_MIN_VERSION
    PLEBIAN_OS_KILIX_GO_VERSION
    PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION
    PLEBIAN_OS_KILIX_GO_SHA256_AMD64
    PLEBIAN_OS_KILIX_GO_SHA256_ARM64
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256
    PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE
    PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES
    PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256
    PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT
    PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL
    PLEBIAN_OS_INSTALL_VOICE_MODEL
    KILIX_VOICE_REF
    KILIX_VOICE_LIB_VERSION
    KILIX_VOICE_LIB_URL
    KILIX_VOICE_LIB_SHA256
    KILIX_VOICE_MODEL_URL
    KILIX_VOICE_MODEL_SHA256
    PLEBIAN_OS_INSTALL_WAYDROID
    PLEBIAN_OS_WAYDROID_CLOSURE_SHA256
)

# The exact tag a selection resolved: v<x.y.z> or v<x.y.z>-rcN and its tag
# object. The selector records them; a manifest never pins them. They let Pleb
# and the updater tell a candidate from the final of the same VERSION. A
# development-commit selection records both empty.
SELECTION_IDENTITY_KEYS=(
    PLEBIAN_OS_RELEASE_TAG
    PLEBIAN_OS_RELEASE_TAG_OBJECT
)

# Release-controlled too, but consumed only while building the image: the
# installed system has no copy to move. They are still validated, because a
# closure which cannot build is not a closure, and then reported as build-only.
BUILD_ONLY_RELEASE_KEYS=(
    PLEBIAN_OS_NETINST_URL
    PLEBIAN_OS_NETINST_SHA256
    PLEBIAN_OS_NETINST_MAX_BYTES
)

# A release manifest supplies these defaults when an image is built, but an
# installed machine owns the resulting policy in /etc/default/plebian-os.
# Selecting a later closure validates and reports them without moving them into
# closure.env or overriding the operator's installed choice.
OPERATOR_INSTALL_POLICY_KEYS=(
    PLEBIAN_OS_DESKTOP
    PLEBIAN_OS_KIOSK
)

# Must be present in the manifest and non-empty.
REQUIRED_VALUE_KEYS=(
    PLEBIAN_OS_VERSION
    PLEBIAN_OS_RELEASE_MODE
    PLEBIAN_OS_REPO
    PLEBIAN_OS_REF
    PLEB_REPO
    PLEB_REF
    KILIX_REPO
    KILIX_REF
    KILIX95_REPO
    KILIX95_REF
    KILIX_SYSTEM_MONITOR_REPO
    KILIX_SYSTEM_MONITOR_REF
    KILIX_DESKTOP_SDK_REPO
    KILIX_DESKTOP_SDK_REF
    KILIX_ICEWM_REPO
    KILIX_ICEWM_REF
    KILIX_MEDIA_SDK_REPO
    KILIX_MEDIA_SDK_REF
    KILIX_WAYDROID_REPO
    KILIX_WAYDROID_REF
    KILIX_SECRETS_REPO
    KILIX_SECRETS_REF
    NEURONTE_REPO
    NEURONTE_REF
    PLEBIAN_OS_NETINST_URL
    PLEBIAN_OS_NETINST_SHA256
    PLEBIAN_OS_INSTALL_UV
    KILIX_PREBUILT_VERSION
    KILIX_PREBUILT_SHA256
    PLEBIAN_OS_BUILD_KILIX_FORK
    PLEBIAN_OS_KILIX_GO_MIN_VERSION
    PLEBIAN_OS_KILIX_GO_VERSION
    PLEBIAN_OS_KILIX_GO_SHA256_AMD64
    PLEBIAN_OS_KILIX_GO_SHA256_ARM64
)

# Must be present, and must be empty: a release pins exact commits, and a branch
# left behind on the machine is exactly how a closure silently becomes a mixture.
REQUIRED_EMPTY_KEYS=(
    PLEBIAN_OS_BRANCH
    PLEB_BRANCH
    KILIX_BRANCH
    KILIX95_BRANCH
    KILIX_SYSTEM_MONITOR_BRANCH
    KILIX_DESKTOP_SDK_BRANCH
    KILIX_ICEWM_BRANCH
    KILIX_MEDIA_SDK_BRANCH
    KILIX_WAYDROID_BRANCH
    KILIX_SECRETS_BRANCH
)

VOICE_CLOSURE_KEYS=(
    KILIX_VOICE_REF
    KILIX_VOICE_LIB_VERSION
    KILIX_VOICE_LIB_URL
    KILIX_VOICE_LIB_SHA256
    KILIX_VOICE_MODEL_URL
    KILIX_VOICE_MODEL_SHA256
)

declare -A MANIFEST=()
declare -A REQUIREMENTS=()
declare -A CLOSURE=()
declare -A BEFORE=()
declare -A AFTER=()
declare -A COMPONENT_INSTALLED=()
declare -A COMPONENT_TARGET=()
declare -A COMPONENT_DIRECTION=()

TARGET=""
RELEASE_TAG=""
RELEASE_TAG_OBJECT=""
DEVELOPMENT_COMMIT=""
SOURCE_DIR=""
OFFLINE=0
DRY_RUN=0
MODE=select
OS_COMMIT=""
SOURCE_VERSION=""
STAGE=""
STANDALONE_PLEB_BOOTSTRAP=""

PENDING_SELECTION=""
SELECTION_ATTEMPT=""
SELECT_SIGNALLED=0
# 1 when --rollback has no selection-pending marker. The trusted tag may
# restore only the record that tag wrote. 0 keeps an ordinary rollback.
REQUIRE_OWN_RECORD=0

cleanup_stage() {
    [ -z "$STAGE" ] || rm -rf -- "$STAGE"
    STAGE=""
    # A selection that failed by itself leaves no marker. One that was
    # signalled keeps it: the marker is how the next --rollback learns that
    # this selection may never have replaced the closure.
    if [ -n "$PENDING_SELECTION" ] && [ "$SELECT_SIGNALLED" = 0 ]; then
        rm -f -- "$PENDING_SELECTION"
    fi
    PENDING_SELECTION=""
    # selection-attempt is the same kind of marker, written earlier: a signal
    # keeps it, and every other exit removes it.
    if [ -n "$SELECTION_ATTEMPT" ] && [ "$SELECT_SIGNALLED" = 0 ]; then
        rm -f -- "$SELECTION_ATTEMPT"
    fi
    SELECTION_ATTEMPT=""
}
trap cleanup_stage EXIT

closure_reject() {
    die "release $TARGET closure is not selectable: $*"
}

# ── reading shell configuration ─────────────────────────────────────────────
# /etc/pleb/session.env is read the way pleb-session and the updater read it —
# by sourcing it. Nothing else agrees with its self-guarding
# `if [ -z "${NAME+x}" ]` form, where the first definition of a name wins.
dump_env_file_values() {
    local file="$1"
    env -i HOME="${HOME:-/nonexistent}" PATH="${PATH:-/usr/bin:/bin}" \
        bash --noprofile --norc -c '
set -e
__closure_pre=" $(compgen -v | tr "\n" " ") "
# shellcheck source=/dev/null
. "$1"
for __closure_name in $(compgen -v); do
    case "$__closure_pre" in *" $__closure_name "*) continue ;; esac
    case "$__closure_name" in __closure_pre|__closure_name) continue ;; esac
    printf "%s=%s\0" "$__closure_name" "${!__closure_name}"
done
' bash "$file"
}

read_env_file_into() {
    local -n _values="$1"
    local file="$2" dump="$STAGE/env-dump" kv name
    dump_env_file_values "$file" >"$dump" \
        || die "could not read $file as shell configuration"
    _values=()
    while IFS= read -r -d '' kv; do
        name="${kv%%=*}"
        _values["$name"]="${kv#*=}"
    done <"$dump"
    rm -f -- "$dump"
}

# ── the release manifest ────────────────────────────────────────────────────
# Same parse as build/remaster-iso.sh's load_release_manifest, and the same
# refusals: a malformed line, a bad key, a duplicate, or a placeholder is not a
# closure. Nothing is exported here — the manifest is data, not environment.
parse_release_manifest() {
    local manifest="$1" line key val
    local -A seen=()
    MANIFEST=()
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|\#*) continue ;; esac
        case "$line" in
            *=*) ;;
            *) closure_reject "invalid manifest line: $line" ;;
        esac
        key="${line%%=*}"
        val="${line#*=}"
        val="${val%\"}"; val="${val#\"}"          # tolerate optional quotes
        case "$key" in
            ''|[0-9]*|*[!A-Za-z0-9_]*) closure_reject "invalid manifest key: $key" ;;
        esac
        [ -z "${seen[$key]:-}" ] \
            || closure_reject "duplicate manifest key: $key"
        seen[$key]=1
        [ "$val" != REPLACE_ME ] \
            || closure_reject "$key is still REPLACE_ME — the release was never finished"
        case "${val^^}" in
            REPLACE-ME|TBD|TODO|FIXME|XXX|CHANGEME|CHANGE_ME|PLACEHOLDER|UNSET|NONE|*\<*|*\>*)
                closure_reject "$key is still a placeholder ('$val') — the release was never finished"
                ;;
        esac
        MANIFEST["$key"]="$val"
    done <"$manifest"
}

parse_release_requirements() {
    local requirements="$1" line key val
    local -A seen=()
    REQUIREMENTS=()
    [ -f "$requirements" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|\#*) continue ;; esac
        case "$line" in
            *=*) ;;
            *) closure_reject "invalid requirements line: $line" ;;
        esac
        key="${line%%=*}"
        val="${line#*=}"
        val="${val%\"}"; val="${val#\"}"
        case "$key" in
            ''|[0-9]*|*[!A-Za-z0-9_]*) closure_reject "invalid requirements key: $key" ;;
        esac
        [ -z "${seen[$key]:-}" ] \
            || closure_reject "duplicate requirements key: $key"
        seen[$key]=1
        [ "$val" != REPLACE_ME ] \
            || closure_reject "requirement $key is still REPLACE_ME"
        case "${val^^}" in
            REPLACE-ME|TBD|TODO|FIXME|XXX|CHANGEME|CHANGE_ME|PLACEHOLDER|UNSET|NONE|*\<*|*\>*)
                closure_reject "requirement $key is still a placeholder ('$val')"
                ;;
        esac
        REQUIREMENTS["$key"]="$val"
    done <"$requirements"
}

validate_release_requirements() {
    local key
    for key in "${!REQUIREMENTS[@]}"; do
        [ -n "${MANIFEST[$key]+x}" ] \
            || closure_reject "manifest must declare required key $key"
        [ "${MANIFEST[$key]}" = "${REQUIREMENTS[$key]}" ] \
            || closure_reject "release requirements demand $key=${REQUIREMENTS[$key]} (manifest has ${MANIFEST[$key]})"
    done
}

require_manifest_format() {
    local key="$1" pattern="$2" description="$3"
    local value="${MANIFEST[$key]:-}"
    [[ "$value" =~ $pattern ]] \
        || closure_reject "$key must be $description (got '$value')"
}

release_requires_f120_roots() {
    [ "$TARGET" = 0.2.1 ]
}

is_f120_root_key() {
    case "$1" in
        KILIX_SYSTEM_MONITOR_*|KILIX_DESKTOP_SDK_*|KILIX_ICEWM_*|\
        KILIX_MEDIA_SDK_*|KILIX_WAYDROID_*) return 0 ;;
        *) return 1 ;;
    esac
}

release_requires_secrets_root() {
    [ "$TARGET" = 0.2.3 ]
}

is_secrets_root_key() {
    case "$1" in
        KILIX_SECRETS_*) return 0 ;;
        *) return 1 ;;
    esac
}

# The 0.2.3 and 0.2.4 releases install the pinned Neuronte faces Kilix 95 reads.
release_requires_neuronte() {
    case "$TARGET" in
        0.2.3|0.2.4) return 0 ;;
        *) return 1 ;;
    esac
}

is_neuronte_key() {
    case "$1" in
        NEURONTE_*) return 0 ;;
        *) return 1 ;;
    esac
}

# The exact Debian Go files a release installs. Debian's backports suite keeps
# only the current upload, so a Debian Go selection pins the compiler (amd64)
# and source (all) files by name, size and SHA-256, plus the snapshot.debian.org
# timestamp and release-mirror base that keep those bytes available after the
# upload is replaced. Debian Go needs all of them; without Debian Go none may
# be set. The installer checks the same rules again before it downloads.
DEBIAN_GO_DEB_KEYS=(
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256
    PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE
    PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES
    PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256
    PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT
    PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL
)

validate_debian_go_files() {
    local debian="${MANIFEST[PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION]:-}" key missing=()
    if [ -z "$debian" ]; then
        for key in "${DEBIAN_GO_DEB_KEYS[@]}"; do
            [ -z "${MANIFEST[$key]:-}" ] \
                || closure_reject "$key requires PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION"
        done
        return 0
    fi
    for key in "${DEBIAN_GO_DEB_KEYS[@]}"; do
        [ -n "${MANIFEST[$key]:-}" ] || missing+=("$key")
    done
    [ "${#missing[@]}" -eq 0 ] \
        || closure_reject "Debian Go needs exact package file pins and fallback sources — no value for: ${missing[*]}"
    [ "${MANIFEST[PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE]}" = "golang-1.27-go_${debian}_amd64.deb" ] \
        || closure_reject "PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE must be golang-1.27-go_${debian}_amd64.deb (got '${MANIFEST[PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE]}')"
    [ "${MANIFEST[PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE]}" = "golang-1.27-src_${debian}_all.deb" ] \
        || closure_reject "PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE must be golang-1.27-src_${debian}_all.deb (got '${MANIFEST[PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE]}')"
    for key in PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES; do
        require_manifest_format "$key" '^[1-9][0-9]{0,9}$' "an exact byte count"
    done
    for key in PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256; do
        require_manifest_format "$key" '^[0-9a-f]{64}$' "a 64-character lowercase SHA-256"
    done
    require_manifest_format PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT \
        '^[0-9]{8}T[0-9]{6}Z$' "a snapshot.debian.org timestamp holding the pinned files"
    require_manifest_format PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL \
        '^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~%+-]+)*$' "an https release-mirror base URL without a trailing slash"
}

# One externally selected inert .deb, never a checkpoint or a native build.
# Older closures may omit it; a strict 0.2.2 closure may not. Any partial
# selection is invalid in development too. Keep the three standalone callers
# identical; tests execute the complete boundary on each copy.
validate_mpv_release_closure() {
    local key present=0
    for key in PLEBIAN_OS_MPV_URL PLEBIAN_OS_MPV_SHA256 PLEBIAN_OS_MPV_BYTES \
        PLEBIAN_OS_MPV_VERSION PLEBIAN_OS_MPV_SOURCE_REF PLEBIAN_OS_MPV_LAUNCHER_REF; do
        [ -z "${!key:-}" ] || present=$((present + 1))
    done
    # Legacy closures omit this component. The 0.2.2 requirements file makes
    # its complete selection mandatory for the newly integrated release.
    [ "$present" != 0 ] || return 0
    [ "$present" = 6 ] || { echo 'mpv closure requires all six exact fields' >&2; return 1; }
    [[ "$PLEBIAN_OS_MPV_URL" =~ ^https://github\.com/itsmygithubacct/kilix-mpv/releases/download/[A-Za-z0-9._+-]+/[A-Za-z0-9._%+-]+\.deb$ ||
           "$PLEBIAN_OS_MPV_URL" = "https://itsmygithubacct.github.io/plebian-apt/pool/main/k/kilix-mpv/kilix-mpv_${PLEBIAN_OS_MPV_VERSION}_amd64.deb" ]] \
        && [ "${#PLEBIAN_OS_MPV_URL}" -le 2048 ] \
        || { echo 'mpv package must use a versioned project package URL' >&2; return 1; }
    [[ "$PLEBIAN_OS_MPV_SHA256" =~ ^[0-9a-f]{64}$ ]] \
        || { echo 'invalid mpv package SHA-256' >&2; return 1; }
    [[ "$PLEBIAN_OS_MPV_BYTES" =~ ^[1-9][0-9]{0,6}$ ]] && [ "$PLEBIAN_OS_MPV_BYTES" -le 8388608 ] \
        || { echo 'mpv package size must be in 1..8388608' >&2; return 1; }
    [[ "$PLEBIAN_OS_MPV_VERSION" =~ ^[0-9][A-Za-z0-9.+~:-]{0,99}$ ]] \
        || { echo 'invalid mpv package version' >&2; return 1; }
    for key in PLEBIAN_OS_MPV_SOURCE_REF PLEBIAN_OS_MPV_LAUNCHER_REF; do
        [[ "${!key}" =~ ^[0-9a-f]{40}$ ]] \
            || { echo 'mpv sources require full lowercase commit SHAs' >&2; return 1; }
    done
}

validate_qt_release_closure() {
    local version="$1" mode="$2" key present=0 authority port
    local url_pattern='^https://[A-Za-z0-9][A-Za-z0-9._~:/?&=%+-]*$'
    for key in PLEBIAN_OS_QT_RUNTIME_URL PLEBIAN_OS_QT_RUNTIME_SHA256 PLEBIAN_OS_QT_RUNTIME_BYTES; do
        [ -z "${!key:-}" ] || present=$((present + 1))
    done
    if [ "$present" = 0 ] && { [[ ! "$version" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]] || [ "$mode" != 1 ]; }; then
        return 0
    fi
    [ "$present" = 3 ] || { echo 'Qt runtime closure requires all three exact fields' >&2; return 1; }
    [[ "$PLEBIAN_OS_QT_RUNTIME_URL" =~ $url_pattern ]] && [ "${#PLEBIAN_OS_QT_RUNTIME_URL}" -le 2048 ] \
        || { echo 'Qt runtime URL must be a bounded HTTPS URL without credentials' >&2; return 1; }
    authority="${PLEBIAN_OS_QT_RUNTIME_URL#https://}"
    authority="${authority%%[/?]*}"
    if [[ "$authority" == *:* ]]; then
        port="${authority#*:}"
        [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] \
            || { echo 'invalid Qt runtime HTTPS port' >&2; return 1; }
    fi
    [[ "$PLEBIAN_OS_QT_RUNTIME_SHA256" =~ ^[0-9a-f]{64}$ ]] \
        || { echo 'Qt runtime checksum must be a lowercase SHA-256' >&2; return 1; }
    [[ "$PLEBIAN_OS_QT_RUNTIME_BYTES" =~ ^[1-9][0-9]{0,8}$ ]] && [ "$PLEBIAN_OS_QT_RUNTIME_BYTES" -le 134217728 ] \
        || { echo 'Qt runtime byte count must be in 1..134217728' >&2; return 1; }
}

validate_native_release_closure() {
    local version="$1" mode="$2" key present=0
    local authority port
    local url_pattern='^https://[A-Za-z0-9][A-Za-z0-9._~:/?&=%+-]*$'
    for key in PLEBIAN_OS_NATIVE_DEB_URL PLEBIAN_OS_NATIVE_DEB_SHA256 \
        PLEBIAN_OS_NATIVE_DEB_BYTES PLEBIAN_OS_NATIVE_SOURCE_REF \
        PLEBIAN_OS_NATIVE_CONTENT_REF; do
        [ -z "${!key:-}" ] || present=$((present + 1))
    done
    if [ "$present" = 0 ] && { [[ ! "$version" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]] || [ "$mode" != 1 ]; }; then
        return 0
    fi
    [ "$present" = 5 ] || {
        echo "native runtime closure requires all five exact PLEBIAN_OS_NATIVE_* fields" >&2
        return 1
    }
    [[ "${PLEBIAN_OS_NATIVE_DEB_URL}" =~ $url_pattern ]] \
        && [ "${#PLEBIAN_OS_NATIVE_DEB_URL}" -le 2048 ] || {
        echo "PLEBIAN_OS_NATIVE_DEB_URL must be a bounded HTTPS URL without credentials" >&2
        return 1
    }
    authority="${PLEBIAN_OS_NATIVE_DEB_URL#https://}"
    authority="${authority%%[/?]*}"
    if [[ "$authority" == *:* ]]; then
        port="${authority#*:}"
        [[ "$port" =~ ^[1-9][0-9]{0,4}$ ]] && [ "$port" -le 65535 ] || {
            echo "native HTTPS port must be a canonical decimal integer in 1..65535" >&2
            return 1
        }
    fi
    [[ "${PLEBIAN_OS_NATIVE_DEB_BYTES}" =~ ^[1-9][0-9]{0,6}$ ]] \
        && [ "${PLEBIAN_OS_NATIVE_DEB_BYTES}" -le 8388608 ] || {
        echo "PLEBIAN_OS_NATIVE_DEB_BYTES must be an exact byte count in 1..8388608" >&2
        return 1
    }
    [[ "${PLEBIAN_OS_NATIVE_DEB_SHA256}" =~ ^[0-9a-f]{64}$ ]] || {
        echo "PLEBIAN_OS_NATIVE_DEB_SHA256 must be a lowercase SHA-256" >&2
        return 1
    }
    for key in PLEBIAN_OS_NATIVE_SOURCE_REF PLEBIAN_OS_NATIVE_CONTENT_REF; do
        [[ "${!key}" =~ ^[0-9a-f]{40}$ ]] || {
            echo "$key must be a full lowercase commit SHA" >&2
            return 1
        }
    done
}

validate_release_architecture() {
    local machine
    machine="$(uname -m)"
    case "$machine" in
        x86_64|amd64) return 0 ;;
        aarch64|arm64) ;;
        *) closure_reject "unsupported release architecture: $machine" ;;
    esac
    # The selected 0.2.2 converter is required and source-embedded. A different
    # wheel or disabled optional feature cannot qualify the complete closure.
    [[ ! "$TARGET" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]] || [ "$RELEASE_MANIFEST_STEM" = "$TARGET-arm64" ] \
        || closure_reject "0.2.2 has no source-qualified ARM64 closure; required converter, native runtime and patched Qt/player artifacts are not selected for ARM64"
    [ "${MANIFEST[PLEBIAN_OS_INSTALL_WAYDROID]:-0}" != 1 ] \
        || closure_reject "selected Waydroid closure is amd64-only"
    if [ "${MANIFEST[PLEBIAN_OS_INSTALL_VOICE_MODEL]:-0}" = 1 ]; then
        case "${MANIFEST[KILIX_VOICE_LIB_URL]:-}" in
            *_x86_64.whl) closure_reject "selected Vosk wheel is x86_64" ;;
        esac
    fi
    case "${MANIFEST[KILIX_PREBUILT_SHA256]:-}" in
        bc230142b2bd27f2a4bf1b1b67575f3d397a4ea2cc83f4ac2b912c306a939693|967a1958e7fc67b495d279c0963bcd1a0482097151817ce6506fabc822689af7)
            closure_reject "selected kitty checksum is amd64-only" ;;
    esac
    case "${MANIFEST[PLEBIAN_OS_MPV_URL]:-} ${MANIFEST[PLEBIAN_OS_NATIVE_DEB_URL]:-}" in
        *_amd64.deb*) closure_reject "selected native/player package is amd64-only" ;;
    esac
    [ "${MANIFEST[PLEBIAN_OS_QT_RUNTIME_SHA256]:-}" != 623b5f2669fbf42679694ca5c8d3f841536a1f2bc449d66166f057650c8f4ad1 ] \
        || closure_reject "selected patched Qt bundle is amd64-only"
}

# A complete ARM64 companion is not an admitted release. The 0.2.2 provisioner
# and updater refuse ARM64 outright, so selecting a closure here would leave the
# machine pointing at a stack its own tools refuse to install. Run after every
# closure check, so a companion is still diagnosed in full, and before anything
# is staged or written.
refuse_unadmitted_release_architecture() {
    case "$(uname -m)" in
        aarch64|arm64) ;;
        *) return 0 ;;
    esac
    [[ ! "$TARGET" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]] \
        || closure_reject "0.2.2 ARM64 release admission is closed: releases/$RELEASE_MANIFEST_STEM.env passed closure checks, but ARM64 installer media, voice carrier, Waydroid and installed acceptance are not qualified; installed stack unchanged"
}

validate_release_closure() {
    local PLEBIAN_OS_NATIVE_DEB_URL="${MANIFEST[PLEBIAN_OS_NATIVE_DEB_URL]:-}"
    local PLEBIAN_OS_NATIVE_DEB_SHA256="${MANIFEST[PLEBIAN_OS_NATIVE_DEB_SHA256]:-}"
    local PLEBIAN_OS_NATIVE_DEB_BYTES="${MANIFEST[PLEBIAN_OS_NATIVE_DEB_BYTES]:-}"
    local PLEBIAN_OS_NATIVE_SOURCE_REF="${MANIFEST[PLEBIAN_OS_NATIVE_SOURCE_REF]:-}"
    local PLEBIAN_OS_NATIVE_CONTENT_REF="${MANIFEST[PLEBIAN_OS_NATIVE_CONTENT_REF]:-}"
    local PLEBIAN_OS_QT_RUNTIME_URL="${MANIFEST[PLEBIAN_OS_QT_RUNTIME_URL]:-}"
    local PLEBIAN_OS_QT_RUNTIME_SHA256="${MANIFEST[PLEBIAN_OS_QT_RUNTIME_SHA256]:-}"
    local PLEBIAN_OS_QT_RUNTIME_BYTES="${MANIFEST[PLEBIAN_OS_QT_RUNTIME_BYTES]:-}"
    local PLEBIAN_OS_MPV_URL="${MANIFEST[PLEBIAN_OS_MPV_URL]:-}"
    local PLEBIAN_OS_MPV_SHA256="${MANIFEST[PLEBIAN_OS_MPV_SHA256]:-}"
    local PLEBIAN_OS_MPV_BYTES="${MANIFEST[PLEBIAN_OS_MPV_BYTES]:-}"
    local PLEBIAN_OS_MPV_VERSION="${MANIFEST[PLEBIAN_OS_MPV_VERSION]:-}"
    local PLEBIAN_OS_MPV_SOURCE_REF="${MANIFEST[PLEBIAN_OS_MPV_SOURCE_REF]:-}"
    local PLEBIAN_OS_MPV_LAUNCHER_REF="${MANIFEST[PLEBIAN_OS_MPV_LAUNCHER_REF]:-}"
    validate_qt_release_closure "$TARGET" 1 || closure_reject "invalid Qt runtime closure"
    validate_mpv_release_closure || closure_reject "invalid mpv closure"
    validate_native_release_closure "$TARGET" 1 || closure_reject "invalid native runtime closure"
    local key value missing=() present=()

    # The precedent is load_release_manifest: a manifest whose version disagrees
    # with its own identifier, or with the VERSION of the commit it came from,
    # is refused before anything else is believed.
    [ "${MANIFEST[PLEBIAN_OS_RELEASE_MODE]:-}" = 1 ] \
        || closure_reject "PLEBIAN_OS_RELEASE_MODE must be 1 (got '${MANIFEST[PLEBIAN_OS_RELEASE_MODE]:-unset}')"
    [ "${MANIFEST[PLEBIAN_OS_VERSION]:-}" = "$TARGET" ] \
        || closure_reject "PLEBIAN_OS_VERSION is '${MANIFEST[PLEBIAN_OS_VERSION]:-unset}', not $TARGET"
    [ "$SOURCE_VERSION" = "$TARGET" ] \
        || closure_reject "the release commit's VERSION reads '$SOURCE_VERSION', not $TARGET"
    for key in "${SELECTION_IDENTITY_KEYS[@]}"; do
        [ -z "${MANIFEST[$key]+x}" ] \
            || closure_reject "$key is recorded by the selection, not pinned by a release manifest"
    done
    validate_release_requirements

    for key in "${REQUIRED_VALUE_KEYS[@]}"; do
        if [[ "$key" == PLEBIAN_OS_KILIX_GO_SHA256_* ]] && [ -n "${MANIFEST[PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION]:-}" ]; then
            continue
        fi
        if is_f120_root_key "$key" && ! release_requires_f120_roots; then
            continue
        fi
        if is_secrets_root_key "$key" && ! release_requires_secrets_root; then
            continue
        fi
        if is_neuronte_key "$key" && ! release_requires_neuronte; then
            continue
        fi
        [ -n "${MANIFEST[$key]:-}" ] || missing+=("$key")
    done
    [ "${#missing[@]}" -eq 0 ] \
        || closure_reject "incomplete closure — no value for: ${missing[*]}"
    # Empty explicitly selects live Debian; an omitted policy is incomplete.
    [ -n "${MANIFEST[PLEBIAN_OS_APT_SNAPSHOT]+x}" ] \
        || closure_reject "incomplete closure — PLEBIAN_OS_APT_SNAPSHOT must be declared, even empty"

    for key in "${REQUIRED_EMPTY_KEYS[@]}"; do
        if is_f120_root_key "$key" && ! release_requires_f120_roots; then
            continue
        fi
        if is_secrets_root_key "$key" && ! release_requires_secrets_root; then
            continue
        fi
        if is_neuronte_key "$key" && ! release_requires_neuronte; then
            continue
        fi
        [ -n "${MANIFEST[$key]+x}" ] || present+=("$key")
    done
    [ "${#present[@]}" -eq 0 ] \
        || closure_reject "incomplete closure — these must be declared, even empty: ${present[*]}"
    for key in "${REQUIRED_EMPTY_KEYS[@]}"; do
        if is_f120_root_key "$key" && ! release_requires_f120_roots; then
            continue
        fi
        if is_secrets_root_key "$key" && ! release_requires_secrets_root; then
            continue
        fi
        if is_neuronte_key "$key" && ! release_requires_neuronte; then
            continue
        fi
        [ -z "${MANIFEST[$key]}" ] \
            || closure_reject "$key must be empty in a release closure — a release pins exact commits, not branches (got '${MANIFEST[$key]}')"
    done

    for key in PLEB_REF KILIX_REF KILIX95_REF; do
        require_manifest_format "$key" '^[0-9a-f]{40}$' \
            "a full 40-character lowercase commit SHA"
    done
    if release_requires_f120_roots; then
        for key in KILIX_SYSTEM_MONITOR_REF KILIX_DESKTOP_SDK_REF \
            KILIX_ICEWM_REF KILIX_MEDIA_SDK_REF KILIX_WAYDROID_REF; do
            require_manifest_format "$key" '^[0-9a-f]{40}$' \
                "a full 40-character lowercase commit SHA"
        done
        [ "${MANIFEST[KILIX_SYSTEM_MONITOR_REPO]}" = \
            https://github.com/itsmygithubacct/kilix-system-monitor.git ] \
            || closure_reject "KILIX_SYSTEM_MONITOR_REPO must name the canonical release repository"
        [ "${MANIFEST[KILIX_DESKTOP_SDK_REPO]}" = \
            https://github.com/itsmygithubacct/kilix-desktop-sdk.git ] \
            || closure_reject "KILIX_DESKTOP_SDK_REPO must name the canonical release repository"
        [ "${MANIFEST[KILIX_ICEWM_REPO]}" = \
            https://github.com/itsmygithubacct/kilix-icewm.git ] \
            || closure_reject "KILIX_ICEWM_REPO must name the canonical release repository"
        [ "${MANIFEST[KILIX_MEDIA_SDK_REPO]}" = \
            https://github.com/itsmygithubacct/kilix-media-sdk.git ] \
            || closure_reject "KILIX_MEDIA_SDK_REPO must name the canonical release repository"
        [ "${MANIFEST[KILIX_WAYDROID_REPO]}" = \
            https://github.com/itsmygithubacct/kilix-waydroid.git ] \
            || closure_reject "KILIX_WAYDROID_REPO must name the canonical release repository"
    fi
    if release_requires_secrets_root; then
        require_manifest_format KILIX_SECRETS_REF '^[0-9a-f]{40}$' \
            "a full 40-character lowercase commit SHA"
        [ "${MANIFEST[KILIX_SECRETS_REPO]}" = \
            https://github.com/itsmygithubacct/kilix-secrets.git ] \
            || closure_reject "KILIX_SECRETS_REPO must name the canonical release repository"
    fi
    if release_requires_neuronte; then
        require_manifest_format NEURONTE_REF '^[0-9a-f]{40}$' \
            "a full 40-character lowercase commit SHA"
        [ "${MANIFEST[NEURONTE_REPO]}" = \
            https://github.com/itsmygithubacct/neuronte-v2.git ] \
            || closure_reject "NEURONTE_REPO must name the canonical release repository"
    fi
    for key in PLEBIAN_OS_REPO PLEB_REPO KILIX_REPO KILIX95_REPO; do
        require_manifest_format "$key" '^https://[A-Za-z0-9._~:/?#@!$&+,;=%-]+\.git$' \
            "an https git URL"
    done
    require_manifest_format PLEBIAN_OS_APT_SNAPSHOT \
        '^([0-9]{8}T[0-9]{6}Z)?$' "empty for live Debian or a snapshot.debian.org timestamp"
    require_manifest_format PLEBIAN_OS_NETINST_URL '^https://' "an https URL"
    require_manifest_format PLEBIAN_OS_NETINST_SHA256 '^[0-9a-f]{64}$' \
        "a 64-character lowercase SHA-256"
    if [ -n "${MANIFEST[PLEBIAN_OS_NETINST_MAX_BYTES]+x}" ]; then
        require_manifest_format PLEBIAN_OS_NETINST_MAX_BYTES \
            '^[1-9][0-9]*$' "a positive byte count"
    fi
    for key in "${OPERATOR_INSTALL_POLICY_KEYS[@]}"; do
        [ -n "${MANIFEST[$key]+x}" ] || continue
        require_manifest_format "$key" '^[01]$' \
            "0 or 1 (an image default; an installed operator choice is preserved)"
    done
    require_manifest_format KILIX_PREBUILT_VERSION \
        '^[0-9][0-9A-Za-z.+-]*$' "an engine version"
    require_manifest_format KILIX_PREBUILT_SHA256 '^[0-9a-f]{64}$' \
        "a 64-character lowercase SHA-256"
    require_manifest_format PLEBIAN_OS_BUILD_KILIX_FORK '^[01]$' "0 or 1"
    require_manifest_format PLEBIAN_OS_KILIX_GO_MIN_VERSION \
        '^[0-9]+\.[0-9]+$' "a Go MAJOR.MINOR floor"
    require_manifest_format PLEBIAN_OS_KILIX_GO_VERSION \
        '^go[0-9]+\.[0-9]+(\.[0-9]+)?$' "an exact goX.Y.Z toolchain version"
    for key in PLEBIAN_OS_KILIX_GO_SHA256_AMD64 PLEBIAN_OS_KILIX_GO_SHA256_ARM64; do
        [ -z "${MANIFEST[PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION]:-}" ] || continue
        require_manifest_format "$key" '^[0-9a-f]{64}$' \
            "a 64-character lowercase SHA-256"
    done

    if [ -n "${MANIFEST[PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION]:-}" ]; then
        require_manifest_format PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION \
            '^1\.27\.[0-9]+-[0-9]+~bpo13\+[0-9]+$' "an exact trixie-backports Go package version"
        [[ "${MANIFEST[PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION]}" == "${MANIFEST[PLEBIAN_OS_KILIX_GO_VERSION]#go}-"* ]] \
            || closure_reject "Debian Go package and compiler versions differ"
        [ -z "${MANIFEST[PLEBIAN_OS_APT_SNAPSHOT]}" ] \
            || closure_reject "Debian Go requires the live backports source"
    fi
    validate_debian_go_files

    value="${MANIFEST[PLEBIAN_OS_INSTALL_UV]:-}"
    case "$value" in
        0) ;;
        1)
            for key in PLEBIAN_OS_UV_VERSION PLEBIAN_OS_UV_INSTALLER_SHA256; do
                [ -n "${MANIFEST[$key]:-}" ] \
                    || closure_reject "PLEBIAN_OS_INSTALL_UV=1 needs a pinned $key"
            done
            require_manifest_format PLEBIAN_OS_UV_VERSION \
                '^[0-9]+\.[0-9]+\.[0-9]+$' "an exact semantic version"
            require_manifest_format PLEBIAN_OS_UV_INSTALLER_SHA256 \
                '^[0-9a-f]{64}$' "a 64-character lowercase SHA-256"
            if release_requires_f120_roots; then
                [ -n "${MANIFEST[PLEBIAN_OS_UV_INSTALLER_MAX_BYTES]:-}" ] \
                    || closure_reject "PLEBIAN_OS_INSTALL_UV=1 needs a pinned PLEBIAN_OS_UV_INSTALLER_MAX_BYTES"
                require_manifest_format PLEBIAN_OS_UV_INSTALLER_MAX_BYTES \
                    '^[1-9][0-9]*$' "a positive byte count"
            fi
            ;;
        *) closure_reject "PLEBIAN_OS_INSTALL_UV must be 0 or 1 (got '$value')" ;;
    esac

    # The Kilix Voice closure is optional, but "enabled" and "complete" are the
    # only two acceptable states; a half-pinned optional closure is the mixture
    # the upgrade policy forbids. Since OD-BB, enabled means "this release
    # advertises the dictation model as a first-use pull", not "install it while
    # provisioning" — so what these keys must pin is the advertisement the
    # user's later, licence-accepted install verifies against. The completeness
    # rule is unchanged, and matters more: an advertisement missing its URL or
    # digest would be an unverifiable download.
    value="${MANIFEST[PLEBIAN_OS_INSTALL_VOICE_MODEL]:-0}"
    case "$value" in
        0|1) ;;
        *) closure_reject "PLEBIAN_OS_INSTALL_VOICE_MODEL must be 0 or 1 (got '$value')" ;;
    esac
    if [ "$value" = 1 ]; then
        missing=()
        for key in "${VOICE_CLOSURE_KEYS[@]}"; do
            [ -n "${MANIFEST[$key]:-}" ] || missing+=("$key")
        done
        [ "${#missing[@]}" -eq 0 ] \
            || closure_reject "PLEBIAN_OS_INSTALL_VOICE_MODEL=1 needs pinned values for: ${missing[*]}"
        require_manifest_format KILIX_VOICE_REF '^[0-9a-f]{40}$' \
            "a full 40-character lowercase commit SHA"
        require_manifest_format KILIX_VOICE_LIB_VERSION \
            '^[A-Za-z0-9][A-Za-z0-9._-]*$' "a library version"
        require_manifest_format KILIX_VOICE_LIB_URL '^https://' "an https URL"
        require_manifest_format KILIX_VOICE_MODEL_URL '^https://' "an https URL"
        for key in KILIX_VOICE_LIB_SHA256 KILIX_VOICE_MODEL_SHA256; do
            require_manifest_format "$key" '^[0-9a-f]{64}$' \
                "a 64-character lowercase SHA-256"
        done
    else
        for key in "${VOICE_CLOSURE_KEYS[@]}"; do
            [ -z "${MANIFEST[$key]:-}" ] \
                || closure_reject "$key is pinned but PLEBIAN_OS_INSTALL_VOICE_MODEL is $value"
        done
    fi

    value="${MANIFEST[PLEBIAN_OS_INSTALL_WAYDROID]:-0}"
    if release_requires_f120_roots && [ "$value" != 1 ]; then
        closure_reject "0.2.1 requires PLEBIAN_OS_INSTALL_WAYDROID=1 so the accepted first-use helper is staged"
    fi
    case "$value" in
        0)
            [ -z "${MANIFEST[PLEBIAN_OS_WAYDROID_CLOSURE_SHA256]:-}" ] \
                || closure_reject "Waydroid closure hash is pinned while installation is disabled"
            ;;
        1)
            require_manifest_format PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 \
                '^[0-9a-f]{64}$' "a 64-character lowercase SHA-256"
            ;;
        *) closure_reject "PLEBIAN_OS_INSTALL_WAYDROID must be 0 or 1 (got '$value')" ;;
    esac

    # PLEBIAN_OS_REF names the release tag while the image is built; the
    # installed system persists the commit that tag resolved to, never the
    # movable name.
    value="${MANIFEST[PLEBIAN_OS_REF]}"
    case "$value" in
        "${RELEASE_TAG:-v$TARGET}") ;;
        "$OS_COMMIT") ;;
        *) closure_reject "PLEBIAN_OS_REF must be ${RELEASE_TAG:-v$TARGET} or its exact commit $OS_COMMIT (got '$value')" ;;
    esac
}

# Build the closure exactly as the machine will persist it.
build_selected_closure() {
    local key
    CLOSURE=()
    for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
        [ -n "${MANIFEST[$key]+x}" ] || continue
        CLOSURE["$key"]="${MANIFEST[$key]}"
    done
    CLOSURE[PLEBIAN_OS_RELEASE]="$TARGET"
    CLOSURE[PLEBIAN_OS_VERSION]="$TARGET"
    CLOSURE[PLEBIAN_OS_REF]="$OS_COMMIT"
    if [ -n "$DEVELOPMENT_COMMIT" ]; then
        CLOSURE[PLEBIAN_OS_RELEASE_TAG]=""
        CLOSURE[PLEBIAN_OS_RELEASE_TAG_OBJECT]=""
    else
        CLOSURE[PLEBIAN_OS_RELEASE_TAG]="${RELEASE_TAG:-v$TARGET}"
        CLOSURE[PLEBIAN_OS_RELEASE_TAG_OBJECT]="$RELEASE_TAG_OBJECT"
    fi
    for key in "${REQUIRED_EMPTY_KEYS[@]}"; do
        if is_f120_root_key "$key" && ! release_requires_f120_roots; then
            continue
        fi
        if is_secrets_root_key "$key" && ! release_requires_secrets_root; then
            continue
        fi
        if is_neuronte_key "$key" && ! release_requires_neuronte; then
            continue
        fi
        CLOSURE["$key"]=""
    done
    if [ "${MANIFEST[PLEBIAN_OS_INSTALL_VOICE_MODEL]:-0}" != 1 ]; then
        for key in "${VOICE_CLOSURE_KEYS[@]}"; do
            CLOSURE["$key"]=""
        done
        CLOSURE[PLEBIAN_OS_INSTALL_VOICE_MODEL]=0
    fi
    # Optional closures only become part of a release when its manifest names
    # them.  In particular, do not synthesize Waydroid=0 into historical
    # closures: selecting an older published release must not rewrite that
    # release's byte-for-byte operator configuration merely because a newer
    # selector knows about a future optional feature.
}

# ── resolving the immutable closure source ──────────────────────────────────
resolve_closure_source() {
    local remote expected tag_ref tag_object trusted release_tag="${RELEASE_TAG:-v$TARGET}"
    # A bare repository is a source too, and is in fact what Pleb hands us:
    # `_pleb_release_cache_prepare` builds the hop cache with `git init --bare`
    # and then *validates* that it is bare. Requiring a `.git` directory here
    # therefore rejected every real caller, and `pleb update --to`/`--latest`
    # could not complete on any machine -- it died at
    # "no Plebian-OS source checkout" after fetching the target tag, leaving the
    # installed closure untouched. Nothing below needs a working tree: this
    # function reads the object store only, as the comment further down says.
    { [ -d "$SOURCE_DIR/.git" ] \
        || [ "$(git -C "$SOURCE_DIR" rev-parse --is-bare-repository 2>/dev/null)" = true ]; } \
        || die "no Plebian-OS source checkout at $SOURCE_DIR — pass --source DIR"
    expected="${BEFORE[PLEBIAN_OS_REPO]:-${PLEBIAN_OS_REPO:-}}"
    remote="$(git -C "$SOURCE_DIR" config --get remote.origin.url 2>/dev/null || true)"
    if [ -n "$remote" ] && [ -n "$expected" ] && [ "$remote" != "$expected" ] \
        && [ "${PLEBIAN_OS_TRUST_EXISTING_CHECKOUT:-0}" != 1 ]; then
        die "Plebian-OS checkout at $SOURCE_DIR has origin '$remote', expected '$expected' (set PLEBIAN_OS_TRUST_EXISTING_CHECKOUT=1 to override)"
    fi
    if [ -n "$DEVELOPMENT_COMMIT" ]; then
        # 0.2.2's exact-development-source lane. A development commit carries no
        # release tag, so the trusted-tag anchor below cannot and must not apply
        # to it; the exactness check on $DEVELOPMENT_COMMIT is its own anchor.
        if [ "$OFFLINE" = 1 ]; then
            OS_COMMIT="$(git -C "$SOURCE_DIR" rev-parse --verify --quiet "$DEVELOPMENT_COMMIT^{commit}")" \
                || die "development commit $DEVELOPMENT_COMMIT is not in $SOURCE_DIR and --offline forbids fetching it"
        else
            log "fetching exact development commit $DEVELOPMENT_COMMIT into $SOURCE_DIR"
            # A normal fetch can accept an already-local SHA even when origin
            # lacks it. Refetch makes the online lane check the remote object.
            git -C "$SOURCE_DIR" -c fetch.recurseSubmodules=false fetch \
                --refetch --no-tags --no-recurse-submodules origin "$DEVELOPMENT_COMMIT" \
                || die "could not fetch development commit $DEVELOPMENT_COMMIT from origin"
            OS_COMMIT="$(git -C "$SOURCE_DIR" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null)" \
                || die "development source fetch did not resolve to a commit"
        fi
        [ "$OS_COMMIT" = "$DEVELOPMENT_COMMIT" ] \
            || die "development source resolved to '$OS_COMMIT', not exact commit $DEVELOPMENT_COMMIT"
        warn "DEVELOPMENT source selection: this is not release or published-image acceptance"
    else
        # F107-A's release-tag lane: fetch into a private ref namespace and
        # anchor the tag OBJECT, not the tag name.
        if [ "$OFFLINE" = 1 ]; then
            tag_ref="refs/tags/$release_tag"
            tag_object="$(git -C "$SOURCE_DIR" rev-parse --verify --quiet "$tag_ref")" \
                || die "release tag $release_tag is not in $SOURCE_DIR and --offline forbids fetching it"
        else
            log "fetching the published release tag $release_tag into $SOURCE_DIR"
            tag_ref="refs/plebian-os-select/tags/$release_tag"
            git -C "$SOURCE_DIR" fetch --force --no-tags origin \
                "refs/tags/$release_tag:$tag_ref" \
                || die "could not fetch release tag $release_tag from origin — is $TARGET published?"
            tag_object="$(git -C "$SOURCE_DIR" rev-parse --verify "$tag_ref" 2>/dev/null)" \
                || die "release tag $release_tag did not resolve to an object"
        fi
        if [ "$release_tag" != "v$TARGET" ]; then
            [ "$(git -C "$SOURCE_DIR" cat-file -t "$tag_ref")" = tag ] \
                || die "RC release tag $release_tag must be annotated"
        fi
        trusted="${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:-}"
        if [ -n "$trusted" ]; then
            [[ "$trusted" =~ ^[0-9a-f]{40}$ ]] \
                || die "PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA must be a full lowercase object SHA"
            [ "$tag_object" = "$trusted" ] \
                || die "release tag $release_tag object is $tag_object, not trusted object $trusted"
        elif [ "$OFFLINE" = 1 ]; then
            die "--offline requires PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA; a local tag name is not a trust anchor"
        fi
        OS_COMMIT="$(git -C "$SOURCE_DIR" rev-parse --verify "$tag_ref^{commit}" 2>/dev/null)" \
            || die "release tag $release_tag did not resolve to a commit"
        [[ "$tag_object" =~ ^[0-9a-f]{40}$ ]] \
            || die "release tag $release_tag did not resolve to a full object SHA"
        RELEASE_TAG_OBJECT="$tag_object"
    fi
    # Only the object store is read. HEAD and the working tree stay put, so the
    # updater still finds the clean pinned checkout it insists on.
    SOURCE_VERSION="$(git -C "$SOURCE_DIR" show "$OS_COMMIT:VERSION" 2>/dev/null)" \
        || closure_reject "the release commit $OS_COMMIT has no VERSION file"
    SOURCE_VERSION="${SOURCE_VERSION%$'\n'}"
    RELEASE_MANIFEST_STEM="$TARGET"
    case "$(uname -m)" in
        aarch64|arm64)
            [[ ! "$TARGET" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]] || RELEASE_MANIFEST_STEM="$TARGET-arm64" ;;
    esac
    if ! git -C "$SOURCE_DIR" show "$OS_COMMIT:releases/$RELEASE_MANIFEST_STEM.env" >"$STAGE/manifest.env" 2>/dev/null; then
        [ "$RELEASE_MANIFEST_STEM" = "$TARGET" ] \
            || closure_reject "0.2.2 has no source-qualified ARM64 closure at releases/$RELEASE_MANIFEST_STEM.env; installed stack unchanged"
        closure_reject "the release commit $OS_COMMIT has no releases/$TARGET.env"
    fi
    if git -C "$SOURCE_DIR" cat-file -e \
            "$OS_COMMIT:releases/$RELEASE_MANIFEST_STEM.requirements" 2>/dev/null; then
        git -C "$SOURCE_DIR" show \
            "$OS_COMMIT:releases/$RELEASE_MANIFEST_STEM.requirements" >"$STAGE/requirements"
    elif [ "$RELEASE_MANIFEST_STEM" != "$TARGET" ]; then
        closure_reject "ARM64 release has no architecture-specific requirements"
    elif [ "$TARGET" = 0.1.9 ]; then
        closure_reject "the release commit $OS_COMMIT has no releases/$TARGET.requirements"
    fi
}

# Stage the selector and updater from the exact target commit, not from its
# mutable working tree. Requiring the running selector bytes to match that
# object enforces the documented rule that an upgrade executes the target
# release's own selector. Both hashes are rechecked inside the privileged
# transaction before either installed tool is replaced.
stage_target_tools() {
    local self tool label
    git -C "$SOURCE_DIR" show \
        "$OS_COMMIT:provision/plebian-os-select-closure.sh" \
        >"$STAGE/plebian-os-select-closure" 2>/dev/null \
        || closure_reject "the release commit $OS_COMMIT has no target selector"
    git -C "$SOURCE_DIR" show \
        "$OS_COMMIT:provision/plebian-os-update.sh" \
        >"$STAGE/plebian-os-update" 2>/dev/null \
        || closure_reject "the release commit $OS_COMMIT has no target updater"
    [ -s "$STAGE/plebian-os-select-closure" ] \
        || closure_reject "the release commit $OS_COMMIT has an empty target selector"
    [ -s "$STAGE/plebian-os-update" ] \
        || closure_reject "the release commit $OS_COMMIT has an empty target updater"
    for tool in plebian-os-select-closure plebian-os-update; do
        case "$tool" in
            plebian-os-select-closure) label=selector ;;
            plebian-os-update) label=updater ;;
        esac
        bash -n "$STAGE/$tool" \
            || closure_reject "the release commit $OS_COMMIT has an invalid target $label"
    done
    self="$(readlink -f -- "$0" 2>/dev/null || true)"
    [ -n "$self" ] && [ -f "$self" ] \
        || closure_reject "could not resolve the running target selector"
    cmp -s -- "$self" "$STAGE/plebian-os-select-closure" \
        || closure_reject "the running selector does not match provision/plebian-os-select-closure.sh in target commit $OS_COMMIT"
    chmod 0700 "$STAGE/plebian-os-select-closure" "$STAGE/plebian-os-update"
    sha256sum "$STAGE/plebian-os-select-closure" | awk '{print $1}' \
        >"$STAGE/selector.sha256"
    sha256sum "$STAGE/plebian-os-update" | awk '{print $1}' \
        >"$STAGE/updater.sha256"
}

# ── proving every component's publication and direction ────────────────────
# A server may allow fetch-by-SHA for an object which is not on any advertised
# ref. Fetchability is therefore not publication. Keep a private mirror of the
# advertised heads/tags for each component and require the selected commit to
# be reachable from at least one of them. Offline selection trusts only a
# previously populated mirror; an arbitrary loose object is not enough.
component_public_cache() {
    local label="$1" repo="$2" cache_name="$3" filter="${4:-}"
    local cache_root cache remote
    cache_root="${PLEBIAN_OS_COMPONENT_CACHE_HOME:-${XDG_CACHE_HOME:-$HOME/.cache}/plebian-os/closure-components}"
    case "$cache_root" in /*) ;; *) closure_reject "component cache root must be absolute" ;; esac
    cache="$cache_root/$cache_name.git"
    mkdir -p -- "$cache_root"
    chmod 0700 -- "$cache_root"
    if [ ! -d "$cache" ]; then
        git init --bare --quiet "$cache" \
            || closure_reject "could not create the $label public-ref cache"
        git -C "$cache" remote add origin "$repo" \
            || closure_reject "could not configure the $label public-ref cache"
        # A filtered cache holds commits and trees; ancestry needs nothing more.
        if [ -n "$filter" ]; then
            git -C "$cache" config remote.origin.promisor true \
                && git -C "$cache" config remote.origin.partialclonefilter "$filter" \
                || closure_reject "could not configure the $label public-ref cache filter"
        fi
    fi
    [ ! -L "$cache" ] \
        && [ "$(git -C "$cache" rev-parse --is-bare-repository 2>/dev/null)" = true ] \
        || closure_reject "$label public-ref cache is not a safe bare repository"
    remote="$(git -C "$cache" config --get remote.origin.url 2>/dev/null || true)"
    [ "$remote" = "$repo" ] \
        || closure_reject "$label public-ref cache origin is '$remote', expected '$repo'"
    printf '%s\n' "$cache"
}

verify_component_public_reachability() {
    local label="$1" ref_key="$2" repo="$3" cache_name="$4"
    local target="$5" filter="${6:-}" cache ref tip support="" ref_count=0
    local -a filter_args=()
    [ -z "$filter" ] || filter_args=("--filter=$filter")
    cache="$(component_public_cache "$label" "$repo" "$cache_name" "$filter")"
    COMPONENT_PUBLIC_CACHE="$cache"
    # Publication is a property of a RELEASE. A --development-commit selection
    # states in its own log line that it is "not release or published-image
    # acceptance", and 0.2.2 requires that lane to work offline against local
    # component histories (tests/test_closure_selection.py
    # test_development_commit_still_checks_real_component_histories). Requiring
    # a populated advertised-ref mirror there would make the lane impossible,
    # so the publication proof applies to release selections only. Every other
    # component check -- exact 40-character refs, real ancestry and direction --
    # still runs, which is what that test is named for.
    if [ -n "$DEVELOPMENT_COMMIT" ]; then
        warn "DEVELOPMENT selection: not proving public reachability for $label"
        return 0
    fi
    if [ "$OFFLINE" != 1 ]; then
        log "refreshing advertised refs for $label public reachability"
        git -C "$cache" fetch --quiet --prune --force --no-tags "${filter_args[@]}" origin \
            '+refs/heads/*:refs/plebian-os-public/heads/*' \
            '+refs/tags/*:refs/plebian-os-public/tags/*' \
            || closure_reject "could not fetch advertised refs for $label from $repo"
    fi
    while IFS= read -r ref; do
        [ -n "$ref" ] || continue
        ref_count=$((ref_count + 1))
        tip="$(git -C "$cache" rev-parse --verify "$ref^{commit}" 2>/dev/null || true)"
        [ -n "$tip" ] || continue
        if git -C "$cache" merge-base --is-ancestor "$target" "$tip" 2>/dev/null; then
            support="$ref"
            break
        fi
    done < <(git -C "$cache" for-each-ref --format='%(refname)' \
        refs/plebian-os-public/heads refs/plebian-os-public/tags)
    [ "$ref_count" -gt 0 ] \
        || closure_reject "$label has no cached advertised refs; --offline cannot prove public reachability"
    [ -n "$support" ] \
        || closure_reject "$label target $ref_key=$target is not reachable from any advertised head or tag"
    COMPONENT_PUBLIC_CACHE="$cache"
}

# A release number can rise while one hand-built component pin falls. Fetch the
# exact target commit into the installed checkout's object store, without moving
# HEAD or any branch, then compare the two commits rather than inferring every
# component's direction from PLEBIAN_OS_VERSION.
prepare_component_ancestry() {
    local label="$1" ref_key="$2" repo_key="$3" dir="$4" cache_name="$5"
    local installed="${BEFORE[$ref_key]:-}" target="${CLOSURE[$ref_key]:-}"
    local repo="${CLOSURE[$repo_key]:-}" resolved shallow
    local -a deepen=()

    # A standalone machine that never selected a closure pins nothing; what its
    # checkout has is what is installed, and the move is judged from there.
    if [ -z "$installed" ] && [ "$SELECTOR_MODE" = standalone ] \
            && [ -z "${BEFORE[PLEBIAN_OS_VERSION]:-}" ] \
            && git -C "$dir" rev-parse --git-dir >/dev/null 2>&1; then
        installed="$(git -C "$dir" rev-parse --verify 'HEAD^{commit}' 2>/dev/null || true)"
        [ -z "$installed" ] \
            || log "$label: no installed $ref_key pin (first selection); comparing from checkout HEAD ${installed:0:12}"
    fi
    [[ "$installed" =~ ^[0-9a-f]{40}$ ]] \
        || closure_reject "installed $ref_key must be a full 40-character commit before $label ancestry can be checked (got '$installed')"
    [[ "$target" =~ ^[0-9a-f]{40}$ ]] \
        || closure_reject "selected $ref_key is not a full 40-character commit"
    verify_component_public_reachability \
        "$label" "$ref_key" "$repo" "$cache_name" "$target"
    case "$dir" in
        /*) ;;
        *) closure_reject "$label checkout path must be absolute before ancestry can be checked (got '$dir')" ;;
    esac
    git -C "$dir" rev-parse --git-dir >/dev/null 2>&1 \
        || closure_reject "no $label git checkout at $dir; cannot compare $installed with $target"
    resolved="$(git -C "$dir" rev-parse --verify "$installed^{commit}" 2>/dev/null || true)"
    if [ "$resolved" != "$installed" ] && [ "$OFFLINE" != 1 ]; then
        log "fetching installed $label identity ${installed:0:12} for component ancestry"
        git -C "$dir" -c fetch.recurseSubmodules=false fetch \
            --no-tags --no-recurse-submodules "$repo" "$installed" \
            || closure_reject "installed $label $ref_key=$installed is not publicly fetchable from $repo"
        resolved="$(git -C "$dir" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null || true)"
    fi
    [ "$resolved" = "$installed" ] \
        || closure_reject "$label checkout at $dir does not contain installed $ref_key=$installed"

    shallow="$(git -C "$dir" rev-parse --is-shallow-repository 2>/dev/null || true)"
    case "$shallow" in true|false) ;; *) closure_reject "could not inspect $label checkout history at $dir" ;; esac
    if [ "$OFFLINE" = 1 ]; then
        [ "$shallow" = false ] \
            || closure_reject "$label checkout at $dir is shallow; --offline cannot prove component ancestry"
        resolved="$(git -C "$dir" rev-parse --verify "$target^{commit}" 2>/dev/null || true)"
        [ "$resolved" = "$target" ] \
            || closure_reject "$label target $ref_key=$target is not in $dir and --offline forbids fetching it"
    else
        [ "$shallow" = false ] || deepen=(--unshallow)
        log "fetching $label target ${target:0:12} for component ancestry"
        git -C "$dir" -c fetch.recurseSubmodules=false fetch \
            --no-tags --no-recurse-submodules "${deepen[@]}" "$repo" "$target" \
            || closure_reject "could not fetch $label target $ref_key=$target from $repo"
        resolved="$(git -C "$dir" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null || true)"
        [ "$resolved" = "$target" ] \
            || closure_reject "$label fetch resolved to '$resolved', not selected $ref_key=$target"
        [ "$(git -C "$dir" rev-parse --is-shallow-repository 2>/dev/null || true)" = false ] \
            || closure_reject "$label history remains shallow after fetching; component ancestry is not provable"
    fi

    COMPONENT_INSTALLED["$ref_key"]="$installed"
    COMPONENT_TARGET["$ref_key"]="$target"
    if [ "$installed" = "$target" ]; then
        COMPONENT_DIRECTION["$ref_key"]=unchanged
    elif git -C "$dir" merge-base --is-ancestor "$installed" "$target"; then
        COMPONENT_DIRECTION["$ref_key"]=forward
    elif git -C "$dir" merge-base --is-ancestor "$target" "$installed"; then
        COMPONENT_DIRECTION["$ref_key"]=downgrade
    else
        COMPONENT_DIRECTION["$ref_key"]=diverged
    fi
}

prepare_component_target_only() {
    local label="$1" ref_key="$2" repo_key="$3" cache_name="$4" filter="${5:-}"
    local target="${CLOSURE[$ref_key]:-}" repo="${CLOSURE[$repo_key]:-}"
    local installed="${BEFORE[$ref_key]:-}" cache
    [[ "$target" =~ ^[0-9a-f]{40}$ ]] \
        || closure_reject "selected $ref_key is not a full 40-character commit"
    verify_component_public_reachability \
        "$label" "$ref_key" "$repo" "$cache_name" "$target" "$filter"
    cache="$COMPONENT_PUBLIC_CACHE"
    COMPONENT_INSTALLED["$ref_key"]="$installed"
    COMPONENT_TARGET["$ref_key"]="$target"
    if [ "$installed" = "$target" ]; then
        COMPONENT_DIRECTION["$ref_key"]=unchanged
    elif ! [[ "$installed" =~ ^[0-9a-f]{40}$ ]] \
            || ! git -C "$cache" cat-file -e "$installed^{commit}" 2>/dev/null; then
        COMPONENT_DIRECTION["$ref_key"]=install
    elif git -C "$cache" merge-base --is-ancestor "$installed" "$target"; then
        COMPONENT_DIRECTION["$ref_key"]=forward
    elif git -C "$cache" merge-base --is-ancestor "$target" "$installed"; then
        COMPONENT_DIRECTION["$ref_key"]=downgrade
    else
        COMPONENT_DIRECTION["$ref_key"]=diverged
    fi
}

prepare_component_ancestry_checks() {
    # The existing closure-fixture suite reroots /etc and tests rendering/write
    # behavior without component repositories. The explicit test-only bypass is
    # impossible for the live root; dedicated ancestry fixtures exercise this
    # path without it.
    if [ -n "$CLOSURE_ROOT" ] \
            && [ "${PLEBIAN_OS_SELECT_TEST_SKIP_COMPONENT_ANCESTRY:-0}" = 1 ]; then
        return 0
    fi
    if [ "$SELECTOR_MODE" = standalone ]; then
        prepare_component_target_only \
            "Plebian-OS" PLEBIAN_OS_REF PLEBIAN_OS_REPO plebian-os
    else
        prepare_component_ancestry \
            "Plebian-OS" PLEBIAN_OS_REF PLEBIAN_OS_REPO "$SOURCE_DIR" plebian-os
    fi
    prepare_component_ancestry \
        "Pleb" PLEB_REF PLEB_REPO "${PLEBIAN_OS_PLEB_DIR:-${BEFORE[PLEB_DIR]:-}}" pleb
    prepare_component_ancestry \
        "Kilix" KILIX_REF KILIX_REPO "${PLEBIAN_OS_KILIX_DIR:-${BEFORE[KILIX_DIR]:-}}" kilix
    if git -C "${PLEBIAN_OS_KILIX95_DIR:-${BEFORE[KILIX95_DIR]:-}}" \
            rev-parse --git-dir >/dev/null 2>&1; then
        prepare_component_ancestry \
            "Kilix 95" KILIX95_REF KILIX95_REPO \
            "${PLEBIAN_OS_KILIX95_DIR:-${BEFORE[KILIX95_DIR]:-}}" kilix-95
    elif [ "$SELECTOR_MODE" = standalone ]; then
        prepare_component_target_only \
            "Kilix 95" KILIX95_REF KILIX95_REPO kilix-95
    else
        closure_reject "no Kilix 95 git checkout is available for component comparison"
    fi
    if release_requires_f120_roots; then
        prepare_component_target_only \
            "Kilix System Monitor" KILIX_SYSTEM_MONITOR_REF \
            KILIX_SYSTEM_MONITOR_REPO kilix-system-monitor
        prepare_component_target_only \
            "Kilix Desktop SDK" KILIX_DESKTOP_SDK_REF \
            KILIX_DESKTOP_SDK_REPO kilix-desktop-sdk
        prepare_component_target_only \
            "Kilix IceWM" KILIX_ICEWM_REF KILIX_ICEWM_REPO kilix-icewm
        prepare_component_target_only \
            "Kilix Media SDK" KILIX_MEDIA_SDK_REF \
            KILIX_MEDIA_SDK_REPO kilix-media-sdk
        prepare_component_target_only \
            "Kilix Waydroid" KILIX_WAYDROID_REF \
            KILIX_WAYDROID_REPO kilix-waydroid
    fi
    if release_requires_secrets_root; then
        prepare_component_target_only \
            "Kilix Secrets" KILIX_SECRETS_REF \
            KILIX_SECRETS_REPO kilix-secrets
    fi
    if release_requires_neuronte; then
        # Commits and trees only. The cache is named for the repository: a
        # machine that selected an earlier closure keeps a "neuronte" cache
        # whose origin is the full Neuronte repository, and a cache is never
        # repointed.
        prepare_component_target_only \
            "Neuronte" NEURONTE_REF NEURONTE_REPO neuronte-v2 blob:none
    fi
}

# ── rendering /etc/pleb/session.env ─────────────────────────────────────────
# The provisioner writes every managed value in one exact shape:
#     if [ -z "${NAME+x}" ]; then NAME=value; fi
# Only those lines are rewritten, in place, so comments, ordering, export lines,
# and every operator-owned line survive byte for byte.
MANAGED_LINE_RE='^if \[ -z "\$\{([A-Za-z_][A-Za-z0-9_]*)\+x\}" \]; then ([A-Za-z_][A-Za-z0-9_]*)=(.*); fi$'
MANAGED_PREFIX_RE='^if \[ -z "\$\{([A-Za-z_][A-Za-z0-9_]*)\+x\}" \]; then '
SIMPLE_ASSIGN_RE='^(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$'

# A release-controlled key assigned in any other shape is a hand edit this tool
# must not silently overwrite or silently lose to. Name it and stop.
scan_for_unmanaged_release_keys() {
    local src="$1" line stripped key managed lineno=0
    while IFS= read -r line || [ -n "$line" ]; do
        lineno=$((lineno + 1))
        managed=""
        if [[ $line =~ $MANAGED_LINE_RE ]] \
            && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]; then
            managed="${BASH_REMATCH[1]}"
        elif [[ $line =~ $MANAGED_PREFIX_RE ]]; then
            die "$src line $lineno defines ${BASH_REMATCH[1]} in a managed form this tool cannot rewrite safely; restore the provisioner's exact line or reprovision before selecting a closure"
        fi
        stripped="${line%%#*}"
        for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
            [ "$key" != "$managed" ] || continue
            if [[ $stripped =~ (^|[^A-Za-z0-9_])"$key"[=+] ]]; then
                die "$src line $lineno sets the release-controlled key $key outside the managed form; resolve that edit by hand before selecting a closure"
            fi
        done
    done <"$src"
}

split_release_assignment_name() {
    local line="$1" name key
    if [[ $line =~ $MANAGED_LINE_RE ]] \
            && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]; then
        name="${BASH_REMATCH[1]}"
    elif [[ $line =~ $SIMPLE_ASSIGN_RE ]]; then
        name="${BASH_REMATCH[2]}"
    else
        return 1
    fi
    for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
        if [ "$name" = "$key" ]; then
            printf '%s\n' "$name"
            return 0
        fi
    done
    return 1
}

scan_for_ambiguous_split_release_keys() {
    local src="$1" line stripped key lineno=0
    [ -f "$src" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        lineno=$((lineno + 1))
        if split_release_assignment_name "$line" >/dev/null; then
            continue
        fi
        stripped="${line%%#*}"
        for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
            if [[ $stripped =~ (^|[^A-Za-z0-9_])"$key"[=+] ]]; then
                die "$src line $lineno sets release-controlled key $key in an ambiguous form; use a plain KEY=value assignment or resolve the edit before migration"
            fi
        done
    done <"$src"
}

render_candidate_session_env() {
    local src="$1" dst="$2" line name key
    local -A written=()
    local -a appended=()
    : >"$dst"
    while IFS= read -r line || [ -n "$line" ]; do
        if [[ $line =~ $MANAGED_LINE_RE ]] \
            && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ] \
            && [ -n "${CLOSURE[${BASH_REMATCH[1]}]+x}" ]; then
            name="${BASH_REMATCH[1]}"
            printf 'if [ -z "${%s+x}" ]; then %s=%q; fi\n' \
                "$name" "$name" "${CLOSURE[$name]}" >>"$dst"
            written["$name"]=1
            continue
        fi
        printf '%s\n' "$line" >>"$dst"
    done <"$src"
    # A target release may introduce a pin the installed release never had.
    for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
        [ -n "${CLOSURE[$key]+x}" ] || continue
        [ -z "${written[$key]:-}" ] || continue
        appended+=("$key")
    done
    if [ "${#appended[@]}" -gt 0 ]; then
        printf '%s\n' "# Added by plebian-os-select-closure — release $TARGET closure keys." >>"$dst"
        for key in "${appended[@]}"; do
            printf 'if [ -z "${%s+x}" ]; then %s=%q; fi\n' \
                "$key" "$key" "${CLOSURE[$key]}" >>"$dst"
        done
        log "closure adds ${#appended[@]} key(s) this release introduces: ${appended[*]}"
    fi
}

# The rendered file is proven, by sourcing it, to be exactly the old
# configuration with exactly the closure moved — before anything is written.
verify_candidate_closure() {
    local candidate="$1" key
    read_env_file_into AFTER "$candidate"
    for key in "${!CLOSURE[@]}"; do
        [ -n "${AFTER[$key]+x}" ] \
            || die "rendered configuration does not define the closure key $key; nothing was written"
        [ "${AFTER[$key]}" = "${CLOSURE[$key]}" ] \
            || die "rendered configuration would read $key='${AFTER[$key]}' instead of the selected '${CLOSURE[$key]}'; nothing was written"
    done
    for key in "${!BEFORE[@]}"; do
        [ -z "${CLOSURE[$key]+x}" ] || continue
        [ -n "${AFTER[$key]+x}" ] \
            || die "rendered configuration would drop the operator-controlled key $key; nothing was written"
        [ "${AFTER[$key]}" = "${BEFORE[$key]}" ] \
            || die "rendered configuration would change the operator-controlled key $key from '${BEFORE[$key]}' to '${AFTER[$key]}'; nothing was written"
    done
    for key in "${!AFTER[@]}"; do
        [ -z "${BEFORE[$key]+x}" ] || continue
        [ -z "${CLOSURE[$key]+x}" ] || continue
        die "rendered configuration would introduce $key, which is not part of the $TARGET closure; nothing was written"
    done
}

split_layout_active() {
    case "$CLOSURE_LAYOUT" in
        split) return 0 ;;
        legacy) return 1 ;;
    esac
    [ -f "$CLOSURE_ENV" ] && return 0
    [ -n "$TARGET" ] && ! version_is_older "$TARGET" 0.2.1
}

read_installed_configuration() {
    local combined="$STAGE/installed.env"
    : >"$combined"
    if [ -f "$SESSION_ENV" ]; then
        cat -- "$SESSION_ENV" >>"$combined"
        printf '\n' >>"$combined"
    fi
    if split_layout_active && [ -f "$CLOSURE_ENV" ]; then
        cat -- "$CLOSURE_ENV" >>"$combined"
        printf '\n' >>"$combined"
    fi
    read_env_file_into BEFORE "$combined"
}

render_split_session_env() {
    local src="$1" dst="$2" line
    : >"$dst"
    [ -f "$src" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        split_release_assignment_name "$line" >/dev/null && continue
        printf '%s\n' "$line" >>"$dst"
    done <"$src"
}

verify_split_candidate() {
    local combined="$STAGE/candidate-pair.env" key
    : >"$combined"
    cat -- "$STAGE/session.env.new" >>"$combined"
    printf '\n' >>"$combined"
    cat -- "$STAGE/closure.env" >>"$combined"
    read_env_file_into AFTER "$combined"
    for key in "${!CLOSURE[@]}"; do
        [ -n "${AFTER[$key]+x}" ] \
            || die "rendered closure.env does not define $key; nothing was written"
        [ "${AFTER[$key]}" = "${CLOSURE[$key]}" ] \
            || die "rendered closure.env would read $key='${AFTER[$key]}' instead of '${CLOSURE[$key]}'; nothing was written"
    done
    for key in "${!BEFORE[@]}"; do
        [ -z "${CLOSURE[$key]+x}" ] || continue
        [ -n "${AFTER[$key]+x}" ] \
            || die "split configuration would drop operator-controlled key $key; nothing was written"
        [ "${AFTER[$key]}" = "${BEFORE[$key]}" ] \
            || die "split configuration would change operator-controlled key $key; nothing was written"
    done
    for key in "${!AFTER[@]}"; do
        [ -z "${BEFORE[$key]+x}" ] || continue
        [ -z "${CLOSURE[$key]+x}" ] || continue
        die "split configuration would introduce non-closure key $key; nothing was written"
    done
}

# ── announcing the move ─────────────────────────────────────────────────────
version_is_older() {
    [ "$1" != "$2" ] \
        && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n 1)" = "$1" ]
}

short_value() {
    local value="$1"
    if [[ "$value" =~ ^[0-9a-f]{40}$ ]]; then
        printf '%s\n' "${value:0:12}"
    elif [ -z "$value" ]; then
        printf '%s\n' "(unset)"
    else
        printf '%s\n' "$value"
    fi
}

# Same discipline as pleb's announce_component_move: name both ends and the
# thing that decided them, and say "DOWNGRADE" out loud when the machine is
# being walked backwards. The coordinated release and every Git component are
# judged independently; a rising release number cannot hide a falling pin.
announce_component_moves() {
    local ref_key label installed target direction pinned_by
    for ref_key in PLEBIAN_OS_REF PLEB_REF KILIX_REF KILIX95_REF \
            KILIX_SYSTEM_MONITOR_REF KILIX_DESKTOP_SDK_REF KILIX_ICEWM_REF \
            KILIX_MEDIA_SDK_REF KILIX_WAYDROID_REF KILIX_SECRETS_REF NEURONTE_REF; do
        case "$ref_key" in
            PLEBIAN_OS_REF) label="Plebian-OS" ;;
            PLEB_REF) label="Pleb" ;;
            KILIX_REF) label="Kilix" ;;
            KILIX95_REF) label="Kilix 95" ;;
            KILIX_SYSTEM_MONITOR_REF) label="Kilix System Monitor" ;;
            KILIX_DESKTOP_SDK_REF) label="Kilix Desktop SDK" ;;
            KILIX_ICEWM_REF) label="Kilix IceWM" ;;
            KILIX_MEDIA_SDK_REF) label="Kilix Media SDK" ;;
            KILIX_WAYDROID_REF) label="Kilix Waydroid" ;;
            KILIX_SECRETS_REF) label="Kilix Secrets" ;;
            NEURONTE_REF) label="Neuronte" ;;
        esac
        installed="${COMPONENT_INSTALLED[$ref_key]:-}"
        target="${COMPONENT_TARGET[$ref_key]:-}"
        direction="${COMPONENT_DIRECTION[$ref_key]:-unchecked}"
        [ "$direction" != unchecked ] || continue
        pinned_by="$ref_key in releases/$RELEASE_MANIFEST_STEM.env@${OS_COMMIT:0:12}"
        case "$direction" in
            unchanged)
                log "component $label: ${installed:0:12} -> ${target:0:12} (unchanged; $pinned_by)"
                ;;
            forward)
                log "component $label: ${installed:0:12} -> ${target:0:12} (forward; $pinned_by)"
                ;;
            downgrade)
                warn "component $label: ${installed:0:12} -> ${target:0:12} (DOWNGRADE; $pinned_by)"
                ;;
            diverged)
                warn "component $label: ${installed:0:12} -> ${target:0:12} (DIVERGED, neither commit is an ancestor; $pinned_by)"
                ;;
            install)
                log "component $label: not installed -> ${target:0:12} (install; $pinned_by)"
                ;;
        esac
    done
}

announce_closure_move() {
    local installed="${BEFORE[PLEBIAN_OS_VERSION]:-}" pinned_by key moved=0 unchanged=0
    pinned_by="releases/$RELEASE_MANIFEST_STEM.env@${OS_COMMIT:0:12}"
    if [ -z "$installed" ]; then
        warn "closure: this machine records no PLEBIAN_OS_VERSION; treating $TARGET as a first selection"
    elif [ "$installed" = "$TARGET" ] && [ -n "${BEFORE[PLEBIAN_OS_RELEASE_TAG]:-}" ] \
            && [ "${BEFORE[PLEBIAN_OS_RELEASE_TAG]}" != "${CLOSURE[PLEBIAN_OS_RELEASE_TAG]}" ]; then
        log "closure: ${BEFORE[PLEBIAN_OS_RELEASE_TAG]} -> ${CLOSURE[PLEBIAN_OS_RELEASE_TAG]:-development commit} (same VERSION $TARGET, pinned by $pinned_by)"
    elif [ "$installed" = "$TARGET" ]; then
        log "closure: $installed -> $TARGET (reselecting the same release, pinned by $pinned_by)"
    elif version_is_older "$TARGET" "$installed"; then
        warn "closure: $installed -> $TARGET (DOWNGRADE, pinned by $pinned_by)"
        warn "closure: the installed release was newer; select $installed again to keep it"
    else
        log "closure: $installed -> $TARGET (pinned by $pinned_by)"
    fi
    announce_component_moves
    for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
        [ -n "${CLOSURE[$key]+x}" ] || continue
        if [ "${BEFORE[$key]:-}" = "${CLOSURE[$key]}" ] && [ -n "${BEFORE[$key]+x}" ]; then
            unchanged=$((unchanged + 1))
            continue
        fi
        moved=$((moved + 1))
        log "  $key: $(short_value "${BEFORE[$key]:-}") -> $(short_value "${CLOSURE[$key]}")"
    done
    log "closure: $moved release-controlled key(s) move, $unchanged already match"
    for key in "${BUILD_ONLY_RELEASE_KEYS[@]}"; do
        [ -n "${MANIFEST[$key]+x}" ] || continue
        log "  $key: validated, image-build input only (not persisted on an installed machine)"
    done
    for key in "${OPERATOR_INSTALL_POLICY_KEYS[@]}"; do
        [ -n "${MANIFEST[$key]+x}" ] || continue
        log "  $key: validated image default only (installed operator policy is unchanged)"
    done
}

# ── applying it ─────────────────────────────────────────────────────────────
# The target selector, target updater, and session configuration form one
# rollback unit. This lets a target release teach an older installed image both
# its payload list and its end-of-transaction validation before the operator
# invokes the updater. All replacements are prepared beside their destinations
# before any is moved; a later failure restores prior bytes or prior absence.
installed_tool_fingerprint() {
    local path="$1"
    if [ -L "$path" ]; then
        printf 'symlink:%s:%s\n' "$(stat -c '%u:%g:%a' -- "$path")" "$(readlink -- "$path")"
    elif [ -f "$path" ]; then
        printf 'file:%s:%s\n' "$(stat -c '%u:%g:%a' -- "$path")" \
            "$(sha256sum -- "$path" | awk '{print $1}')"
    elif [ -e "$path" ]; then
        printf 'other:%s\n' "$(stat -c '%F:%u:%g:%a' -- "$path")"
    else
        printf '%s\n' absent
    fi
}

# Older records only name the UTC second before mktemp's random suffix.
# Within that second compare when the snapshot saved its metadata. New names
# also include nanoseconds so lexical order breaks ties on coarse filesystems.
newer_recovery_record() {
    local candidate="$1" previous="$2" candidate_time previous_time
    local candidate_stamp="${1##*/closure-rollback.}" previous_stamp="${2##*/closure-rollback.}"
    [ -n "$previous" ] || return 0
    if [[ "${candidate_stamp%%.*}" != "${previous_stamp%%.*}" ]]; then
        [[ "${candidate_stamp%%.*}" > "${previous_stamp%%.*}" ]]
        return
    fi
    candidate_time="$candidate/meta"
    previous_time="$previous/meta"
    [[ -f "$candidate_time" && ! -L "$candidate_time" ]] || candidate_time="$candidate"
    [[ -f "$previous_time" && ! -L "$previous_time" ]] || previous_time="$previous"
    [[ ! "$previous_time" -nt "$candidate_time" ]]
}

# Read only literal numeric release metadata; never execute saved configuration.
# Guarded defaults keep the first value; plain/export assignments replace it.
# Status 3 means the record parses and assigns the key nowhere (a standalone
# machine that never selected a release); 2 means missing, invalid or ambiguous.
record_release_value() {
    local key="$1" file line rhs value="" decoded char quote escaped guarded found=0
    local managed='^if \[ -z "\$\{([A-Za-z_][A-Za-z0-9_]*)\+x\}" \]; then ([A-Za-z_][A-Za-z0-9_]*)=(.*); fi$'
    local simple='^(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$'
    local -a files=(session.env)
    if [ -e "$record/release-metadata.env" ]; then
        files=(release-metadata.env)
    elif [ -f "$record/closure.existed" ] && [ "$(cat "$record/closure.existed")" = 1 ]; then
        files+=(closure.env)
    fi
    for file in "${files[@]}"; do
        if [ "$file" = session.env ] && [ -f "$record/session.existed" ] \
                && [ "$(cat "$record/session.existed")" = 0 ]; then continue; fi
        [ -f "$record/$file" ] && [ ! -L "$record/$file" ] || return 2
        while IFS= read -r line || [ -n "$line" ]; do
            guarded=0
            [[ ! $line =~ ^[[:space:]]*(#|$) ]] || continue
            if [[ $line =~ $managed ]] && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]; then
                if [ "${BASH_REMATCH[1]}" != "$key" ]; then
                    [[ ! $line =~ (^|[^A-Za-z0-9_])"$key"[=+] ]] || return 2
                    continue
                fi
                rhs="${BASH_REMATCH[3]}"; guarded=1
            elif [[ $line =~ $simple ]]; then
                if [ "${BASH_REMATCH[2]}" != "$key" ]; then
                    [[ ! $line =~ (^|[^A-Za-z0-9_])"$key"[=+] ]] || return 2
                    continue
                fi
                rhs="${BASH_REMATCH[3]}"
            else
                [[ ! $line =~ (^|[^A-Za-z0-9_])"$key"[=+] ]] || return 2
                continue
            fi
            decoded=""; quote=""; escaped=0
            while [ -n "$rhs" ]; do
                char="${rhs:0:1}"; rhs="${rhs:1}"
                if [ "$escaped" = 1 ]; then
                    [[ "$char" =~ ^[0-9.]$ ]] || return 2
                    decoded+="$char"; escaped=0
                elif [ "$char" = "\\" ] && [ "$quote" != "'" ]; then
                    # Inside double quotes bash preserves backslashes before
                    # digits/dots, so those are not numeric literal values.
                    [ -z "$quote" ] || return 2
                    escaped=1
                elif [ "$char" = "'" ] || [ "$char" = '"' ]; then
                    if [ -z "$quote" ]; then quote="$char"
                    elif [ "$quote" = "$char" ]; then quote=""
                    else return 2; fi
                else
                    [[ "$char" =~ ^[0-9.]$ ]] || return 2
                    decoded+="$char"
                fi
            done
            [ -z "$quote" ] && [ "$escaped" = 0 ] || return 2
            if [ "$guarded" = 0 ] || [ "$found" = 0 ]; then value="$decoded"; found=1; fi
        done <"$record/$file"
    done
    [ "$found" = 1 ] || return 3
    case "$key" in
        PLEBIAN_OS_RELEASE_MODE) [[ "$value" =~ ^[01]$ ]] || return 2 ;;
        PLEBIAN_OS_VERSION) [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 2 ;;
        *) return 2 ;;
    esac
    printf '%s\n' "$value"
}

# ── recovery records are ordered by the selection that wrote them ──────────
# A record is named closure-rollback.<UTC second>.<random>, and every selector
# since 0.1.8 restores the newest one by that second. Before 0.2.3 a record
# took the current second, and rollback took the last name in glob order: two
# selections in one second (an RC and its final, back to back), or a clock set
# back, left the order to the random suffix, and --rollback could restore the
# record of the selection before the last one. A new record now takes the
# current second only if it is later than every existing record's; otherwise
# it takes the second after the newest. The names keep their form, so a record
# written here also sorts last for the glob-order rollback of an older
# selector, and existing records keep their meaning. The time a selection ran
# is in the record's meta (at=).
recovery_record_seconds() {
    local stamp="$1"
    [[ "$stamp" =~ ^([0-9]{8})T([0-9]{6})Z$ ]] || return 1
    printf '%s\n' "$((10#${BASH_REMATCH[1]}${BASH_REMATCH[2]}))"
}

# Print the stamp for a new record under $1.
recovery_record_stamp() {
    local base="$1" now now_key candidate stamp key newest="" newest_key=-1 epoch next
    now="$(date -u +%Y%m%dT%H%M%SZ)" || return 1
    now_key="$(recovery_record_seconds "$now")" || return 1
    for candidate in "$base"/closure-rollback.*; do
        [ -e "$candidate" ] || [ -L "$candidate" ] || continue
        stamp="${candidate##*/closure-rollback.}"
        stamp="${stamp%%.*}"
        key="$(recovery_record_seconds "$stamp")" || continue
        if (( key > newest_key )); then newest="$stamp" newest_key="$key"; fi
    done
    if (( now_key > newest_key )); then
        printf '%s\n' "$now"
        return 0
    fi
    epoch="$(date -u -d "${newest:0:4}-${newest:4:2}-${newest:6:2} ${newest:9:2}:${newest:11:2}:${newest:13:2} UTC" +%s)" \
        || return 1
    [[ "$epoch" =~ ^[0-9]+$ ]] || return 1
    next="$(date -u -d "@$((epoch + 1))" +%Y%m%dT%H%M%SZ)" || return 1
    key="$(recovery_record_seconds "$next")" || return 1
    (( key > newest_key )) || return 1
    printf '%s\n' "$next"
}

# Print the newest of the records given, by the second in each name. Status 12
# when that is not provable: a name with no second, or two records sharing the
# newest second. Only an earlier selector writes such a pair, and nothing in
# it says which selection came last, so rollback refuses rather than guess.
newest_recovery_record() {
    local candidate stamp key newest="" newest_key=-1 tied=0
    for candidate in "$@"; do
        stamp="${candidate##*/closure-rollback.}"
        stamp="${stamp%%.*}"
        key="$(recovery_record_seconds "$stamp")" || return 12
        if (( key > newest_key )); then
            newest="$candidate" newest_key="$key" tied=0
        elif (( key == newest_key )); then
            tied=1
        fi
    done
    [ -n "$newest" ] || return 4
    [ "$tied" = 0 ] || return 12
    printf '%s\n' "$newest"
}

die_unordered_recovery_records() {
    die "refusing rollback: cannot tell which recovery record is newest under $RECOVERY_BASE. Two unrestored closure-rollback records share the newest second (written by a selector before 0.2.3, or by two selector runs at once), or a closure-rollback entry has no second in its name. Nothing was restored or marked, and the selected closure is still installed. To change releases, select the one you want explicitly with 'pleb update --to <version>'. Do not delete recovery records."
}

apply_selected_closure() {
    local pre_sha post_sha selector_pre selector_post selector_expected
    local updater_pre updater_post updater_expected rc=0 record
    pre_sha="$(sha256sum "$SESSION_ENV" | awk '{print $1}')"
    selector_pre="$(installed_tool_fingerprint "$SELECTOR_DST")"
    updater_pre="$(installed_tool_fingerprint "$UPDATER_DST")"
    sha256sum "$STAGE/session.env.new" | awk '{print $1}' >"$STAGE/candidate.sha256"
    selector_expected="$(cat "$STAGE/selector.sha256")"
    updater_expected="$(cat "$STAGE/updater.sha256")"
    # The record path comes back on stdout into a file this user owns: a root
    # shell writing into the stage would leave something root cannot hand back.
    closure_elevate bash -s -- \
        "$SESSION_ENV" "$SELECTOR_DST" "$UPDATER_DST" "$STAGE" "$RECOVERY_BASE" \
        "${PLEBIAN_OS_SELECT_TEST_FAIL_AFTER:-}" >"$STAGE/record" < <(declare -f record_release_value recovery_record_seconds recovery_record_stamp; cat <<'ROOT_APPLY'
set -euo pipefail

# >>> plebian-os-paths
PLEBIAN_OS_SBINDIR=/usr/sbin
PLEBIAN_OS_BINDIR=/usr/bin
PLEBIAN_OS_LIBEXECDIR=/usr/libexec/plebian-os
PLEBIAN_OS_LIBDIR=/usr/lib/plebian-os
PLEBIAN_OS_DATADIR=/usr/share/plebian-os
PLEBIAN_OS_NOTICEDIR=/usr/share/plebian-os/notices
PLEBIAN_OS_PAYLOADDIR=/var/lib/plebian-os/payloads
PLEBIAN_OS_UNITDIR=/usr/lib/systemd/system
# <<< plebian-os-paths
umask 077
env_path="$1"; selector_path="$2"; updater_path="$3"; stage="$4"; base="$5"; fail_after="$6"
case "$env_path" in */etc/pleb/session.env) ;; *) exit 2 ;; esac
case "$selector_path" in *$PLEBIAN_OS_BINDIR/plebian-os-select-closure) ;; *) exit 2 ;; esac
case "$updater_path" in *$PLEBIAN_OS_BINDIR/plebian-os-update) ;; *) exit 2 ;; esac
[ -d "$stage" ] && [ ! -L "$stage" ] || exit 2
if [ "$EUID" = 0 ]; then
    [ "$(stat -c '%u' -- "$stage")" = "${SUDO_UID:-0}" ] || exit 2
    for dir in / /etc /etc/pleb /var /var/lib /usr "$PLEBIAN_OS_BINDIR"; do
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' -- "$dir")" = 0 ] \
            || exit 2
        dir_mode="$(stat -c '%a' -- "$dir")"
        (( (8#$dir_mode & 8#22) == 0 )) || exit 2
    done
fi
[ -f "$env_path" ] && [ ! -L "$env_path" ] || exit 2
[ -d "$(dirname -- "$selector_path")" ] \
    && [ ! -L "$(dirname -- "$selector_path")" ] \
    && [ "$(dirname -- "$selector_path")" = "$(dirname -- "$updater_path")" ] || exit 2
tool_names=(plebian-os-select-closure plebian-os-update)
tool_paths=("$selector_path" "$updater_path")
tool_hash_files=(selector.sha256 updater.sha256)
tool_record_keys=(selector updater)
tool_expected=() tool_tmp=() tool_moved=(0 0)
for i in "${!tool_paths[@]}"; do
    path="${tool_paths[$i]}"
    if [ -e "$path" ] || [ -L "$path" ]; then
        [ -f "$path" ] && [ ! -L "$path" ] || exit 2
        if [ "$EUID" = 0 ]; then
            [ "$(stat -c '%u:%g' -- "$path")" = 0:0 ] || exit 2
            tool_mode="$(stat -c '%a' -- "$path")"
            (( (8#$tool_mode & 8#22) == 0 )) || exit 2
        fi
    fi
done
expected="$(cat -- "$stage/candidate.sha256")"
[[ "$expected" =~ ^[0-9a-f]{64}$ ]] || exit 2
[ -f "$stage/session.env.new" ] && [ ! -L "$stage/session.env.new" ] || exit 2
[ "$(sha256sum -- "$stage/session.env.new" | awk '{print $1}')" = "$expected" ] || exit 3
for i in "${!tool_names[@]}"; do
    tool_expected[$i]="$(cat -- "$stage/${tool_hash_files[$i]}")"
    [[ "${tool_expected[$i]}" =~ ^[0-9a-f]{64}$ ]] || exit 2
    [ -f "$stage/${tool_names[$i]}" ] \
        && [ ! -L "$stage/${tool_names[$i]}" ] || exit 2
    [ "$(sha256sum -- "$stage/${tool_names[$i]}" | awk '{print $1}')" \
        = "${tool_expected[$i]}" ] || exit 3
    bash -n "$stage/${tool_names[$i]}" || exit 3
done
mkdir -p -- "$base"
[ -d "$base" ] && [ ! -L "$base" ] || exit 2
if [ "$EUID" = 0 ]; then
    [ "$(stat -c '%u' -- "$base")" = 0 ] || exit 2
    base_mode="$(stat -c '%a' -- "$base")"
    (( (8#$base_mode & 8#22) == 0 )) || exit 2
fi
stamp="$(recovery_record_stamp "$base")" || exit 2
record="$(mktemp -d "$base/closure-rollback.$stamp.XXXXXX")"
env_tmp="" env_moved=0
restore_copy() {
    local src="$1" dst="$2" tmp
    tmp="$(mktemp "$(dirname -- "$dst")/.plebian-os-restore.XXXXXX")" || return 1
    rm -f -- "$tmp" || return 1
    cp -a -- "$src" "$tmp" && mv -fT -- "$tmp" "$dst"
}
cleanup() {
    rc=$?
    trap - EXIT
    [ -z "$env_tmp" ] || rm -f -- "$env_tmp"
    for path in "${tool_tmp[@]:-}"; do
        [ -z "$path" ] || rm -f -- "$path"
    done
    if [ "$rc" -ne 0 ]; then
        set +e
        rollback_ok=1
        if [ "$env_moved" = 1 ]; then
            restore_copy "$record/session.env" "$env_path" || rollback_ok=0
        fi
        for ((i=${#tool_paths[@]}-1; i>=0; i--)); do
            [ "${tool_moved[$i]}" = 1 ] || continue
            name="${tool_names[$i]}"
            key="${tool_record_keys[$i]}"
            if [ "$(cat "$record/$key.existed" 2>/dev/null)" = 1 ]; then
                restore_copy "$record/$name" "${tool_paths[$i]}" || rollback_ok=0
            else
                rm -f -- "${tool_paths[$i]}" || rollback_ok=0
            fi
        done
        if [ "$rollback_ok" = 1 ]; then
            rm -rf -- "$record"
        else
            rc=10
        fi
    fi
    exit "$rc"
}
trap cleanup EXIT
cp -a -- "$env_path" "$record/session.env"
for i in "${!tool_paths[@]}"; do
    name="${tool_names[$i]}"
    key="${tool_record_keys[$i]}"
    if [ -e "${tool_paths[$i]}" ]; then
        printf '%s\n' 1 >"$record/$key.existed"
        cp -a -- "${tool_paths[$i]}" "$record/$name"
    else
        printf '%s\n' 0 >"$record/$key.existed"
    fi
done
cp -- "$stage/closure.env" "$record/closure.env"
record_version="$(record_release_value PLEBIAN_OS_VERSION)" || exit 6
record_mode="$(record_release_value PLEBIAN_OS_RELEASE_MODE)" || exit 6
printf 'PLEBIAN_OS_VERSION=%s\nPLEBIAN_OS_RELEASE_MODE=%s\n' \
    "$record_version" "$record_mode" >"$record/release-metadata.env"
cp -- "$stage/meta" "$record/meta"
[ "$fail_after" != backup ] || exit 9
env_tmp="$(mktemp "$(dirname -- "$env_path")/.session.env.XXXXXX")"
cat -- "$stage/session.env.new" >"$env_tmp"
[ "$(sha256sum -- "$env_tmp" | awk '{print $1}')" = "$expected" ] || exit 3
chmod 0644 -- "$env_tmp"
for i in "${!tool_paths[@]}"; do
    tool_tmp[$i]="$(mktemp "$(dirname -- "${tool_paths[$i]}")/.${tool_names[$i]}.XXXXXX")"
    install -m 0755 -- "$stage/${tool_names[$i]}" "${tool_tmp[$i]}"
    [ "$(sha256sum -- "${tool_tmp[$i]}" | awk '{print $1}')" \
        = "${tool_expected[$i]}" ] || exit 3
done
[ "$fail_after" != stage ] || exit 9
mv -fT -- "${tool_tmp[0]}" "${tool_paths[0]}"
tool_tmp[0]=""
tool_moved[0]=1
[ "$fail_after" != selector ] || exit 9
mv -fT -- "${tool_tmp[1]}" "${tool_paths[1]}"
tool_tmp[1]=""
tool_moved[1]=1
[ "$fail_after" != updater ] || exit 9
mv -fT -- "$env_tmp" "$env_path"
env_tmp=""
env_moved=1
printf '%s\n' "$record"
ROOT_APPLY
    ) || rc=$?
    if [ "$rc" -ne 0 ]; then
        post_sha="$(sha256sum "$SESSION_ENV" 2>/dev/null | awk '{print $1}')" || post_sha=""
        selector_post="$(installed_tool_fingerprint "$SELECTOR_DST")"
        updater_post="$(installed_tool_fingerprint "$UPDATER_DST")"
        if [ "$post_sha" = "$pre_sha" ] \
            && [ "$selector_post" = "$selector_pre" ] \
            && [ "$updater_post" = "$updater_pre" ]; then
            case "$rc" in
                9) die "injected closure write failure; the session and installed tools are unchanged and the previous closure is still selected" ;;
                *) die "could not select the closure (status $rc); the previous session and installed tools are intact" ;;
            esac
        fi
        die "could not select the closure (status $rc) AND the session or installed tools no longer match their previous state; recover from $RECOVERY_BASE before running plebian-os-update"
    fi
    record="$(cat "$STAGE/record")"
    log "previous closure saved for recovery: $record"
    selector_post="$(installed_tool_fingerprint "$SELECTOR_DST")"
    updater_post="$(installed_tool_fingerprint "$UPDATER_DST")"
    case "$selector_pre" in
        absent) log "installed the target selector -> $SELECTOR_DST ($selector_expected)" ;;
        "$selector_post") log "target selector already matched -> $SELECTOR_DST ($selector_expected)" ;;
        *) log "updated the installed target selector -> $SELECTOR_DST ($selector_expected)" ;;
    esac
    case "$updater_pre" in
        absent) log "installed the target updater -> $UPDATER_DST ($updater_expected)" ;;
        "$updater_post") log "target updater already matched -> $UPDATER_DST ($updater_expected)" ;;
        *) log "updated the installed target updater -> $UPDATER_DST ($updater_expected)" ;;
    esac
}

apply_split_closure() {
    local session_pre closure_pre session_post closure_post rc=0 record
    local selector_pre=absent updater_pre=absent selector_post=absent updater_post=absent
    local config_uid config_gid
    config_uid="$(id -u)"
    config_gid="$(id -g)"
    session_pre="$(installed_tool_fingerprint "$SESSION_ENV")"
    closure_pre="$(installed_tool_fingerprint "$CLOSURE_ENV")"
    if [ -n "$SELECTOR_DST" ]; then
        selector_pre="$(installed_tool_fingerprint "$SELECTOR_DST")"
        updater_pre="$(installed_tool_fingerprint "$UPDATER_DST")"
    fi
    sha256sum "$STAGE/session.env.new" | awk '{print $1}' >"$STAGE/session.sha256"
    sha256sum "$STAGE/closure.env" | awk '{print $1}' >"$STAGE/closure.sha256"
    closure_elevate bash -s -- \
        "$SESSION_ENV" "$CLOSURE_ENV" "$SELECTOR_DST" "$UPDATER_DST" \
        "$STAGE" "$RECOVERY_BASE" "$SELECTOR_MODE" \
        "${PLEBIAN_OS_SELECT_TEST_FAIL_AFTER:-}" "$config_uid" "$config_gid" \
        >"$STAGE/record" < <(declare -f record_release_value recovery_record_seconds recovery_record_stamp; cat <<'ROOT_SPLIT_APPLY'
set -euo pipefail

# >>> plebian-os-paths
PLEBIAN_OS_SBINDIR=/usr/sbin
PLEBIAN_OS_BINDIR=/usr/bin
PLEBIAN_OS_LIBEXECDIR=/usr/libexec/plebian-os
PLEBIAN_OS_LIBDIR=/usr/lib/plebian-os
PLEBIAN_OS_DATADIR=/usr/share/plebian-os
PLEBIAN_OS_NOTICEDIR=/usr/share/plebian-os/notices
PLEBIAN_OS_PAYLOADDIR=/var/lib/plebian-os/payloads
PLEBIAN_OS_UNITDIR=/usr/lib/systemd/system
# <<< plebian-os-paths
umask 077
session_path="$1"; closure_path="$2"; selector_path="$3"; updater_path="$4"
stage="$5"; base="$6"; mode="$7"; fail_after="$8"
config_uid="$9"; config_gid="${10}"
[ "$session_path" != "$closure_path" ] || exit 2
case "$session_path:$closure_path:$base" in *$'\n'*|*$'\r'*) exit 2 ;; esac
case "$mode" in
    image)
        case "$session_path" in */etc/pleb/session.env) ;; *) exit 2 ;; esac
        case "$closure_path" in */etc/pleb/closure.env) ;; *) exit 2 ;; esac
        case "$selector_path" in *$PLEBIAN_OS_BINDIR/plebian-os-select-closure) ;; *) exit 2 ;; esac
        case "$updater_path" in *$PLEBIAN_OS_BINDIR/plebian-os-update) ;; *) exit 2 ;; esac
        file_mode=0644
        ;;
    standalone)
        [ -z "$selector_path" ] && [ -z "$updater_path" ] || exit 2
        [ "$(dirname -- "$session_path")" = "$(dirname -- "$closure_path")" ] || exit 2
        [[ "$config_uid" =~ ^[0-9]+$ && "$config_gid" =~ ^[0-9]+$ ]] || exit 2
        [ "$config_uid" = "${SUDO_UID:-$(id -u)}" ] || exit 2
        [ "$config_gid" = "${SUDO_GID:-$(id -g)}" ] || exit 2
        file_mode=0600
        ;;
    *) exit 2 ;;
esac
[ -d "$stage" ] && [ ! -L "$stage" ] || exit 2
if [ "$mode" = standalone ]; then
    [ "$(stat -c '%u' -- "$stage")" = "$config_uid" ] || exit 2
fi
for path in "$session_path" "$closure_path"; do
    parent="$(dirname -- "$path")"
    mkdir -p -- "$parent"
    [ -d "$parent" ] && [ ! -L "$parent" ] || exit 2
done
mkdir -p -- "$base"
[ -d "$base" ] && [ ! -L "$base" ] || exit 2
if [ "$mode" = standalone ]; then
    chmod 0700 -- "$(dirname -- "$session_path")" "$base"
fi
names=(session.env closure.env)
paths=("$session_path" "$closure_path")
stage_names=(session.env.new closure.env)
hash_names=(session.sha256 closure.sha256)
keys=(session closure)
boundaries=(session closure)
modes=("$file_mode" "$file_mode")
if [ "$mode" = image ]; then
    names+=(plebian-os-select-closure plebian-os-update)
    paths+=("$selector_path" "$updater_path")
    stage_names+=(plebian-os-select-closure plebian-os-update)
    hash_names+=(selector.sha256 updater.sha256)
    keys+=(selector updater)
    boundaries+=(selector updater)
    modes+=(0755 0755)
fi
expected=() tmps=() moved=()
for i in "${!paths[@]}"; do
    path="${paths[$i]}"
    if [ -e "$path" ] || [ -L "$path" ]; then
        [ -f "$path" ] && [ ! -L "$path" ] || exit 2
    fi
    expected[$i]="$(cat -- "$stage/${hash_names[$i]}")"
    [[ "${expected[$i]}" =~ ^[0-9a-f]{64}$ ]] || exit 2
    [ -f "$stage/${stage_names[$i]}" ] && [ ! -L "$stage/${stage_names[$i]}" ] || exit 2
    [ "$(sha256sum "$stage/${stage_names[$i]}" | awk '{print $1}')" = "${expected[$i]}" ] || exit 3
    moved[$i]=0
done
stamp="$(recovery_record_stamp "$base")" || exit 2
record="$(mktemp -d "$base/closure-rollback.$stamp.XXXXXX")"
restore_copy() {
    local src="$1" dst="$2" tmp
    tmp="$(mktemp "$(dirname -- "$dst")/.plebian-os-restore.XXXXXX")" || return 1
    rm -f -- "$tmp" || return 1
    cp -a -- "$src" "$tmp" && mv -fT -- "$tmp" "$dst"
}
cleanup() {
    rc=$?
    trap - EXIT
    for tmp in "${tmps[@]:-}"; do [ -z "$tmp" ] || rm -f -- "$tmp"; done
    if [ "$rc" -ne 0 ]; then
        set +e
        rollback_ok=1
        for ((i=${#paths[@]}-1; i>=0; i--)); do
            [ "${moved[$i]}" = 1 ] || continue
            key="${keys[$i]}"; path="${paths[$i]}"
            if [ "$(cat "$record/$key.existed" 2>/dev/null)" = 1 ]; then
                restore_copy "$record/${names[$i]}" "$path" || rollback_ok=0
            else
                rm -f -- "$path" || rollback_ok=0
            fi
        done
        if [ "$rollback_ok" = 1 ]; then rm -rf -- "$record"; else rc=10; fi
    fi
    exit "$rc"
}
trap cleanup EXIT
for i in "${!paths[@]}"; do
    path="${paths[$i]}"; key="${keys[$i]}"
    if [ -e "$path" ]; then
        printf '%s\n' 1 >"$record/$key.existed"
        cp -a -- "$path" "$record/${names[$i]}"
    else
        printf '%s\n' 0 >"$record/$key.existed"
    fi
done
version_status=0 release_mode_status=0
record_version="$(record_release_value PLEBIAN_OS_VERSION)" || version_status=$?
record_mode="$(record_release_value PLEBIAN_OS_RELEASE_MODE)" || release_mode_status=$?
if [ "$version_status" = 0 ] && [ "$release_mode_status" = 0 ]; then
    printf 'PLEBIAN_OS_VERSION=%s\nPLEBIAN_OS_RELEASE_MODE=%s\n' \
        "$record_version" "$record_mode" >"$record/release-metadata.env"
elif [ "$mode" = standalone ] && [ "$version_status" = 3 ] \
        && [ "$release_mode_status" = 3 ] \
        && [ "$(cat -- "$record/closure.existed")" = 0 ]; then
    # A first standalone selection: no closure.env, and no session.env value
    # for either key. The record says so. Its rollback restores that unselected
    # state: closure.env absent again, and session.env byte-for-byte (or absent).
    # Standalone rollback never reads release metadata; a reader that does
    # gets status 3 from this file and refuses.
    printf '%s\n' '# No Plebian-OS release was selected before this record.' \
        >"$record/release-metadata.env"
else
    exit 6
fi
cp -- "$stage/meta" "$record/meta"
cp -- "$stage/closure.env" "$record/selected-closure.env"
for file in "$record"/*; do sync -f "$file"; done
sync -f "$record"
sync -f "$base"
[ "$fail_after" != backup ] || exit 9
for i in "${!paths[@]}"; do
    path="${paths[$i]}"
    tmps[$i]="$(mktemp "$(dirname -- "$path")/.${names[$i]}.XXXXXX")"
    if [ "$mode" = standalone ]; then
        # These are USER configuration files even when the bounded transaction
        # runs through sudo. Root-owned 0600 replacements cannot be read by Pleb.
        install -o "$config_uid" -g "$config_gid" -m "${modes[$i]}" \
            -- "$stage/${stage_names[$i]}" "${tmps[$i]}"
        [ "$(stat -c '%u:%g:%a' -- "${tmps[$i]}")" = "$config_uid:$config_gid:600" ] || exit 3
    else
        install -m "${modes[$i]}" -- "$stage/${stage_names[$i]}" "${tmps[$i]}"
    fi
    [ "$(sha256sum "${tmps[$i]}" | awk '{print $1}')" = "${expected[$i]}" ] || exit 3
    sync -f "${tmps[$i]}"
done
[ "$fail_after" != stage ] || exit 9
# Tools first: the target behavior is installed before its target closure is
# made active.  The operator/session file then migrates, and closure.env is the
# commit point because both readers load it last.
order=()
if [ "$mode" = image ]; then order=(2 3 0 1); else order=(0 1); fi
for i in "${order[@]}"; do
    mv -fT -- "${tmps[$i]}" "${paths[$i]}"
    tmps[$i]=""
    moved[$i]=1
    [ "$fail_after" != "${boundaries[$i]}" ] || exit 9
done
sync -f "$(dirname -- "$closure_path")"
printf '%s\n' "$record"
ROOT_SPLIT_APPLY
    ) || rc=$?
    if [ "$rc" -ne 0 ]; then
        session_post="$(installed_tool_fingerprint "$SESSION_ENV")"
        closure_post="$(installed_tool_fingerprint "$CLOSURE_ENV")"
        if [ -n "$SELECTOR_DST" ]; then
            selector_post="$(installed_tool_fingerprint "$SELECTOR_DST")"
            updater_post="$(installed_tool_fingerprint "$UPDATER_DST")"
        fi
        if [ "$session_post" = "$session_pre" ] && [ "$closure_post" = "$closure_pre" ] \
                && [ "$selector_post" = "$selector_pre" ] \
                && [ "$updater_post" = "$updater_pre" ]; then
            case "$rc" in
                9) die "injected split-closure failure; session.env, closure.env, and installed tools are unchanged" ;;
                *) die "could not select the split closure (status $rc); previous bytes are intact" ;;
            esac
        fi
        die "could not select the split closure (status $rc) AND rollback was incomplete; recover from $RECOVERY_BASE"
    fi
    record="$(cat "$STAGE/record")"
    log "previous session and closure saved for one-generation recovery: $record"
    if [ "$SELECTOR_MODE" = standalone ]; then
        log "validated the target OS updater but did not deploy it: standalone mode has no OS layer"
    fi
}

write_closure_record() {
    local key
    {
        printf '%s\n' "# Plebian-OS release $TARGET closure selected by plebian-os-select-closure."
        printf '%s\n' "# Release-controlled file; hand editing is unsupported. Use 'pleb update'."
        for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
            [ -n "${CLOSURE[$key]+x}" ] || continue
            printf '%s=%s\n' "$key" "${CLOSURE[$key]}"
        done
    } >"$STAGE/closure.env"
    {
        printf 'from=%s\n' "${BEFORE[PLEBIAN_OS_VERSION]:-unknown}"
        printf 'to=%s\n' "$TARGET"
        printf 'os_commit=%s\n' "$OS_COMMIT"
        printf 'source=%s\n' "$SOURCE_DIR"
        printf 'at=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        if [[ "${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:-}" =~ ^[0-9a-f]{40}$ ]]; then
            printf 'selection_tag=%s\n' "$PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA"
        fi
        if [ -n "$DEVELOPMENT_COMMIT" ]; then
            printf 'selection_kind=development-commit\n'
            printf 'release_acceptance=not-claimed\n'
        fi
    } >"$STAGE/meta"
}

# ── subcommands ─────────────────────────────────────────────────────────────
show_installed_closure() {
    local key
    read_installed_configuration
    log "release-controlled keys currently selected from $SESSION_ENV and $CLOSURE_ENV:"
    for key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
        if [ -n "${BEFORE[$key]+x}" ]; then
            printf '  %s=%s\n' "$key" "${BEFORE[$key]}"
        else
            printf '  %s (not set)\n' "$key"
        fi
    done
}

rollback_previous_closure() {
    local rc=0 record prev
    closure_elevate bash -s -- \
        "$SESSION_ENV" "$SELECTOR_DST" "$UPDATER_DST" "$RECOVERY_BASE" \
        "${PLEBIAN_OS_SELECT_TEST_FAIL_AFTER:-}" \
        "${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:-}" \
        "${REQUIRE_OWN_RECORD:-0}" \
        >"$STAGE/record" < <(declare -f record_release_value refuse_unrelated_recovery_record recovery_record_seconds newest_recovery_record; cat <<'ROOT_ROLLBACK'
set -euo pipefail

# >>> plebian-os-paths
PLEBIAN_OS_SBINDIR=/usr/sbin
PLEBIAN_OS_BINDIR=/usr/bin
PLEBIAN_OS_LIBEXECDIR=/usr/libexec/plebian-os
PLEBIAN_OS_LIBDIR=/usr/lib/plebian-os
PLEBIAN_OS_DATADIR=/usr/share/plebian-os
PLEBIAN_OS_NOTICEDIR=/usr/share/plebian-os/notices
PLEBIAN_OS_PAYLOADDIR=/var/lib/plebian-os/payloads
PLEBIAN_OS_UNITDIR=/usr/lib/systemd/system
# <<< plebian-os-paths
umask 077
env_path="$1"; selector_path="$2"; updater_path="$3"; base="$4"; fail_after="$5"
trusted_tag="${6:-}"; require_own="${7:-0}"
case "$env_path" in */etc/pleb/session.env) ;; *) exit 2 ;; esac
case "$selector_path" in *$PLEBIAN_OS_BINDIR/plebian-os-select-closure) ;; *) exit 2 ;; esac
case "$updater_path" in *$PLEBIAN_OS_BINDIR/plebian-os-update) ;; *) exit 2 ;; esac
[ -d "$base" ] && [ ! -L "$base" ] || exit 4
if [ "$EUID" = 0 ]; then
    for dir in / /etc /etc/pleb /var /var/lib /usr "$PLEBIAN_OS_BINDIR" "$base"; do
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' -- "$dir")" = 0 ] \
            || exit 2
        dir_mode="$(stat -c '%a' -- "$dir")"
        (( (8#$dir_mode & 8#22) == 0 )) || exit 2
    done
fi
candidates=()
for candidate in "$base"/closure-rollback.*; do
    [ -d "$candidate" ] && [ ! -L "$candidate" ] || continue
    [ -f "$candidate/session.env" ] || continue
    if [ -e "$candidate/restored" ]; then continue; fi
    candidates+=("$candidate")
done
[ "${#candidates[@]}" -gt 0 ] || exit 4
record_status=0
record="$(newest_recovery_record "${candidates[@]}")" || record_status=$?
[ "$record_status" = 0 ] || exit "$record_status"
refuse_unrelated_recovery_record "$record" "$require_own" "$trusted_tag"
if [ "$EUID" = 0 ]; then
    [ "$(stat -c '%u' -- "$record")" = 0 ] || exit 2
    record_mode="$(stat -c '%a' -- "$record")"
    (( (8#$record_mode & 8#22) == 0 )) || exit 2
fi
# A machine that Plebian-OS has moved off the Debian install snapshot cannot
# return to a release older than 0.2.2: its updater accepts only snapshot
# indexes, and its exact package pins predate the security updates now
# installed. Only what a committed Plebian-OS migration leaves counts (the
# retired installer source or the managed live source, with the snapshot source
# gone). The managed backports source is not evidence: it is removed again
# under a snapshot, and a copy of it alone does not show this migration. The
# security policy is written before a switch that can still roll
# back, so it is not evidence, and a machine an administrator unpinned by hand
# can still undo a selection. The record is read as data, never sourced.
apt_root="${env_path%/etc/pleb/session.env}/etc/apt"
migrated=0
if [ ! -e "$apt_root/sources.list.d/plebian-os-snapshot.sources" ]; then
    for evidence in "$apt_root/sources.list.plebian-os-installer-snapshot" \
        "$apt_root/sources.list.d/plebian-os-debian.sources"; do
        if [ -e "$evidence" ]; then migrated=1; fi
    done
fi
record_version="$(record_release_value PLEBIAN_OS_VERSION)" || exit 6
record_mode="$(record_release_value PLEBIAN_OS_RELEASE_MODE)" || exit 6
if [ "$migrated" = 1 ] \
    && [ "$record_mode" = 1 ] \
    && [[ "$record_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
    && [ "$record_version" != 0.2.2 ] \
    && [ "$(printf '%s\n%s\n' "$record_version" 0.2.2 | sort -V | head -n 1)" = "$record_version" ]; then
    printf '%s\n' "$record_version"
    exit 5
fi
manage_selector=0
selector_before_selection=""
if [ -f "$record/selector.existed" ] && [ ! -L "$record/selector.existed" ]; then
    selector_before_selection="$(cat "$record/selector.existed")"
    case "$selector_before_selection" in
        0) ;;
        1)
            [ -f "$record/plebian-os-select-closure" ] \
                && [ ! -L "$record/plebian-os-select-closure" ] || exit 2
            bash -n "$record/plebian-os-select-closure" || exit 2
            ;;
        *) exit 2 ;;
    esac
    manage_selector=1
fi
manage_updater=0
updater_before_selection=""
if [ -f "$record/updater.existed" ] && [ ! -L "$record/updater.existed" ]; then
    updater_before_selection="$(cat "$record/updater.existed")"
    case "$updater_before_selection" in
        0) ;;
        1)
            [ -f "$record/plebian-os-update" ] \
                && [ ! -L "$record/plebian-os-update" ] || exit 2
            bash -n "$record/plebian-os-update" || exit 2
            ;;
        *) exit 2 ;;
    esac
    manage_updater=1
fi
[ -f "$env_path" ] && [ ! -L "$env_path" ] || exit 2
[ -f "$record/session.env" ] && [ ! -L "$record/session.env" ] || exit 2
if [ -e "$selector_path" ] || [ -L "$selector_path" ]; then
    [ -f "$selector_path" ] && [ ! -L "$selector_path" ] || exit 2
    if [ "$EUID" = 0 ]; then
        [ "$(stat -c '%u:%g' -- "$selector_path")" = 0:0 ] || exit 2
        selector_mode="$(stat -c '%a' -- "$selector_path")"
        (( (8#$selector_mode & 8#22) == 0 )) || exit 2
    fi
fi
if [ -e "$updater_path" ] || [ -L "$updater_path" ]; then
    [ -f "$updater_path" ] && [ ! -L "$updater_path" ] || exit 2
    if [ "$EUID" = 0 ]; then
        [ "$(stat -c '%u:%g' -- "$updater_path")" = 0:0 ] || exit 2
        updater_mode="$(stat -c '%a' -- "$updater_path")"
        (( (8#$updater_mode & 8#22) == 0 )) || exit 2
    fi
fi
env_new="$(mktemp "$(dirname -- "$env_path")/.session.env.plebian-os-restore.XXXXXX")"
env_current="$(mktemp "$(dirname -- "$env_path")/.session.env.plebian-os-current.XXXXXX")"
selector_new="" selector_current="" selector_current_existed=0
updater_new="" updater_current="" updater_current_existed=0
env_moved=0 selector_moved=0 updater_moved=0 restored_marked=0
rm -f -- "$env_new" "$env_current"
cp -a -- "$record/session.env" "$env_new"
cp -a -- "$env_path" "$env_current"
chmod 0644 -- "$env_new"
if [ "$manage_selector" = 1 ]; then
    if [ -e "$selector_path" ]; then
        selector_current_existed=1
        selector_current="$(mktemp "$(dirname -- "$selector_path")/.plebian-os-selector-current.XXXXXX")"
        rm -f -- "$selector_current"
        cp -a -- "$selector_path" "$selector_current"
    fi
    if [ "$selector_before_selection" = 1 ]; then
        selector_new="$(mktemp "$(dirname -- "$selector_path")/.plebian-os-selector-restore.XXXXXX")"
        rm -f -- "$selector_new"
        cp -a -- "$record/plebian-os-select-closure" "$selector_new"
    fi
fi
if [ "$manage_updater" = 1 ]; then
    if [ -e "$updater_path" ]; then
        updater_current_existed=1
        updater_current="$(mktemp "$(dirname -- "$updater_path")/.plebian-os-updater-current.XXXXXX")"
        rm -f -- "$updater_current"
        cp -a -- "$updater_path" "$updater_current"
    fi
    if [ "$updater_before_selection" = 1 ]; then
        updater_new="$(mktemp "$(dirname -- "$updater_path")/.plebian-os-updater-restore.XXXXXX")"
        rm -f -- "$updater_new"
        cp -a -- "$record/plebian-os-update" "$updater_new"
    fi
fi
restore_copy() {
    local src="$1" dst="$2" tmp
    tmp="$(mktemp "$(dirname -- "$dst")/.plebian-os-rollback-undo.XXXXXX")" || return 1
    rm -f -- "$tmp" || return 1
    cp -a -- "$src" "$tmp" && mv -fT -- "$tmp" "$dst"
}

cleanup() {
    rc=$?
    trap - EXIT
    if [ "$rc" -ne 0 ]; then
        set +e
        undo_ok=1
        if [ "$env_moved" = 1 ]; then
            restore_copy "$env_current" "$env_path" || undo_ok=0
        fi
        if [ "$selector_moved" = 1 ]; then
            if [ "$selector_current_existed" = 1 ]; then
                restore_copy "$selector_current" "$selector_path" || undo_ok=0
            else
                rm -f -- "$selector_path" || undo_ok=0
            fi
        fi
        if [ "$updater_moved" = 1 ]; then
            if [ "$updater_current_existed" = 1 ]; then
                restore_copy "$updater_current" "$updater_path" || undo_ok=0
            else
                rm -f -- "$updater_path" || undo_ok=0
            fi
        fi
        if [ "$restored_marked" = 1 ]; then
            rm -f -- "$record/restored" || undo_ok=0
        fi
        [ "$undo_ok" = 1 ] || rc=10
    fi
    [ -z "$env_new" ] || rm -f -- "$env_new"
    [ -z "$env_current" ] || rm -f -- "$env_current"
    [ -z "$selector_new" ] || rm -f -- "$selector_new"
    [ -z "$selector_current" ] || rm -f -- "$selector_current"
    [ -z "$updater_new" ] || rm -f -- "$updater_new"
    [ -z "$updater_current" ] || rm -f -- "$updater_current"
    exit "$rc"
}
trap cleanup EXIT
if [ "$manage_selector" = 1 ]; then
    if [ "$selector_before_selection" = 1 ]; then
        mv -fT -- "$selector_new" "$selector_path"
        selector_new=""
    else
        rm -f -- "$selector_path"
    fi
    selector_moved=1
fi
[ "$fail_after" != rollback-selector ] || exit 9
if [ "$manage_updater" = 1 ]; then
    if [ "$updater_before_selection" = 1 ]; then
        mv -fT -- "$updater_new" "$updater_path"
        updater_new=""
    else
        rm -f -- "$updater_path"
    fi
    updater_moved=1
fi
[ "$fail_after" != rollback-updater ] || exit 9
mv -fT -- "$env_new" "$env_path"
env_new=""
env_moved=1
[ "$fail_after" != rollback-session ] || exit 9
: >"$record/restored"
restored_marked=1
printf '%s\n' "$record"
ROOT_ROLLBACK
    ) || rc=$?
    case "$rc" in
        0) ;;
        6) die "recovery release metadata is missing, invalid, or ambiguous; no files were restored" ;;
        4) die "no closure to roll back to under $RECOVERY_BASE — this tool has not replaced a closure on this machine" ;;
        5)
            prev="$(cat "$STAGE/record")"
            die "this machine has left the Debian install snapshot; release $prev predates live security sources and its updater would refuse live Debian indexes. Select a release >= 0.2.2 instead" ;;
        11) die_unstarted_selection ;;
        12) die_unordered_recovery_records ;;
        *) die "could not restore the previous closure (status $rc); the selected session and installed tools were retained" ;;
    esac
    record="$(cat "$STAGE/record")"
    log "previous closure restored into $SESSION_ENV from $record"
    log "the installed selector and updater were restored to their pre-selection states"
    log "run 'plebian-os-update --restart' to put the machine back on it"
    log "Do not run plebian-os-provision or any other privileged provisioner in between."
}

rollback_split_closure() {
    local rc=0 session_pre closure_pre session_post closure_post record
    local selector_pre=absent updater_pre=absent selector_post=absent updater_post=absent
    session_pre="$(installed_tool_fingerprint "$SESSION_ENV")"
    closure_pre="$(installed_tool_fingerprint "$CLOSURE_ENV")"
    if [ -n "$SELECTOR_DST" ]; then
        selector_pre="$(installed_tool_fingerprint "$SELECTOR_DST")"
        updater_pre="$(installed_tool_fingerprint "$UPDATER_DST")"
    fi
    closure_elevate bash -s -- \
        "$SESSION_ENV" "$CLOSURE_ENV" "$SELECTOR_DST" "$UPDATER_DST" \
        "$RECOVERY_BASE" "$SELECTOR_MODE" \
        "${PLEBIAN_OS_SELECT_TEST_FAIL_AFTER:-}" \
        "${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:-}" \
        "${REQUIRE_OWN_RECORD:-0}" \
        >"$STAGE/record" < <(declare -f record_release_value refuse_unrelated_recovery_record recovery_record_seconds newest_recovery_record; cat <<'ROOT_SPLIT_ROLLBACK'
set -euo pipefail
umask 077
session_path="$1"; closure_path="$2"; selector_path="$3"; updater_path="$4"
base="$5"; mode="$6"; fail_after="$7"
trusted_tag="${8:-}"; require_own="${9:-0}"
[ -d "$base" ] && [ ! -L "$base" ] || exit 4
candidates=()
every=()
for candidate in "$base"/closure-rollback.*; do
    [ -d "$candidate" ] && [ ! -L "$candidate" ] || continue
    [ -f "$candidate/session.existed" ] && [ -f "$candidate/closure.existed" ] || continue
    every+=("$candidate")
    [ ! -e "$candidate/restored" ] || continue
    candidates+=("$candidate")
done
# A hop driver that died after this rollback ran, before it cleared its own
# marker, asks again with the same trusted tag. Look at the newest record of
# all, spent or not: records are never pruned, so an earlier completed hop
# leaves an older unspent one that must not be mistaken for this hop's, and
# must not be walked back to. When the newest record is spent, is this tag's
# own, and the installed session and closure are the bytes it saved, there is
# nothing left to undo: say so (exit 15). When it is spent and is this tag's
# own but the installed closure differs, refuse (exit 16) rather than walk back
# to an older record. Anything else continues exactly as before.
if [ "$require_own" = 1 ] && [[ "$trusted_tag" =~ ^[0-9a-f]{40}$ ]] \
        && [ "${#every[@]}" -gt 0 ]; then
    newest_status=0
    newest="$(newest_recovery_record "${every[@]}")" || newest_status=$?
    # Two newest records the order of which cannot be told: refuse, and never
    # guess which one this hop wrote.
    [ "$newest_status" = 0 ] || exit "$newest_status"
    if [ -f "$newest/restored" ] && [ ! -L "$newest/restored" ] \
            && refuse_unrelated_recovery_record "$newest" 1 "$trusted_tag"; then
        installed_as_saved=1
        for pair in "session:$session_path:session.env" "closure:$closure_path:closure.env"; do
            key="${pair%%:*}"; rest="${pair#*:}"; path="${rest%%:*}"; name="${rest#*:}"
            case "$(cat "$newest/$key.existed" 2>/dev/null || true)" in
                0) if [ -e "$path" ] || [ -L "$path" ]; then installed_as_saved=0; fi ;;
                1) if [ ! -f "$path" ] || [ -L "$path" ] \
                        || [ ! -f "$newest/$name" ] || [ -L "$newest/$name" ] \
                        || ! cmp -s -- "$newest/$name" "$path"; then installed_as_saved=0; fi ;;
                *) installed_as_saved=0 ;;
            esac
        done
        [ "$installed_as_saved" != 1 ] || exit 15
        # This hop's own record is spent but the installed closure is not what
        # it saved: never fall back to an older record, same tag or not.
        exit 16
    fi
fi
[ "${#candidates[@]}" -gt 0 ] || exit 4
record_status=0
record="$(newest_recovery_record "${candidates[@]}")" || record_status=$?
[ "$record_status" = 0 ] || exit "$record_status"
refuse_unrelated_recovery_record "$record" "$require_own" "$trusted_tag"

# Apply the same live-APT downgrade floor as legacy rollback, reading the
# saved split pair in configuration order. Never source recovery records.
# plebian-os-debian-backports.sources is not evidence of the migration.
if [ "$mode" = image ]; then
    apt_root="${session_path%/etc/pleb/session.env}/etc/apt"
    migrated=0
    if [ ! -e "$apt_root/sources.list.d/plebian-os-snapshot.sources" ]; then
        for evidence in "$apt_root/sources.list.plebian-os-installer-snapshot" \
            "$apt_root/sources.list.d/plebian-os-debian.sources"; do
            if [ -e "$evidence" ]; then migrated=1; fi
        done
    fi
    record_version="$(record_release_value PLEBIAN_OS_VERSION)" || exit 6
    record_mode="$(record_release_value PLEBIAN_OS_RELEASE_MODE)" || exit 6
    if [ "$migrated" = 1 ] \
        && [ "$record_mode" = 1 ] \
        && [[ "$record_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        && [ "$record_version" != 0.2.2 ] \
        && [ "$(printf '%s\n%s\n' "$record_version" 0.2.2 | sort -V | head -n 1)" = "$record_version" ]; then
        printf '%s\n' "$record_version"
        exit 5
    fi
fi
names=(session.env closure.env)
paths=("$session_path" "$closure_path")
keys=(session closure)
boundaries=(rollback-session rollback-closure)
if [ "$mode" = image ]; then
    names+=(plebian-os-select-closure plebian-os-update)
    paths+=("$selector_path" "$updater_path")
    keys+=(selector updater)
    boundaries+=(rollback-selector rollback-updater)
fi
current_dir="$(mktemp -d "$base/.closure-rollback-current.XXXXXX")"
current_existed=() moved=()
restored_marked=0
restore_copy() {
    local src="$1" dst="$2" tmp
    tmp="$(mktemp "$(dirname -- "$dst")/.plebian-os-restore.XXXXXX")" || return 1
    rm -f -- "$tmp" || return 1
    cp -a -- "$src" "$tmp" && mv -fT -- "$tmp" "$dst"
}
cleanup() {
    rc=$?
    trap - EXIT
    if [ "$rc" -ne 0 ]; then
        set +e
        rollback_ok=1
        for ((i=${#paths[@]}-1; i>=0; i--)); do
            [ "${moved[$i]:-0}" = 1 ] || continue
            if [ "${current_existed[$i]}" = 1 ]; then
                restore_copy "$current_dir/${names[$i]}" "${paths[$i]}" || rollback_ok=0
            else
                rm -f -- "${paths[$i]}" || rollback_ok=0
            fi
        done
        if [ "$restored_marked" = 1 ]; then
            rm -f -- "$record/restored" || rollback_ok=0
        fi
        if [ "$rollback_ok" != 1 ]; then
            printf 'rollback compensation incomplete; current files retained at %s\n' "$current_dir" >&2
            exit 10
        fi
    fi
    rm -rf -- "$current_dir"
    exit "$rc"
}
trap cleanup EXIT
for i in "${!paths[@]}"; do
    path="${paths[$i]}"; key="${keys[$i]}"
    case "$(cat "$record/$key.existed" 2>/dev/null || true)" in
        0) ;;
        1) [ -f "$record/${names[$i]}" ] && [ ! -L "$record/${names[$i]}" ] || exit 2 ;;
        *) exit 2 ;;
    esac
    if [ -e "$path" ] || [ -L "$path" ]; then
        [ -f "$path" ] && [ ! -L "$path" ] || exit 2
        current_existed[$i]=1
        cp -a -- "$path" "$current_dir/${names[$i]}"
    else
        current_existed[$i]=0
    fi
    moved[$i]=0
done
sync -f "$current_dir"
[ "$fail_after" != rollback-stage ] || exit 9
order=(1 0)
if [ "$mode" = image ]; then order+=(3 2); fi
for i in "${order[@]}"; do
    key="${keys[$i]}"; path="${paths[$i]}"
    if [ "$(cat "$record/$key.existed")" = 1 ]; then
        restore_copy "$record/${names[$i]}" "$path"
    else
        rm -f -- "$path"
    fi
    moved[$i]=1
    [ "$fail_after" != "${boundaries[$i]}" ] || exit 9
done
restored_marked=1
printf '%s\n' "restored=$(date -u +%Y-%m-%dT%H:%M:%SZ)" >"$record/restored"
sync -f "$record/restored"
sync -f "$record"
printf '%s\n' "$record"
ROOT_SPLIT_ROLLBACK
    ) || rc=$?
    if [ "$rc" = 15 ]; then
        log "this selection was already rolled back and the previous closure is installed; nothing to restore"
        return 0
    fi
    if [ "$rc" -ne 0 ]; then
        session_post="$(installed_tool_fingerprint "$SESSION_ENV")"
        closure_post="$(installed_tool_fingerprint "$CLOSURE_ENV")"
        if [ -n "$SELECTOR_DST" ]; then
            selector_post="$(installed_tool_fingerprint "$SELECTOR_DST")"
            updater_post="$(installed_tool_fingerprint "$UPDATER_DST")"
        fi
        if [ "$session_post" = "$session_pre" ] && [ "$closure_post" = "$closure_pre" ] \
                && [ "$selector_post" = "$selector_pre" ] \
                && [ "$updater_post" = "$updater_pre" ]; then
            case "$rc" in
                6) die "recovery release metadata is missing, invalid, or ambiguous; no files were restored" ;;
                4) die "no split closure to roll back to" ;;
                16) die "refusing rollback: this hop's recovery record is already restored and the installed session or closure has changed since, so nothing was restored. If the installed closure is the one you want, remove Pleb's hop marker (release-hop/active, phase and baseline under the Pleb state directory, normally ~/.local/gpu_terminal/pleb/state); to change releases afterwards use 'pleb update --to <version>'." ;;
                9) die "injected split rollback failure; the selected session, closure, and tools were retained" ;;
                11) die_unstarted_selection ;;
                12) die_unordered_recovery_records ;;
                *) die "split closure rollback failed with status $rc; the selected bytes were retained" ;;
            esac
        fi
        die "split closure rollback failed with status $rc AND recovery was incomplete; inspect $RECOVERY_BASE"
    fi
    record="$(cat "$STAGE/record")"
    log "previous split closure restored from $record"
    if [ "$SELECTOR_MODE" = image ]; then
        log "the installed selector and updater were restored to their pre-selection states"
    fi
}

stage_standalone_pleb_bootstrap() {
    local dir target path entry
    [ "$SELECTOR_MODE" = standalone ] && [ -n "${PLEB_UPDATE_LOCK_FD:-}" ] \
        || return 0
    dir="${PLEBIAN_OS_PLEB_DIR:-${BEFORE[PLEB_DIR]:-}}"
    target="${COMPONENT_TARGET[PLEB_REF]:-}"
    [ -n "$target" ] && [ "$target" = "${CLOSURE[PLEB_REF]:-}" ] \
        || closure_reject "standalone bootstrap requires the validated Pleb target"
    [ "$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null)" != "$target" ] \
        || return 0
    # The 0.2.1 caller starts its child from this checkout but treats a
    # borrowed lock as proof an OS updater already moved it. Stage only the
    # selected Pleb's existing self-update helpers, before any closure write.
    # Fixed paths and regular Git blob modes avoid extracting arbitrary trees.
    mkdir -p -- "$STAGE/pleb-bootstrap/lib"
    for path in lib/common.sh lib/storage.sh lib/update.sh lib/preserve.sh lib/closure.sh; do
        entry="$(git -C "$dir" ls-tree "$target" -- "$path")"
        case "$entry" in
            "100644 blob "*$'\t'"$path"|"100755 blob "*$'\t'"$path") ;;
            *) closure_reject "selected Pleb bootstrap helper is not a regular blob: $path" ;;
        esac
        git -C "$dir" show "$target:$path" >"$STAGE/pleb-bootstrap/$path" \
            || closure_reject "could not stage selected Pleb helper $path"
        bash -n "$STAGE/pleb-bootstrap/$path" \
            || closure_reject "selected Pleb helper does not parse: $path"
    done
    STANDALONE_PLEB_BOOTSTRAP="$STAGE/pleb-bootstrap"
}

bootstrap_standalone_pleb() {
    local dir target
    [ -n "$STANDALONE_PLEB_BOOTSTRAP" ] || return 0
    dir="${PLEBIAN_OS_PLEB_DIR:-${BEFORE[PLEB_DIR]:-}}"
    target="${COMPONENT_TARGET[PLEB_REF]}"
    log "bootstrapping standalone Pleb ${target:0:12} under the invoking updater's lock"
    env "PLEB_ROOT=$dir" "PLEB_DIR=$dir" \
        "PLEB_REPO=${CLOSURE[PLEB_REPO]}" "PLEB_REF=$target" "PLEB_BRANCH=" \
        "PLEB_ENV_USER=$SESSION_ENV" "PLEB_CLOSURE_USER=$CLOSURE_ENV" \
        "PLEB_RELEASE_HOP_APPLY=1" \
        bash -s -- "$STANDALONE_PLEB_BOOTSTRAP" "$dir" "$target" <<'PLEB_BOOTSTRAP'
set -euo pipefail
source "$1/lib/common.sh"
source "$1/lib/update.sh"
_acquire_update_lock
trap _update_cleanup EXIT
_prepare_pleb_self_update
[ "$_PLEB_SELF_UPDATE_OK" = 1 ] || die "selected Pleb self-update is disabled or unavailable"
_update_pleb_self --local-ref
[ "$(git -C "$2" rev-parse --verify HEAD)" = "$3" ] \
    || die "standalone Pleb did not reach the selected commit"
PLEB_BOOTSTRAP
}

preflight_image_source_checkouts() {
    [ "$SELECTOR_MODE" = image ] && [ -n "${PLEB_UPDATE_LOCK_FD:-}" ] || return 0
    # Refuse before advancing the closure. The 0.2.1 caller cannot reconcile
    # with its restored old updater under an inherited lock after an apply
    # preflight failure, and leaves an incomplete transition marker behind.
    # Reuse the target updater's existing guard without entering a transaction.
    env -u PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY \
        "PLEB_DIR=${PLEBIAN_OS_PLEB_DIR:-${BEFORE[PLEB_DIR]:-}}" \
        "KILIX_DIR=${PLEBIAN_OS_KILIX_DIR:-${BEFORE[KILIX_DIR]:-}}" \
        "KILIX95_DIR=${PLEBIAN_OS_KILIX95_DIR:-${BEFORE[KILIX95_DIR]:-}}" \
        "PLEBIAN_OS_DIR=${BEFORE[PLEBIAN_OS_DIR]:-}" \
        "PLEBIAN_OS_SELF_UPDATE=${BEFORE[PLEBIAN_OS_SELF_UPDATE]:-1}" \
        "$STAGE/plebian-os-update" --check-source-checkouts
}

select_closure() {
    read_installed_configuration
    if [ -z "$SOURCE_DIR" ]; then
        SOURCE_DIR="${BEFORE[PLEBIAN_OS_DIR]:-}"
        [ -n "$SOURCE_DIR" ] \
            || die "this machine records no PLEBIAN_OS_DIR — pass --source DIR"
    fi
    resolve_closure_source
    parse_release_manifest "$STAGE/manifest.env"
    parse_release_requirements "$STAGE/requirements"
    validate_release_architecture
    validate_release_closure
    refuse_unadmitted_release_architecture
    build_selected_closure
    prepare_component_ancestry_checks
    stage_target_tools
    stage_standalone_pleb_bootstrap
    preflight_image_source_checkouts
    log "release $TARGET closure validated from ${SOURCE_DIR}: releases/$RELEASE_MANIFEST_STEM.env @ $OS_COMMIT"
    announce_closure_move
    if split_layout_active; then
        scan_for_ambiguous_split_release_keys "$SESSION_ENV"
        render_split_session_env "$SESSION_ENV" "$STAGE/session.env.new"
        write_closure_record
        select_test_fail_after render
        verify_split_candidate
        select_test_fail_after verify
        if [ "$DRY_RUN" = 1 ]; then
            log "--dry-run: the $TARGET split closure is complete and selectable; nothing was written"
            return 0
        fi
        apply_split_closure
        if ! bootstrap_standalone_pleb; then
            warn "standalone Pleb bootstrap failed; restoring the previous closure"
            rollback_split_closure
            die "standalone Pleb bootstrap failed; the previous closure is restored"
        fi
        if [ -n "$DEVELOPMENT_COMMIT" ]; then
            log "development $TARGET closure selected in $CLOSURE_ENV at $OS_COMMIT; operator choices remain in $SESSION_ENV; no release acceptance claimed."
        else
            log "release $TARGET closure selected in $CLOSURE_ENV; operator choices remain in $SESSION_ENV."
        fi
    else
        scan_for_unmanaged_release_keys "$SESSION_ENV"
        render_candidate_session_env "$SESSION_ENV" "$STAGE/session.env.new"
        select_test_fail_after render
        verify_candidate_closure "$STAGE/session.env.new"
        select_test_fail_after verify
        if [ "$DRY_RUN" = 1 ]; then
            log "--dry-run: the $TARGET closure is complete and selectable; nothing was written"
            return 0
        fi
        write_closure_record
        apply_selected_closure
        if [ -n "$DEVELOPMENT_COMMIT" ]; then
            log "development $TARGET closure selected in $SESSION_ENV at $OS_COMMIT; no release acceptance claimed."
        else
            log "release $TARGET closure selected in $SESSION_ENV."
        fi
    fi
    if [ "$SELECTOR_MODE" = image ]; then
        log "Next, and only next, run:"
        if [ -n "$DEVELOPMENT_COMMIT" ]; then
            log "    plebian-os-update --revalidate-current --restart"
        else
            log "    plebian-os-update --restart"
        fi
        log "Do not run plebian-os-provision or any other privileged provisioner between this selection and the updater."
    else
        log "Standalone closure selection complete; the invoking Pleb updater now applies the selected component refs."
    fi
    log "To put the previous closure back, invoke this selector with --rollback."
}

# ── a rollback restores only what its own selection replaced ───────────────
# --rollback restores the newest record nobody has restored yet. The published
# client records `selecting` before it execs this selector, and on the next
# run it always asks for --rollback. Two different requests look alike if the
# only clue is "there is an older record":
#
#   * a completed selection is being undone on purpose (no marker, because
#     success already removed it; the trusted tag is the tag that wrote the
#     newest record);
#   * the new hop died before selection-pending existed (no marker either;
#     the trusted tag is the new hop, and the newest record belongs to an
#     earlier one). Restoring that record moves the machine back a release.
#   * a same-tag reselect died in that same window. Its trusted tag DID write
#     the newest record, because the previous selection of this tag completed.
#     Restoring that record undoes a selection that this attempt never replaced.
#
# A selection writes selection-attempt (tag, target, and the release already
# installed) before it blocks, and still publishes selection-pending, with the
# fingerprints of every file it may replace, before it does anything slow.
# The attempt is removed as soon as that pending marker is published, because
# pending supersedes it. The same tag with those fingerprints unchanged
# restores nothing. A pending marker that does not prove that is spent: the
# selection got far enough to write its own record, and the ordinary rollback
# restores that record. No pending marker, but a selection-attempt for this
# trusted tag whose target is both the release recorded before the attempt
# and the release still installed, is an interrupted reselect: restore
# nothing. A completed cross-version selection does not match that, even if
# the attempt file is still there. No marker plus a trusted tag that did not
# write the newest record is an unstarted selection: refuse, and do not mark,
# delete, or overwrite the older record. No trusted tag is a manual rollback
# of the newest record.
die_unstarted_selection() {
    die "refusing rollback: no selection for this trusted tag replaced the closure, so the newest older recovery record was left unchanged and the installed closure was not modified. An unstarted or unprovable selection has nothing to undo; clear only the pre-selection marker and keep the installed closure. Do not delete recovery records."
}

# Exit 11 before any rollback write when this trusted tag did not write the
# newest unrestored record. A manual rollback has no trusted tag. A spent
# marker passes require_own=0 and keeps the ordinary restore.
refuse_unrelated_recovery_record() {
    local record="$1" require_own="$2" trusted_tag="$3" record_tag=""
    [ "$require_own" = 1 ] || return 0
    [[ "$trusted_tag" =~ ^[0-9a-f]{40}$ ]] || return 0
    if [ -f "$record/meta" ] && [ ! -L "$record/meta" ]; then
        record_tag="$(sed -n 's/^selection_tag=\([0-9a-f]\{40\}\)$/\1/p' -- "$record/meta")"
    fi
    [ "$record_tag" = "$trusted_tag" ] || return 11
}
pending_selection_path() {
    selector_state_home
    printf '%s\n' "$PLEB_STATE_HOME/selection-pending"
}

pending_selection_facts() {
    printf 'format=1\n'
    printf 'tag=%s\n' "${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:--}"
    printf 'session=%s\n' "$(installed_tool_fingerprint "$SESSION_ENV")"
    printf 'closure=%s\n' "$(installed_tool_fingerprint "$CLOSURE_ENV")"
    if [ -n "$SELECTOR_DST" ]; then
        printf 'selector=%s\n' "$(installed_tool_fingerprint "$SELECTOR_DST")"
        printf 'updater=%s\n' "$(installed_tool_fingerprint "$UPDATER_DST")"
    fi
}

arm_selection_signal_traps() {
    trap 'SELECT_SIGNALLED=1; exit 130' INT
    trap 'SELECT_SIGNALLED=1; exit 143' TERM
    trap 'SELECT_SIGNALLED=1; exit 129' HUP
}

begin_pending_selection() {
    local path tmp
    path="$(pending_selection_path)"
    mkdir -p -- "$(dirname -- "$path")"
    tmp="$(mktemp "$(dirname -- "$path")/.selection-pending.XXXXXX")" \
        || die "could not record that a selection has begun"
    pending_selection_facts >"$tmp"
    mv -fT -- "$tmp" "$path"
    PENDING_SELECTION="$path"
    # Pending supersedes the attempt. A signal while selection-pending is
    # removed, after the closure has already been replaced, must not still
    # find an attempt and treat that finished selection as a reselect.
    end_selection_attempt
    arm_selection_signal_traps
}

selection_attempt_path() {
    selector_state_home
    printf '%s\n' "$PLEB_STATE_HOME/selection-attempt"
}

begin_selection_attempt() {
    local path tmp tag installed
    path="$(selection_attempt_path)"
    mkdir -p -- "$(dirname -- "$path")"
    tag="${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:--}"
    [[ "$tag" =~ ^[0-9a-f]{40}$ ]] || tag="-"
    installed="$(installed_release_version || true)"
    [[ "$installed" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || installed="-"
    tmp="$(mktemp "$(dirname -- "$path")/.selection-attempt.XXXXXX")" \
        || die "could not record that a selection was attempted"
    {
        printf 'format=1\n'
        printf 'tag=%s\n' "$tag"
        printf 'target=%s\n' "$TARGET"
        printf 'installed=%s\n' "$installed"
    } >"$tmp"
    mv -fT -- "$tmp" "$path"
    SELECTION_ATTEMPT="$path"
}

end_selection_attempt() {
    [ -z "$SELECTION_ATTEMPT" ] || rm -f -- "$SELECTION_ATTEMPT"
    SELECTION_ATTEMPT=""
}

clear_selection_attempt() {
    local path
    path="$(selection_attempt_path)"
    rm -f -- "$path"
    SELECTION_ATTEMPT=""
}

# The installed release, read as text. closure.env is a plain KEY=value file.
# An older session.env keeps the provisioner's guarded assignment. Neither
# file is sourced.
installed_release_version() {
    local file line value
    for file in "$CLOSURE_ENV" "$SESSION_ENV"; do
        [ -f "$file" ] && [ ! -L "$file" ] || continue
        line="$(sed -n \
            -e 's/^PLEBIAN_OS_VERSION=//p' \
            -e 's/^if \[ -z "\${PLEBIAN_OS_VERSION+x}" \]; then PLEBIAN_OS_VERSION=//p' \
            -- "$file" | head -n 1)"
        value="${line%%; fi}"
        value="${value#\'}"
        value="${value%\'}"
        value="${value#\"}"
        value="${value%\"}"
        [[ "$value" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || continue
        printf '%s\n' "$value"
        return 0
    done
    return 1
}

# Exit 0 when this trusted tag's selection died before selection-pending, the
# release installed before the attempt was already the target, and that
# release is still installed. A finished cross-version selection fails the
# before-attempt check. Any other attempt is stale: remove it and let the
# caller decide from the recovery record.
acknowledge_interrupted_reselect() {
    local path tag target trusted installed recorded
    path="$(selection_attempt_path)"
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
    tag="$(sed -n 's/^tag=\([0-9a-f]\{40\}\|-\)$/\1/p' -- "$path" | head -n 1)"
    target="$(sed -n 's/^target=\([0-9][0-9.]*\)$/\1/p' -- "$path" | head -n 1)"
    recorded="$(sed -n 's/^installed=\([0-9][0-9.]*\|-\)$/\1/p' -- "$path" | head -n 1)"
    trusted="${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:-}"
    if [[ "$trusted" =~ ^[0-9a-f]{40}$ ]] && [ "$tag" = "$trusted" ]; then
        installed="$(installed_release_version || true)"
        if [ -n "$installed" ] && [ "$installed" = "$target" ]; then
            if [ "$recorded" = "$target" ]; then
                rm -f -- "$path"
                SELECTION_ATTEMPT=""
                log "interrupted reselect of $target; the installed closure is unchanged and nothing was restored"
                settle_interrupted_hop_marker selecting "nothing was replaced"
                exit 0
            fi
        fi
    fi
    rm -f -- "$path"
    SELECTION_ATTEMPT=""
    return 1
}

end_pending_selection() {
    [ -z "$PENDING_SELECTION" ] || rm -f -- "$PENDING_SELECTION"
    PENDING_SELECTION=""
}

# 0: same tag, files unchanged. The caller exits 0 and restores nothing.
# 1: no marker. The caller may restore only a record this trusted tag wrote.
# 2: a marker was present but does not prove the files are unchanged. The
#    ordinary rollback restores the newest record.
rollback_selection_disposition() {
    local path recorded
    path="$(pending_selection_path)"
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
    recorded="$(cat -- "$path")"
    rm -f -- "$path"
    if [ "$recorded" = "$(pending_selection_facts)" ]; then
        return 0
    fi
    return 2
}

# ── an interrupted update must be recovered before a new selection ─────────
# Selecting a closure while an update is waiting for recovery leaves the
# machine pinned to a release that is not installed. The four functions below
# are copied verbatim from plebian-os-update (tests/test_interrupted_update.py
# keeps them identical); the state directory is derived the same way, by
# sourcing session.env and closure.env over the caller's environment.
process_start_ticks() {
    local stat
    stat="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
    stat="${stat##*) }"
    # Field 22 overall is the 20th after the parenthesised command name.
    awk '{print $20}' <<<"$stat"
}

stack_transaction_owner_alive() {
    local dir="$1" pid start boot now
    [ -f "$dir/owner" ] || return 1
    pid="$(sed -n 's/^pid=\([0-9]\+\)$/\1/p' "$dir/owner")"
    start="$(sed -n 's/^start=\([0-9]\+\)$/\1/p' "$dir/owner")"
    boot="$(sed -n 's/^boot=\(.*\)$/\1/p' "$dir/owner")"
    [ -n "$pid" ] && [ -n "$start" ] || return 1
    [ "$boot" = "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" ] || return 1
    now="$(process_start_ticks "$pid")" || return 1
    [ "$now" = "$start" ]
}

is_legacy_stack_leftover() {
    local marker
    [ ! -e "$1/owner" ] || return 1
    for marker in active committed committed.prepared root-transaction native-finish-pending; do
        [ ! -e "$1/$marker" ] || return 1
    done
    return 0
}

interrupted_stack_transactions() {
    local dir
    for dir in "$PLEB_STATE_HOME"/stack-rollback.*; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        [ "$(stat -c '%u' -- "$dir" 2>/dev/null)" = "$EUID" ] || continue
        [ "$dir" != "${_STACK_TXN_DIR:-}" ] || continue
        [ ! -e "$dir/failure-reason" ] || continue    # reported; has its own procedure
        [ ! -e "$dir/native-finish-pending" ] || continue   # committed; native cleanup only
        is_legacy_stack_leftover "$dir" && continue        # an earlier updater's; never blocks
        stack_transaction_owner_alive "$dir" && continue
        printf '%s\n' "$dir"
    done
}

selector_state_home() {
    # Exactly the updater's derivation: its environment, then session.env and
    # closure.env sourced over it (their self-guarding assignments keep a
    # caller's value), then the same defaults.
    PLEB_STATE_HOME="$(
        set +eu
        # shellcheck source=/dev/null
        if [ -f "$SESSION_ENV" ]; then . "$SESSION_ENV"; fi
        # shellcheck source=/dev/null
        if [ -f "$CLOSURE_ENV" ]; then . "$CLOSURE_ENV"; fi
        GPU_TERMINAL_HOME="${GPU_TERMINAL_HOME:-$HOME/.local/gpu_terminal}"
        PLEB_STORAGE_HOME="${PLEB_STORAGE_HOME:-$GPU_TERMINAL_HOME/pleb}"
        printf '%s' "${PLEB_STATE_HOME:-$PLEB_STORAGE_HOME/state}"
    )"
    [ -n "$PLEB_STATE_HOME" ] || die "could not determine Pleb's state directory"
}

refuse_selection_during_interrupted_update() {
    local found
    selector_state_home
    found="$(interrupted_stack_transactions)"
    [ -n "$found" ] || return 0
    warn "a previous plebian-os-update stopped before it finished, and its recovery is pending:"
    while IFS= read -r dir; do warn "  $dir"; done <<<"$found"
    [ "$DRY_RUN" = 1 ] && { warn "a real selection would be refused until that is recovered"; return 0; }
    die "run 'plebian-os-update --recover-interrupted' first; selecting now would pin a release that is not installed"
}

# ── a rollback waits for a running update to finish its own ─────────────────
# An update that is still running owns a stack transaction. When it is
# interrupted it finishes its shielded package step, which can take minutes,
# and then rolls back from its own snapshot, taken after the selection. That
# snapshot holds the selected session.env, selector and updater, so its
# rollback puts them back. A selector rollback that ran before it would restore
# the previous closure, stamp the recovery record restored, and then be
# overwritten, leaving a pinned-new session with no recovery record to repair
# it. A caller whose own traps do not defer a signal until the update returns
# (a hangup under a Pleb that traps only INT and TERM) reaches this rollback
# while that update is still running. So the restore waits for the update to
# end, and always lands last.
process_is_self_or_ancestor() {
    local want="$1" pid="$$" stat
    while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
        [ "$pid" = "$want" ] && return 0
        stat="$(cat "/proc/$pid/stat" 2>/dev/null)" || return 1
        stat="${stat##*) }"
        pid="$(awk '{print $2}' <<<"$stat")"
    done
    return 1
}

running_stack_transactions() {
    local dir pid
    for dir in "$PLEB_STATE_HOME"/stack-rollback.*; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        [ "$(stat -c '%u' -- "$dir" 2>/dev/null)" = "$EUID" ] || continue
        stack_transaction_owner_alive "$dir" || continue
        pid="$(sed -n 's/^pid=\([0-9]\+\)$/\1/p' "$dir/owner")"
        # An updater that runs this selector cannot end before it returns.
        ! process_is_self_or_ancestor "$pid" || continue
        printf '%s\n' "$dir"
    done
}

wait_for_running_update() {
    local limit="${PLEBIAN_OS_SELECT_UPDATE_WAIT_SECONDS:-1800}" waited=0 found dir said=0
    [[ "$limit" =~ ^[0-9]+$ ]] || limit=1800
    selector_state_home
    while found="$(running_stack_transactions)"; [ -n "$found" ]; do
        if [ "$said" = 0 ]; then
            said=1
            warn "a plebian-os-update is still running and will restore its own snapshot when it ends:"
            while IFS= read -r dir; do warn "  $dir"; done <<<"$found"
            warn "waiting up to ${limit}s for it to finish before restoring the previous closure"
        fi
        if [ "$waited" -ge "$limit" ]; then
            warn "the update is still running after ${limit}s; the installed closure was not modified"
            warn "the recovery record is unchanged. When that update has finished, run 'pleb update --rollback' (a manual"
            warn "plebian-os-select-closure --rollback restores the newest record not yet restored, which can be an older hop)"
            exit 13
        fi
        sleep 1
        waited=$((waited + 1))
    done
    [ "$said" = 0 ] || log "the running update finished; restoring the previous closure"
}

# ── a finished rollback settles the hop marker Pleb left behind ─────────────
# A driver that dies after this rollback restored the closure (a dropped
# terminal is the usual cause) leaves Pleb's marker, release-hop/active with
# phase `selecting` or `selected`, in the user's state directory. The next
# `pleb update` would then try to recover a hop that is already undone, and a
# Pleb from before 0.2.3 cannot: its plain-update recovery runs the updater
# while holding the update lock the updater needs. Once the rollback has fully
# succeeded (or answered "already rolled back"), remove that marker when it is
# provably the one for this rollback:
#   - image mode, and a request bound to a trusted tag object (the hop driver);
#   - release-hop is a real directory and its files are regular files owned by
#     the invoking user, under the state directory derived for this run;
#   - active has the 4-line form of Pleb 0.2.2 or the 5-line form of later
#     ones, well formed, and its third line is exactly the trusted tag object;
#   - phase is `selecting` or `selected` (a `complete` hop is a finished one
#     that --rollback can still undo, and `rolling-back` belongs to a driver
#     that is in the middle of its own rollback);
#   - no retained failed rollback (a dead update's stack-rollback directory
#     whose note says rollback-complete: no) exists: that half-restored stack
#     still needs the reconcile the marker would trigger.
# Only active, phase and baseline go. Standalone machines keep theirs: Pleb's
# recovery also puts their checkouts back. This runs only after success: every
# failure, and the wait for a running update (status 13), exits earlier. It
# also runs where this selector finds that a selection replaced nothing (the
# pending marker still equals the installed files, or an interrupted same-tag
# reselect left the closure installed): the closure is certainly the one before
# the hop there, and the marker, then necessarily `selecting`, is the only thing
# a dropped driver left. The rollback path settles only a request bound to the
# hop's own record (REQUIRE_OWN_RECORD=1): an unbound one may have restored an
# older hop's record.
retained_failed_rollback_exists() {
    local dir
    for dir in "$PLEB_STATE_HOME"/stack-rollback.*; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        [ "$(stat -c '%u' -- "$dir" 2>/dev/null)" = "$EUID" ] || continue
        [ -f "$dir/failure-reason" ] && [ ! -L "$dir/failure-reason" ] || continue
        grep -qx -- 'rollback-complete: no' "$dir/failure-reason" 2>/dev/null || continue
        ! stack_transaction_owner_alive "$dir" || continue
        return 0
    done
    return 1
}

settle_interrupted_hop_marker() {
    local phases="${1:-selecting selected}" reason="${2:-the closure was already restored}"
    local tag="${PLEBIAN_OS_TRUSTED_TAG_OBJECT_SHA:-}" dir active phase lines value
    [ "$SELECTOR_MODE" = image ] || return 0
    [[ "$tag" =~ ^[0-9a-f]{40}$ ]] || return 0
    [ -n "${PLEB_STATE_HOME:-}" ] || return 0
    dir="$PLEB_STATE_HOME/release-hop"
    active="$dir/active"
    phase="$dir/phase"
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' -- "$dir" 2>/dev/null)" = "$EUID" ] || return 0
    for value in "$active" "$phase"; do
        [ -f "$value" ] && [ ! -L "$value" ] \
            && [ "$(stat -c '%u' -- "$value" 2>/dev/null)" = "$EUID" ] || return 0
    done
    lines="$(wc -l <"$active")"
    { [ "$lines" = 4 ] || [ "$lines" = 5 ]; } || return 0
    [[ "$(sed -n 1p -- "$active")" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 0
    [[ "$(sed -n 2p -- "$active")" =~ ^[0-9a-f]{40}$ ]] || return 0
    [ "$(sed -n 3p -- "$active")" = "$tag" ] || return 0
    [[ "$(sed -n 4p -- "$active")" =~ ^[0-9a-f]{64}$ ]] || return 0
    if [ "$lines" = 5 ]; then
        [[ "$(sed -n 5p -- "$active")" =~ ^v[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?(-rc[1-9][0-9]*)?$ ]] \
            || return 0
    fi
    case " $phases " in *" $(cat -- "$phase") "*) ;; *) return 0 ;; esac
    ! retained_failed_rollback_exists || return 0
    rm -f -- "$active" "$phase" "$dir/baseline"
    log "settled the interrupted release hop's marker in $dir; $reason"
}

usage() {
    sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --show) MODE=show ;;
        --rollback) MODE=rollback ;;
        --dry-run) DRY_RUN=1 ;;
        --offline) OFFLINE=1 ;;
        --source)
            [ "$#" -ge 2 ] || die "--source needs a directory"
            SOURCE_DIR="$2"; shift ;;
        --source=*) SOURCE_DIR="${1#--source=}" ;;
        --release-tag)
            [ "$#" -ge 2 ] || die "--release-tag needs a tag"
            [ -z "$RELEASE_TAG" ] || die "select one release tag at a time"
            RELEASE_TAG="$2"; shift ;;
        --development-commit)
            [ "$#" -ge 2 ] || die "--development-commit needs a full commit"
            [ -z "$DEVELOPMENT_COMMIT" ] || die "select one development commit at a time"
            [[ "$2" =~ ^[0-9a-f]{40}$ ]] \
                || die "--development-commit requires a lowercase 40-character commit"
            DEVELOPMENT_COMMIT="$2"; shift ;;
        [0-9]*.[0-9]*.[0-9]*)
            [ -z "$TARGET" ] || die "select one release at a time (already given $TARGET)"
            TARGET="$1" ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
    shift
done

[ -z "$DEVELOPMENT_COMMIT" ] || [ "$MODE" = select ] \
    || die "--development-commit requires a target selection, not --show or --rollback"
[ -z "$RELEASE_TAG" ] || { [ "$MODE" = select ] && [ -z "$DEVELOPMENT_COMMIT" ]; } \
    || die "--release-tag requires a tagged target selection, not development/show/rollback"
[ -z "$RELEASE_TAG" ] || valid_release_tag "$TARGET" "$RELEASE_TAG" \
    || die "--release-tag must be v$TARGET or v$TARGET-rcN (N >= 1)"
# Only a selection has a dry run; --rollback and --show would ignore the flag.
[ "$DRY_RUN" = 0 ] || [ "$MODE" = select ] \
    || die "--dry-run applies to a selection only, not --show or --rollback"

# Older updaters execute the selector from the target tag. Enforce the
# 0.2.4 fresh-install policy here, before even starting a selection.
if [ "$MODE" = select ] && [ "$TARGET" = 0.2.4 ]; then
    die "0.2.4 requires a fresh install from the package image. Back up your files before installing. Use APT on a packaged system."
fi

# In particular, the 0.2.3 caller still supplies /usr/local destinations.
# Only validate those after ruling out an unsupported target.
if [ "$SELECTOR_MODE" = image ]; then
    [ -n "$SELECTOR_DST" ] && [ -n "$UPDATER_DST" ] \
        || die "image selector mode requires selector and updater destinations"
    if [ -z "$CLOSURE_ROOT" ]; then
        [ "$SESSION_ENV" = /etc/pleb/session.env ] \
            && [ "$CLOSURE_ENV" = /etc/pleb/closure.env ] \
            && [ "$RECOVERY_BASE" = /var/lib/plebian-os ] \
            && [ "$SELECTOR_DST" = "$PLEBIAN_OS_BINDIR/plebian-os-select-closure" ] \
            && [ "$UPDATER_DST" = "$PLEBIAN_OS_BINDIR/plebian-os-update" ] \
            || die "live image mode uses only the installed Plebian-OS closure paths"
    fi
else
    [ -z "$SELECTOR_DST" ] && [ -z "$UPDATER_DST" ] \
        || die "standalone selector mode must not deploy Plebian-OS tools"
fi

umask 077
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/plebian-os-closure.XXXXXX")"

if [ ! -f "$SESSION_ENV" ] && [ "$SELECTOR_MODE" != standalone ]; then
    die "no installed session configuration at $SESSION_ENV — this tool runs on a provisioned machine, not in a source checkout"
fi

case "$MODE" in
    rollback) SELECTOR_RECORD=1; wait_for_running_update ;;
esac

case "$MODE" in
    rollback|select) refuse_selection_during_interrupted_update ;;
esac

case "$MODE" in
    show)
        [ -z "$TARGET" ] || die "--show takes no release argument"
        show_installed_closure
        ;;
    rollback)
        [ -z "$TARGET" ] || die "--rollback takes no release argument"
        disposition=0
        rollback_selection_disposition || disposition=$?
        case "$disposition" in
            0)
                clear_selection_attempt
                log "the interrupted selection had not replaced the closure; the installed closure is unchanged and nothing was restored"
                settle_interrupted_hop_marker selecting "nothing was replaced"
                exit 0
                ;;
            1)
                acknowledge_interrupted_reselect || true
                REQUIRE_OWN_RECORD=1
                ;;
            2)
                clear_selection_attempt
                REQUIRE_OWN_RECORD=0
                ;;
            *) die "could not read the interrupted-selection marker" ;;
        esac
        if split_layout_active; then
            rollback_split_closure
        else
            rollback_previous_closure
        fi
        [ "$REQUIRE_OWN_RECORD" != 1 ] || settle_interrupted_hop_marker
        ;;
    select)
        [ -n "$TARGET" ] \
            || die "name the target release, e.g. plebian-os-select-closure 0.1.8 (try --help)"
        [[ "$TARGET" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
            || die "invalid release identifier: $TARGET"
        if [ "$DRY_RUN" != 1 ]; then
            arm_selection_signal_traps
            begin_selection_attempt
            arm_selection_hold_before_pending
            begin_pending_selection
        fi
        select_closure
        select_test_fail_after applied
        end_pending_selection
        end_selection_attempt
        ;;
esac
