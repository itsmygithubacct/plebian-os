#!/usr/bin/env bash
# plebian-os-update.sh — refresh the whole Plebian-OS software stack.
#
# With task-pleb-desktop installed, APT updates the packaged stack.
# Reinstall damaged packages and restore lost data from backup.
# After an interrupted install, wait for APT to exit before completing
# package configuration with dpkg --configure -a.
#
# On a checkout installation, this script pulls or pins kilix, the optional
# desktop provider, and pleb, then re-runs `pleb install`. It updates the pleb
# repo itself and re-applies the install — the kilix/pleb command symlinks,
# the pleb-session launcher, and the xsession entry
# — so a change to any of those lands too. It ALSO refreshes the Plebian-OS layer
# itself (the provisioner, dependency installer, password helper, systemd unit,
# version marker, branded desktop/greeter wallpaper configuration, artwork
# notices, and this helper) from a plebian-os
# checkout. Updates are
# serialized; participating checkouts must be clean and pinned refs resolve to
# the fetched commit. One outer recovery transaction covers the deployed OS
# layer, checkout positions, engine artifacts, shared settings, `pleb
# install` outputs, and the catalog Claudex checkout.
# Disable OS-layer refresh with PLEBIAN_OS_SELF_UPDATE=0.
#
# Usage: plebian-os-update [--restart] [--revalidate-current]
#        plebian-os-update --recover-interrupted
#        plebian-os-update --check-source-checkouts
# --check-source-checkouts checks the whole-stack cleanliness precondition
# without allocating storage, acquiring locks, selecting or applying a release.
# By default the running graphical session is left alone. Pass --restart to ask
# Pleb to restart it only after the stack update has completed successfully.
# By default the newest published stable Plebian-OS release is selected before
# the stack is refreshed. Pass --revalidate-current only for recovery or
# diagnostics when the selected release must not change.
# An update stopped by power loss or a kill leaves its recovery data behind with
# no failure record. Later updates refuse to start until
# --recover-interrupted has restored the installation from before it (or, when
# the interrupted update had already committed, cleared what it left).
#
# Run as the Pleb user; `pleb install` elevates via sudo where it needs root.
# Deployed to the target as $PLEBIAN_OS_BINDIR/plebian-os-update and offered by
# desktop providers as a clickable stack update action.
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

# Keep the installed selector/updater self-contained. Only a stable tag or a
# numbered RC of the same numeric VERSION is a supported release identity.
valid_release_tag() {
    local version="$1" tag="$2" suffix
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 1
    [ "$tag" = "v$version" ] && return 0
    suffix="${tag#"v$version-rc"}"
    [ "$suffix" != "$tag" ] && [[ "$suffix" =~ ^[1-9][0-9]*$ ]]
}


# The terminal is not the record. A Ctrl-C kills a `tee` in the same foreground
# group and drops whatever that pipe had not flushed. Every line is appended
# here first, then written to the terminal. `_UPDATE_LOG_FD` is empty until
# open_updater_log runs.
_update_record() {
    [ -n "${_UPDATE_LOG_FD:-}" ] || return 0
    printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || printf '%s' now)" "$*" \
        2>/dev/null 1>&"$_UPDATE_LOG_FD" || true
}
# A hung-up terminal fails every write with EIO. The line is in the log above;
# losing it on the terminal must not end a rollback that set -e would abort.
log()  { _update_record "$*"; printf '\033[1;35m[plebian-os]\033[0m %s\n' "$*" || true; }
warn() { _update_record "$*"; printf '\033[1;33m[plebian-os]\033[0m %s\n' "$*" >&2 || true; }
# `exit` does not trigger the ERR trap, so a die() -- the convention at 152 call
# sites here -- would otherwise reach the EXIT-trap cleanup with no record of
# what went wrong, and the retained failure-reason would read "<not captured>".
# The message die() is already printing IS the diagnosis; keep it.
discard_release_apt_config() {
    [ -n "${RELEASE_APT_CONFIG:-}" ] || return 0
    rm -rf -- "$RELEASE_APT_CONFIG"
    RELEASE_APT_CONFIG=""
}
die()  {
    # Rollback still has to remove packages through this configuration.
    # The transaction cleanup discards it after that rollback. A failure
    # before the transaction starts discards it here.
    if [ "${_STACK_TXN_ACTIVE:-0}" != 1 ]; then
        discard_release_apt_config
    fi
    _STACK_FAIL_COMMAND="die: $*"
    _update_record "$*"
    printf '\033[1;31m[plebian-os] %s\033[0m\n' "$*" >&2 || true
    exit 1
}

# After the terminal hangs up, every child that writes to it (apt, dpkg, the
# helper scripts) fails or dies on EIO in the middle of the rollback. The log
# keeps every line, so point the dead descriptors at /dev/null. Standard input
# counts: a child that reads a hung-up terminal gets EIO. A hung-up terminal
# is still named /dev/pts/N or /dev/ttyN but no longer answers isatty.
# Anything else, and a terminal that still answers, is left alone, so output
# on a live terminal is unchanged.
detach_dead_terminal() {
    local fd target
    for fd in 0 1 2; do
        target="$(readlink "/proc/$$/fd/$fd" 2>/dev/null)" || continue
        case "$target" in /dev/pts/*|/dev/tty*) ;; *) continue ;; esac
        [ -t "$fd" ] && continue
        case "$fd" in 0) exec 0</dev/null ;; 1) exec 1>/dev/null ;; *) exec 2>/dev/null ;; esac
    done
    return 0
}

# Own log for this updater. A test may name PLEBIAN_OS_UPDATE_LOG; otherwise a
# real run uses the private Pleb state directory. Library-only loads stay quiet
# unless a test asked for the file.
open_updater_log() {
    local path dir old_umask bytes
    if [ -n "${PLEBIAN_OS_UPDATE_LOG:-}" ]; then
        path="$PLEBIAN_OS_UPDATE_LOG"
    elif [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" = 1 ]; then
        return 0
    else
        [ -n "${PLEB_STATE_HOME:-}" ] || return 0
        path="${PLEB_STATE_HOME}/update.log"
    fi
    case "$path" in
        *[$'\n\r']*) return 0 ;;
    esac
    # Append would follow a symlink and would keep a pre-existing mode.
    if [ -L "$path" ] || [ -L "$path.1" ]; then
        printf '%s\n' "updater log path is a symlink; not writing it" >&2
        return 0
    fi
    if [ -e "$path" ] && [ ! -f "$path" ]; then
        return 0
    fi
    dir="$(dirname -- "$path")"
    mkdir -p -- "$dir" 2>/dev/null || return 0
    # One older generation, so a long-lived machine does not grow this file
    # without a bound. The check is the file we are about to append to.
    if [ -f "$path" ]; then
        bytes="$(wc -c < "$path" 2>/dev/null | tr -d '[:space:]' || printf '0')"
        if [ "${bytes:-0}" -gt 1048576 ]; then
            mv -f -- "$path" "$path.1" 2>/dev/null || return 0
        fi
    fi
    old_umask="$(umask)"
    umask 077
    exec {_UPDATE_LOG_FD}>>"$path" || { umask "$old_umask"; return 0; }
    umask "$old_umask"
    [ -n "${_UPDATE_LOG_FD:-}" ] || return 0
    chmod 0600 -- "$path" 2>/dev/null || true
    # The package-step helper is a child of this shell. It writes the
    # interrupt line here, so the descriptor stays inheritable.
    export PLEBIAN_OS_UPDATE_LOG_FD="$_UPDATE_LOG_FD"
    return 0
}

restart_lightdm_session() {
    local -a elevate=()
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    log "stack committed; restarting LightDM to load it"
    if command -v systemd-run >/dev/null 2>&1; then
        # $svc is intentionally expanded by the detached root shell.
        # shellcheck disable=SC2016
        if ! "${elevate[@]}" systemd-run \
            --unit="plebian-os-restart-lightdm-$$" --collect \
            --description="Restart LightDM after Plebian-OS update" \
            /bin/sh -c '
svc=lightdm
systemctl stop "$svc" --no-block >/dev/null 2>&1 || true
sleep 2
systemctl kill -s KILL "$svc" >/dev/null 2>&1 || true
systemctl reset-failed "$svc" >/dev/null 2>&1 || true
systemctl start "$svc"
'; then
            warn "stack updated, but the requested LightDM restart could not be scheduled"
        fi
    elif ! "${elevate[@]}" systemctl restart lightdm; then
        warn "stack updated, but the requested LightDM restart failed"
    fi
}

package_is_installed() {
    local status
    status="$(dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null)" && [ "$status" = installed ]
}

packaged_os_update() {
    local recovery="After an interruption, wait for APT to exit, then run sudo dpkg --configure -a. Repair files with sudo apt install --reinstall PACKAGE from the signed repository. The apt remove command uninstalls packages. Restore lost data from a verified backup."
    local package restart=0
    local -a installed_packages=() elevate=()

    if [ "$#" -gt 1 ]; then
        printf 'Unsupported packaged update options: %s\n' "$*" >&2
        return 2
    fi
    if [ "$#" -eq 1 ]; then
        case "$1" in
            --check-source-checkouts) echo "apt owns updates on this packaged installation."; return 0 ;;
            --recover-interrupted) echo "$recovery" >&2; return 1 ;;
            --restart) restart=1 ;;
            --revalidate-current) echo "--revalidate-current requires a checkout installation." >&2; return 1 ;;
            --version|-V) printf 'plebian-os-update '; cat "$PLEBIAN_OS_DATADIR/VERSION"; return ;;
            -h|--help)
                echo "Usage: plebian-os-update [--restart | --check-source-checkouts]"
                echo "$recovery"
                return 0 ;;
            *) printf 'unknown packaged update option: %s\n' "$1" >&2; return 2 ;;
        esac
    fi

    for package in task-pleb-desktop pleb-desktop pleb kilix; do
        if package_is_installed "$package"; then
            installed_packages+=("$package")
        fi
    done
    if [ "${#installed_packages[@]}" -eq 0 ]; then
        echo "No installed Pleb desktop packages found." >&2
        return 1
    fi
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    "${elevate[@]}" apt-get update || return
    LC_ALL=C apt-cache policy "${installed_packages[@]}" || return
    echo "apt-get upgrade can also upgrade other installed Debian packages."
    # Preserve apt's automatic-install marks on the named dependencies.
    "${elevate[@]}" apt-get upgrade --only-upgrade "${installed_packages[@]}" || return
    echo "$recovery"
    if [ "$restart" = 1 ]; then
        restart_lightdm_session
    fi
}

require_unprivileged_updater() {
    [ "${1:-$EUID}" -ne 0 ] \
        || die "run plebian-os-update without sudo (it elevates only bounded system steps)"
}
# Dispatch before any checkout configuration, source carrier, lock or recovery
# state. Only the checkout updater needs an unprivileged session.
if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" != 1 ]; then
    if package_is_installed task-pleb-desktop; then
        packaged_os_update "$@"
        exit $?
    fi
    require_unprivileged_updater "$EUID"
fi

# Keep all existing source/rollback operations inside one bounded offline Git
# environment when a digest-bound carrier is installed or explicitly selected.
# The helper owns its temporary source pool for this invocation and cleans it.
if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" != 1 ] && [ "${KILIX_SOURCE_CARRIER_SESSION:-0}" != 1 ] \
    && { [ -n "${KILIX_SOURCE_CARRIER_MANIFEST:-}${KILIX_SOURCE_CARRIER_SHA256:-}" ] \
         || [ -e "$PLEBIAN_OS_PAYLOADDIR/source-carrier/manifest.json" ]; }; then
    _source_carrier_helper="$(dirname "${BASH_SOURCE[0]}")/plebian-os-source-carrier"
    [ -f "$_source_carrier_helper" ] || _source_carrier_helper=$PLEBIAN_OS_SBINDIR/plebian-os-source-carrier
    [ -f "$_source_carrier_helper" ] || { echo 'source carrier bootstrap is missing' >&2; exit 1; }
    exec /usr/bin/python3 "$_source_carrier_helper" run /bin/bash "${BASH_SOURCE[0]}" "$@"
fi

# The deployed provisioner, which reconciles apt sources after a committed update.
PROVISION_HELPER_DST=$PLEBIAN_OS_SBINDIR/plebian-os-provision
DESKTOP_WALLPAPER_DST=$PLEBIAN_OS_DATADIR/wallpapers/plebian-os.png
DESKTOP_WALLPAPER_SHA256=8291496ec91ba107537a2649458bc167e2a6c8700504a1e019ae4563ae5625da
# shellcheck disable=SC2034
LIGHTDM_GREETER_CONFIG_DST=/etc/lightdm/lightdm-gtk-greeter.conf.d/50-plebian-os.conf
# These notice constants are also an exact staged-script contract consumed by
# stage_and_validate_os_layer; they are deliberately not expanded at runtime.
# shellcheck disable=SC2034
INSTALLER_ATTRIBUTION_DST=$PLEBIAN_OS_NOTICEDIR/installer/ATTRIBUTION.md
# shellcheck disable=SC2034
INSTALLER_ATTRIBUTION_SHA256=3503192cf57c91e7f6ebc9fe9e0b3109e84ff5ce850abab4991cdd0c2e39ad35
# shellcheck disable=SC2034
GPL2_LICENSE_DST=$PLEBIAN_OS_NOTICEDIR/COPYING.GPL-2
# shellcheck disable=SC2034
GPL2_LICENSE_SHA256=8177f97513213526df2cf6184d8ff986c675afb514d4e68a404010521b880643
_DEPLOYED_DESKTOP_WALLPAPER_SHA256="$DESKTOP_WALLPAPER_SHA256"

desktop_wallpaper_matches_expected_hash() {
    local path="$1" expected="$2" actual
    [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || return 1
    actual="$(sha256sum "$path" 2>/dev/null | awk '{print $1}')" || return 1
    [ "$actual" = "$expected" ]
}

# Keep release provenance bound to the exact semantic uv pin while accepting
# the structured Rust target suffix emitted by current uv binaries.
uv_version_matches_pin() {
    local actual="$1" expected="$2" prefix target
    [ -n "$actual" ] && [ -n "$expected" ] || return 1
    [ "$actual" != "uv $expected" ] || return 0
    prefix="uv $expected ("
    case "$actual" in
        "$prefix"*) target="${actual#"$prefix"}" ;;
        *) return 1 ;;
    esac
    case "$target" in
        *')') target="${target%)}" ;;
        *) return 1 ;;
    esac
    [ -n "$target" ] && [[ "$target" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]]
}

provenance_kv() {
    printf '%s=%q\n' "$1" "$2"
}

ensure_private_update_dir() {
    local path="$1" anchor="$2" label="$3"
    local secure_intermediates="${4:-0}"
    local resolved anchor_real path_real owner mode current remaining component
    local -a allocations
    case "$path" in
        /*) ;;
        *) die "$label must be an absolute path: $path" ;;
    esac
    case "$path" in
        "$anchor"/*) ;;
        *) die "$label must be a strict descendant of $anchor: $path" ;;
    esac
    resolved="$(readlink -m -- "$path" 2>/dev/null)" \
        || die "could not resolve $label: $path"
    [ "$resolved" = "$path" ] \
        || die "$label must not contain symlinks or non-normal components: $path"
    allocations=("$path")
    if [ "$secure_intermediates" = 1 ]; then
        allocations=()
        current="$anchor"
        remaining="${path#"$anchor"/}"
        while [ -n "$remaining" ]; do
            component="${remaining%%/*}"
            [ -n "$component" ] \
                || die "$label contains an empty path component: $path"
            current="$current/$component"
            allocations+=("$current")
            if [ "$component" = "$remaining" ]; then
                remaining=""
            else
                remaining="${remaining#*/}"
            fi
        done
    fi
    for current in "${allocations[@]}"; do
        install -d -m 0700 -- "$current" \
            || die "could not create or secure $label: $current"
        resolved="$(readlink -m -- "$current" 2>/dev/null)" \
            || die "could not resolve allocated $label component: $current"
        [ "$resolved" = "$current" ] && [ -d "$current" ] \
            && [ ! -L "$current" ] \
            || die "$label acquired an unsafe directory component: $current"
        owner="$(stat -c '%u' -- "$current" 2>/dev/null)" \
            || die "could not inspect allocated $label component: $current"
        mode="$(stat -c '%a' -- "$current" 2>/dev/null)" \
            || die "could not inspect allocated $label component mode: $current"
        [ "$owner" = "$EUID" ] && [ "$mode" = 700 ] \
            || die "$label components must be owned by the updating user with mode 0700: $current"
    done
    resolved="$(readlink -m -- "$path" 2>/dev/null)" \
        || die "could not resolve allocated $label: $path"
    [ "$resolved" = "$path" ] && [ -d "$path" ] && [ ! -L "$path" ] \
        || die "$label became an unsafe directory during allocation: $path"
    anchor_real="$(readlink -f -- "$anchor" 2>/dev/null)" \
        || die "could not resolve $label parent: $anchor"
    path_real="$(readlink -f -- "$path" 2>/dev/null)" \
        || die "could not resolve allocated $label: $path"
    case "$path_real" in
        "$anchor_real"/*) ;;
        *) die "$label escaped its private parent $anchor: $path" ;;
    esac
}

secure_managed_pleb_desktop_dir() {
    local state_dir="$1"
    # An explicit desktop outside PLEB_DATA_HOME belongs to its operator.  The
    # updater may seed its state file, but must not chmod the directory.
    case "$state_dir" in
        "$PLEB_DATA_HOME")
            ensure_private_update_dir "$PLEB_DATA_HOME" \
                "$PLEB_STORAGE_HOME" PLEB_DATA_HOME 1
            ;;
        "$PLEB_DATA_HOME"/*)
            ensure_private_update_dir "$PLEB_DATA_HOME" \
                "$PLEB_STORAGE_HOME" PLEB_DATA_HOME 1
            ensure_private_update_dir "$state_dir" "$PLEB_DATA_HOME" \
                KILIX_DESKTOP_DIR 1
            ;;
        *) return 0 ;;
    esac
}

allocate_coordinated_private_storage() {
    local i
    local -a labels roots category_labels category_roots category_paths
    labels=(
        GPU_TERMINAL_HOME
        PLEB_STORAGE_HOME
        KILIX_STORAGE_HOME
        KILIX95_STORAGE_HOME
        PLEBIAN_OS_STORAGE_HOME
    )
    roots=(
        "$GPU_TERMINAL_HOME"
        "$PLEB_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$PLEBIAN_OS_STORAGE_HOME"
    )
    ensure_private_update_dir "${roots[0]}" "$HOME" "${labels[0]}"
    for i in 1 2 3 4; do
        ensure_private_update_dir "${roots[$i]}" "$GPU_TERMINAL_HOME" \
            "${labels[$i]}" 1
    done

    category_labels=(
        PLEB_CONFIG_HOME PLEB_STATE_HOME PLEB_CACHE_HOME PLEB_SESSION_HOME
        PLEB_DATA_HOME KILIX_CONFIG_HOME KILIX_STATE_DIRECTORY
        KILIX_CACHE_HOME KILIX_SESSION_HOME KILIX_BUILD_DIRECTORY
        KILIX_DATA_HOME KILIX_PREBUILT_HOME KILIX95_CONFIG_HOME
        KILIX95_STATE_HOME KILIX95_CACHE_HOME KILIX95_SESSION_HOME
        KILIX95_DATA_HOME PLEBIAN_OS_SESSION_HOME
    )
    category_roots=(
        "$PLEB_STORAGE_HOME" "$PLEB_STORAGE_HOME" "$PLEB_STORAGE_HOME"
        "$PLEB_STORAGE_HOME" "$PLEB_STORAGE_HOME" "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME" "$KILIX_STORAGE_HOME" "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME" "$KILIX_STORAGE_HOME" "$KILIX_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME" "$KILIX95_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME" "$KILIX95_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME" "$PLEBIAN_OS_STORAGE_HOME"
    )
    category_paths=(
        "$PLEB_CONFIG_HOME" "$PLEB_STATE_HOME" "$PLEB_CACHE_HOME"
        "$PLEB_SESSION_HOME" "$PLEB_DATA_HOME" "$KILIX_CONFIG_HOME"
        "$KILIX_STATE_DIRECTORY" "$KILIX_CACHE_HOME" "$KILIX_SESSION_HOME"
        "$KILIX_BUILD_DIRECTORY" "$KILIX_DATA_HOME" "$KILIX_PREBUILT_HOME"
        "$KILIX95_CONFIG_HOME" "$KILIX95_STATE_HOME" "$KILIX95_CACHE_HOME"
        "$KILIX95_SESSION_HOME" "$KILIX95_DATA_HOME"
        "$PLEBIAN_OS_SESSION_HOME"
    )
    for i in "${!category_paths[@]}"; do
        ensure_private_update_dir "${category_paths[$i]}" \
            "${category_roots[$i]}" "${category_labels[$i]}" 1
    done
    secure_managed_pleb_desktop_dir "$KILIX_DESKTOP_DIR"
}

seed_desktop_wallpaper_state_if_absent() {
    local state_dir="$1" wallpaper="$2" state_path="$1/.state.json" owner rc
    secure_managed_pleb_desktop_dir "$state_dir" || return 1
    if [ -e "$state_path" ] || [ -L "$state_path" ]; then
        log "preserving existing Pleb desktop state (including wallpaper): $state_path"
        return 0
    fi
    mkdir -p -- "$state_dir" \
        || { warn "could not create Pleb desktop state directory: $state_dir"; return 1; }
    [ -d "$state_dir" ] && [ ! -L "$state_dir" ] \
        || { warn "Pleb desktop state path is not a safe directory: $state_dir"; return 1; }
    owner="$(stat -c '%u' "$state_dir" 2>/dev/null)" \
        || { warn "could not inspect Pleb desktop state directory: $state_dir"; return 1; }
    [ "$owner" = "$(id -u)" ] \
        || { warn "Pleb desktop state directory is not owned by the updating user: $state_dir"; return 1; }

    if python3 - "$state_dir" "$state_path" "$wallpaper" <<'PY'
import json
import os
import sys
import tempfile

state_dir, state_path, wallpaper = sys.argv[1:]
fd, temporary = tempfile.mkstemp(prefix=".state.json.plebian-os.", dir=state_dir)
try:
    os.fchmod(fd, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        json.dump({
            "wall_image": wallpaper,
            "wall_mode": "stretch",
            "wall_custom": True,
        }, stream, indent=1)
        stream.write("\n")
        stream.flush()
        os.fsync(stream.fileno())
    try:
        os.link(temporary, state_path, follow_symlinks=False)
    except FileExistsError:
        raise SystemExit(17)
finally:
    try:
        os.unlink(temporary)
    except FileNotFoundError:
        pass
PY
    then
        log "new Kilix desktop will use $wallpaper"
    else
        rc=$?
        if [ "$rc" = 17 ]; then
            log "Pleb desktop state appeared concurrently; preserving it"
            return 0
        fi
        warn "could not seed Pleb desktop wallpaper state"
        return 1
    fi
}

selected_desktop_wallpaper_state_dir() {
    case "$KILIX_DESKTOP_PROVIDER" in
        external|builtin|auto) printf '%s\n' "$KILIX_DESKTOP_DIR" ;;
        *) return 1 ;;
    esac
}

seed_desktop_wallpaper_after_commit() {
    local state_dir owner mode dir
    case "${PLEB_DESKTOP:-0}" in 1|yes|true|on) ;; *) return 0 ;; esac
    if [ "$(id -u)" = 0 ]; then
        warn "stack committed; run plebian-os-update as the desktop user to seed its wallpaper"
        return 0
    fi
    for dir in / /usr /usr/share; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || {
            warn "installed desktop wallpaper has an unsafe fixed ancestor: $dir"
            return 1
        }
        owner="$(stat -c '%u' "$dir" 2>/dev/null)" || return 1
        mode="$(stat -c '%a' "$dir" 2>/dev/null)" || return 1
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) || {
            warn "desktop wallpaper ancestor is not safely root-owned: $dir"
            return 1
        }
    done
    for dir in $PLEBIAN_OS_DATADIR \
        $PLEBIAN_OS_DATADIR/wallpapers; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || {
            warn "installed desktop wallpaper has an unsafe parent directory"
            return 1
        }
        owner="$(stat -c '%u' "$dir" 2>/dev/null)" || return 1
        mode="$(stat -c '%a' "$dir" 2>/dev/null)" || return 1
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            && (( (8#$mode & 8#1) != 0 )) || {
            warn "desktop wallpaper directory is not safely user-traversable: $dir"
            return 1
        }
    done
    if [ ! -f "$DESKTOP_WALLPAPER_DST" ] || [ -L "$DESKTOP_WALLPAPER_DST" ]; then
        warn "stack committed, but the validated desktop wallpaper is not installed; not seeding user state"
        return 0
    fi
    owner="$(stat -c '%u' "$DESKTOP_WALLPAPER_DST" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' "$DESKTOP_WALLPAPER_DST" 2>/dev/null)" || return 1
    [ "$owner" = 0 ] && [ "$mode" = 644 ] || {
        warn "installed desktop wallpaper has unsafe ownership or mode; not seeding user state"
        return 1
    }
    desktop_wallpaper_matches_expected_hash \
        "$DESKTOP_WALLPAPER_DST" "$_DEPLOYED_DESKTOP_WALLPAPER_SHA256" || {
        warn "installed desktop wallpaper checksum mismatch; not seeding user state"
        return 1
    }
    state_dir="$(selected_desktop_wallpaper_state_dir)" || {
        log "desktop provider $KILIX_DESKTOP_PROVIDER does not use managed Pleb wallpaper state"
        return 0
    }
    case "$state_dir" in
        /*) ;;
        *) warn "KILIX_DESKTOP_DIR must be absolute to seed the wallpaper"; return 1 ;;
    esac
    seed_desktop_wallpaper_state_if_absent "$state_dir" "$DESKTOP_WALLPAPER_DST"
}

root_config_safe_to_source() {
    local cfg="$1" owner mode dir
    [ "$(id -u)" = 0 ] || return 0
    [ -f "$cfg" ] && [ ! -L "$cfg" ] || return 1
    owner="$(stat -c '%u' "$cfg" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' "$cfg" 2>/dev/null)" || return 1
    [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) || return 1
    dir="$(dirname "$cfg")"
    while [ "$dir" != / ]; do
        owner="$(stat -c '%u' "$dir" 2>/dev/null)" || return 1
        mode="$(stat -c '%a' "$dir" 2>/dev/null)" || return 1
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) || return 1
        dir="$(dirname "$dir")"
    done
}

# The shell which starts an update can belong to a previously selected
# release. Remove exactly the installed selector's release-controlled keys
# before loading the root-owned session file; operator-controlled environment
# choices remain intact. This also makes the documented selector-then-updater
# sequence work from an already-open terminal.
# The optional selector argument supports isolated fixture callers.
# shellcheck disable=SC2120
selected_release_environment_keys() {
    local selector="${1:-$PLEBIAN_OS_BINDIR/plebian-os-select-closure}"
    local output keys
    [ -x "$selector" ] || {
        warn "target closure selector is not executable: $selector"
        return 1
    }
    output="$("$selector" --show)" || {
        warn "could not read the target selector's release-controlled keys"
        return 1
    }
    keys="$(printf '%s\n' "$output" | sed -n \
        -e 's/^  \([A-Z][A-Z0-9_]*\)=.*/\1/p' \
        -e 's/^  \([A-Z][A-Z0-9_]*\) (not set)$/\1/p')"
    [ -n "$keys" ] || {
        warn "target selector reported no release-controlled keys"
        return 1
    }
    printf '%s\n' "$keys"
}

# Help needs no installed selector and no configuration, so answer it before
# either is read; a machine that has never been provisioned can still ask.
check_source_checkouts=0
for _source_check_arg in "$@"; do
    [ "$_source_check_arg" != --check-source-checkouts ] || check_source_checkouts=1
done
if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" != 1 ]; then
    for _help_arg in "$@"; do
        case "$_help_arg" in
            -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        esac
    done
fi

if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" != 1 ] \
        && [ "$check_source_checkouts" != 1 ]; then
    release_keys="$(selected_release_environment_keys)" \
        || die "could not prepare a clean selected-release environment"
    clean_release_env=(env)
    clean_release_env_needed=0
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        if [[ -v $key ]]; then
            clean_release_env+=(-u "$key")
            clean_release_env_needed=1
        fi
    done <<<"$release_keys"
    if [ "$clean_release_env_needed" = 1 ]; then
        # Replacing the process is the environment-cleaning boundary. The
        # second invocation observes no selected-release keys, so no sentinel
        # controlled by the caller is needed to prevent another relaunch.
        # shellcheck disable=SC2093
        exec "${clean_release_env[@]}" "$0" "$@"
        die "could not relaunch the updater with its selected release environment"
    fi
fi

if [ "$check_source_checkouts" != 1 ] && [ -r /etc/pleb/session.env ]; then
    root_config_safe_to_source /etc/pleb/session.env \
        || die "refusing to source unsafe /etc/pleb/session.env as root"
    # shellcheck source=/dev/null
    . /etc/pleb/session.env
fi
# The target selector splits release pins out of session.env before the
# first update from 0.2.1. Read those pins before deriving any defaults, even
# while the installed Pleb still predates the split configuration format.
if [ "$check_source_checkouts" != 1 ] \
        && { [ -e /etc/pleb/closure.env ] || [ -L /etc/pleb/closure.env ]; }; then
    root_config_safe_to_source /etc/pleb/closure.env \
        || die "refusing to source unsafe /etc/pleb/closure.env as root"
    [ -r /etc/pleb/closure.env ] \
        || die "selected closure /etc/pleb/closure.env is not readable"
    # shellcheck source=/dev/null
    . /etc/pleb/closure.env
fi

GPU_TERMINAL_SOURCE_HOME="${GPU_TERMINAL_SOURCE_HOME:-$HOME/.local/gpu_terminal/sources}"
PLEB_DIR="${PLEB_DIR:-$GPU_TERMINAL_SOURCE_HOME/pleb}"
PLEB_REPO="${PLEB_REPO:-https://github.com/itsmygithubacct/pleb.git}"
PLEB_BRANCH="${PLEB_BRANCH:-}"
PLEB_REF="${PLEB_REF:-}"
GPU_TERMINAL_HOME="${GPU_TERMINAL_HOME:-$HOME/.local/gpu_terminal}"
GPU_TERMINAL_SETTINGS_FILE="${GPU_TERMINAL_SETTINGS_FILE:-$GPU_TERMINAL_HOME/settings.conf}"
PLEB_STORAGE_HOME="${PLEB_STORAGE_HOME:-$GPU_TERMINAL_HOME/pleb}"
PLEB_CONFIG_HOME="${PLEB_CONFIG_HOME:-$PLEB_STORAGE_HOME/config}"
PLEB_STATE_HOME="${PLEB_STATE_HOME:-$PLEB_STORAGE_HOME/state}"
# --check-source-checkouts must not create the data tree. The log lives under
# PLEB_STATE_HOME, which is inside GPU_TERMINAL_HOME.
if [ "$check_source_checkouts" != 1 ]; then
    open_updater_log
    detach_dead_terminal
fi
PLEB_CACHE_HOME="${PLEB_CACHE_HOME:-$PLEB_STORAGE_HOME/cache}"
PLEB_SESSION_HOME="${PLEB_SESSION_HOME:-$PLEB_STORAGE_HOME/session}"
PLEB_DATA_HOME="${PLEB_DATA_HOME:-$PLEB_STORAGE_HOME/data}"
KILIX_DIR="${KILIX_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix}"
KILIX_STORAGE_HOME="${KILIX_STORAGE_HOME:-$GPU_TERMINAL_HOME/kilix}"
KILIX_CONFIG_HOME="${KILIX_CONFIG_HOME:-$KILIX_STORAGE_HOME/config}"
KILIX_STATE_DIRECTORY="${KILIX_STATE_DIRECTORY:-$KILIX_STORAGE_HOME/state}"
KILIX_CACHE_HOME="${KILIX_CACHE_HOME:-$KILIX_STORAGE_HOME/cache}"
KILIX_SESSION_HOME="${KILIX_SESSION_HOME:-$KILIX_STORAGE_HOME/session}"
KILIX_BUILD_DIRECTORY="${KILIX_BUILD_DIRECTORY:-$KILIX_STORAGE_HOME/build}"
KILIX_DATA_HOME="${KILIX_DATA_HOME:-$KILIX_STORAGE_HOME/data}"
KILIX_DESKTOP_DIR="${KILIX_DESKTOP_DIR:-$PLEB_DATA_HOME/desktop}"
KILIX_PREBUILT_HOME="${KILIX_PREBUILT_HOME:-$KILIX_STORAGE_HOME/prebuilt/kitty.app}"
KILIX_REPO="${KILIX_REPO:-https://github.com/itsmygithubacct/kilix.git}"
KILIX_BRANCH="${KILIX_BRANCH:-}"
KILIX_REF="${KILIX_REF:-}"
KILIX_PREBUILT_VERSION="${KILIX_PREBUILT_VERSION:-0.47.4}"
KILIX_PREBUILT_SHA256="${KILIX_PREBUILT_SHA256:-bc230142b2bd27f2a4bf1b1b67575f3d397a4ea2cc83f4ac2b912c306a939693}"
KILIX_VOICE_REF="${KILIX_VOICE_REF:-}"
PLEBIAN_OS_NATIVE_DEB_URL="${PLEBIAN_OS_NATIVE_DEB_URL:-}"
PLEBIAN_OS_NATIVE_DEB_SHA256="${PLEBIAN_OS_NATIVE_DEB_SHA256:-}"
PLEBIAN_OS_NATIVE_DEB_BYTES="${PLEBIAN_OS_NATIVE_DEB_BYTES:-}"
PLEBIAN_OS_NATIVE_SOURCE_REF="${PLEBIAN_OS_NATIVE_SOURCE_REF:-}"
PLEBIAN_OS_NATIVE_CONTENT_REF="${PLEBIAN_OS_NATIVE_CONTENT_REF:-}"
PLEBIAN_OS_QT_RUNTIME_URL="${PLEBIAN_OS_QT_RUNTIME_URL:-}"
PLEBIAN_OS_QT_RUNTIME_SHA256="${PLEBIAN_OS_QT_RUNTIME_SHA256:-}"
PLEBIAN_OS_QT_RUNTIME_BYTES="${PLEBIAN_OS_QT_RUNTIME_BYTES:-}"
PLEBIAN_OS_MPV_URL="${PLEBIAN_OS_MPV_URL:-}"
PLEBIAN_OS_MPV_SHA256="${PLEBIAN_OS_MPV_SHA256:-}"
PLEBIAN_OS_MPV_BYTES="${PLEBIAN_OS_MPV_BYTES:-}"
PLEBIAN_OS_MPV_VERSION="${PLEBIAN_OS_MPV_VERSION:-}"
PLEBIAN_OS_MPV_SOURCE_REF="${PLEBIAN_OS_MPV_SOURCE_REF:-}"
PLEBIAN_OS_MPV_LAUNCHER_REF="${PLEBIAN_OS_MPV_LAUNCHER_REF:-}"
KILIX_VOICE_LIB_VERSION="${KILIX_VOICE_LIB_VERSION:-}"
KILIX_VOICE_LIB_URL="${KILIX_VOICE_LIB_URL:-}"
KILIX_VOICE_LIB_SHA256="${KILIX_VOICE_LIB_SHA256:-}"
KILIX_VOICE_MODEL_URL="${KILIX_VOICE_MODEL_URL:-}"
KILIX_VOICE_MODEL_SHA256="${KILIX_VOICE_MODEL_SHA256:-}"
PLEBIAN_OS_INSTALL_VOICE_MODEL="${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}"
PLEBIAN_OS_INSTALL_WAYDROID="${PLEBIAN_OS_INSTALL_WAYDROID:-0}"
PLEBIAN_OS_WAYDROID_CLOSURE_SHA256="${PLEBIAN_OS_WAYDROID_CLOSURE_SHA256:-}"
PLEBIAN_OS_BUILD_KILIX_FORK="${PLEBIAN_OS_BUILD_KILIX_FORK:-1}"
PLEBIAN_OS_KILIX_GO_MIN_VERSION="${PLEBIAN_OS_KILIX_GO_MIN_VERSION:-1.26}"
PLEBIAN_OS_KILIX_GO_VERSION="${PLEBIAN_OS_KILIX_GO_VERSION:-}"
PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION="${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}"
PLEBIAN_OS_KILIX_GO_SHA256_AMD64="${PLEBIAN_OS_KILIX_GO_SHA256_AMD64:-}"
PLEBIAN_OS_KILIX_GO_SHA256_ARM64="${PLEBIAN_OS_KILIX_GO_SHA256_ARM64:-}"
PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE:-}"
PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES:-}"
PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256:-}"
PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE="${PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE:-}"
PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES="${PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES:-}"
PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256="${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:-}"
PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT="${PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT:-}"
PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL="${PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL:-}"
KILIX_DESKTOP_PROVIDER="${KILIX_DESKTOP_PROVIDER:-auto}"
KILIX_DESKTOP_COMMAND="${KILIX_DESKTOP_COMMAND:-}"
KILIX_DESKTOP_NAME="${KILIX_DESKTOP_NAME:-desktop}"
KILIX_DESKTOP_FLAVOR="${KILIX_DESKTOP_FLAVOR:-95}"
KILIX_CAP_AUTO_INSTALL="${KILIX_CAP_AUTO_INSTALL:-1}"
KILIX_CAP_DIR="${KILIX_CAP_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-cap}"
KILIX_CAP_REPO="${KILIX_CAP_REPO:-https://github.com/itsmygithubacct/kilix-cap.git}"
KILIX_CAP_REF="${KILIX_CAP_REF:-}"
KILIX_CAP_TRUST_EXISTING_CHECKOUT="${KILIX_CAP_TRUST_EXISTING_CHECKOUT:-0}"
KILIX_CAP_ALLOW_MUTABLE_REF="${KILIX_CAP_ALLOW_MUTABLE_REF:-0}"
KILIX_TUI_UTILS_AUTO_INSTALL="${KILIX_TUI_UTILS_AUTO_INSTALL:-1}"
KILIX_TUI_UTILS_DIR="${KILIX_TUI_UTILS_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-tui-utils}"
KILIX_TUI_UTILS_REPO="${KILIX_TUI_UTILS_REPO:-https://github.com/itsmygithubacct/kilix-tui-utils.git}"
KILIX_TUI_UTILS_REF="${KILIX_TUI_UTILS_REF:-}"
KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT="${KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT:-0}"
KILIX_TUI_UTILS_ALLOW_MUTABLE_REF="${KILIX_TUI_UTILS_ALLOW_MUTABLE_REF:-0}"
KILIX_LAND_DESKTOP_AUTO_INSTALL="${KILIX_LAND_DESKTOP_AUTO_INSTALL:-1}"
KILIX_LAND_DESKTOP_DIR="${KILIX_LAND_DESKTOP_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-land-desktop}"
KILIX_LAND_DESKTOP_REPO="${KILIX_LAND_DESKTOP_REPO:-https://github.com/itsmygithubacct/kilix-land-desktop.git}"
KILIX_LAND_DESKTOP_REF="${KILIX_LAND_DESKTOP_REF:-}"
KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT="${KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT:-0}"
KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF="${KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF:-0}"
KILIX_LAND_DESKTOP_ASSETS="${KILIX_LAND_DESKTOP_ASSETS:-}"
KILIX_LAND_DESKTOP_CONFIG_HOME="${KILIX_LAND_DESKTOP_CONFIG_HOME:-}"
KILIX_LAND_DESKTOP_EXTERNAL_APPS="${KILIX_LAND_DESKTOP_EXTERNAL_APPS:-}"
KILIX_LAND_DESKTOP_AUDIO="${KILIX_LAND_DESKTOP_AUDIO:-}"
KILIX95_DIR="${KILIX95_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95}"
# Desktop checkouts moved below kilix-desktops/. A configured legacy path
# that does not exist follows them, as in pleb (lib/common.sh).
rehome_legacy_desktop_paths() {
    if [ "$KILIX_CAP_DIR" = "$GPU_TERMINAL_SOURCE_HOME/kilix-cap" ] \
       && [ ! -e "$KILIX_CAP_DIR" ] && [ ! -L "$KILIX_CAP_DIR" ]; then
        KILIX_CAP_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-cap"
    fi
    if [ "$KILIX_TUI_UTILS_DIR" = "$GPU_TERMINAL_SOURCE_HOME/kilix-tui-utils" ] \
       && [ ! -e "$KILIX_TUI_UTILS_DIR" ] && [ ! -L "$KILIX_TUI_UTILS_DIR" ]; then
        KILIX_TUI_UTILS_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-tui-utils"
    fi
    if [ "$KILIX_LAND_DESKTOP_DIR" = "$GPU_TERMINAL_SOURCE_HOME/kilix-land-desktop" ] \
       && [ ! -e "$KILIX_LAND_DESKTOP_DIR" ] \
       && [ ! -L "$KILIX_LAND_DESKTOP_DIR" ]; then
        KILIX_LAND_DESKTOP_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-land-desktop"
    fi
    if [ "$KILIX95_DIR" = "$GPU_TERMINAL_SOURCE_HOME/kilix-95" ] \
       && [ ! -e "$KILIX95_DIR" ] && [ ! -L "$KILIX95_DIR" ]; then
        KILIX95_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95"
    fi
}
rehome_legacy_desktop_paths
KILIX95_STORAGE_HOME="${KILIX95_STORAGE_HOME:-$GPU_TERMINAL_HOME/kilix-95}"
KILIX95_CONFIG_HOME="${KILIX95_CONFIG_HOME:-$KILIX95_STORAGE_HOME/config}"
KILIX95_STATE_HOME="${KILIX95_STATE_HOME:-$KILIX95_STORAGE_HOME/state}"
KILIX95_CACHE_HOME="${KILIX95_CACHE_HOME:-$KILIX95_STORAGE_HOME/cache}"
KILIX95_SESSION_HOME="${KILIX95_SESSION_HOME:-$KILIX95_STORAGE_HOME/session}"
KILIX95_DATA_HOME="${KILIX95_DATA_HOME:-$KILIX95_STORAGE_HOME/data}"
KILIX95_REPO="${KILIX95_REPO:-https://github.com/itsmygithubacct/kilix-95.git}"
KILIX95_BRANCH="${KILIX95_BRANCH:-}"
KILIX95_REF="${KILIX95_REF:-}"
KILIX95_AUTO_INSTALL="${KILIX95_AUTO_INSTALL:-1}"
KILIX_SYSTEM_MONITOR_REPO="${KILIX_SYSTEM_MONITOR_REPO:-https://github.com/itsmygithubacct/kilix-system-monitor.git}"
KILIX_SYSTEM_MONITOR_BRANCH="${KILIX_SYSTEM_MONITOR_BRANCH:-}"
KILIX_SYSTEM_MONITOR_REF="${KILIX_SYSTEM_MONITOR_REF:-}"
KILIX_DESKTOP_SDK_REPO="${KILIX_DESKTOP_SDK_REPO:-https://github.com/itsmygithubacct/kilix-desktop-sdk.git}"
KILIX_DESKTOP_SDK_BRANCH="${KILIX_DESKTOP_SDK_BRANCH:-}"
KILIX_DESKTOP_SDK_REF="${KILIX_DESKTOP_SDK_REF:-}"
KILIX_ICEWM_REPO="${KILIX_ICEWM_REPO:-https://github.com/itsmygithubacct/kilix-icewm.git}"
KILIX_ICEWM_BRANCH="${KILIX_ICEWM_BRANCH:-}"
KILIX_ICEWM_REF="${KILIX_ICEWM_REF:-}"
KILIX_MEDIA_SDK_REPO="${KILIX_MEDIA_SDK_REPO:-https://github.com/itsmygithubacct/kilix-media-sdk.git}"
KILIX_MEDIA_SDK_BRANCH="${KILIX_MEDIA_SDK_BRANCH:-}"
KILIX_MEDIA_SDK_REF="${KILIX_MEDIA_SDK_REF:-}"
KILIX_WAYDROID_REPO="${KILIX_WAYDROID_REPO:-https://github.com/itsmygithubacct/kilix-waydroid.git}"
KILIX_WAYDROID_BRANCH="${KILIX_WAYDROID_BRANCH:-}"
KILIX_WAYDROID_REF="${KILIX_WAYDROID_REF:-}"
KILIX_SECRETS_REPO="${KILIX_SECRETS_REPO:-https://github.com/itsmygithubacct/kilix-secrets.git}"
KILIX_SECRETS_BRANCH="${KILIX_SECRETS_BRANCH:-}"
KILIX_SECRETS_REF="${KILIX_SECRETS_REF:-}"
NEURONTE_REPO="${NEURONTE_REPO:-https://github.com/itsmygithubacct/neuronte-v2.git}"
NEURONTE_REF="${NEURONTE_REF:-}"
PLEB_DESKTOP="${PLEB_DESKTOP:-1}"
PLEB_WM="${PLEB_WM:-openbox}"
KILIX_RUN_ALIASES="${KILIX_RUN_ALIASES:-1}"
PLEBIAN_OS_STORAGE_HOME="${PLEBIAN_OS_STORAGE_HOME:-$GPU_TERMINAL_HOME/plebian-os}"
PLEBIAN_OS_SESSION_HOME="${PLEBIAN_OS_SESSION_HOME:-$PLEBIAN_OS_STORAGE_HOME/session}"

# `pleb install` normally owns these system paths. The stack updater
# snapshots the fixed, distribution-managed destinations before invoking it so
# a later failure can restore the complete previous install. Custom install
# destinations remain supported by `pleb install` directly, but are rejected by
# this privileged whole-stack transaction rather than feeding caller-controlled
# paths into its root rollback routine.
SESSION_BIN_DST="${SESSION_BIN_DST:-/usr/local/bin/pleb-session}"
PLEB_LOCK_DST="${PLEB_LOCK_DST:-/usr/local/bin/pleb-lock}"
PLEB_DISPLAYS_DST="${PLEB_DISPLAYS_DST:-/usr/local/lib/pleb/displays.py}"
XSESSION_DST="${XSESSION_DST:-/usr/share/xsessions/pleb.desktop}"
KILIX_LINK="${KILIX_LINK:-/usr/local/bin/kilix}"
KILIX_SETTINGS_LINK="${KILIX_SETTINGS_LINK:-/usr/local/bin/kilix-settings}"
KILIX_TEMPS_LINK="${KILIX_TEMPS_LINK:-/usr/local/bin/kilix-temps}"
TMUX_TUI_LINK="${TMUX_TUI_LINK:-/usr/local/bin/tmux-tui}"
TMUX_CLI_LINK="${TMUX_CLI_LINK:-/usr/local/bin/tb}"
KILIX_VOICE_TTS_LINK="${KILIX_VOICE_TTS_LINK:-/usr/local/bin/kilix-tts}"
KILIX_VOICE_STT_LINK="${KILIX_VOICE_STT_LINK:-/usr/local/bin/kilix-stt}"
PLEB_LINK="${PLEB_LINK:-/usr/local/bin/pleb}"
PLEB_RECOVERY_DOC_DST="${PLEB_RECOVERY_DOC_DST:-/usr/local/share/doc/pleb/RECOVERY.md}"
OPENBOX_CONFIG_DST="${OPENBOX_CONFIG_DST:-/usr/local/share/pleb/openbox/rc.xml}"
NOTIFICATION_THEME_DST="${NOTIFICATION_THEME_DST:-/usr/local/share/themes/Smoke/xfce-notify-4.0/gtk.css}"
TMUX_TUI_BIN="$HOME/.local/bin/tmux-tui"
TMUX_CLI_BIN="$HOME/.local/bin/tb"
TMUX_TUI_STAMP="$KILIX_STATE_DIRECTORY/tmux-tui-install.refs"
KILIX_VOICE_TTS_BIN="$HOME/.local/bin/kilix-tts"
KILIX_VOICE_STT_BIN="$HOME/.local/bin/kilix-stt"
KILIX_VOICE_DAEMON_BIN="$HOME/.local/bin/kilix-voiced"
KILIX_VOICE_STAMP="$KILIX_STATE_DIRECTORY/kilix-voice-install.refs"
KILIX_VOICE_RUNTIME_LINK="$KILIX_DATA_HOME/voice/runtime/current"
KILIX_VOICE_LIBRARY_LINK="$KILIX_DATA_HOME/voice/lib/current"
KILIX_VOICE_MODEL_LINK="$KILIX_DATA_HOME/voice/models/small-en-us"
KILIX_PTY_BROKER_BUILD="$KILIX_BUILD_DIRECTORY/libraries/kitty-pty-broker"

# Plebian-OS layer self-update: the OS's own scripts (provisioner, dependency
# installer, this update helper) come from a plebian-os checkout so an installed
# system can pull OS-layer fixes — not just pleb/kilix — with one command.
PLEBIAN_OS_DIR="${PLEBIAN_OS_DIR:-$GPU_TERMINAL_SOURCE_HOME/plebian-os}"
PLEBIAN_OS_REPO="${PLEBIAN_OS_REPO:-https://github.com/itsmygithubacct/plebian-os.git}"
PLEBIAN_OS_BRANCH="${PLEBIAN_OS_BRANCH:-}"
PLEBIAN_OS_REF="${PLEBIAN_OS_REF:-}"
PLEBIAN_OS_SELF_UPDATE="${PLEBIAN_OS_SELF_UPDATE:-1}"
PLEBIAN_OS_VERSION="${PLEBIAN_OS_VERSION:-}"
[ -n "$PLEBIAN_OS_VERSION" ] || PLEBIAN_OS_VERSION="$(cat "$PLEBIAN_OS_DIR/VERSION" 2>/dev/null || echo unknown)"
PLEBIAN_OS_RELEASE="${PLEBIAN_OS_RELEASE:-}"
PLEBIAN_OS_RELEASE_MODE="${PLEBIAN_OS_RELEASE_MODE:-0}"
# Held from the release preflight until the process exits. Every release apt
# install uses this directory, and the final provenance record copies its
# indexes, so the record cannot claim Debian-only while a step used another
# configuration.
RELEASE_APT_CONFIG=""
PLEBIAN_OS_APT_SNAPSHOT="${PLEBIAN_OS_APT_SNAPSHOT:-}"
PLEBIAN_OS_INSTALL_UV="${PLEBIAN_OS_INSTALL_UV:-0}"
PLEBIAN_OS_UV_VERSION="${PLEBIAN_OS_UV_VERSION:-}"
PLEBIAN_OS_UV_INSTALLER_SHA256="${PLEBIAN_OS_UV_INSTALLER_SHA256:-}"
PLEBIAN_OS_UV_INSTALLER_MAX_BYTES="${PLEBIAN_OS_UV_INSTALLER_MAX_BYTES:-}"

restart_arg=--no-restart
select_latest_release=1
recover_interrupted=0
# Set only after the complete local-candidate gate succeeds. These are reset
# unconditionally so caller-provided environment cannot opt into the bypass.
_PLEBIAN_OS_LOCAL_CANDIDATE_TAG=""
_PLEBIAN_OS_LOCAL_CANDIDATE_TAG_OBJECT=""
_PLEBIAN_OS_LOCAL_CANDIDATE_COMMIT=""
while [ "$#" -gt 0 ]; do
    case "$1" in
        --version|-V) echo "plebian-os-update $PLEBIAN_OS_VERSION"; exit 0 ;;
        -h|--help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
        --restart) restart_arg=--restart ;;
        --revalidate-current) select_latest_release=0 ;;
        --recover-interrupted) recover_interrupted=1 ;;
        --check-source-checkouts) check_source_checkouts=1 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
    shift
done

# Repair the complete coordinated data tree before the update lock is the first
# writer on an older or freshly created installation.
if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" != 1 ] \
        && [ "$check_source_checkouts" != 1 ]; then
    allocate_coordinated_private_storage
fi

acquire_update_lock() {
    local lock="$PLEB_STATE_HOME/update.lock" fd fd_path path_identity fd_identity
    command -v flock >/dev/null 2>&1 \
        || die "flock is required to serialize stack updates (install util-linux)"
    mkdir -p "$PLEB_STATE_HOME"
    if [ -n "${PLEB_UPDATE_LOCK_FD:-}" ]; then
        fd="$PLEB_UPDATE_LOCK_FD"
        [[ "$fd" =~ ^[0-9]+$ ]] \
            || die "PLEB_UPDATE_LOCK_FD must be a numeric inherited descriptor"
        fd_path="/proc/$$/fd/$fd"
        [ -e "$fd_path" ] \
            || die "PLEB_UPDATE_LOCK_FD=$fd is not open in this process"
        [ -f "$lock" ] && [ ! -L "$lock" ] \
            && [ "$(stat -c '%u:%h' -- "$lock" 2>/dev/null)" = "$EUID:1" ] \
            || die "inherited Pleb update lock is not an owned regular file: $lock"
        path_identity="$(stat -c '%d:%i' -- "$lock" 2>/dev/null)" \
            || die "could not inspect the Pleb update lock"
        fd_identity="$(stat -Lc '%d:%i' -- "$fd_path" 2>/dev/null)" \
            || die "could not inspect the inherited Pleb update-lock descriptor"
        [ "$fd_identity" = "$path_identity" ] \
            || die "PLEB_UPDATE_LOCK_FD does not refer to $lock"
        # Older Pleb callers created this empty file under umask 022. Repair
        # only the verified owned inode, then recheck its path binding.
        chmod 0600 -- "$fd_path" || die "could not secure inherited update lock"
        [ "$(stat -c '%u:%a:%h:%d:%i' -- "$lock" 2>/dev/null)" = "$EUID:600:1:$fd_identity" ] \
            || die "inherited Pleb update lock changed before handoff: $lock"
        # The named-hop caller holds this open-file-description lock across
        # selection, apply and recovery. Duplication preserves that ownership;
        # child cleanup closes its references and never unlocks the caller.
        exec 9>&"$fd" || die "could not borrow the Pleb update lock"
    else
        exec 9>>"$lock"
        chmod 0600 "$lock" \
            || die "could not secure update lock: $lock"
    fi
    flock -n 9 \
        || die "another Pleb/Plebian-OS update is already running (lock: $lock)"
    PLEB_UPDATE_LOCK_FD=9
    export PLEB_UPDATE_LOCK_FD
}

_STACK_KILIX_LOCK_FD=""
_STACK_KILIX_LOCK_BORROWED=0

release_kilix_transaction_lock() {
    if [ -n "${_STACK_KILIX_LOCK_FD:-}" ]; then
        if [ "${_STACK_KILIX_LOCK_BORROWED:-0}" != 1 ]; then
            flock -u "$_STACK_KILIX_LOCK_FD" 2>/dev/null || true
            exec {_STACK_KILIX_LOCK_FD}>&-
        fi
        _STACK_KILIX_LOCK_FD=""
        _STACK_KILIX_LOCK_BORROWED=0
    fi
}

acquire_kilix_transaction_lock() {
    local lock_path fd fd_path path_identity fd_identity existed=0
    [ -z "${_STACK_KILIX_LOCK_FD:-}" ] || return 0
    command -v flock >/dev/null 2>&1 \
        || die "flock is required to serialize Kilix build/update transactions"
    [ -d "$KILIX_STATE_DIRECTORY" ] && [ ! -L "$KILIX_STATE_DIRECTORY" ] \
        && [ "$(stat -c '%u:%a' -- "$KILIX_STATE_DIRECTORY" 2>/dev/null)" \
            = "$EUID:700" ] \
        || die "KILIX_STATE_DIRECTORY must be a private allocated directory"
    lock_path="$(cd "$KILIX_STATE_DIRECTORY" && pwd -P)/build-update.lock" \
        || die "could not resolve the Kilix transaction lock path"
    if [ -e "$lock_path" ] || [ -L "$lock_path" ]; then
        existed=1
        [ -f "$lock_path" ] && [ ! -L "$lock_path" ] \
            && [ "$(stat -c '%u:%a:%h' -- "$lock_path" 2>/dev/null)" \
                = "$EUID:600:1" ] \
            || die "refusing unsafe Kilix transaction lock: $lock_path"
    fi
    if [ -n "${KILIX_TRANSACTION_LOCK_FD:-}" ]; then
        fd="$KILIX_TRANSACTION_LOCK_FD"
        [[ "$fd" =~ ^[0-9]+$ ]] \
            || die "KILIX_TRANSACTION_LOCK_FD must be a numeric inherited descriptor"
        fd_path="/proc/$$/fd/$fd"
        [ -e "$fd_path" ] \
            || die "KILIX_TRANSACTION_LOCK_FD=$fd is not open in this process"
        _STACK_KILIX_LOCK_FD="$fd"
        _STACK_KILIX_LOCK_BORROWED=1
    else
        exec {_STACK_KILIX_LOCK_FD}>"$lock_path" \
            || die "could not open the Kilix transaction lock: $lock_path"
        fd="$_STACK_KILIX_LOCK_FD"
        fd_path="/proc/$$/fd/$fd"
        _STACK_KILIX_LOCK_BORROWED=0
    fi
    [ "$existed" = 1 ] || chmod 0600 -- "$lock_path" \
        || die "could not protect the Kilix transaction lock: $lock_path"
    [ -f "$lock_path" ] && [ ! -L "$lock_path" ] \
        && [ "$(stat -c '%u:%a:%h' -- "$lock_path" 2>/dev/null)" \
            = "$EUID:600:1" ] \
        || die "Kilix transaction lock is not a private regular file: $lock_path"
    path_identity="$(stat -c '%d:%i' -- "$lock_path" 2>/dev/null)" \
        || die "could not inspect the Kilix transaction lock"
    fd_identity="$(stat -Lc '%d:%i' -- "$fd_path" 2>/dev/null)" \
        || die "could not inspect the inherited Kilix transaction-lock descriptor"
    [ "$fd_identity" = "$path_identity" ] \
        || die "KILIX_TRANSACTION_LOCK_FD does not refer to $lock_path"
    # Blocking is correct here — a concurrent build or update must finish before
    # this one starts — but blocking in silence looks like a hang, so say so
    # first. Only announce when the lock is actually contended.
    if ! flock -n -x "$fd"; then
        log "waiting for the Kilix build/update lock ($lock_path)..."
        flock -x "$fd" || die "could not acquire the Kilix transaction lock"
    fi
    KILIX_TRANSACTION_LOCK_FD="$fd"
    KILIX_TRANSACTION_LOCK_PATH="$lock_path"
    export KILIX_TRANSACTION_LOCK_FD KILIX_TRANSACTION_LOCK_PATH
}
if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" != 1 ] \
        && [ "$check_source_checkouts" != 1 ]; then
    acquire_update_lock
    acquire_kilix_transaction_lock
fi

_STACK_TXN_DIR=""
_STACK_ROOT_TXN_DIR=""
_STACK_TXN_ACTIVE=0
_STACK_TXN_COMMITTED=0
_STACK_TXN_RETAIN=0
_STACK_KILIX_ROLLBACK_CONTROLLED=0
_OS_LAYER_STAGE=""
_PROVENANCE_STAGE=""

require_standard_install_destinations() {
    if [ "$SESSION_BIN_DST" != /usr/local/bin/pleb-session ] \
        || [ "$PLEB_LOCK_DST" != /usr/local/bin/pleb-lock ] \
        || [ "$PLEB_DISPLAYS_DST" != /usr/local/lib/pleb/displays.py ] \
        || [ "$XSESSION_DST" != /usr/share/xsessions/pleb.desktop ] \
        || [ "$KILIX_LINK" != /usr/local/bin/kilix ] \
        || [ "$KILIX_SETTINGS_LINK" != /usr/local/bin/kilix-settings ] \
        || [ "$KILIX_TEMPS_LINK" != /usr/local/bin/kilix-temps ] \
        || [ "$TMUX_TUI_LINK" != /usr/local/bin/tmux-tui ] \
        || [ "$TMUX_CLI_LINK" != /usr/local/bin/tb ] \
        || [ "$KILIX_VOICE_TTS_LINK" != /usr/local/bin/kilix-tts ] \
        || [ "$KILIX_VOICE_STT_LINK" != /usr/local/bin/kilix-stt ] \
        || [ "$PLEB_LINK" != /usr/local/bin/pleb ] \
        || [ "$PLEB_RECOVERY_DOC_DST" != /usr/local/share/doc/pleb/RECOVERY.md ] \
        || [ "$OPENBOX_CONFIG_DST" != /usr/local/share/pleb/openbox/rc.xml ] \
        || [ "$NOTIFICATION_THEME_DST" != /usr/local/share/themes/Smoke/xfce-notify-4.0/gtk.css ]; then
        die "plebian-os-update cannot transactionally protect custom Pleb install destinations; run 'pleb install' directly"
    fi
}

# A per-user Pleb session.env (loaded after /etc/pleb/session.env by both the
# login session and the pleb CLI) can point the desktop at another source tree
# or engine, such as a developer layout below ~/gpu_terminal. This updater
# hands pleb its own paths explicitly, so it would update, build and link the
# tree below $GPU_TERMINAL_SOURCE_HOME while the session keeps running the
# other one, and the other tree's links make the install fail part-way. Refuse
# before the release hop and the stack transaction. Paths that resolve to the
# same file or directory (a symlinked tree) agree.
PLEBIAN_OS_SOURCE_LAYOUT_KEYS=(GPU_TERMINAL_SOURCE_HOME PLEB_DIR PLEBIAN_OS_DIR
    KILIX_DIR KILIX KILIX95_DIR KILIX_CAP_DIR KILIX_TUI_UTILS_DIR
    KILIX_LAND_DESKTOP_DIR)

per_user_source_layout_conflicts() {
    local file="$1" key
    local -a values=()
    [ -r "$file" ] || return 0
    # Only the raw values leave the subshell that sources the user file, so
    # nothing it defines (functions included) takes part in the comparison.
    # Start from this updater's paths, exactly as the login session starts
    # from the system file, and see what the per-user file moves.
    mapfile -d '' -t values < <(
        set +eu
        # Readonly, so the file can neither replace nor reorder the list.
        readonly -a _plebian_os_layout_keys=("${PLEBIAN_OS_SOURCE_LAYOUT_KEYS[@]}")
        # shellcheck source=/dev/null
        . "$file" </dev/null >/dev/null 2>&1
        for key in "${_plebian_os_layout_keys[@]}"; do
            builtin printf '%s\0' "${!key-}"
        done
    )
    [ "${#values[@]}" = "${#PLEBIAN_OS_SOURCE_LAYOUT_KEYS[@]}" ] || {
        printf -- '-\037\037\n'
        return 0
    }
    (
        set +eu
        local index ours built_engine
        # This updater's view. KILIX names the engine the session launches;
        # pleb defaults it from KILIX_DIR (lib/common.sh KILIX_DEFAULT).
        for key in "${PLEBIAN_OS_SOURCE_LAYOUT_KEYS[@]}"; do
            declare "_plebian_os_updater_$key=${!key}"
        done
        _plebian_os_updater_KILIX="${KILIX:-$KILIX_DIR/kilix}"
        built_engine="$KILIX_DIR/kilix"
        for index in "${!PLEBIAN_OS_SOURCE_LAYOUT_KEYS[@]}"; do
            printf -v "${PLEBIAN_OS_SOURCE_LAYOUT_KEYS[$index]}" '%s' "${values[$index]}"
        done
        # Pleb derives any path left unset or empty after loading its files
        # (lib/common.sh); an unset key is therefore not a move. Pleb's own
        # PLEB_DIR default is the checkout it runs from, which is this one.
        GPU_TERMINAL_SOURCE_HOME="${GPU_TERMINAL_SOURCE_HOME:-$HOME/.local/gpu_terminal/sources}"
        PLEB_DIR="${PLEB_DIR:-$_plebian_os_updater_PLEB_DIR}"
        PLEBIAN_OS_DIR="${PLEBIAN_OS_DIR:-$GPU_TERMINAL_SOURCE_HOME/plebian-os}"
        KILIX_DIR="${KILIX_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix}"
        KILIX="${KILIX:-$KILIX_DIR/kilix}"
        KILIX95_DIR="${KILIX95_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95}"
        KILIX_CAP_DIR="${KILIX_CAP_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-cap}"
        KILIX_TUI_UTILS_DIR="${KILIX_TUI_UTILS_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-tui-utils}"
        KILIX_LAND_DESKTOP_DIR="${KILIX_LAND_DESKTOP_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-land-desktop}"
        rehome_legacy_desktop_paths
        for key in "${PLEBIAN_OS_SOURCE_LAYOUT_KEYS[@]}"; do
            ours="_plebian_os_updater_$key"
            [ "$(realpath -m -- "${!key}")" = "$(realpath -m -- "${!ours}")" ] \
                && continue
            # The engine this update builds is $KILIX_DIR/kilix whatever the
            # system file names, so a session that ends there agrees too.
            [ "$key" = KILIX ] \
                && [ "$(realpath -m -- "$KILIX")" = "$(realpath -m -- "$built_engine")" ] \
                && continue
            printf '%s\037%s\037%s\n' "$key" "${!key}" "${!ours}"
        done
    )
}

refuse_per_user_source_layout() {
    local file="${PLEB_ENV_USER:-$PLEB_CONFIG_HOME/session.env}" conflicts key theirs ours
    conflicts="$(per_user_source_layout_conflicts "$file")"
    [ -n "$conflicts" ] || return 0
    warn "$file points the desktop session at a different source tree than this update installs:"
    while IFS=$'\037' read -r key theirs ours; do
        if [ "$key" = - ]; then
            warn "  it could not be evaluated (it exits or replaces the updater's key list)"
        else
            warn "  $key: the session uses $theirs; this update would update $ours"
        fi
    done <<<"$conflicts"
    warn "updating would leave the session running the old tree, and the install would stop part-way on its links"
    warn "to use the standard layout, move $file aside (keep its other settings in a new copy without these keys), then rerun"
    warn "to keep the custom layout, update those checkouts yourself with 'pleb update' instead of plebian-os-update"
    die "refusing to update: per-user session.env overrides the source layout"
}

require_clean_transaction_checkout() {
    local dir="$1" label="$2" dirty
    dirty="$(git -C "$dir" status --porcelain --untracked-files=normal \
        --ignore-submodules=none 2>/dev/null)" \
        || die "could not inspect $label checkout at $dir"
    [ -z "$dirty" ] \
        || die "$label checkout at $dir has local changes; refusing a whole-stack update whose rollback could overwrite them"
}

check_stack_source_checkouts() {
    local index dir
    local -a dirs=("$PLEB_DIR" "$KILIX_DIR" "$KILIX95_DIR")
    local -a labels=(pleb kilix "kilix 95")
    case "$PLEBIAN_OS_SELF_UPDATE" in
        1|yes|true|on) dirs+=("$PLEBIAN_OS_DIR"); labels+=(plebian-os) ;;
    esac
    for index in "${!dirs[@]}"; do
        dir="${dirs[$index]}"
        if [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; then
            require_clean_transaction_checkout "$dir" "${labels[$index]}"
        elif [ -e "$dir" ] || [ -L "$dir" ]; then
            die "${labels[$index]} path at $dir exists but is not a git checkout"
        fi
    done
}

record_stack_checkout() {
    local dir="$1" key="$2" label="$3"
    if [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; then
        require_clean_transaction_checkout "$dir" "$label"
        printf '%s\n' 1 >"$_STACK_TXN_DIR/$key.existed"
        git -C "$dir" rev-parse --verify HEAD >"$_STACK_TXN_DIR/$key.head" \
            || die "could not record the pre-update $label commit"
        git -C "$dir" symbolic-ref --quiet HEAD >"$_STACK_TXN_DIR/$key.ref" \
            || : >"$_STACK_TXN_DIR/$key.ref"
    elif [ -e "$dir" ] || [ -L "$dir" ]; then
        die "$label path at $dir exists but is not a git checkout"
    else
        printf '%s\n' 0 >"$_STACK_TXN_DIR/$key.existed"
    fi
}

record_kilix_submodule() {
    local dir="$1" key="$2" label="$3" entry
    if [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; then
        record_stack_checkout "$dir" "$key" "$label"
        printf '%s\n' initialized >"$_STACK_TXN_DIR/$key.worktree"
    elif [ -e "$dir" ] || [ -L "$dir" ]; then
        [ -d "$dir" ] && [ ! -L "$dir" ] \
            || die "$label path at $dir is not a safe uninitialized submodule"
        entry="$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit)"
        [ -z "$entry" ] \
            || die "$label path at $dir is nonempty but is not a git checkout"
        printf '%s\n' 0 >"$_STACK_TXN_DIR/$key.existed"
        printf '%s\n' empty >"$_STACK_TXN_DIR/$key.worktree"
    else
        printf '%s\n' 0 >"$_STACK_TXN_DIR/$key.existed"
        printf '%s\n' absent >"$_STACK_TXN_DIR/$key.worktree"
    fi
}

kilix_submodule_path_is_safe() {
    local path="$1" root resolved
    case "$path" in
        ''|/*|.|..|../*|*/../*|*/..|*$'\n'*|*$'\r'*|*$'\t'*) return 1 ;;
    esac
    root="$(cd "$KILIX_DIR" && pwd -P)" || return 1
    resolved="$(readlink -m -- "$KILIX_DIR/$path" 2>/dev/null)" || return 1
    case "$resolved" in "$root"/*) ;; *) return 1 ;; esac
}

record_kilix_submodules_in_repo() {
    local repo="$1" prefix="$2" entry metadata mode path full index key
    git -C "$repo" ls-files --stage >/dev/null \
        || die "could not enumerate Kilix submodules below ${prefix:-<root>}"
    while IFS= read -r -d '' entry; do
        case "$entry" in *$'\t'*) ;; *) die "invalid Kilix index entry" ;; esac
        metadata="${entry%%$'\t'*}"
        mode="${metadata%% *}"
        [ "$mode" = 160000 ] || continue
        path="${entry#*$'\t'}"
        if [ -n "$prefix" ]; then
            full="$prefix/$path"
        else
            full="$path"
        fi
        kilix_submodule_path_is_safe "$full" \
            || die "unsafe Kilix submodule path in the pre-update checkout"
        index="$(cat "$_STACK_TXN_DIR/kilix-submodule.count")"
        [[ "$index" =~ ^[0-9]+$ ]] \
            || die "invalid Kilix submodule transaction count"
        key="$(printf 'kilix-submodule-%06d' "$index")"
        printf '%s\n' "$full" >"$_STACK_TXN_DIR/$key.path"
        printf '%s\n' "$prefix" >"$_STACK_TXN_DIR/$key.parent"
        printf '%s\n' "$path" >"$_STACK_TXN_DIR/$key.name"
        record_kilix_submodule "$KILIX_DIR/$full" "$key" \
            "Kilix submodule $full"
        printf '%s\n' "$((index + 1))" \
            >"$_STACK_TXN_DIR/kilix-submodule.count"
        if [ "$(cat "$_STACK_TXN_DIR/$key.existed")" = 1 ]; then
            record_kilix_submodules_in_repo "$KILIX_DIR/$full" "$full"
        fi
    done < <(git -C "$repo" ls-files --stage -z)
}

record_kilix_submodule_tree() {
    printf '%s\n' 0 >"$_STACK_TXN_DIR/kilix-submodule.count"
    record_kilix_submodules_in_repo "$KILIX_DIR" ""
}

snapshot_stack_path() {
    local path="$1" key="$2"
    if [ -e "$path" ] || [ -L "$path" ]; then
        : >"$_STACK_TXN_DIR/$key.present"
        cp -a -- "$path" "$_STACK_TXN_DIR/$key" \
            || die "could not snapshot install-managed path $path"
    fi
}

validate_shared_settings_snapshot_path() {
    local path="$GPU_TERMINAL_SETTINGS_FILE" resolved parent owner mode links
    case "$path" in
        /*) ;;
        *) die "GPU_TERMINAL_SETTINGS_FILE must be absolute: $path" ;;
    esac
    resolved="$(readlink -m -- "$path" 2>/dev/null)" \
        || die "could not resolve shared Kilix settings: $path"
    [ "$resolved" = "$path" ] \
        || die "shared Kilix settings must not contain symlinks or non-normal components: $path"
    parent="$(dirname "$path")"
    [ -d "$parent" ] && [ ! -L "$parent" ] \
        || die "shared Kilix settings parent is not a safe directory: $parent"
    owner="$(stat -c '%u' -- "$parent" 2>/dev/null)" \
        || die "could not inspect shared Kilix settings parent: $parent"
    mode="$(stat -c '%a' -- "$parent" 2>/dev/null)" \
        || die "could not inspect shared Kilix settings parent mode: $parent"
    [ "$owner" = "$EUID" ] && (( (8#$mode & 8#22) == 0 )) \
        || die "shared Kilix settings parent must be user-owned and not group/world writable: $parent"
    if [ -e "$path" ] || [ -L "$path" ]; then
        [ -f "$path" ] && [ ! -L "$path" ] \
            || die "shared Kilix settings are not a regular file: $path"
        owner="$(stat -c '%u' -- "$path" 2>/dev/null)" \
            || die "could not inspect shared Kilix settings ownership: $path"
        mode="$(stat -c '%a' -- "$path" 2>/dev/null)" \
            || die "could not inspect shared Kilix settings mode: $path"
        links="$(stat -c '%h' -- "$path" 2>/dev/null)" \
            || die "could not inspect shared Kilix settings links: $path"
        [ "$owner" = "$EUID" ] && [ "$mode" = 600 ] && [ "$links" = 1 ] \
            || die "shared Kilix settings must be user-owned, mode 0600, with one hard link: $path"
    fi
}

begin_root_stack_snapshot() {
    local -a elevate=()
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    "${elevate[@]}" bash -s <<'ROOT_SNAPSHOT'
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
base=/var/lib/plebian-os
mkdir -p -- "$base"
[ -d "$base" ] && [ ! -L "$base" ] && [ "$(stat -c '%u' "$base")" = 0 ] || exit 2
mode="$(stat -c '%a' "$base")"
(( (8#$mode & 8#22) == 0 )) || exit 2
txn="$(mktemp -d "$base/update-rollback.XXXXXX")"
paths=(
    $PLEBIAN_OS_SBINDIR/plebian-os-provision
    $PLEBIAN_OS_SBINDIR/plebian-os-install-deps
    $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier
    $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime
    $PLEBIAN_OS_LIBEXECDIR/native_package.py
    $PLEBIAN_OS_LIBEXECDIR/native_state.py
    $PLEBIAN_OS_LIBEXECDIR/native_process.py
    $PLEBIAN_OS_LIBEXECDIR/native_runtime.py
    $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-passwd
    /etc/ssh/sshd_config.d/50-plebian-os-legacy-default.conf
    /etc/systemd/logind.conf.d/50-plebian-lid.conf
    /etc/systemd/logind.conf.d/.50-plebian-lid.conf.stage
    $PLEBIAN_OS_BINDIR/plebian-os-update
    $PLEBIAN_OS_BINDIR/plebian-os-select-closure
    $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver
    $PLEBIAN_OS_UNITDIR/plebian-os-firstboot.service
    $PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt
    $PLEBIAN_OS_DATADIR/VERSION
    $PLEBIAN_OS_DATADIR/ollama-release.env
    $PLEBIAN_OS_DATADIR/wallpapers/plebian-os.png
    $PLEBIAN_OS_NOTICEDIR/installer/ATTRIBUTION.md
    $PLEBIAN_OS_NOTICEDIR/COPYING.GPL-2
    /etc/lightdm/lightdm-gtk-greeter.conf.d/50-plebian-os.conf
    /usr/local/bin/pleb-session
    /usr/local/bin/pleb-lock
    /usr/local/lib/pleb/displays.py
    /usr/local/lib/pleb/capture_sources.py
    /usr/local/lib/pleb/capture_registry.py
    /usr/local/lib/pleb/capture_session.py
    /usr/local/lib/pleb/capture_screenshot.py
    /usr/local/lib/pleb/capture_worker.py
    /usr/local/lib/pleb/capture_portal.py
    /usr/local/lib/pleb/capture_transport.so
    /usr/local/share/xdg-desktop-portal/portals/pleb.portal
    /usr/local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.pleb.service
    /etc/xdg-desktop-portal/pleb-portals.conf
    /etc/xdg/mimeapps.list
    /etc/wireplumber/wireplumber.conf.d/50pleb-video-only.conf
    /etc/systemd/user/pipewire-pulse.service
    /etc/systemd/user/pipewire-pulse.socket
    /usr/share/xsessions/pleb.desktop
    /usr/local/bin/kilix
    /usr/local/bin/kilix-waydroid
    /usr/local/lib/kilix-waydroid/kilix_waydroid/__init__.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/__main__.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/cli.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/first_use.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/runtime.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/sdk.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/system.py
    /usr/local/share/kilix-waydroid/source.tar
    /usr/local/share/kilix-waydroid/provenance.env
    /usr/lib/plebian-os/waydroid/plebian-os-waydroid-setup
    /usr/lib/plebian-os/waydroid/waydroid-closure.env
    /usr/lib/plebian-os/waydroid/waydroid-closure.sha256
    /usr/local/bin/kilix-settings
    /usr/local/bin/kilix-temps
    /usr/local/bin/tmux-tui
    /usr/local/bin/tb
    /usr/local/bin/kilix-tts
    /usr/local/bin/kilix-stt
    /usr/local/bin/pleb
    /usr/local/share/doc/pleb/RECOVERY.md
    /usr/local/share/pleb/openbox/rc.xml
    /usr/local/share/themes/Smoke/xfce-notify-4.0/gtk.css
    /etc/pleb/session.env
    /usr/local/bin/uv
    /usr/local/bin/uvx
    /var/lib/plebian-os/packages.list
    /var/lib/plebian-os/versions.env
    /var/lib/plebian-os/apt-sources.list
    /etc/systemd/system/kilix-private-bus-supervisor@.service
    /usr/share/polkit-1/rules.d/90-kilix-private-bus.rules
    /usr/local/lib/pleb/screensaver.py
    /usr/local/lib/pleb/.screensaver.py.new
    /usr/local/lib/pleb/session-bin/xdg-screensaver
    /usr/local/lib/pleb/session-bin/.xdg-screensaver.new
)
managed_dirs=(
    /usr/local/lib
    /usr/local/lib/pleb
    /usr/lib/plebian-os
    /usr/lib/plebian-os/waydroid
    /usr/local/lib/kilix-waydroid
    /usr/local/lib/kilix-waydroid/kilix_waydroid
    /usr/local/share/kilix-waydroid
    /usr/local/share/xdg-desktop-portal
    /usr/local/share/xdg-desktop-portal/portals
    /usr/local/share/dbus-1
    /usr/local/share/dbus-1/services
    /etc/xdg-desktop-portal
    /etc/xdg
    /etc/wireplumber
    /etc/wireplumber/wireplumber.conf.d
    /etc/systemd/user
    $PLEBIAN_OS_PAYLOADDIR
    $PLEBIAN_OS_LIBEXECDIR
    $PLEBIAN_OS_DATADIR
    $PLEBIAN_OS_DATADIR/wallpapers
    /usr/local/share/doc
    $PLEBIAN_OS_NOTICEDIR
    $PLEBIAN_OS_NOTICEDIR/installer
    /usr/local/share/doc/pleb
    /etc/lightdm/lightdm-gtk-greeter.conf.d
    /etc/ssh/sshd_config.d
    /etc/systemd/logind.conf.d
    /usr/local/share/pleb
    /usr/local/share/pleb/openbox
    /usr/local/share/themes
    /usr/local/share/themes/Smoke
    /usr/local/share/themes/Smoke/xfce-notify-4.0
    /etc/pleb
    /usr/local/lib/pleb/session-bin
)
# Keep Zell's keys separate from the older numeric snapshot layout, including
# snapshots made before Zell was managed by the updater.
zell_paths=(
    /usr/local/bin/zell
    /usr/local/share/kilix-zell
    $PLEBIAN_OS_SBINDIR/install-zell-runtime.py
    $PLEBIAN_OS_DATADIR/zell-runtime.json
    $PLEBIAN_OS_PAYLOADDIR/zell-0.1.1-x86_64.tar.xz
    /usr/local/lib/systemd/user/kilix-secrets.service
    /usr/local/lib/systemd/user/kilix-secrets.socket
)
zell_dirs=(
    /usr/local/bin
    /usr/local/lib/systemd
    /usr/local/lib/systemd/user
)
# Named keys keep recovery of snapshots from older updaters unchanged. Zell
# already owns the two shared user units; record each destination only once.
secrets_paths=(
    /usr/local/bin/kilix-secrets
    /usr/local/bin/kilix-secretsd
    /usr/local/include/kilix_secrets.h
    /usr/local/lib/libkilix-secrets.a
    /usr/local/lib/libkilix-secrets.so.0
    /usr/local/lib/libkilix-secrets.so
    /usr/local/lib/pkgconfig/kilix-secrets.pc
    /usr/local/share/doc/kilix-secrets/DEPENDENCIES.md
    /usr/local/share/doc/kilix-secrets/F113-CUSTODY-INTERFACE.md
    /usr/local/share/doc/kilix-secrets/LICENSE
    /usr/local/share/doc/kilix-secrets/THIRD_PARTY_NOTICES.md
    /usr/local/share/kilix-secrets/source.tar
    /usr/local/share/kilix-secrets/provenance.env
    /etc/systemd/user/sockets.target.wants/kilix-secrets.socket
)
secrets_dirs=(
    /usr/local/include
    /usr/local/lib/pkgconfig
    /usr/local/share/doc/kilix-secrets
    /usr/local/share/kilix-secrets
    /etc/systemd/user/sockets.target.wants
)
path_keys=("${!paths[@]}")
dir_keys=()
for i in "${!managed_dirs[@]}"; do dir_keys+=("dir.$i"); done
for i in "${!zell_paths[@]}"; do
    paths+=("${zell_paths[$i]}")
    path_keys+=("zell.$i")
done
for i in "${!zell_dirs[@]}"; do
    managed_dirs+=("${zell_dirs[$i]}")
    dir_keys+=("zell-dir.$i")
done
for i in "${!secrets_paths[@]}"; do
    paths+=("${secrets_paths[$i]}")
    path_keys+=("secrets.$i")
done
for i in "${!secrets_dirs[@]}"; do
    managed_dirs+=("${secrets_dirs[$i]}")
    dir_keys+=("secrets-dir.$i")
done
# Named keys preserve the numeric layout of pre-notification snapshots.
paths+=(/usr/local/lib/pleb/notification_center.py /usr/local/lib/pleb/.notification_center.py.new)
path_keys+=(notifications.0 notifications.1)
paths+=($PLEBIAN_OS_SBINDIR/plebian-os-ssh-server)
path_keys+=(ssh-server.0)
cleanup() {
    rc=$?
    trap - EXIT
    [ "$rc" -eq 0 ] || rm -rf -- "$txn"
    exit "$rc"
}
trap cleanup EXIT
mkdir "$txn/items"
for dir in / /usr "$PLEBIAN_OS_BINDIR" "$PLEBIAN_OS_SBINDIR" /usr/libexec /usr/share \
    /usr/lib /usr/lib/systemd "$PLEBIAN_OS_UNITDIR" /usr/local /usr/local/share \
    /etc /etc/lightdm /etc/systemd /var /var/lib /var/lib/plebian-os; do
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] \
        || exit 2
    dir_mode="$(stat -c '%a' "$dir")"
    (( (8#$dir_mode & 8#22) == 0 )) || exit 2
done
if [ -e /etc/ssh ] || [ -L /etc/ssh ]; then
    [ -d /etc/ssh ] && [ ! -L /etc/ssh ] \
        && [ "$(stat -c '%u' /etc/ssh)" = 0 ] || exit 2
    ssh_mode="$(stat -c '%a' /etc/ssh)"
    (( (8#$ssh_mode & 8#22) == 0 )) || exit 2
fi
for i in "${!managed_dirs[@]}"; do
    dir="${managed_dirs[$i]}"
    if [ -e "$dir" ] || [ -L "$dir" ]; then
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] \
            || exit 2
        dir_mode="$(stat -c '%a' "$dir")"
        (( (8#$dir_mode & 8#22) == 0 )) \
            && (( (8#$dir_mode & 8#1) != 0 )) || exit 2
        : >"$txn/${dir_keys[$i]}.present"
    fi
done
for i in "${!paths[@]}"; do
    if [ -e "${paths[$i]}" ] || [ -L "${paths[$i]}" ]; then
        : >"$txn/${path_keys[$i]}.present"
        cp -a -- "${paths[$i]}" "$txn/items/${path_keys[$i]}"
    fi
done
: >"$txn/zell-runtime"
: >"$txn/zell-usr-sbin"
: >"$txn/kilix-secrets"
: >"$txn/pleb-notifications"
: >"$txn/ssh-server-helper"
printf '%s\n' "$txn"
ROOT_SNAPSHOT
}

validate_root_transaction_dir() {
    case "$1" in
        /var/lib/plebian-os/update-rollback.*) ;;
        *) return 1 ;;
    esac
}

restore_root_stack_snapshot() {
    local root_txn="$1"
    local -a elevate=()
    validate_root_transaction_dir "$root_txn" || return 1
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    "${elevate[@]}" bash -s -- "$root_txn" <<'ROOT_RESTORE'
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
txn="$1"
case "$txn" in /var/lib/plebian-os/update-rollback.*) ;; *) exit 2 ;; esac
[ -d "$txn" ] && [ ! -L "$txn" ] && [ "$(stat -c '%u' "$txn")" = 0 ] || exit 2
mode="$(stat -c '%a' "$txn")"
(( (8#$mode & 8#077) == 0 )) || exit 2
for dir in / /usr "$PLEBIAN_OS_BINDIR" "$PLEBIAN_OS_SBINDIR" /usr/libexec /usr/share \
    /usr/lib /usr/lib/systemd "$PLEBIAN_OS_UNITDIR" /usr/local /usr/local/share \
    /etc /etc/lightdm /etc/systemd /var /var/lib /var/lib/plebian-os; do
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] \
        || exit 2
    dir_mode="$(stat -c '%a' "$dir")"
    (( (8#$dir_mode & 8#22) == 0 )) || exit 2
done
if [ -e /etc/ssh ] || [ -L /etc/ssh ]; then
    [ -d /etc/ssh ] && [ ! -L /etc/ssh ] \
        && [ "$(stat -c '%u' /etc/ssh)" = 0 ] || exit 2
    ssh_mode="$(stat -c '%a' /etc/ssh)"
    (( (8#$ssh_mode & 8#22) == 0 )) || exit 2
fi
paths=(
    $PLEBIAN_OS_SBINDIR/plebian-os-provision
    $PLEBIAN_OS_SBINDIR/plebian-os-install-deps
    $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier
    $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime
    $PLEBIAN_OS_LIBEXECDIR/native_package.py
    $PLEBIAN_OS_LIBEXECDIR/native_state.py
    $PLEBIAN_OS_LIBEXECDIR/native_process.py
    $PLEBIAN_OS_LIBEXECDIR/native_runtime.py
    $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-passwd
    /etc/ssh/sshd_config.d/50-plebian-os-legacy-default.conf
    /etc/systemd/logind.conf.d/50-plebian-lid.conf
    /etc/systemd/logind.conf.d/.50-plebian-lid.conf.stage
    $PLEBIAN_OS_BINDIR/plebian-os-update
    $PLEBIAN_OS_BINDIR/plebian-os-select-closure
    $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver
    $PLEBIAN_OS_UNITDIR/plebian-os-firstboot.service
    $PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt
    $PLEBIAN_OS_DATADIR/VERSION
    $PLEBIAN_OS_DATADIR/ollama-release.env
    $PLEBIAN_OS_DATADIR/wallpapers/plebian-os.png
    $PLEBIAN_OS_NOTICEDIR/installer/ATTRIBUTION.md
    $PLEBIAN_OS_NOTICEDIR/COPYING.GPL-2
    /etc/lightdm/lightdm-gtk-greeter.conf.d/50-plebian-os.conf
    /usr/local/bin/pleb-session
    /usr/local/bin/pleb-lock
    /usr/local/lib/pleb/displays.py
    /usr/local/lib/pleb/capture_sources.py
    /usr/local/lib/pleb/capture_registry.py
    /usr/local/lib/pleb/capture_session.py
    /usr/local/lib/pleb/capture_screenshot.py
    /usr/local/lib/pleb/capture_worker.py
    /usr/local/lib/pleb/capture_portal.py
    /usr/local/lib/pleb/capture_transport.so
    /usr/local/share/xdg-desktop-portal/portals/pleb.portal
    /usr/local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.pleb.service
    /etc/xdg-desktop-portal/pleb-portals.conf
    /etc/xdg/mimeapps.list
    /etc/wireplumber/wireplumber.conf.d/50pleb-video-only.conf
    /etc/systemd/user/pipewire-pulse.service
    /etc/systemd/user/pipewire-pulse.socket
    /usr/share/xsessions/pleb.desktop
    /usr/local/bin/kilix
    /usr/local/bin/kilix-waydroid
    /usr/local/lib/kilix-waydroid/kilix_waydroid/__init__.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/__main__.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/cli.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/first_use.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/runtime.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/sdk.py
    /usr/local/lib/kilix-waydroid/kilix_waydroid/system.py
    /usr/local/share/kilix-waydroid/source.tar
    /usr/local/share/kilix-waydroid/provenance.env
    /usr/lib/plebian-os/waydroid/plebian-os-waydroid-setup
    /usr/lib/plebian-os/waydroid/waydroid-closure.env
    /usr/lib/plebian-os/waydroid/waydroid-closure.sha256
    /usr/local/bin/kilix-settings
    /usr/local/bin/kilix-temps
    /usr/local/bin/tmux-tui
    /usr/local/bin/tb
    /usr/local/bin/kilix-tts
    /usr/local/bin/kilix-stt
    /usr/local/bin/pleb
    /usr/local/share/doc/pleb/RECOVERY.md
    /usr/local/share/pleb/openbox/rc.xml
    /usr/local/share/themes/Smoke/xfce-notify-4.0/gtk.css
    /etc/pleb/session.env
    /usr/local/bin/uv
    /usr/local/bin/uvx
    /var/lib/plebian-os/packages.list
    /var/lib/plebian-os/versions.env
    /var/lib/plebian-os/apt-sources.list
    /etc/systemd/system/kilix-private-bus-supervisor@.service
    /usr/share/polkit-1/rules.d/90-kilix-private-bus.rules
    /usr/local/lib/pleb/screensaver.py
    /usr/local/lib/pleb/.screensaver.py.new
    /usr/local/lib/pleb/session-bin/xdg-screensaver
    /usr/local/lib/pleb/session-bin/.xdg-screensaver.new
)
managed_dirs=(
    /usr/local/lib
    /usr/local/lib/pleb
    /usr/lib/plebian-os
    /usr/lib/plebian-os/waydroid
    /usr/local/lib/kilix-waydroid
    /usr/local/lib/kilix-waydroid/kilix_waydroid
    /usr/local/share/kilix-waydroid
    /usr/local/share/xdg-desktop-portal
    /usr/local/share/xdg-desktop-portal/portals
    /usr/local/share/dbus-1
    /usr/local/share/dbus-1/services
    /etc/xdg-desktop-portal
    /etc/xdg
    /etc/wireplumber
    /etc/wireplumber/wireplumber.conf.d
    /etc/systemd/user
    $PLEBIAN_OS_PAYLOADDIR
    $PLEBIAN_OS_LIBEXECDIR
    $PLEBIAN_OS_DATADIR
    $PLEBIAN_OS_DATADIR/wallpapers
    /usr/local/share/doc
    $PLEBIAN_OS_NOTICEDIR
    $PLEBIAN_OS_NOTICEDIR/installer
    /usr/local/share/doc/pleb
    /etc/lightdm/lightdm-gtk-greeter.conf.d
    /etc/ssh/sshd_config.d
    /etc/systemd/logind.conf.d
    /usr/local/share/pleb
    /usr/local/share/pleb/openbox
    /usr/local/share/themes
    /usr/local/share/themes/Smoke
    /usr/local/share/themes/Smoke/xfce-notify-4.0
    /etc/pleb
    /usr/local/lib/pleb/session-bin
)
# Keep Zell's keys separate from the older numeric snapshot layout, including
# snapshots made before Zell was managed by the updater.
zell_paths=(
    /usr/local/bin/zell
    /usr/local/share/kilix-zell
    $PLEBIAN_OS_SBINDIR/install-zell-runtime.py
    $PLEBIAN_OS_DATADIR/zell-runtime.json
    $PLEBIAN_OS_PAYLOADDIR/zell-0.1.1-x86_64.tar.xz
    /usr/local/lib/systemd/user/kilix-secrets.service
    /usr/local/lib/systemd/user/kilix-secrets.socket
)
zell_dirs=(
    /usr/local/bin
    /usr/local/lib/systemd
    /usr/local/lib/systemd/user
)
secrets_paths=(
    /usr/local/bin/kilix-secrets
    /usr/local/bin/kilix-secretsd
    /usr/local/include/kilix_secrets.h
    /usr/local/lib/libkilix-secrets.a
    /usr/local/lib/libkilix-secrets.so.0
    /usr/local/lib/libkilix-secrets.so
    /usr/local/lib/pkgconfig/kilix-secrets.pc
    /usr/local/share/doc/kilix-secrets/DEPENDENCIES.md
    /usr/local/share/doc/kilix-secrets/F113-CUSTODY-INTERFACE.md
    /usr/local/share/doc/kilix-secrets/LICENSE
    /usr/local/share/doc/kilix-secrets/THIRD_PARTY_NOTICES.md
    /usr/local/share/kilix-secrets/source.tar
    /usr/local/share/kilix-secrets/provenance.env
    /etc/systemd/user/sockets.target.wants/kilix-secrets.socket
)
secrets_dirs=(
    /usr/local/include
    /usr/local/lib/pkgconfig
    /usr/local/share/doc/kilix-secrets
    /usr/local/share/kilix-secrets
    /etc/systemd/user/sockets.target.wants
)
path_keys=("${!paths[@]}")
dir_keys=()
for i in "${!managed_dirs[@]}"; do dir_keys+=("dir.$i"); done
if [ -f "$txn/zell-runtime" ]; then
    # Previous Zell snapshots recorded a different helper and directory layout.
    [ -f "$txn/zell-usr-sbin" ] || {
        echo "Zell snapshot predates the helper move. Use its matching updater for recovery." >&2
        exit 2
    }
    for dir in /usr/local/lib "$PLEBIAN_OS_DATADIR" "$PLEBIAN_OS_PAYLOADDIR" "${zell_dirs[@]}"; do
        if [ -e "$dir" ] || [ -L "$dir" ]; then
            [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] || exit 2
            dir_mode="$(stat -c '%a' "$dir")"
            (( (8#$dir_mode & 8#22) == 0 )) && (( (8#$dir_mode & 8#1) != 0 )) || exit 2
        fi
    done
    for i in "${!zell_paths[@]}"; do
        paths+=("${zell_paths[$i]}")
        path_keys+=("zell.$i")
    done
    for i in "${!zell_dirs[@]}"; do
        managed_dirs+=("${zell_dirs[$i]}")
        dir_keys+=("zell-dir.$i")
    done
fi
if [ -f "$txn/kilix-secrets" ]; then
    for dir in /usr/local/share/doc /etc/systemd/user "${secrets_dirs[@]}"; do
        if [ -e "$dir" ] || [ -L "$dir" ]; then
            [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] || exit 2
            dir_mode="$(stat -c '%a' "$dir")"
            (( (8#$dir_mode & 8#22) == 0 )) && (( (8#$dir_mode & 8#1) != 0 )) || exit 2
        fi
    done
    for i in "${!secrets_paths[@]}"; do
        paths+=("${secrets_paths[$i]}")
        path_keys+=("secrets.$i")
    done
    for i in "${!secrets_dirs[@]}"; do
        managed_dirs+=("${secrets_dirs[$i]}")
        dir_keys+=("secrets-dir.$i")
    done
fi
if [ -f "$txn/pleb-notifications" ]; then
    paths+=(/usr/local/lib/pleb/notification_center.py /usr/local/lib/pleb/.notification_center.py.new)
    path_keys+=(notifications.0 notifications.1)
fi
# A snapshot from before 0.2.3's SSH server helper never recorded it.
if [ -f "$txn/ssh-server-helper" ]; then
    paths+=($PLEBIAN_OS_SBINDIR/plebian-os-ssh-server)
    path_keys+=(ssh-server.0)
fi
new_paths=()
cleanup_new() {
    local path cleanup_failed=0
    for path in "${new_paths[@]:-}"; do
        if [ -n "$path" ]; then
            rm -rf -- "$path" || cleanup_failed=1
        fi
    done
    return "$cleanup_failed"
}
trap cleanup_new EXIT
# Prepare every old object beside its destination before changing any path.
for i in "${!paths[@]}"; do
    [ -f "$txn/${path_keys[$i]}.present" ] || continue
    dest="${paths[$i]}"
    mkdir -p -- "$(dirname "$dest")"
    new="$(dirname "$dest")/.$(basename "$dest").plebian-os-restore.$$"
    cp -a -- "$txn/items/${path_keys[$i]}" "$new"
    new_paths[$i]="$new"
done
for i in "${!paths[@]}"; do
    dest="${paths[$i]}"
    if [ -f "$txn/${path_keys[$i]}.present" ]; then
        # A populated runtime directory cannot be replaced by mv -T. Its old
        # tree is fully staged above and remains in the recovery snapshot.
        if [ "$dest" = /usr/local/share/kilix-zell ] && [ -d "$dest" ] && [ ! -L "$dest" ]; then
            rm -rf -- "$dest"
        fi
        mv -fT -- "${new_paths[$i]}" "$dest"
        new_paths[$i]=""
    else
        rm -rf -- "$dest"
    fi
done
for ((i=${#managed_dirs[@]}-1; i>=0; i--)); do
    [ -f "$txn/${dir_keys[$i]}.present" ] && continue
    dir="${managed_dirs[$i]}"
    if [ -d "$dir" ] && [ ! -L "$dir" ]; then
        rmdir -- "$dir"
    elif [ -e "$dir" ] || [ -L "$dir" ]; then
        exit 1
    fi
done
if [ -x /usr/sbin/sshd ] && [ -f /etc/ssh/sshd_config ] \
        && [ ! -L /etc/ssh/sshd_config ]; then
    /usr/sbin/sshd -t -f /etc/ssh/sshd_config || exit 1
    if systemctl is-active --quiet ssh.service; then
        systemctl reload ssh.service || exit 1
    fi
fi
systemctl daemon-reload
[ ! -f "$txn/kilix-secrets-installed" ] || ldconfig
trap - EXIT
cleanup_new
ROOT_RESTORE
}

remove_root_stack_snapshot() {
    local root_txn="$1"
    local -a elevate=()
    validate_root_transaction_dir "$root_txn" || return 1
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    "${elevate[@]}" bash -s -- "$root_txn" <<'ROOT_CLEAN'
set -euo pipefail
txn="$1"
case "$txn" in /var/lib/plebian-os/update-rollback.*) ;; *) exit 2 ;; esac
[ -d "$txn" ] && [ ! -L "$txn" ] && [ "$(stat -c '%u' "$txn")" = 0 ] || exit 2
mode="$(stat -c '%a' "$txn")"
(( (8#$mode & 8#077) == 0 )) || exit 2
rm -rf -- "$txn"
ROOT_CLEAN
}

restore_stack_checkout() {
    local dir="$1" key="$2" label="$3" cleanliness="${4:-strict}"
    local existed head ref branch dirty log_file
    case "$cleanliness" in
        strict) ;;
        transaction-controlled)
            [ "${_STACK_KILIX_ROLLBACK_CONTROLLED:-0}" = 1 ] || return 1
            case "$dir" in "$KILIX_DIR"|"$KILIX_DIR"/*) ;; *) return 1 ;; esac
            ;;
        *) return 1 ;;
    esac
    existed="$(cat "$_STACK_TXN_DIR/$key.existed" 2>/dev/null || echo 0)"
    if [ "$existed" = 0 ]; then
        if [ -e "$dir" ] || [ -L "$dir" ]; then
            # It was created by this update. Move it out of the live location
            # but retain it with the recovery state in case anything external
            # wrote into it while the command was running.
            mv -- "$dir" "$_STACK_TXN_DIR/$key.created" || return 1
            _STACK_TXN_RETAIN=1
            warn "$label was newly created; preserved it at $_STACK_TXN_DIR/$key.created"
        fi
        return 0
    fi
    [ -d "$dir/.git" ] || [ -f "$dir/.git" ] || return 1
    dirty="$(git -C "$dir" status --porcelain --untracked-files=normal \
        --ignore-submodules=none 2>/dev/null)" \
        || return 1
    if [ -n "$dirty" ] && [ "$cleanliness" = strict ]; then
        warn "$label acquired local changes while the updater was running; preserving them and retaining recovery state"
        return 1
    fi
    head="$(cat "$_STACK_TXN_DIR/$key.head")"
    ref="$(cat "$_STACK_TXN_DIR/$key.ref")"
    # Never recurse: pleb sets submodule.recurse=true on Kilix, and a
    # recursive checkout that dies inside a submodule (an embedded gitdir with
    # linked worktrees cannot be relocated) stops after rewriting part of the
    # parent tree while HEAD stays on the target. Submodules are restored
    # afterwards, one by one, by restore_recorded_kilix_submodules.
    log_file="$_STACK_TXN_DIR/$key.restore.log"
    if [ -n "$ref" ]; then
        branch="${ref#refs/heads/}"
        git -C "$dir" -c submodule.recurse=false checkout "$branch" \
            >"$log_file" 2>&1 \
            && git -C "$dir" -c submodule.recurse=false reset --hard "$head" \
                >>"$log_file" 2>&1
    else
        git -C "$dir" -c submodule.recurse=false checkout --detach "$head" \
            >"$log_file" 2>&1 \
            && git -C "$dir" -c submodule.recurse=false reset --hard "$head" \
                >>"$log_file" 2>&1
    fi || {
        warn "could not return $label to $head; git said: $(tail -n 3 -- "$log_file" | tr '\n' ' ')"
        return 1
    }
}

kilix_submodule_was_recorded() {
    local wanted="$1" count index key recorded
    count="$(cat "$_STACK_TXN_DIR/kilix-submodule.count" 2>/dev/null)" \
        || return 2
    [[ "$count" =~ ^[0-9]+$ ]] || return 2
    for ((index=0; index<count; index++)); do
        key="$(printf 'kilix-submodule-%06d' "$index")"
        recorded="$(cat "$_STACK_TXN_DIR/$key.path" 2>/dev/null)" \
            || return 2
        [ "$recorded" = "$wanted" ] && return 0
    done
    return 1
}

deinit_new_kilix_submodules_in_repo() {
    local repo="$1" prefix="$2" entry metadata mode path full dirty child
    local recorded_rc
    git -C "$repo" ls-files --stage >/dev/null || return 1
    while IFS= read -r -d '' entry; do
        case "$entry" in *$'\t'*) ;; *) return 1 ;; esac
        metadata="${entry%%$'\t'*}"
        mode="${metadata%% *}"
        [ "$mode" = 160000 ] || continue
        path="${entry#*$'\t'}"
        if [ -n "$prefix" ]; then
            full="$prefix/$path"
        else
            full="$path"
        fi
        kilix_submodule_path_is_safe "$full" || return 1
        child="$KILIX_DIR/$full"
        if [ -d "$child/.git" ] || [ -f "$child/.git" ]; then
            deinit_new_kilix_submodules_in_repo "$child" "$full" || return 1
        fi
        if kilix_submodule_was_recorded "$full"; then
            continue
        else
            recorded_rc=$?
            [ "$recorded_rc" = 1 ] || return 1
        fi
        if [ -d "$child/.git" ] || [ -f "$child/.git" ]; then
            dirty="$(git -C "$child" status --porcelain \
                --untracked-files=normal --ignore-submodules=none \
                2>/dev/null)" || return 1
            if [ -n "$dirty" ]; then
                warn "new Kilix submodule $full acquired local changes; refusing to deinitialize it"
                return 1
            fi
        elif [ -e "$child" ] || [ -L "$child" ]; then
            [ -d "$child" ] && [ ! -L "$child" ] \
                && [ -z "$(find "$child" -mindepth 1 -maxdepth 1 -print -quit)" ] \
                || return 1
        fi
        git -C "$repo" submodule deinit -f -- "$path" >/dev/null 2>&1 \
            || return 1
        if [ -d "$child" ] && [ ! -L "$child" ]; then
            rmdir -- "$child" || return 1
        elif [ -e "$child" ] || [ -L "$child" ]; then
            return 1
        fi
    done < <(git -C "$repo" ls-files --stage -z)
}

deinit_new_kilix_submodules() {
    local dirty
    dirty="$(git -C "$KILIX_DIR" status --porcelain \
        --untracked-files=normal --ignore-submodules=none \
        2>/dev/null)" || return 1
    if [ -n "$dirty" ]; then
        warn "Kilix acquired local changes while the updater was running; refusing to deinitialize submodules"
        return 1
    fi
    deinit_new_kilix_submodules_in_repo "$KILIX_DIR" ""
}

restore_recorded_kilix_submodules() {
    local count index key path parent name state repo dir mode dirty
    count="$(cat "$_STACK_TXN_DIR/kilix-submodule.count" 2>/dev/null)" \
        || return 1
    [[ "$count" =~ ^[0-9]+$ ]] || return 1
    for ((index=0; index<count; index++)); do
        key="$(printf 'kilix-submodule-%06d' "$index")"
        path="$(cat "$_STACK_TXN_DIR/$key.path")" || return 1
        parent="$(cat "$_STACK_TXN_DIR/$key.parent")" || return 1
        name="$(cat "$_STACK_TXN_DIR/$key.name")" || return 1
        state="$(cat "$_STACK_TXN_DIR/$key.worktree")" || return 1
        kilix_submodule_path_is_safe "$path" || return 1
        if [ -n "$parent" ]; then
            repo="$KILIX_DIR/$parent"
        else
            repo="$KILIX_DIR"
        fi
        [ -d "$repo/.git" ] || [ -f "$repo/.git" ] || return 1
        mode="$(git -C "$repo" ls-files --stage -- "$name" 2>/dev/null \
            | awk 'NR == 1 { print $1 }')"
        [ "$mode" = 160000 ] || return 1
        dir="$KILIX_DIR/$path"
        case "$state" in
            initialized)
                git -C "$repo" submodule sync -- "$name" >/dev/null 2>&1 \
                    || return 1
                git -C "$repo" -c submodule.recurse=false \
                    submodule update --init -- "$name" >/dev/null 2>&1 \
                    || return 1
                restore_stack_checkout "$dir" "$key" \
                    "Kilix submodule $path" transaction-controlled || return 1
                ;;
            absent|empty)
                if [ -d "$dir/.git" ] || [ -f "$dir/.git" ]; then
                    dirty="$(git -C "$dir" status --porcelain \
                        --untracked-files=normal --ignore-submodules=none \
                        2>/dev/null)" || return 1
                    [ -z "$dirty" ] || return 1
                    git -C "$repo" submodule deinit -f -- "$name" \
                        >/dev/null 2>&1 || return 1
                fi
                if [ "$state" = absent ]; then
                    if [ -d "$dir" ] && [ ! -L "$dir" ]; then
                        rmdir -- "$dir" || return 1
                    elif [ -e "$dir" ] || [ -L "$dir" ]; then
                        return 1
                    fi
                else
                    if [ ! -e "$dir" ]; then
                        mkdir -p -- "$dir" || return 1
                    fi
                    [ -d "$dir" ] && [ ! -L "$dir" ] \
                        && [ -z "$(find "$dir" -mindepth 1 -maxdepth 1 -print -quit)" ] \
                        || return 1
                fi
                ;;
            *) return 1 ;;
        esac
    done
}

restore_stack_path() {
    local path="$1" key="$2" kind="${3:-tree}" tmp
    if [ "$kind" = file ]; then
        [ ! -d "$path" ] || [ -L "$path" ] || return 1
        if [ -f "$_STACK_TXN_DIR/$key.present" ]; then
            mkdir -p -- "$(dirname "$path")" || return 1
            tmp="$(mktemp "${path}.restore.XXXXXX")" || return 1
            rm -f -- "$tmp" || return 1
            if ! cp -a -- "$_STACK_TXN_DIR/$key" "$tmp" \
                || ! mv -Tf -- "$tmp" "$path"; then
                rm -f -- "$tmp"
                return 1
            fi
        else
            rm -f -- "$path" || return 1
        fi
    else
        rm -rf -- "$path" || return 1
        if [ -f "$_STACK_TXN_DIR/$key.present" ]; then
            mkdir -p -- "$(dirname "$path")" || return 1
            cp -a -- "$_STACK_TXN_DIR/$key" "$path" || return 1
        fi
    fi
}

# The optional program and all product data are separate. Retain code generations
# as recovery residue; the transaction restores only the exact selection record.
# Hold the same directory flock used by the host through snapshot, mutation and
# rollback, so an active private window cannot race an OS update.
acquire_voicebox_delivery_lock() {
    local root="$KILIX_DATA_HOME/voicebox"
    [ -d "$root" ] || [ -n "${KILIX_VOICEBOX_PACKAGE:-}" ] || return 0
    /usr/bin/python3 -I -B "$KILIX_DIR/config/kilix_sdk/voicebox.py" lockcheck --root "$root" \
        || die "Voicebox delivery root refused"
    exec {KILIX_VOICEBOX_TRANSACTION_FD}<"$root"
    export KILIX_VOICEBOX_TRANSACTION_FD
    flock -n -x "$KILIX_VOICEBOX_TRANSACTION_FD" \
        || die "Voicebox is in use; close its private tab before updating"
    /usr/bin/python3 -I -B "$KILIX_DIR/config/kilix_sdk/voicebox.py" lockcheck --root "$root" \
        || die "Voicebox transaction root changed"
}

install_optional_voicebox_update() {
    local package="${KILIX_VOICEBOX_PACKAGE:-}" digest="${KILIX_VOICEBOX_PACKAGE_SHA256:-}"
    [ -n "$package$digest" ] || return 0
    [[ "$package" == /* && "$digest" =~ ^[0-9a-f]{64}$ ]] \
        || die "Voicebox requires an explicit absolute offline package and SHA256"
    [ -f "$package" ] && [ ! -L "$package" ] || die "Voicebox offline package is unavailable"
    /usr/bin/python3 -I -B "$KILIX_DIR/config/kilix_sdk/voicebox.py" update \
        --root "$KILIX_DATA_HOME/voicebox" --package "$package" --sha256 "$digest" \
        || die "optional Voicebox update refused"
}

validate_kilix_fork_stamp_path() {
    local stamp="$KILIX_STATE_DIRECTORY/fork-built-ref" owner mode links
    if [ -e "$stamp" ] || [ -L "$stamp" ]; then
        [ -f "$stamp" ] && [ ! -L "$stamp" ] \
            || die "refusing unsafe Kilix fork-build stamp: $stamp"
        owner="$(stat -c '%u' -- "$stamp" 2>/dev/null)" \
            || die "could not inspect Kilix fork-build stamp: $stamp"
        [ "$owner" = "$EUID" ] \
            || die "Kilix fork-build stamp is not owned by the updating user: $stamp"
        mode="$(stat -c '%a' -- "$stamp" 2>/dev/null)" \
            || die "could not inspect Kilix fork-build stamp mode: $stamp"
        [ "$mode" = 600 ] \
            || die "Kilix fork-build stamp must have mode 0600: $stamp"
        links="$(stat -c '%h' -- "$stamp" 2>/dev/null)" \
            || die "could not inspect Kilix fork-build stamp links: $stamp"
        [ "$links" = 1 ] \
            || die "Kilix fork-build stamp must have exactly one hard link: $stamp"
    fi
}

validate_legacy_kilix_fork_stamp_path() {
    local stamp="$PLEB_STATE_HOME/kilix-fork-built-ref" owner links
    if [ -e "$stamp" ] || [ -L "$stamp" ]; then
        [ -f "$stamp" ] && [ ! -L "$stamp" ] \
            || die "refusing unsafe legacy Pleb-side Kilix fork stamp: $stamp"
        owner="$(stat -c '%u' -- "$stamp" 2>/dev/null)" \
            || die "could not inspect legacy Pleb-side Kilix fork stamp: $stamp"
        [ "$owner" = "$EUID" ] \
            || die "legacy Pleb-side Kilix fork stamp is not owned by the updating user: $stamp"
        links="$(stat -c '%h' -- "$stamp" 2>/dev/null)" \
            || die "could not inspect legacy Pleb-side Kilix fork stamp links: $stamp"
        [ "$links" = 1 ] \
            || die "legacy Pleb-side Kilix fork stamp must have exactly one hard link: $stamp"
    fi
}

kilix_generation_entry_identity() {
    local path="$1" output="$2" device inode target
    if [ -L "$path" ]; then
        target="$(readlink -- "$path")" || return 1
        [[ "$target" =~ ^generations/build\.[A-Za-z0-9]+$ ]] || return 1
        kilix_generation_target_is_contained "$target" || return 1
        device="$(stat -c '%d' -- "$path")" || return 1
        inode="$(stat -c '%i' -- "$path")" || return 1
        printf 'symlink\t%s\t%s\t%s\n' "$device" "$inode" "$target" >"$output"
    elif [ -d "$path" ]; then
        device="$(stat -c '%d' -- "$path")" || return 1
        inode="$(stat -c '%i' -- "$path")" || return 1
        printf 'directory\t%s\t%s\n' "$device" "$inode" >"$output"
    elif [ -e "$path" ]; then
        return 1
    else
        printf '%s\n' absent >"$output"
    fi
}

kilix_generation_target_is_contained() {
    local target="$1" build_root candidate candidate_root
    [[ "$target" =~ ^generations/build\.[A-Za-z0-9]+$ ]] || return 1
    candidate="$KILIX_BUILD_DIRECTORY/$target"
    [ -d "$candidate" ] && [ ! -L "$candidate" ] || return 1
    build_root="$(cd "$KILIX_BUILD_DIRECTORY" && pwd -P)" || return 1
    candidate_root="$(cd "$candidate" && pwd -P)" || return 1
    [ "$candidate_root" = "$build_root/$target" ]
}

kilix_generation_target() {
    local entry="$1" target
    [ -L "$entry" ] || return 1
    target="$(readlink -- "$entry")" || return 1
    [[ "$target" =~ ^generations/build\.[A-Za-z0-9]+$ ]] || return 1
    printf '%s\n' "$target"
}

collect_unreferenced_kilix_generation() {
    local target="$1" link path owner
    [[ "$target" =~ ^generations/build\.[A-Za-z0-9]+$ ]] || return 1
    for link in current previous prepared; do
        if [ -L "$KILIX_BUILD_DIRECTORY/$link" ] \
            && [ "$(readlink -- "$KILIX_BUILD_DIRECTORY/$link")" = "$target" ]; then
            return 0
        fi
    done
    path="$KILIX_BUILD_DIRECTORY/$target"
    [ -e "$path" ] || [ -L "$path" ] || return 0
    kilix_generation_target_is_contained "$target" || return 1
    owner="$(stat -c '%u' -- "$path" 2>/dev/null)" || return 1
    [ "$owner" = "$EUID" ] || return 1
    rm -rf -- "$path"
}

# Where the outgoing Kilix generation waits while this transaction is in
# flight. The shape is a contract with the engine's generation collector
# (kilix build.sh, generation_target_is_referenced): a `.update-rollback.*`
# directory below the build directory holding entries named `*.entry`. A
# nested `kilix --build` reclaims every generation it cannot see a reference
# to, so parking anywhere else has the collector delete the generation this
# transaction is holding for its own rollback — which then restores `previous`
# onto a deleted target and leaves the machine unable to update at all.
# Changing either half of this without the other reintroduces exactly that.
KILIX_ENGINE_PARK_TEMPLATE=".update-rollback.XXXXXX"
KILIX_ENGINE_PARK_ENTRY="previous.entry"

kilix_engine_park_path() {
    local park
    park="$(cat "$_STACK_TXN_DIR/kilix-engine.park" 2>/dev/null || true)"
    [ -n "$park" ] || return 1
    [ "$(dirname "$park")" = "$KILIX_BUILD_DIRECTORY" ] || return 1
    [[ "$(basename "$park")" =~ ^\.update-rollback\.[A-Za-z0-9]+$ ]] || return 1
    printf '%s\n' "$park"
}

# A `previous` entry naming a generation that is no longer on disk references
# nothing: there is no state left to roll back to, only an entry that fails
# every safety check and stops all three update paths. Plebian-OS releases up
# to 0.1.8 parked outside the collector's contract, so a failed update that had
# rebuilt the engine could leave exactly that behind. Retire the stale entry
# instead of refusing, so the machine repairs itself on the next update rather
# than needing hand surgery in the build directory.
repair_dangling_kilix_previous_entry() {
    local previous="$KILIX_BUILD_DIRECTORY/previous" target
    [ -L "$previous" ] || return 0
    target="$(readlink -- "$previous")" || return 0
    [[ "$target" =~ ^generations/build\.[A-Za-z0-9]+$ ]] || return 0
    [ -e "$KILIX_BUILD_DIRECTORY/$target" ] && return 0
    warn "previous Kilix generation $target is gone; retiring the stale entry"
    rm -f -- "$previous" \
        || die "could not retire the stale Kilix previous generation entry: $previous"
}

snapshot_kilix_engine_generation() {
    local current="$KILIX_BUILD_DIRECTORY/current"
    local previous="$KILIX_BUILD_DIRECTORY/previous"
    repair_dangling_kilix_previous_entry
    kilix_generation_entry_identity "$current" \
        "$_STACK_TXN_DIR/kilix-engine.current.identity" \
        || die "refusing unsafe Kilix current generation entry: $current"
    kilix_generation_entry_identity "$previous" \
        "$_STACK_TXN_DIR/kilix-engine.previous.identity" \
        || die "refusing unsafe Kilix previous generation entry: $previous"
    if [ -L "$current" ]; then
        cp -a -- "$current" "$_STACK_TXN_DIR/kilix-engine.current.entry" \
            || die "could not snapshot the Kilix current generation entry"
    fi
    printf '%s\n' 0 >"$_STACK_TXN_DIR/kilix-engine.previous.parked"
}

begin_kilix_engine_mutation() {
    local previous="$KILIX_BUILD_DIRECTORY/previous" park
    if [ -e "$previous" ] || [ -L "$previous" ]; then
        park="$(mktemp -d "$KILIX_BUILD_DIRECTORY/$KILIX_ENGINE_PARK_TEMPLATE")" \
            || die "could not create Kilix generation rollback state"
        chmod 0700 -- "$park" \
            || die "could not protect Kilix generation rollback state"
        printf '%s\n' "$park" >"$_STACK_TXN_DIR/kilix-engine.park"
        mv -- "$previous" "$park/$KILIX_ENGINE_PARK_ENTRY" \
            || die "could not park the previous Kilix generation"
        printf '%s\n' 1 >"$_STACK_TXN_DIR/kilix-engine.previous.parked"
    fi
}

remove_kilix_generation_entry() {
    local entry="$1"
    if [ -d "$entry" ] && [ ! -L "$entry" ]; then
        rm -rf -- "$entry"
    elif [ -e "$entry" ] || [ -L "$entry" ]; then
        rm -f -- "$entry"
    fi
}

restore_kilix_engine_generation() {
    local current="$KILIX_BUILD_DIRECTORY/current"
    local previous="$KILIX_BUILD_DIRECTORY/previous"
    local old_current current_after previous_after park parked_entry parked
    local new_target=""
    old_current="$(cat "$_STACK_TXN_DIR/kilix-engine.current.identity")" \
        || return 1
    kilix_generation_entry_identity "$current" \
        "$_STACK_TXN_DIR/kilix-engine.current.after" || return 1
    current_after="$(cat "$_STACK_TXN_DIR/kilix-engine.current.after")" \
        || return 1
    if [ "$current_after" != "$old_current" ]; then
        new_target="$(kilix_generation_target "$current" 2>/dev/null || true)"
        if [ "$old_current" != absent ]; then
            kilix_generation_entry_identity "$previous" \
                "$_STACK_TXN_DIR/kilix-engine.previous.after" || return 1
            previous_after="$(cat "$_STACK_TXN_DIR/kilix-engine.previous.after")" \
                || return 1
            if [ "$previous_after" = "$old_current" ]; then
                remove_kilix_generation_entry "$current" || return 1
                mv -- "$previous" "$current" || return 1
            elif [ -L "$_STACK_TXN_DIR/kilix-engine.current.entry" ]; then
                remove_kilix_generation_entry "$current" || return 1
                cp -a -- "$_STACK_TXN_DIR/kilix-engine.current.entry" "$current" \
                    || return 1
            else
                return 1
            fi
        else
            remove_kilix_generation_entry "$current" || return 1
        fi
    fi
    parked="$(cat "$_STACK_TXN_DIR/kilix-engine.previous.parked" 2>/dev/null || echo 0)"
    if [ "$parked" = 1 ]; then
        park="$(kilix_engine_park_path)" || return 1
        parked_entry="$park/$KILIX_ENGINE_PARK_ENTRY"
        [ -e "$parked_entry" ] || [ -L "$parked_entry" ] || return 1
        [ ! -e "$previous" ] && [ ! -L "$previous" ] || return 1
        mv -- "$parked_entry" "$previous" || return 1
        rmdir -- "$park" || return 1
    else
        [ ! -e "$previous" ] && [ ! -L "$previous" ] || return 1
    fi
    [ -z "$new_target" ] \
        || collect_unreferenced_kilix_generation "$new_target" || return 1
}

commit_kilix_engine_generation() {
    local current="$KILIX_BUILD_DIRECTORY/current"
    local previous="$KILIX_BUILD_DIRECTORY/previous"
    local old_current current_after previous_after park parked_entry parked
    local retired_target=""
    old_current="$(cat "$_STACK_TXN_DIR/kilix-engine.current.identity")" \
        || return 1
    kilix_generation_entry_identity "$current" \
        "$_STACK_TXN_DIR/kilix-engine.current.commit" || return 1
    current_after="$(cat "$_STACK_TXN_DIR/kilix-engine.current.commit")" \
        || return 1
    parked="$(cat "$_STACK_TXN_DIR/kilix-engine.previous.parked" 2>/dev/null || echo 0)"
    if [ "$current_after" = "$old_current" ]; then
        if [ "$parked" = 1 ]; then
            park="$(kilix_engine_park_path)" || return 1
            [ ! -e "$previous" ] && [ ! -L "$previous" ] || return 1
            mv -- "$park/$KILIX_ENGINE_PARK_ENTRY" "$previous" \
                || return 1
            rmdir -- "$park" || return 1
        else
            [ ! -e "$previous" ] && [ ! -L "$previous" ] || return 1
        fi
        return 0
    fi
    if [ "$old_current" != absent ]; then
        kilix_generation_entry_identity "$previous" \
            "$_STACK_TXN_DIR/kilix-engine.previous.commit" || return 1
        previous_after="$(cat "$_STACK_TXN_DIR/kilix-engine.previous.commit")" \
            || return 1
        [ "$previous_after" = "$old_current" ] || return 1
    else
        [ ! -e "$previous" ] && [ ! -L "$previous" ] || return 1
    fi
    if [ "$parked" = 1 ]; then
        park="$(kilix_engine_park_path)" || return 1
        parked_entry="$park/$KILIX_ENGINE_PARK_ENTRY"
        retired_target="$(kilix_generation_target "$parked_entry" \
            2>/dev/null || true)"
        if ! remove_kilix_generation_entry "$parked_entry" \
            || ! rmdir -- "$park"; then
            warn "stack committed, but old Kilix generation recovery data remains at $park"
            return 0
        fi
        if [ -n "$retired_target" ] \
            && ! collect_unreferenced_kilix_generation "$retired_target"; then
            warn "stack committed, but superseded Kilix generation cleanup was incomplete: $retired_target"
        fi
    fi
}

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

# The package operation belongs to the enclosing OS transaction. Record a
# caller-chosen token BEFORE prepare; never infer ownership from another
# process's active journal. A failed outer rollback keeps the deployed helper.
NATIVE_TRANSACTION_TOKEN=
NATIVE_TRANSACTION_STARTED=0
QT_RUNTIME_TRANSACTION_STARTED=0
MPV_TRANSACTION_STARTED=0

mpv_download_archive() {
    /usr/bin/prlimit --fsize="$PLEBIAN_OS_MPV_BYTES:$PLEBIAN_OS_MPV_BYTES" -- \
        /usr/bin/timeout --signal=TERM --kill-after=5s 305s \
        /usr/bin/curl --disable --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --max-redirs 5 \
        --connect-timeout 20 --max-time 300 --max-filesize "$PLEBIAN_OS_MPV_BYTES" \
        --output "$1" --url "$PLEBIAN_OS_MPV_URL"
}

apply_selected_mpv_runtime() {
    local outer="$1" dry_run="$2" stage
    validate_mpv_release_closure || return 1
    [ -n "$PLEBIAN_OS_MPV_URL" ] || return 0
    if [ "$dry_run" = 1 ]; then
        log "would install and verify the exact selected mpv runtime inside the OS transaction"
        return 0
    fi
    [ "$MPV_TRANSACTION_STARTED" = 0 ] || return 1
    stage="$(mktemp "$outer/mpv-runtime.XXXXXX")" || return 1
    chmod 0600 -- "$stage" || return 1
    mpv_download_archive "$stage" || return 1
    # Snapshot the player before installation. The root helper checks held package
    # bytes independently; the outer transaction retains the prior packages.
    mpv_runtime_command --snapshot "$_STACK_ROOT_TXN_DIR/mpv-runtime" || return 1
    (umask 077; set -C; printf '1\n' >"$outer/mpv-runtime-transaction") || return 1
    MPV_TRANSACTION_STARTED=1
    mpv_runtime_command --install-package "$stage" \
        --sha256 "$PLEBIAN_OS_MPV_SHA256" --bytes "$PLEBIAN_OS_MPV_BYTES" \
        --version "$PLEBIAN_OS_MPV_VERSION" --source-commit "$PLEBIAN_OS_MPV_SOURCE_REF" \
        --launcher-commit "$PLEBIAN_OS_MPV_LAUNCHER_REF"
}

rollback_mpv_runtime_transaction() {
    local snapshot="$_STACK_ROOT_TXN_DIR/mpv-runtime" probe=0
    [ "$MPV_TRANSACTION_STARTED" = 1 ] || return 0
    [ "$_STACK_ROOT_TXN_DIR" != "" ] || return 1
    mpv_runtime_snapshot_probe "$snapshot/SNAPSHOT.json" || probe=$?
    case "$probe" in
        0) warn "mpv package recovery snapshot is missing"; return 1 ;;
        10) ;;
        *) warn "could not inspect the mpv package recovery snapshot"; return 1 ;;
    esac
    mpv_runtime_command --restore "$snapshot" || {
        warn "mpv package rollback failed; retaining the current helper and root recovery snapshots"
        return 1
    }
    MPV_TRANSACTION_STARTED=0
}

mpv_runtime_command() {
    local -a elevate=() prefix=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        if [ -z "${RELEASE_APT_CONFIG:-}" ] || [ ! -d "$RELEASE_APT_CONFIG" ] \
                || [ -L "$RELEASE_APT_CONFIG" ] || [ ! -f "$RELEASE_APT_CONFIG/apt.conf" ]; then
            warn "release apt configuration is missing; refusing the system apt configuration"
            return 1
        fi
        # sudo does not forward arbitrary environment variables.
        prefix=(env "PLEBIAN_OS_RELEASE_MODE=1" "PLEBIAN_OS_RELEASE_APT_CONFIG=$RELEASE_APT_CONFIG")
        if [ -n "${PLEBIAN_OS_DPKG_STATUS:-}" ]; then
            prefix+=("PLEBIAN_OS_DPKG_STATUS=$PLEBIAN_OS_DPKG_STATUS")
        fi
        if [ -n "${PLEBIAN_OS_APT_EXTENDED_STATES:-}" ]; then
            prefix+=("PLEBIAN_OS_APT_EXTENDED_STATES=$PLEBIAN_OS_APT_EXTENDED_STATES")
        fi
    fi
    "${elevate[@]}" "${prefix[@]}" $PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime "$@"
}

mpv_runtime_snapshot_probe() {
    local -a elevate=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    # Distinguish an absent snapshot (0) from sudo/inspection failure. A failed
    # elevation must retain the outer snapshot instead of skipping mpv rollback.
    "${elevate[@]}" /bin/sh -c 'if [ -f "$1" ]; then exit 10; fi' mpv-snapshot "$1"
}


qt_download_archive() {
    /usr/bin/prlimit --fsize="$PLEBIAN_OS_QT_RUNTIME_BYTES:$PLEBIAN_OS_QT_RUNTIME_BYTES" -- \
        /usr/bin/timeout --signal=TERM --kill-after=5s 305s \
        /usr/bin/curl --disable --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --max-redirs 5 \
        --connect-timeout 20 --max-time 300 --max-filesize "$PLEBIAN_OS_QT_RUNTIME_BYTES" \
        --output "$1" --url "$PLEBIAN_OS_QT_RUNTIME_URL"
}

apply_selected_qt_runtime() {
    local outer="$1" dry_run="$2" version="${PLEBIAN_OS_RELEASE:-$PLEBIAN_OS_VERSION}" stage
    validate_qt_release_closure "$version" "$PLEBIAN_OS_RELEASE_MODE" || return 1
    [ -n "$PLEBIAN_OS_QT_RUNTIME_URL" ] || return 0
    if [ "$dry_run" = 1 ]; then
        log "would install and verify the exact selected Qt runtime inside the OS transaction"
        return 0
    fi
    [ "$QT_RUNTIME_TRANSACTION_STARTED" = 0 ] || return 1
    stage="$(mktemp "$outer/qt-runtime.XXXXXX")" || return 1
    chmod 0600 -- "$stage" || return 1
    qt_download_archive "$stage" || return 1
    # Snapshot packages before installation. The root helper checks held bundle
    # bytes independently; the outer transaction retains the prior packages.
    qt_runtime_command --snapshot "$_STACK_ROOT_TXN_DIR/qt-runtime" || return 1
    (umask 077; set -C; printf '1\n' >"$outer/qt-runtime-transaction") || return 1
    QT_RUNTIME_TRANSACTION_STARTED=1
    qt_runtime_command --install-bundle "$stage" \
        --sha256 "$PLEBIAN_OS_QT_RUNTIME_SHA256" --bytes "$PLEBIAN_OS_QT_RUNTIME_BYTES" \
        --snapshot-path "$_STACK_ROOT_TXN_DIR/qt-runtime"
}

rollback_qt_runtime_transaction() {
    local snapshot="$_STACK_ROOT_TXN_DIR/qt-runtime" probe=0
    [ "$QT_RUNTIME_TRANSACTION_STARTED" = 1 ] || return 0
    [ "$_STACK_ROOT_TXN_DIR" != "" ] || return 1
    qt_runtime_snapshot_probe "$snapshot/SNAPSHOT.json" || probe=$?
    case "$probe" in
        0) warn "Qt package recovery snapshot is missing"; return 1 ;;
        10) ;;
        *) warn "could not inspect the Qt package recovery snapshot"; return 1 ;;
    esac
    qt_runtime_command --restore "$snapshot" || {
        warn "Qt package rollback failed; retaining the current helper and root recovery snapshots"
        return 1
    }
    QT_RUNTIME_TRANSACTION_STARTED=0
}

qt_runtime_command() {
    local -a elevate=() prefix=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        if [ -z "${RELEASE_APT_CONFIG:-}" ] || [ ! -d "$RELEASE_APT_CONFIG" ] \
                || [ -L "$RELEASE_APT_CONFIG" ] || [ ! -f "$RELEASE_APT_CONFIG/apt.conf" ]; then
            warn "release apt configuration is missing; refusing the system apt configuration"
            return 1
        fi
        # sudo does not forward arbitrary environment variables.
        prefix=(env "PLEBIAN_OS_RELEASE_MODE=1" "PLEBIAN_OS_RELEASE_APT_CONFIG=$RELEASE_APT_CONFIG")
        if [ -n "${PLEBIAN_OS_DPKG_STATUS:-}" ]; then
            prefix+=("PLEBIAN_OS_DPKG_STATUS=$PLEBIAN_OS_DPKG_STATUS")
        fi
        if [ -n "${PLEBIAN_OS_APT_EXTENDED_STATES:-}" ]; then
            prefix+=("PLEBIAN_OS_APT_EXTENDED_STATES=$PLEBIAN_OS_APT_EXTENDED_STATES")
        fi
    fi
    "${elevate[@]}" "${prefix[@]}" $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime "$@"
}

qt_runtime_snapshot_probe() {
    local -a elevate=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    # Distinguish an absent snapshot (0) from sudo/inspection failure. A failed
    # elevation must retain the outer snapshot instead of skipping Qt rollback.
    "${elevate[@]}" /bin/sh -c 'if [ -f "$1" ]; then exit 10; fi' qt-snapshot "$1"
}

native_download_archive() {
    local output="$1"
    # Fixed tools, no curlrc, HTTPS-only redirects, one bounded attempt. The
    # kernel file-size limit applies even to an unannounced/chunked response.
    /usr/bin/prlimit --fsize="$PLEBIAN_OS_NATIVE_DEB_BYTES:$PLEBIAN_OS_NATIVE_DEB_BYTES" -- \
        /usr/bin/timeout --signal=TERM --kill-after=5s 125s \
        /usr/bin/curl --disable --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --max-redirs 5 \
        --connect-timeout 20 --max-time 120 \
        --max-filesize "$PLEBIAN_OS_NATIVE_DEB_BYTES" \
        --output "$output" --url "$PLEBIAN_OS_NATIVE_DEB_URL"
}

# On a packaged machine the installer or apt supplies the native library. Its
# version names the source and content commits it was built from. When that is
# the selected build and its files are intact, apt keeps it: the transaction
# helper manages only a package that it installed itself.
packaged_native_runtime_selected() {
    local record version
    package_is_installed pleb && package_is_installed kilix || return 1
    record="$(dpkg-query -W -f '${db:Status-Status} ${Architecture} ${Version}' libkilix-encodec 2>/dev/null)" \
        || return 1
    version="${record#installed amd64 }"
    [ "$version" != "$record" ] || return 1
    [[ "$version" == *"+git${PLEBIAN_OS_NATIVE_SOURCE_REF:0:12}.${PLEBIAN_OS_NATIVE_CONTENT_REF:0:12}" ]] || return 1
    [ "${PLEBIAN_OS_NATIVE_DEB_URL##*/}" = "libkilix-encodec_${version}_amd64.deb" ] || return 1
    record="$(dpkg --verify libkilix-encodec 2>&1)" && [ -z "$record" ]
}

apply_selected_native_runtime() {
    local outer="$1" dry_run="$2" version="$PLEBIAN_OS_RELEASE" stage actual rc=0
    [ -n "$version" ] || version="$PLEBIAN_OS_VERSION"
    validate_native_release_closure "$version" "$PLEBIAN_OS_RELEASE_MODE" || return 1
    [ -n "$PLEBIAN_OS_NATIVE_DEB_URL" ] || return 0
    if [ "$dry_run" = 1 ]; then
        log "would prepare and apply the exact selected native package inside the OS transaction"
        return 0
    fi
    if packaged_native_runtime_selected; then
        log "the selected native library is already installed as a system package"
        return 0
    fi
    [ "$NATIVE_TRANSACTION_STARTED" = 0 ] || return 1
    [ -d "$outer" ] && [ ! -L "$outer" ] \
        && [ "$(stat -c '%u:%a' -- "$outer")" = "$(id -u):700" ] || {
        warn "native staging requires the caller's private outer transaction directory"
        return 1
    }
    stage="$(mktemp "$outer/native-deb.XXXXXX")" || return 1
    chmod 0600 -- "$stage" || return 1
    native_download_archive "$stage" || return 1
    [ "$(wc -c < "$stage")" = "$PLEBIAN_OS_NATIVE_DEB_BYTES" ] || {
        warn "native archive byte count differs from the selected closure"
        return 1
    }
    actual="$(sha256sum -- "$stage" | awk '{print $1}')" || return 1
    [ "$actual" = "$PLEBIAN_OS_NATIVE_DEB_SHA256" ] || {
        warn "native archive checksum differs from the selected closure"
        return 1
    }
    # Dependency preparation is separate from the native package journal.
    # Legacy offers select no custom archives; byte-pinned installed runtimes
    # refuse replacement before any dependency download or mutation.
    # The download above is not a package step. A script that records package
    # windows opens one only around the command that can install packages, and
    # closes it on both results. The provisioner does not record those windows.
    if declare -F begin_package_addition_window >/dev/null 2>&1; then
        begin_package_addition_window
    fi
    native_runtime_command install-dependencies \
        --artifact "$stage" --sha256 "$PLEBIAN_OS_NATIVE_DEB_SHA256" \
        --bytes "$PLEBIAN_OS_NATIVE_DEB_BYTES" \
        --source-commit "$PLEBIAN_OS_NATIVE_SOURCE_REF" \
        --content-commit "$PLEBIAN_OS_NATIVE_CONTENT_REF" || rc=$?
    if declare -F end_package_addition_window >/dev/null 2>&1; then
        end_package_addition_window || true
    fi
    [ "$rc" = 0 ] || return "$rc"
    rc=0
    NATIVE_TRANSACTION_TOKEN="$(/usr/bin/python3 -I -B -c 'import secrets; print(secrets.token_hex(16))')" \
        || return 1
    [[ "$NATIVE_TRANSACTION_TOKEN" =~ ^[0-9a-f]{32}$ ]] || return 1
    (umask 077; set -C; printf '%s\n' "$NATIVE_TRANSACTION_TOKEN" >"$outer/native-transaction") \
        || return 1
    NATIVE_TRANSACTION_STARTED=1
    # The root helper independently reads held bytes and validates all embedded
    # content; the download's shell checksum alone never authorizes execution.
    native_runtime_command prepare --transaction "$NATIVE_TRANSACTION_TOKEN" \
        --artifact "$stage" --sha256 "$PLEBIAN_OS_NATIVE_DEB_SHA256" \
        --bytes "$PLEBIAN_OS_NATIVE_DEB_BYTES" \
        --source-commit "$PLEBIAN_OS_NATIVE_SOURCE_REF" \
        --content-commit "$PLEBIAN_OS_NATIVE_CONTENT_REF" >/dev/null || return 1
    if declare -F begin_package_addition_window >/dev/null 2>&1; then
        begin_package_addition_window
    fi
    native_runtime_command apply "$NATIVE_TRANSACTION_TOKEN" || rc=$?
    if declare -F end_package_addition_window >/dev/null 2>&1; then
        end_package_addition_window || true
    fi
    [ "$rc" = 0 ] || return "$rc"
}

rollback_native_runtime_transaction() {
    [ "$NATIVE_TRANSACTION_STARTED" = 1 ] || return 0
    native_runtime_command rollback "$NATIVE_TRANSACTION_TOKEN" --allow-unpublished || {
        warn "native recovery refused for attempted token $NATIVE_TRANSACTION_TOKEN; this token may have no journal"
        warn "retain deployed helpers and native/outer recovery state; inspect $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime status as root for the active owner"
        return 1
    }
    NATIVE_TRANSACTION_STARTED=0
}

commit_native_runtime_transaction() {
    [ "$NATIVE_TRANSACTION_STARTED" = 1 ] || return 0
    native_runtime_command commit "$NATIVE_TRANSACTION_TOKEN"
}

finish_native_runtime_transaction() {
    [ "$NATIVE_TRANSACTION_STARTED" = 1 ] || return 0
    native_runtime_command finish "$NATIVE_TRANSACTION_TOKEN" || {
        warn "outer stack is committed; native cleanup is pending for token $NATIVE_TRANSACTION_TOKEN"
        warn "inspect /var/lib/plebian-os/native-runtime; do not roll back an already committed outer stack"
        return 1
    }
    NATIVE_TRANSACTION_STARTED=0
}

native_runtime_command() {
    local -a elevate=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    # Own session, terminal signals ignored: see the note below.
    run_package_step_in_its_own_session \
    "${elevate[@]}" /usr/bin/setsid --wait /bin/bash -c \
        'trap "" INT HUP QUIT; exec "$@"' plebian-os-package-step \
        $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime "$@"
}

# Bash does not run its INT trap until the foreground command returns, and a
# shielded apt/dpkg step can run for a long time. This process is that
# foreground command: it says the update was interrupted as soon as the signal
# arrives, writes that line to the updater log first, then waits until the
# shielded step finishes so dpkg is not killed. The command is sys.argv[1:].
# PLEBIAN_OS_PACKAGE_STEP_IGNORE_SIGNAL=1 returns the child's own status, which
# a rollback removal needs so a second Ctrl-C is not reported as a failed remove.
run_package_step_in_its_own_session() {
    if [ "${PLEBIAN_OS_PACKAGE_STEP_IGNORE_SIGNAL:-0}" = 1 ]; then
        "$@"
        return $?
    fi
    /usr/bin/python3 -I -c '
import os, signal, subprocess, sys, time
signalled = []
def note(number, frame):
    signalled.append(number)
signal.signal(signal.SIGINT, note)
signal.signal(signal.SIGTERM, note)
signal.signal(signal.SIGHUP, note)
child = subprocess.Popen(sys.argv[1:])
status = 1
while True:
    try:
        status = child.wait()
        break
    except KeyboardInterrupt:
        signalled.append(signal.SIGINT)
if signalled:
    number = signalled[0]
    codes = {int(signal.SIGINT): 130, int(signal.SIGTERM): 143, int(signal.SIGHUP): 129}
    stamp = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    record = stamp + " interrupted; rolling back\n"
    fd = os.environ.get("PLEBIAN_OS_UPDATE_LOG_FD", "")
    if fd.isdigit():
        try:
            os.write(int(fd), record.encode())
        except OSError:
            pass
    try:
        os.write(2, b"interrupted; rolling back\n")
    except OSError:
        pass
    raise SystemExit(codes.get(number, 130))
if status < 0:
    status = 128 + (-status)
raise SystemExit(status)
' "$@"
}

# The phrase for status 130, 143, and 129. A shielded step may already have
# printed it; saying it again when this trap runs is the path for every other
# foreground command, which cannot be interrupted until it returns.
acknowledge_update_interrupt() {
    local status="$1"
    _STACK_TXN_EXIT_STATUS="$status"
    trap '' INT TERM HUP
    case "$status" in
        130|143|129) ;;
        *) status=1 ;;
    esac
    if [ "${_UPDATE_INTERRUPT_SAID:-0}" != 1 ]; then
        _UPDATE_INTERRUPT_SAID=1
        warn "interrupted; rolling back"
    fi
    exit "$status"
}

# Apt packages this transaction newly installs. The baseline is every package
# installed when the transaction opens. Each later package step records only
# the names that appeared while its window was open, so a package the operator
# installs between steps is not this transaction's. pleb install and pleb
# update also build software, and their windows cover the whole step, so a
# package installed during those steps is recorded with them. The native
# runtime window covers only the commands that install packages. Rollback
# removes the recorded names in reverse order, and only when apt would remove
# nothing else. If this transaction also removed a package that was already
# installed, the new packages are kept, because rollback does not reinstall
# what it removed. Debian upgrades are not names that newly appear, so they
# stay. A missing dpkg-query records nothing and removes nothing. A window is
# closed only by the process that opened it; recovery in another process
# marks that window untracked and removes nothing.
_package_name_is_safe() {
    [[ "$1" =~ ^[a-z0-9][a-z0-9+.-]*$ ]]
}

_installed_package_names() {
    dpkg-query -W -f '${Package}\t${db:Status-Status}\n' 2>/dev/null \
        | awk -F '\t' '$2 == "installed" { print $1 }' \
        | LC_ALL=C sort -u
}

_mark_package_additions_untracked() {
    [ -n "${_STACK_TXN_DIR:-}" ] || return 0
    : >"$_STACK_TXN_DIR/apt-additions-untracked" 2>/dev/null || true
    return 0
}

record_transaction_package_baseline() {
    [ -n "${_STACK_TXN_DIR:-}" ] || return 0
    if ! command -v dpkg-query >/dev/null 2>&1; then
        _mark_package_additions_untracked
        return 0
    fi
    if ! _installed_package_names >"$_STACK_TXN_DIR/apt-installed-before"; then
        rm -f -- "$_STACK_TXN_DIR/apt-installed-before"
        _mark_package_additions_untracked
    fi
    return 0
}

# pid, start ticks and boot id of the process that opened the window. Another
# process, including --recover-interrupted after a kill or a reboot, does not
# match and must not treat packages installed since then as this update's.
_package_window_identity() {
    local start boot
    start="$(process_start_ticks "$$")" || return 1
    boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" || return 1
    printf 'pid=%s\nstart=%s\nboot=%s\n' "$$" "$start" "$boot"
}

_package_window_owner_matches() {
    local pid start boot now
    [ -f "$_STACK_TXN_DIR/apt-window-open" ] || return 1
    pid="$(sed -n 's/^pid=\([0-9]\+\)$/\1/p' "$_STACK_TXN_DIR/apt-window-open")"
    start="$(sed -n 's/^start=\([0-9]\+\)$/\1/p' "$_STACK_TXN_DIR/apt-window-open")"
    boot="$(sed -n 's/^boot=\(.*\)$/\1/p' "$_STACK_TXN_DIR/apt-window-open")"
    [ -n "$pid" ] && [ -n "$start" ] && [ "$pid" = "$$" ] || return 1
    [ "$boot" = "$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" ] || return 1
    now="$(process_start_ticks "$pid")" || return 1
    [ "$now" = "$start" ]
}

begin_package_addition_window() {
    [ -n "${_STACK_TXN_DIR:-}" ] || return 0
    [ ! -e "$_STACK_TXN_DIR/apt-additions-untracked" ] || return 0
    command -v dpkg-query >/dev/null 2>&1 || return 0
    rm -f -- "$_STACK_TXN_DIR/apt-window-open"
    if _installed_package_names >"$_STACK_TXN_DIR/apt-window-before"; then
        _package_window_identity >"$_STACK_TXN_DIR/apt-window-open" || {
            rm -f -- "$_STACK_TXN_DIR/apt-window-before" "$_STACK_TXN_DIR/apt-window-open"
            _mark_package_additions_untracked
            return 0
        }
    else
        rm -f -- "$_STACK_TXN_DIR/apt-window-before"
        _mark_package_additions_untracked
    fi
    return 0
}

end_package_addition_window() {
    local now name
    [ -n "${_STACK_TXN_DIR:-}" ] || return 0
    [ -f "$_STACK_TXN_DIR/apt-window-open" ] || return 0
    if ! _package_window_owner_matches; then
        rm -f -- "$_STACK_TXN_DIR/apt-window-open" "$_STACK_TXN_DIR/apt-window-before"
        _mark_package_additions_untracked
        warn "package window was left open by another process; leaving installed packages in place"
        return 0
    fi
    rm -f -- "$_STACK_TXN_DIR/apt-window-open"
    [ ! -e "$_STACK_TXN_DIR/apt-additions-untracked" ] || return 0
    [ -f "$_STACK_TXN_DIR/apt-window-before" ] || return 0
    if ! command -v dpkg-query >/dev/null 2>&1; then
        _mark_package_additions_untracked
        return 0
    fi
    now="$(mktemp "${TMPDIR:-/tmp}/plebian-os-apt-now.XXXXXX")" || {
        _mark_package_additions_untracked
        return 0
    }
    if ! _installed_package_names >"$now"; then
        rm -f -- "$now"
        _mark_package_additions_untracked
        return 0
    fi
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        _package_name_is_safe "$name" || continue
        if [ -f "$_STACK_TXN_DIR/apt-installed-before" ] \
            && grep -Fxq -- "$name" "$_STACK_TXN_DIR/apt-installed-before"; then
            continue
        fi
        if [ -f "$_STACK_TXN_DIR/apt-additions" ] \
            && grep -Fxq -- "$name" "$_STACK_TXN_DIR/apt-additions"; then
            continue
        fi
        printf '%s\n' "$name" >>"$_STACK_TXN_DIR/apt-additions"
    done < <(LC_ALL=C comm -13 "$_STACK_TXN_DIR/apt-window-before" "$now")
    rm -f -- "$now" "$_STACK_TXN_DIR/apt-window-before"
    return 0
}

_transaction_removed_baseline_names() {
    local name state pkg removed="" listing
    local -A state_of=()
    [ -f "$_STACK_TXN_DIR/apt-installed-before" ] || return 0
    # One listing. A query per baseline name is thousands of processes.
    if listing="$(dpkg-query -W -f '${Package}\t${db:Status-Status}\n' 2>/dev/null)"; then
        while IFS=$'\t' read -r pkg state; do
            [ -n "$pkg" ] || continue
            state_of["$pkg"]="$state"
        done <<<"$listing"
    else
        # A failed listing is the same as a failed per-name query: unknown
        # status counts as gone, and the caller keeps the new packages.
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            _package_name_is_safe "$name" || continue
            removed="${removed:+$removed }$name"
        done <"$_STACK_TXN_DIR/apt-installed-before"
        printf '%s\n' "$removed"
        return 0
    fi
    while IFS= read -r name; do
        [ -n "$name" ] || continue
        _package_name_is_safe "$name" || continue
        [ "${state_of[$name]:-}" = installed ] && continue
        removed="${removed:+$removed }$name"
    done <"$_STACK_TXN_DIR/apt-installed-before"
    printf '%s\n' "$removed"
}

# The child is a new session. It builds the release apt configuration in its
# own mktemp directory, which is root-owned when this step is elevated, and
# removes it before returning. The function text is an argument. A file the
# caller can rewrite is not sourced, and apt does not read a configuration
# from a directory the caller created.
_run_release_apt() {
    local fn sources snapshot codename
    fn="$(declare -f _update_record
        declare -f log
        declare -f validate_release_apt_provenance
        declare -f copy_release_qt_pin
        declare -f prepare_release_apt_config
        declare -f release_apt_get)"
    sources="${PLEBIAN_OS_APT_SOURCES_ROOT:-/etc/apt}"
    snapshot="${PLEBIAN_OS_APT_SNAPSHOT:-}"
    codename="$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-trixie}")"
    "${_REMOVAL_ELEVATE[@]}" /usr/bin/setsid --wait /bin/bash -c \
        'trap "" INT HUP QUIT
         eval "$1" || exit 1
         shift
         sources="$1"
         shift
         snapshot="$1"
         shift
         codename="$1"
         shift
         config="$(mktemp -d /tmp/plebian-os-removal-apt.XXXXXX)" || exit 1
         trap "rm -rf -- \"\$config\"" EXIT
         prepare_release_apt_config "$config" lifetime "$snapshot" "$codename" "$sources" || exit 1
         release_apt_get "$config" "$@"
        ' \
        plebian-os-removal \
        "$fn" \
        "$sources" \
        "$snapshot" \
        "$codename" \
        "$@"
}

_apt_simulated_removals() {
    local pkg="$1" sim status=0
    sim="$(_run_release_apt -s remove -y --no-install-recommends "$pkg" 2>&1)" && status=0 || status=$?
    printf '%s\n' "$sim" | sed -n 's/^Remv \([^ ]\{1,\}\) \[.*/\1/p'
    return "$status"
}

_drop_recorded_addition() {
    local name="$1" next
    [ -f "$_STACK_TXN_DIR/apt-still" ] || return 0
    next="$(mktemp "${TMPDIR:-/tmp}/plebian-os-apt-still.XXXXXX")" || return 0
    grep -Fxv -- "$name" "$_STACK_TXN_DIR/apt-still" >"$next" || true
    mv -f -- "$next" "$_STACK_TXN_DIR/apt-still"
    return 0
}

remove_transaction_package_additions() {
    local -a packages=()
    local i pkg removals sim_ok extra other removed="" uid state short
    local removed_names
    [ -n "${_STACK_TXN_DIR:-}" ] || return 0
    end_package_addition_window || true
    if [ -e "$_STACK_TXN_DIR/apt-additions-untracked" ]; then
        warn "package additions were not tracked; leaving installed packages in place"
        return 0
    fi
    [ -f "$_STACK_TXN_DIR/apt-additions" ] || return 0
    [ -f "$_STACK_TXN_DIR/apt-installed-before" ] || {
        warn "package additions were not tracked; leaving installed packages in place"
        return 0
    }
    if ! command -v dpkg-query >/dev/null 2>&1 || ! command -v apt-get >/dev/null 2>&1; then
        warn "package additions were not tracked; leaving installed packages in place"
        return 0
    fi
    removed_names="$(_transaction_removed_baseline_names)"
    if [ -n "$removed_names" ]; then
        warn "keeping packages this update installed: the update also removed $removed_names, and rollback does not reinstall removed packages"
        return 0
    fi
    cp -f -- "$_STACK_TXN_DIR/apt-additions" "$_STACK_TXN_DIR/apt-still" || {
        warn "package additions could not be read; leaving installed packages in place"
        return 0
    }
    mapfile -t packages < "$_STACK_TXN_DIR/apt-additions"
    [ "${#packages[@]}" -gt 0 ] || return 0
    # A second Ctrl-C must not kill the shell, or turn a finished remove into
    # status 130, while these packages are being taken back.
    trap '' INT TERM HUP
    export PLEBIAN_OS_PACKAGE_STEP_IGNORE_SIGNAL=1
    uid="$(/usr/bin/id -u 2>/dev/null || true)"
    _REMOVAL_ELEVATE=()
    [ "$uid" = 0 ] || _REMOVAL_ELEVATE=(/usr/bin/sudo)
    for ((i=${#packages[@]}-1; i>=0; i--)); do
        pkg="${packages[$i]}"
        [ -n "$pkg" ] || continue
        _package_name_is_safe "$pkg" || continue
        grep -Fxq -- "$pkg" "$_STACK_TXN_DIR/apt-still" || continue
        grep -Fxq -- "$pkg" "$_STACK_TXN_DIR/apt-installed-before" && continue
        state="$(dpkg-query -W -f '${db:Status-Status}' -- "$pkg" 2>/dev/null || true)"
        [ "$state" = installed ] || continue
        removals="$(_apt_simulated_removals "$pkg")" && sim_ok=0 || sim_ok=$?
        if [ "$sim_ok" -ne 0 ]; then
            warn "keeping $pkg: removing it is not safe; it is still installed"
            continue
        fi
        printf '%s\n' "$removals" | sed 's/:.*//' | grep -Fxq -- "$pkg" || {
            warn "keeping $pkg: apt would not remove it; it is still installed"
            continue
        }
        extra=""
        while IFS= read -r other; do
            short="${other%%:*}"
            [ -n "$short" ] || continue
            grep -Fxq -- "$short" "$_STACK_TXN_DIR/apt-additions" && continue
            extra="${extra:+$extra, }$short"
        done <<<"$removals"
        if [ -n "$extra" ]; then
            warn "keeping $pkg: removing it would also remove $extra, which this update did not install"
            continue
        fi
        if ! _run_release_apt remove -y --no-install-recommends "$pkg"; then
            warn "keeping $pkg: apt remove failed; it is still installed"
            continue
        fi
        while IFS= read -r other; do
            short="${other%%:*}"
            [ -n "$short" ] || continue
            _drop_recorded_addition "$short"
        done <<<"$removals"
        removed="${removed:+$removed }$pkg"
    done
    [ -z "$removed" ] || log "removed packages this update had installed: $removed"
    return 0
}

# A Ctrl-C signals every process in the terminal's foreground group, and a
# dpkg killed while unpacking leaves half-installed packages that no rollback
# here can repair. Until now apt and dpkg were outside that group only because
# sudo's default use_pty runs its command on another terminal; with !use_pty,
# with no terminal, or when the updater already runs as root, the signal reached
# dpkg directly. So every step that can run apt or dpkg is started in its own
# session, with the terminal's signals ignored, and is always left to finish.
# The updater itself still takes the signal. run_package_step_in_its_own_session
# says "interrupted; rolling back" immediately and records it, then waits for
# the shielded step. The INT trap runs when that step returns and rolls the
# stack back. The shield is spelled out at each call (native_runtime_command,
# refresh_os_dependencies) because it has to run on the root side of sudo,
# where no function of this script exists.

# An update must not start on, or silently roll back onto, a package database
# an earlier interruption left half-installed. `dpkg --audit` prints nothing
# when every package is fully installed.
package_database_faults() {
    command -v dpkg >/dev/null 2>&1 || return 0
    LC_ALL=C dpkg --audit 2>&1 || true
}

require_consistent_package_database() {
    local faults
    faults="$(package_database_faults)"
    [ -z "$faults" ] && return 0
    warn "dpkg reports packages that an earlier run left half-installed:"
    while IFS= read -r line; do warn "  $line"; done <<<"$faults"
    die "repair the package database first: sudo dpkg --configure -a (then sudo apt-get -f install), and run the update again"
}

_announce_stack_rollback() {
    [ "${_STACK_ROLLBACK_SAID:-0}" = 1 ] && return 0
    _STACK_ROLLBACK_SAID=1
    case "${_STACK_TXN_EXIT_STATUS:-1}" in
        130|143|129)
            warn "interrupted; rolling back" ;;
        *)
            warn "stack update failed; restoring the previous coherent installation" ;;
    esac
}

rollback_stack_transaction() {
    local failed=0 kilix_rollback_ready=0
    # Say why before any package command, so a sudo prompt or apt's own output
    # is not the first thing the operator sees. The case below says it again
    # only when this announcement did not run.
    _announce_stack_rollback
    # Close a package window a die() skipped, then remove only this
    # transaction's new packages. A removal that is not safe is reported and
    # kept; it does not fail the stack rollback. No transaction directory means
    # there is nothing to remove.
    remove_transaction_package_additions || true
    case "${_STACK_TXN_EXIT_STATUS:-1}" in
        *)
            _announce_stack_rollback ;;
    esac
    if [ -n "$(package_database_faults)" ]; then
        warn "dpkg reports half-installed packages; after this rollback run: sudo dpkg --configure -a"
    fi
    rollback_mpv_runtime_transaction || return 1
    rollback_qt_runtime_transaction || return 1
    rollback_native_runtime_transaction || {
        warn "retaining the current OS helper and whole-stack recovery snapshots"
        return 1
    }

    # Deinitialize every submodule introduced by the failed parent update while
    # the new index still names it.  The snapshot is recursive and path-driven,
    # so additions below any existing submodule cannot escape rollback.
    if deinit_new_kilix_submodules; then
        # The full tree was clean immediately before the controlled deinit.
        # From here until the recorded heads are restored, apparent dirtiness
        # can only be the deleted gitlinks created by that operation. Permit
        # checkout/reset to consume precisely this Kilix-only rollback state.
        _STACK_KILIX_ROLLBACK_CONTROLLED=1
        kilix_rollback_ready=1
    else
        failed=1
    fi
    # Restore parent repositories before their pre-existing submodule checkout.
    restore_stack_checkout "$PLEB_DIR" pleb pleb || failed=1
    if [ ! -f "$_STACK_TXN_DIR/os.skipped" ]; then
        restore_stack_checkout "$PLEBIAN_OS_DIR" os plebian-os || failed=1
    fi
    if [ "$kilix_rollback_ready" = 1 ]; then
        if restore_stack_checkout "$KILIX_DIR" kilix kilix \
            transaction-controlled; then
            restore_recorded_kilix_submodules || failed=1
        else
            failed=1
        fi
    fi
    restore_stack_checkout "$KILIX95_DIR" kilix95 "kilix 95" || failed=1

    restore_stack_path "$GPU_TERMINAL_SETTINGS_FILE" shared-settings file \
        || failed=1
    restore_stack_path "$KILIX_PREBUILT_HOME" kilix-prebuilt || failed=1
    restore_kilix_engine_generation || failed=1
    restore_stack_path "$KILIX_STATE_DIRECTORY/fork-built-ref" fork-stamp file || failed=1
    restore_stack_path "$PLEB_STATE_HOME/kilix-fork-built-ref" legacy-fork-stamp file || failed=1
    restore_stack_path "$TMUX_TUI_BIN" tmux-tui-bin file || failed=1
    restore_stack_path "$TMUX_CLI_BIN" tmux-cli-bin file || failed=1
    restore_stack_path "$TMUX_TUI_STAMP" tmux-tui-stamp file || failed=1
    restore_stack_path "$KILIX_VOICE_TTS_BIN" kilix-voice-tts-bin file || failed=1
    restore_stack_path "$KILIX_VOICE_STT_BIN" kilix-voice-stt-bin file || failed=1
    restore_stack_path "$KILIX_VOICE_DAEMON_BIN" kilix-voice-daemon-bin file || failed=1
    restore_stack_path "$KILIX_VOICE_RUNTIME_LINK" kilix-voice-runtime file || failed=1
    restore_stack_path "$KILIX_VOICE_STAMP" kilix-voice-stamp file || failed=1
    restore_stack_path "$KILIX_VOICE_LIBRARY_LINK" kilix-voice-library file || failed=1
    restore_stack_path "$KILIX_VOICE_MODEL_LINK" kilix-voice-model file || failed=1
    restore_stack_path "$KILIX_DATA_HOME/voicebox/selection.json" kilix-voicebox-selection file || failed=1
    restore_stack_path \
        "$KILIX_PTY_BROKER_BUILD" kilix-pty-broker-build || failed=1
    restore_stack_path "$GPU_TERMINAL_SOURCE_HOME/neuronte" neuronte || failed=1
    restore_kilix_claudex_install || failed=1
    restore_root_stack_snapshot "$_STACK_ROOT_TXN_DIR" || failed=1

    if [ "$failed" = 0 ]; then
        log "restored the pre-update OS layer, checkout positions, engine, shared settings, Pleb install outputs, and Claudex checkout"
        # The stack rolled back, but the closure selection did not: it was
        # committed before this transaction opened. Saying "restored" and
        # stopping would tell the operator the machine is coherent when it is
        # pinned-new and installed-old.
        if [ -n "${PLEBIAN_OS_RELEASE_HOP_FROM:-}" ]; then
            warn "this run had already advanced the selected closure from ${PLEBIAN_OS_RELEASE_HOP_FROM} before it failed"
            warn "the stack is back on ${PLEBIAN_OS_RELEASE_HOP_FROM}, but /etc/pleb/session.env still names the target"
            warn "to put the previous closure back, run 'pleb update --rollback' (or 'pleb update --to <version>' to go forward); a 0.2.3 or later Pleb also recovers the hop with a plain 'pleb update'"
            warn "or look at 'plebian-os-select-closure --show' first: a manual --rollback restores the newest record not yet restored, which can be an older hop"
        fi
    else
        warn "automatic stack rollback was incomplete; recovery data retained at $_STACK_TXN_DIR and $_STACK_ROOT_TXN_DIR"
        # Naming the retained data is not a recovery procedure. When the stack
        # rollback cannot finish, session.env can still advertise the target
        # closure while the checkouts sit at the previous one -- installed-old,
        # pinned-new -- and the operator is left with no stated next step.
        # Say which command restores coherence.
        warn "the selected closure was NOT rolled back; /etc/pleb/session.env may still name the target"
        warn "to put the previous closure back, run 'pleb update --rollback' (or 'pleb update --to <version>' to go forward); a 0.2.3 or later Pleb also recovers the hop with a plain 'pleb update'"
        warn "or look at 'plebian-os-select-closure --show' first: a manual --rollback restores the newest record not yet restored, which can be an older hop"
        warn "then 'plebian-os-update --revalidate-current' to put the machine back on it"
    fi
    return "$failed"
}

stack_transaction_cleanup() {
    local rc=$? rollback_ok=1
    # A disconnected terminal or SSH client closes the update's output pipe.
    # Bash does not run EXIT traps when the default SIGPIPE action kills it, so
    # convert that signal into a normal exit while the transaction is active.
    # Once cleanup starts, ignore further SIGPIPE: its own diagnostic writes
    # may target the same closed descriptor, but rollback must keep running.
    trap - EXIT INT TERM HUP PIPE
    trap '' PIPE
    set +e
    detach_dead_terminal
    [ -z "${_OS_LAYER_STAGE:-}" ] || rm -rf -- "$_OS_LAYER_STAGE"
    [ -z "${_PROVENANCE_STAGE:-}" ] || rm -rf -- "$_PROVENANCE_STAGE"
    if [ "${_STACK_TXN_ACTIVE:-0}" = 1 ] \
        && [ "${_STACK_TXN_COMMITTED:-0}" != 1 ]; then
        [ "$rc" -ne 0 ] || rc=1
        _STACK_TXN_EXIT_STATUS="$rc"
        rollback_stack_transaction || rollback_ok=0
    fi
    if [ "$rollback_ok" = 1 ] && [ "${_STACK_TXN_RETAIN:-0}" != 1 ]; then
        [ -z "${_STACK_ROOT_TXN_DIR:-}" ] \
            || remove_root_stack_snapshot "$_STACK_ROOT_TXN_DIR" || rollback_ok=0
        [ "$rollback_ok" = 0 ] || rm -rf -- "${_STACK_TXN_DIR:-}"
    fi
    if [ "$rollback_ok" = 0 ] || [ "${_STACK_TXN_RETAIN:-0}" = 1 ]; then
        # Retaining STATE without retaining the REASON is what made a real
        # bare-metal failure undiagnosable: the retained directory held engine
        # identity, heads and parked generations, and nothing saying why the
        # update stopped. The reason lived only on the terminal, and that
        # terminal was reused. Write what we still know into the directory the
        # operator is told to inspect.
        if [ -n "${_STACK_TXN_DIR:-}" ] && [ -d "$_STACK_TXN_DIR" ]; then
            {
                printf 'exit-status: %s\n' "$rc"
                printf 'when: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
                printf 'failing-command: %s\n' "${_STACK_FAIL_COMMAND:-<not captured>}"
                printf 'rollback-complete: %s\n' \
                    "$([ "$rollback_ok" = 1 ] && echo yes || echo no)"
                printf 'recover-with: pleb update --rollback (or pleb update --to <version> to go forward; a 0.2.3 or later Pleb also recovers it with a plain pleb update)\n'
                printf 'check-first: plebian-os-select-closure --show; a manual --rollback can restore an older hop\n'
                printf 'then: plebian-os-update --revalidate-current --restart\n'
            } > "$_STACK_TXN_DIR/failure-reason" 2>/dev/null || true
            warn "why it stopped: $_STACK_TXN_DIR/failure-reason"
        fi
        warn "stack update recovery data was retained for manual inspection"
        [ "$rollback_ok" = 1 ] || rc=70
    fi
    release_kilix_transaction_lock
    discard_release_apt_config
    exit "$rc"
}

# --- interrupted updates -----------------------------------------------------
# A live transaction directory names its owner; one whose owner is gone and
# that has no failure-reason was abandoned by a process that never reached its
# EXIT trap: a kill, a crash, a power cut. Only those block an update.
#
# A directory with no owner record was left by an updater that predates these
# markers. Nothing in it says how far that run got, and on a machine that has
# updated successfully since, it describes an installation that no longer
# exists, so restoring from it would be wrong. Such leftovers are noted once,
# kept for inspection, and never block: a full update reinstalls the selected
# release either way.

process_start_ticks() {
    local stat
    stat="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
    stat="${stat##*) }"
    # Field 22 overall is the 20th after the parenthesised command name.
    awk '{print $20}' <<<"$stat"
}

record_stack_transaction_owner() {
    local dir="$1" start boot
    start="$(process_start_ticks "$$")" || return 1
    boot="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)" || return 1
    printf 'pid=%s\nstart=%s\nboot=%s\n' "$$" "$start" "$boot" >"$dir/owner.new" \
        && mv -f -- "$dir/owner.new" "$dir/owner"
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

# Left by an updater older than these markers: no owner record, and none of
# the files only a marker-writing updater creates. An RC5-or-later transaction
# that lost its owner file still carries those, and still blocks.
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

# The note written beside an earlier updater's leftover. Its first line also
# marks notes written by RC5, whose advice (select-closure --rollback) was
# wrong on a machine that had updated since; those are rewritten.
LEGACY_LEFTOVER_HEADER='exit-status: interrupted (left by an earlier updater)'

note_legacy_stack_leftovers() {
    local dir noted=0 newest tmp native
    for dir in "$PLEB_STATE_HOME"/stack-rollback.*; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        [ "$(stat -c '%u' -- "$dir" 2>/dev/null)" = "$EUID" ] || continue
        is_legacy_stack_leftover "$dir" || continue
        [ ! -L "$dir/failure-reason" ] || continue          # never written through
        if [ -e "$dir/failure-reason" ]; then
            [ "$(head -n 1 -- "$dir/failure-reason" 2>/dev/null)" = "$LEGACY_LEFTOVER_HEADER" ] \
                || continue                                  # the old updater's own report
            grep -qx 'recover-with: plebian-os-select-closure --rollback' "$dir/failure-reason" \
                || continue                                  # already the current wording
        fi
        # When that updater last wrote here, measured before this note exists.
        newest="$( { stat -c '%Y %n' -- "$dir"/* 2>/dev/null || true; } \
            | { grep -v '/failure-reason' || true; } | sort -n | tail -n 1 | cut -d' ' -f1)"
        native="$(head -n 1 -- "$dir/native-transaction" 2>/dev/null || true)"
        tmp="$dir/failure-reason.new"
        rm -f -- "$tmp" 2>/dev/null || continue             # e.g. a directory there
        if ! ( set -C
            {
                printf '%s\n' "$LEGACY_LEFTOVER_HEADER"
                printf 'contents-last-modified: %s\n' \
                    "$( [ -n "$newest" ] && date -u -d "@$newest" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || echo unknown)"
                printf 'noted: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
                printf 'rollback-complete: unknown (that updater recorded no progress)\n'
                if [ -n "$native" ]; then
                    printf 'blocks-updates: no, unless its native transaction %s is still active\n' "$native"
                    printf '  (plebian-os-update then stops with "native transaction already active";\n'
                    printf '  inspect $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime status as root)\n'
                else
                    printf 'blocks-updates: no\n'
                fi
                printf 'advice: plebian-os-update --revalidate-current reinstalls the selected\n'
                printf '  release; keep this directory only to inspect it, then remove it\n'
            } >"$tmp" ) 2>/dev/null || ! mv -fT -- "$tmp" "$dir/failure-reason" 2>/dev/null; then
            rm -f -- "$tmp"
            continue
        fi
        noted=$((noted + 1))
        warn "kept an earlier updater's leftover (no progress recorded): $dir"
    done
    if [ "$noted" -gt 0 ]; then
        warn "these do not block updates; 'plebian-os-update --revalidate-current' reinstalls"
        warn "the selected release. Remove them once you no longer need them."
    fi
    return 0
}

# A rollback that could not finish retains its recovery data, and the failure
# note it writes says so (rollback-complete: no). Such a directory has its own
# procedure and never blocks an update: the installation is reconciled from the
# selected closure, not restored from that data. Nothing else says the data is
# still there once the terminal that showed the first warning is gone, so say it
# at the start of the next update and of --recover-interrupted.
root_snapshot_in_use() {
    local live
    for live in "$PLEB_STATE_HOME"/stack-rollback.*; do
        [ -d "$live" ] && [ ! -L "$live" ] || continue
        stack_transaction_owner_alive "$live" || continue
        [ "$(head -n 1 -- "$live/root-transaction" 2>/dev/null || true)" != "$1" ] || return 0
    done
    return 1
}

note_retained_failed_rollbacks() {
    local dir root noted=0
    local -a removals=()
    for dir in "$PLEB_STATE_HOME"/stack-rollback.*; do
        [ -d "$dir" ] && [ ! -L "$dir" ] || continue
        [ "$(stat -c '%u' -- "$dir" 2>/dev/null)" = "$EUID" ] || continue
        [ -f "$dir/failure-reason" ] && [ ! -L "$dir/failure-reason" ] || continue
        grep -qx -- 'rollback-complete: no' "$dir/failure-reason" 2>/dev/null || continue
        ! stack_transaction_owner_alive "$dir" || continue
        if [ "$noted" = 0 ]; then
            warn "an earlier update's rollback did not finish; its recovery data is retained and does not block updates:"
            noted=1
        fi
        root="$(head -n 1 -- "$dir/root-transaction" 2>/dev/null || true)"
        warn "  $dir${root:+ and $root}"
        removals+=("rm -rf -- $(printf '%q' "$dir")")
        # The note file is user-writable. A root path is offered as a command
        # only if it has exactly the shape mktemp gives the root snapshot and no
        # running update's transaction names it.
        if [[ "$root" =~ ^/var/lib/plebian-os/update-rollback\.[A-Za-z0-9]+$ ]]; then
            if root_snapshot_in_use "$root"; then
                warn "  ($root belongs to a running update; leave it)"
            else
                removals+=("sudo rm -rf -- $(printf '%q' "$root")")
            fi
        fi
    done
    if [ "$noted" = 1 ]; then
        warn "the installation is reconciled from the selected closure, not from that data."
        warn "Once an update has completed and --recover-interrupted finds nothing, remove it with:"
        for dir in "${removals[@]}"; do warn "  $dir"; done
    fi
    return 0
}

refuse_interrupted_stack_transaction() {
    local found
    found="$(interrupted_stack_transactions)"
    [ -n "$found" ] || return 0
    warn "a previous plebian-os-update stopped before it finished (power loss or a kill),"
    warn "so this machine may be part-way between two installations. Recovery data:"
    while IFS= read -r dir; do warn "  $dir"; done <<<"$found"
    die "run 'plebian-os-update --recover-interrupted' first; it restores the installation from before that update"
}

# The selector writes /etc/pleb/closure.env in its own transaction before the
# update runs, so recovering the update leaves that selection in place. Compare
# it with what is installed (versions.env, which a rollback restores) and say
# whether they agree; if not, name the one command for each way to agree.
report_selection_against_installation() {
    local installed="${PLEBIAN_OS_INSTALLED_VERSIONS:-/var/lib/plebian-os/versions.env}" key sel inst differ=0 known=1
    local -a differing=()
    local -a keys=(PLEBIAN_OS_RELEASE PLEBIAN_OS_REF PLEB_REF KILIX_REF KILIX95_REF) values=()
    if [ -r "$installed" ] && [ ! -L "$installed" ]; then
        mapfile -t values < <(env -i bash --noprofile --norc -c '
            set +u; . "$1" || exit 1; shift
            for key in "$@"; do printf "%s\n" "${!key:-}"; done' bash "$installed" "${keys[@]}" 2>/dev/null)
        [ "${#values[@]}" -eq "${#keys[@]}" ] || known=0
    else
        known=0
    fi
    if [ "$known" = 1 ]; then
        for key in "${!keys[@]}"; do
            sel="${!keys[$key]:-}"; inst="${values[$key]}"
            [ -n "$sel" ] && [ -n "$inst" ] || continue
            [ "$sel" = "$inst" ] || { differ=1; differing+=("${keys[$key]}"); }
        done
        # Agreement needs evidence: the Plebian-OS ref on both sides at least.
        [ -n "${PLEBIAN_OS_REF:-}" ] && [ -n "${values[1]}" ] || known=0
    fi
    if [ "$known" = 1 ]; then
        if [ "$differ" = 0 ]; then
            log "the selected closure matches the installation (release ${PLEBIAN_OS_RELEASE:-${values[0]:-unknown}})"
            return 0
        fi
        warn "/etc/pleb/closure.env selects release ${PLEBIAN_OS_RELEASE:-unknown} (Plebian-OS ${PLEBIAN_OS_REF:0:12}),"
        warn "but release ${values[0]:-unknown} (Plebian-OS ${values[1]:0:12}) is installed (differs: ${differing[*]}). Choose one:"
    else
        warn "could not compare /etc/pleb/closure.env with the installation; if they differ, choose one:"
    fi
    warn "  plebian-os-update --revalidate-current   installs the selected release"
    warn "  pleb update --rollback                   puts the previous closure back (it names the hop it undoes)"
    warn "  plebian-os-select-closure --show         shows the closure that is selected; a manual --rollback restores the newest"
    warn "                                           record not yet restored, which can be an older hop"
}

recover_interrupted_stack_transaction() {
    local -a owned=()
    local orphan root token
    acquire_kilix_transaction_lock
    note_legacy_stack_leftovers
    note_retained_failed_rollbacks
    mapfile -t owned < <(interrupted_stack_transactions)
    if [ "${#owned[@]}" -eq 0 ]; then
        log "no interrupted update to recover"
        report_selection_against_installation
        release_kilix_transaction_lock
        return 0
    fi
    [ "${#owned[@]}" -eq 1 ] \
        || die "several interrupted updates were found; inspect them one at a time: ${owned[*]}"
    orphan="${owned[0]}"
    root=""
    if [ -f "$orphan/root-transaction" ]; then
        root="$(head -n 1 -- "$orphan/root-transaction")"
        validate_root_transaction_dir "$root" \
            || die "the interrupted update recorded an unsafe root recovery path: $root"
    fi
    token=""
    if [ -f "$orphan/native-transaction" ]; then
        token="$(head -n 1 -- "$orphan/native-transaction")"
        [[ "$token" =~ ^[0-9a-f]{32}$ ]] \
            || die "the interrupted update recorded an invalid native transaction token"
    fi
    _STACK_TXN_DIR="$orphan"
    _STACK_ROOT_TXN_DIR="$root"
    QT_RUNTIME_TRANSACTION_STARTED=0
    if [ -f "$orphan/qt-runtime-transaction" ]; then
        [ ! -L "$orphan/qt-runtime-transaction" ] && [ "$(cat "$orphan/qt-runtime-transaction")" = 1 ] \
            || die "the interrupted update recorded an invalid Qt transaction marker"
        QT_RUNTIME_TRANSACTION_STARTED=1
    fi
    MPV_TRANSACTION_STARTED=0
    if [ -f "$orphan/mpv-runtime-transaction" ]; then
        [ ! -L "$orphan/mpv-runtime-transaction" ] && [ "$(cat "$orphan/mpv-runtime-transaction")" = 1 ] \
            || die "the interrupted update recorded an invalid mpv transaction marker"
        MPV_TRANSACTION_STARTED=1
    fi
    NATIVE_TRANSACTION_TOKEN="$token"
    NATIVE_TRANSACTION_STARTED=0
    [ -z "$token" ] || NATIVE_TRANSACTION_STARTED=1
    record_stack_transaction_owner "$orphan" \
        || die "could not take over the interrupted update's recovery data"

    if [ -f "$orphan/committed" ]; then
        log "the interrupted update had already committed the new installation; finishing its cleanup"
        finish_native_runtime_transaction || {
            release_kilix_transaction_lock
            return 70
        }
    elif [ -f "$orphan/active" ]; then
        [ -n "$root" ] || die "the interrupted update left no root recovery path; inspect $orphan"
        warn "restoring the installation from before the update interrupted at $(stat -c '%y' -- "$orphan" | cut -d. -f1)"
        _STACK_TXN_ACTIVE=1
        if ! rollback_stack_transaction; then
            {
                printf 'exit-status: interrupted\n'
                printf 'when: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
                printf 'failing-command: plebian-os-update --recover-interrupted\n'
                printf 'rollback-complete: no\n'
                printf 'recover-with: pleb update --rollback (or pleb update --to <version> to go forward; a 0.2.3 or later Pleb also recovers it with a plain pleb update)\n'
                printf 'check-first: plebian-os-select-closure --show; a manual --rollback can restore an older hop\n'
                printf 'then: plebian-os-update --revalidate-current --restart\n'
            } >"$orphan/failure-reason" 2>/dev/null || true
            warn "recovery was incomplete; recovery data retained at $orphan${root:+ and $root}"
            release_kilix_transaction_lock
            return 70
        fi
        _STACK_TXN_ACTIVE=0
        if [ "${_STACK_TXN_RETAIN:-0}" = 1 ]; then
            {
                printf 'exit-status: interrupted\n'
                printf 'when: %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
                printf 'rollback-complete: yes\n'
                printf 'retained: files the interrupted update created are kept here for inspection\n'
            } >"$orphan/failure-reason" 2>/dev/null || true
            log "restored the installation from before the interrupted update"
            warn "what the interrupted update had created is kept at $orphan${root:+ and $root}"
            report_selection_against_installation
            release_kilix_transaction_lock
            return 0
        fi
        log "restored the installation from before the interrupted update"
        report_selection_against_installation
    else
        log "the interrupted update stopped before it changed anything; removing its recovery data"
        report_selection_against_installation
    fi
    if [ -n "$root" ] && ! remove_root_stack_snapshot "$root"; then
        warn "root recovery data could not be removed: $root"
        release_kilix_transaction_lock
        return 70
    fi
    rm -rf -- "$orphan"
    _STACK_TXN_DIR=""
    _STACK_ROOT_TXN_DIR=""
    release_kilix_transaction_lock
    return 0
}

begin_stack_transaction() {
    _STACK_KILIX_ROLLBACK_CONTROLLED=0
    require_standard_install_destinations
    acquire_kilix_transaction_lock
    validate_kilix_fork_stamp_path
    validate_legacy_kilix_fork_stamp_path
    validate_shared_settings_snapshot_path
    mkdir -p "$PLEB_STATE_HOME"
    chmod 0700 "$PLEB_STATE_HOME" 2>/dev/null || true
    _STACK_TXN_DIR="$(mktemp -d "$PLEB_STATE_HOME/stack-rollback.XXXXXX")" \
        || die "could not create stack rollback state"
    chmod 0700 "$_STACK_TXN_DIR"
    trap stack_transaction_cleanup EXIT
    trap 'acknowledge_update_interrupt 130' INT
    trap 'acknowledge_update_interrupt 143' TERM
    trap 'acknowledge_update_interrupt 129' HUP
    trap 'exit 141' PIPE
    record_transaction_package_baseline
    record_stack_transaction_owner "$_STACK_TXN_DIR" \
        || die "could not record the stack transaction owner"
    # Renamed into place at commit, so marking the commit needs no free space.
    : >"$_STACK_TXN_DIR/committed.prepared" \
        || die "could not prepare the stack transaction commit marker"

    record_stack_checkout "$PLEB_DIR" pleb pleb
    case "$PLEBIAN_OS_SELF_UPDATE" in
        1|yes|true|on) record_stack_checkout "$PLEBIAN_OS_DIR" os plebian-os ;;
        *) : >"$_STACK_TXN_DIR/os.skipped" ;;
    esac
    record_stack_checkout "$KILIX_DIR" kilix kilix
    record_kilix_submodule_tree
    record_stack_checkout "$KILIX95_DIR" kilix95 "kilix 95"
    snapshot_stack_path "$GPU_TERMINAL_SETTINGS_FILE" shared-settings
    snapshot_stack_path "$KILIX_PREBUILT_HOME" kilix-prebuilt
    snapshot_kilix_engine_generation
    snapshot_stack_path "$KILIX_STATE_DIRECTORY/fork-built-ref" fork-stamp
    snapshot_stack_path "$PLEB_STATE_HOME/kilix-fork-built-ref" legacy-fork-stamp
    snapshot_stack_path "$TMUX_TUI_BIN" tmux-tui-bin
    snapshot_stack_path "$TMUX_CLI_BIN" tmux-cli-bin
    snapshot_stack_path "$TMUX_TUI_STAMP" tmux-tui-stamp
    snapshot_stack_path "$KILIX_VOICE_TTS_BIN" kilix-voice-tts-bin
    snapshot_stack_path "$KILIX_VOICE_STT_BIN" kilix-voice-stt-bin
    snapshot_stack_path "$KILIX_VOICE_DAEMON_BIN" kilix-voice-daemon-bin
    snapshot_stack_path "$KILIX_VOICE_RUNTIME_LINK" kilix-voice-runtime
    snapshot_stack_path "$KILIX_VOICE_STAMP" kilix-voice-stamp
    snapshot_stack_path "$KILIX_VOICE_LIBRARY_LINK" kilix-voice-library
    snapshot_stack_path "$KILIX_VOICE_MODEL_LINK" kilix-voice-model
    acquire_voicebox_delivery_lock
    snapshot_stack_path "$KILIX_DATA_HOME/voicebox/selection.json" kilix-voicebox-selection
    snapshot_stack_path "$KILIX_PTY_BROKER_BUILD" kilix-pty-broker-build
    # The default Neuronte tree (install_neuronte_update replaces or creates it):
    # a later failure puts the previous tree back, or removes one this update made.
    snapshot_stack_path "$GPU_TERMINAL_SOURCE_HOME/neuronte" neuronte
    # Claudex checkout, entrypoint, and git bookkeeping, including absence.
    snapshot_kilix_claudex_install
    _STACK_ROOT_TXN_DIR="$(begin_root_stack_snapshot)" \
        || die "could not snapshot the installed OS/Pleb layer"
    validate_root_transaction_dir "$_STACK_ROOT_TXN_DIR" \
        || die "root stack snapshot returned an unsafe recovery path"
    # A process that dies without its EXIT trap takes these facts with it;
    # --recover-interrupted reads them back from the transaction directory.
    printf '%s\n' "$_STACK_ROOT_TXN_DIR" >"$_STACK_TXN_DIR/root-transaction" \
        || die "could not record the root recovery path"
    : >"$_STACK_TXN_DIR/active" || die "could not mark the stack transaction active"
    _STACK_TXN_ACTIVE=1
    begin_kilix_engine_mutation
    rm -f -- "$PLEB_STATE_HOME/kilix-fork-built-ref" \
        || die "could not retire the legacy Pleb-side Kilix fork stamp"
}

commit_stack_transaction() {
    commit_native_runtime_transaction || die "could not commit the selected native runtime"
    commit_kilix_engine_generation \
        || die "could not commit the coherent Kilix generation transaction"
    _STACK_TXN_COMMITTED=1
    mv -f -- "$_STACK_TXN_DIR/committed.prepared" "$_STACK_TXN_DIR/committed" 2>/dev/null \
        || : >"$_STACK_TXN_DIR/committed" 2>/dev/null || true
    _STACK_TXN_ACTIVE=0
    if ! finish_native_runtime_transaction; then
        _STACK_TXN_RETAIN=1
        printf 'native cleanup pending for token %s\n' "$NATIVE_TRANSACTION_TOKEN" \
            >"$_STACK_TXN_DIR/native-finish-pending" 2>/dev/null || true
        warn "coherent stack committed; retaining $_STACK_TXN_DIR and $_STACK_ROOT_TXN_DIR"
        trap - EXIT INT TERM HUP PIPE
        release_kilix_transaction_lock
        return 0
    fi
    if ! remove_root_stack_snapshot "$_STACK_ROOT_TXN_DIR"; then
        warn "updated stack is coherent, but root recovery data could not be removed: $_STACK_ROOT_TXN_DIR"
    else
        _STACK_ROOT_TXN_DIR=""
    fi
    rm -rf -- "$_STACK_TXN_DIR"
    _STACK_TXN_DIR=""
    trap - EXIT INT TERM HUP PIPE
    release_kilix_transaction_lock
}

test_fail_after_boundary() {
    [ "${PLEBIAN_OS_UPDATE_TEST_FAIL_AFTER:-}" != "$1" ] \
        || die "injected stack update failure after $1"
}

# Once the stack commits, the just-deployed provisioner moves a release machine
# from the Debian install snapshot to live Debian security sources. The stack
# stays committed either way; a failure is reported and the next update retries.
# A non-release image can ask for the release apt lifecycle at install time;
# that choice is install policy in /etc/default/plebian-os, never session.env.
# Parsed as the provisioner's read_firstboot_env_value does: last line wins.
release_apt_lifecycle_selected() {
    local value
    [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] && return 0
    value="$(sed -n 's/^[[:space:]]*PLEBIAN_OS_LIVE_SECURITY_UPDATES=//p' \
        "${PLEBIAN_OS_FIRSTBOOT_ENV:-/etc/default/plebian-os}" 2>/dev/null | tail -1)" || value=""
    value="${value%\"}"; value="${value#\"}"
    value="${value%\'}"; value="${value#\'}"
    [ "$value" = 1 ]
}

reconcile_release_apt_sources_after_commit() {
    release_apt_lifecycle_selected || return 0
    local helper="$PROVISION_HELPER_DST"
    local -a elevate=()
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    if [ ! -x "$helper" ] || [ -L "$helper" ]; then
        warn "stack updated, but $helper is missing or unsafe; Debian security sources were not reconciled"
        return 1
    fi
    log "reconciling Debian apt sources for security updates (needs root)"
    if ! "${elevate[@]}" "$helper" --reconcile-apt-sources; then
        warn "stack updated, but apt could not be moved to live Debian security sources; fix the reported apt problem and run plebian-os-update again"
        return 1
    fi
}

# The running desktop consumes this per-user event once. A later desktop starts
# with it as its baseline, so old updates are not announced after restarting.
notify_system_voice_update_complete() {
    [ "$(id -u)" != 0 ] || return 0
    python3 - "$KILIX_STATE_DIRECTORY" <<'VOICE_UPDATE_NOTICE'
import os
from pathlib import Path
import tempfile
import uuid
import sys
root = Path(sys.argv[1])
root.mkdir(parents=True, exist_ok=True, mode=0o700)
fd, temporary = tempfile.mkstemp(prefix='.system-voice-update-', dir=root)
try:
    with os.fdopen(fd, 'w') as stream:
        stream.write(uuid.uuid4().hex+'\n')
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(temporary, root/'system-voice-update-complete')
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
VOICE_UPDATE_NOTICE
}

restart_session_after_commit() {
    [ "$restart_arg" = --restart ] || return 0
    restart_lightdm_session
}

# /etc/pleb/session.env is operator-editable root configuration, so the window
# manager defaults are appended rather than rewritten: an explicit PLEB_WM
# (including `none`) or KILIX_RUN_ALIASES already in the file keeps winning.
# The decision is made on the file text and never on the sourced shell values,
# which can equally have come from this updater's own environment or from the
# defaults above; reading the text is also what keeps the migration idempotent
# across the many updates this helper performs. The pre-migration file is
# already captured by the root stack snapshot, so a later failure restores it.
migrate_pleb_session_env() {
    local env_path=/etc/pleb/session.env
    local -a elevate=()
    [ -e "$env_path" ] || return 0
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    log "applying the session defaults to $env_path (window manager, no automatic lock; existing values win)"
    "${elevate[@]}" bash -s -- "$env_path" <<'ROOT_SESSION_ENV'
set -euo pipefail
env_path="$1"
case "$env_path" in /etc/pleb/session.env) ;; *) exit 2 ;; esac
for dir in / /etc /etc/pleb; do
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] \
        || exit 2
    dir_mode="$(stat -c '%a' "$dir")"
    (( (8#$dir_mode & 8#22) == 0 )) || exit 2
done
[ -f "$env_path" ] && [ ! -L "$env_path" ] || exit 2
owner="$(stat -c '%u' "$env_path")"
mode="$(stat -c '%a' "$env_path")"
[ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) || exit 2
[ "$(stat -c '%s' -- "$env_path")" -le 1048576 ] || exit 2
# The decision is made on the raw bytes of the whole file by a closed grammar,
# never by sourcing, evaluating or per-line guessing (python3 is a hard
# dependency of this stack). The grammar is exactly what plebian-os-provision.sh
# renders into session.env: the guarded defaults `write_session_default` prints
# (value from printf %q: a bare word, '' or backslash-escaped characters), the
# `export NAME NAME...` lines, `#` comment lines, an optional trailing `# ...`
# comment (the kiosk `PLEB_RESPAWN=1   # ...` line), and operator lines of the
# same shapes. Any other line, any NUL, CR or non-UTF-8 byte, any comment
# ending in a backslash, and any unterminated final line other than the exact
# inherited one makes the WHOLE file uncertain: it is not written at all (no
# defaults, no comment) and one NOTE names the file, the lines and the manual
# change. A file that passes: the exact inherited PLEB_IDLE_LOCK_SECONDS=600
# line becomes 0 (unless the operator assigns the name elsewhere, which wins and
# leaves the file alone), a missing name gets its default appended, and bare
# `export NAME` lines are harmless. The final-newline state is preserved, the
# result is re-parsed with the same grammar, and success is printed only after
# the installed file is re-read and matches.
tmp="$(mktemp /etc/pleb/.session.env.XXXXXX)"
trap 'rm -f -- "$tmp"' EXIT
decision="$(python3 - "$env_path" "$tmp" <<'PY_SESSION_GATE'
import re, sys
src, dst = sys.argv[1], sys.argv[2]
# Names an assignment may use: what plebian-os-provision.sh renders into
# session.env (write_session_default, the export lines, PLEB_RESPAWN) plus every
# variable pleb-session reads from the session environment (_pleb_release_vars
# and _pleb_vars) and the documented operator settings (PLEB_WM, PLEB_AUTO_LOCK,
# PLEB_IDLE_LOCK_SECONDS, KILIX_RUN_ALIASES). Anything else, notably bash special
# and integer variables (OPTIND, RANDOM, SECONDS, LINENO, BASH_*, HIST*, IFS, PATH),
# makes the file uncertain. A test keeps this list complete against those sources.
NAMES = frozenset("""
GPU_TERMINAL_HOME GPU_TERMINAL_SETTINGS_FILE GPU_TERMINAL_SOURCE_HOME KILIX
KILIX95_ALLOW_MUTABLE_REF KILIX95_ALLOW_UNPINNED_INSTALL
KILIX95_AUTO_INSTALL KILIX95_BRANCH KILIX95_CACHE_HOME KILIX95_CONFIG_HOME
KILIX95_DATA_HOME KILIX95_DIR KILIX95_REF KILIX95_REPO KILIX95_SESSION_HOME
KILIX95_STATE_HOME KILIX95_STORAGE_HOME KILIX_ALLOW_MUTABLE_REF KILIX_BRANCH
KILIX_BUILD_DIRECTORY KILIX_CACHE_HOME KILIX_CAP_ALLOW_MUTABLE_REF
KILIX_CAP_AUTO_INSTALL KILIX_CAP_DIR KILIX_CAP_REF KILIX_CAP_REPO
KILIX_CAP_TRUST_EXISTING_CHECKOUT KILIX_CONFIG_HOME KILIX_DATA_HOME
KILIX_DESKTOP_COMMAND KILIX_DESKTOP_DIR KILIX_DESKTOP_FLAVOR
KILIX_DESKTOP_NAME KILIX_DESKTOP_PROVIDER KILIX_DESKTOP_SDK_BRANCH
KILIX_DESKTOP_SDK_REF KILIX_DESKTOP_SDK_REPO KILIX_DIR KILIX_ICEWM_BRANCH
KILIX_ICEWM_REF KILIX_ICEWM_REPO KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF
KILIX_LAND_DESKTOP_ASSETS KILIX_LAND_DESKTOP_AUDIO
KILIX_LAND_DESKTOP_AUTO_INSTALL KILIX_LAND_DESKTOP_CONFIG_HOME
KILIX_LAND_DESKTOP_DIR KILIX_LAND_DESKTOP_EXTERNAL_APPS
KILIX_LAND_DESKTOP_REF KILIX_LAND_DESKTOP_REPO
KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT KILIX_MEDIA_SDK_BRANCH
KILIX_MEDIA_SDK_REF KILIX_MEDIA_SDK_REPO KILIX_PREBUILT_HOME
KILIX_PREBUILT_SHA256 KILIX_PREBUILT_VERSION KILIX_REF KILIX_REPO
KILIX_RUN_ALIASES KILIX_RUN_ALIAS_APPS KILIX_RUN_ALIAS_EXCLUDE_APPS
KILIX_SESSION_HOME KILIX_STATE_DIRECTORY KILIX_STORAGE_HOME
KILIX_SYSTEM_MONITOR_BRANCH KILIX_SYSTEM_MONITOR_REF
KILIX_SYSTEM_MONITOR_REPO KILIX_TUI_UTILS_ALLOW_MUTABLE_REF
KILIX_TUI_UTILS_AUTO_INSTALL KILIX_TUI_UTILS_DIR KILIX_TUI_UTILS_REF
KILIX_TUI_UTILS_REPO KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT
KILIX_VOICE_LIB_SHA256 KILIX_VOICE_LIB_URL KILIX_VOICE_LIB_VERSION
KILIX_VOICE_MODEL_SHA256 KILIX_VOICE_MODEL_URL KILIX_VOICE_REF
KILIX_WAYDROID_BRANCH KILIX_WAYDROID_REF KILIX_WAYDROID_REPO
KILIX_SECRETS_BRANCH KILIX_SECRETS_REF KILIX_SECRETS_REPO
NEURONTE_REF NEURONTE_REPO
PLEBIAN_OS_APT_SNAPSHOT PLEBIAN_OS_BRANCH PLEBIAN_OS_BUILD_KILIX_FORK
PLEBIAN_OS_DIR PLEBIAN_OS_INSTALL_UV PLEBIAN_OS_INSTALL_VOICE_MODEL
PLEBIAN_OS_INSTALL_WAYDROID PLEBIAN_OS_KILIX_GO_MIN_VERSION
PLEBIAN_OS_KILIX_GO_SHA256_AMD64 PLEBIAN_OS_KILIX_GO_SHA256_ARM64
PLEBIAN_OS_KILIX_GO_VERSION PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION PLEBIAN_OS_MANAGED_INSTALL
PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES
PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE
PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256
PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL
PLEBIAN_OS_NATIVE_CONTENT_REF PLEBIAN_OS_NATIVE_DEB_BYTES
PLEBIAN_OS_NATIVE_DEB_SHA256 PLEBIAN_OS_NATIVE_DEB_URL
PLEBIAN_OS_QT_RUNTIME_URL PLEBIAN_OS_QT_RUNTIME_SHA256 PLEBIAN_OS_QT_RUNTIME_BYTES
PLEBIAN_OS_MPV_URL PLEBIAN_OS_MPV_SHA256 PLEBIAN_OS_MPV_BYTES PLEBIAN_OS_MPV_VERSION PLEBIAN_OS_MPV_SOURCE_REF PLEBIAN_OS_MPV_LAUNCHER_REF
PLEBIAN_OS_NATIVE_SOURCE_REF PLEBIAN_OS_REF PLEBIAN_OS_RELEASE
PLEBIAN_OS_RELEASE_MODE PLEBIAN_OS_RELEASE_TAG PLEBIAN_OS_RELEASE_TAG_OBJECT
PLEBIAN_OS_REPO PLEBIAN_OS_SESSION_HOME
PLEBIAN_OS_STORAGE_HOME PLEBIAN_OS_UV_INSTALLER_MAX_BYTES
PLEBIAN_OS_UV_INSTALLER_SHA256 PLEBIAN_OS_UV_VERSION PLEBIAN_OS_VERSION
PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 PLEB_AUTO_LOCK PLEB_BG PLEB_BRANCH
PLEB_CACHE_HOME PLEB_CONFIG_HOME PLEB_DATA_HOME PLEB_DESKTOP PLEB_DIR
PLEB_IDLE_LOCK_SECONDS PLEB_INPUT_METHOD PLEB_KILIX_ARGS PLEB_LOG
PLEB_NO_FILL PLEB_OPENBOX_CONFIG PLEB_RECOVER_CRASHES PLEB_REF PLEB_REPO
PLEB_RESPAWN PLEB_SESSION_HOME PLEB_SESSION_SERVICES PLEB_STATE_HOME
PLEB_STORAGE_HOME PLEB_WM PLEB_WM_TIMEOUT
""".split())
NAME = r'[A-Z][A-Z0-9_]*'
WORD = r"(?:[A-Za-z0-9_./:@%+,=~\u0080-\U0010ffff-]|\\[^\n])*"
# bash printf %q writes a string that contains a control character as $'...' using
# \a \b \t \n \v \f \r \E for those bytes, a 3-digit octal for the other
# control bytes and DEL, \\ and \' for backslash and quote, and the raw
# printable text (bytes >= 0x80 are raw or octal depending on the locale). The
# gate accepts that form only: octals for bytes printf %q really escapes
# (001-006, 016-032, 034-037, 177 and 200-377; never 000, never printable ASCII,
# never a byte that has a named escape), the named escapes, and at least one
# control escape in the string (otherwise printf %q would not have used $'...').
# Octal 200-377 is a safe literal superset (a locale-independent spelling of a
# high byte): ANSI-C quoting performs no expansion.
ANSIC = r"(?P<ansi>\$'(?:[^'\\\x00-\x1f\x7f]|\\(?:[abEfnrtv\\']|[0-7]{3}))*')"
CONTROL_OCTALS = {*range(1, 7), *range(14, 27), *range(28, 32), 127, *range(128, 256)}

def ansic_canonical(text):
    body = text[2:-1]
    has_control = False
    for m in re.finditer(r"\\([abEfnrtv]|[0-7]{3}|.)", body):
        e = m.group(1)
        if e in 'abEfnrtv' and len(e) == 1: has_control = True
        elif len(e) == 3:
            if int(e, 8) not in CONTROL_OCTALS: return False
            has_control = True
    return has_control

VAL = rf"(?:{WORD}|'[^'\n]*'|\"[^$`\\\"\n]*\"|{ANSIC})"
BLANK = re.compile(r'[ \t]*')
COMMENT = re.compile(r'[ \t]*#[^\n]*')
ASSIGN = re.compile(rf'[ \t]*(?:export[ \t]+)?({NAME})={VAL}(?:[ \t]+#[^\n]*)?[ \t]*')
EXPORT = re.compile(rf'[ \t]*export((?:[ \t]+{NAME})+)[ \t]*')
GUARD = re.compile(rf'if \[ -z "\$\{{({NAME})\+x\}}" \]; then ({NAME})={VAL}; fi')
IDLE = 'PLEB_IDLE_LOCK_SECONDS'
def guard(n, v): return f'if [ -z "${{{n}+x}}" ]; then {n}={v}; fi'
OLD = guard(IDLE, '600')
NEW = guard(IDLE, '0')
WANT = (('PLEB_WM', 'openbox'), ('KILIX_RUN_ALIASES', '1'), (IDLE, '0'))
# An unterminated final line is accepted only if this updater itself wrote it.
OURS = {OLD, NEW} | {guard(n, v) for n, v in WANT}

def analyze(data):
    """Return (problems, defined, inherited_line_numbers, operator_assigns_idle)."""
    problems, defined, inherited, operator = [], set(), [], False
    line_of = lambda off: data.count(b'\n', 0, off) + 1
    for label, needle in (('NUL byte', b'\0'), ('carriage return', b'\r')):
        i = data.find(needle)
        if i >= 0: problems.append((line_of(i), f'{label} at byte offset {i}'))
    try: text = data.decode('utf-8')
    except UnicodeDecodeError as e:
        problems.append((line_of(e.start), f'not UTF-8 at byte offset {e.start}'))
        return problems, defined, inherited, operator
    lines = text.split('\n')
    last = lines.pop()  # '' when the file ends with a newline
    if last != '':
        if last not in OURS: problems.append((len(lines) + 1, 'unterminated final line'))
        lines.append(last)
    for n, line in enumerate(lines, 1):
        if line == OLD: inherited.append(n); defined.add(IDLE); continue
        if BLANK.fullmatch(line): continue
        if COMMENT.fullmatch(line):
            if line.endswith('\\'): problems.append((n, 'comment ending in a backslash'))
            continue
        m = ASSIGN.fullmatch(line)
        if m and m.group('ansi') and not ansic_canonical(m.group('ansi')):
            problems.append((n, 'ANSI-C quoted value that printf %q would not write')); continue
        if m:
            if m.group(1) not in NAMES: problems.append((n, f'name {m.group(1)[:64]} is not a session setting'))
            elif re.search(r'#[^\n]*\\$', line): problems.append((n, 'comment ending in a backslash'))
            else: defined.add(m.group(1)); operator |= (m.group(1) == IDLE)
            continue
        m = GUARD.fullmatch(line)
        if m and m.group('ansi') and not ansic_canonical(m.group('ansi')):
            problems.append((n, 'ANSI-C quoted value that printf %q would not write')); continue
        if m and m.group(1) == m.group(2):
            if m.group(1) not in NAMES: problems.append((n, f'name {m.group(1)[:64]} is not a session setting'))
            else: defined.add(m.group(1)); operator |= (m.group(1) == IDLE)
            continue
        m = EXPORT.fullmatch(line)
        if m:
            odd = [x for x in m.group(1).split() if x not in NAMES]
            if odd: problems.append((n, f'name {odd[0][:64]} is not a session setting'))
            continue
        problems.append((n, 'outside the session.env grammar'))
    return problems, defined, inherited, operator

data = open(src, 'rb').read()
problems, defined, inherited, operator = analyze(data)
if problems:
    # Whole problem entries only, within a budget that keeps the journal message
    # (prefix + file name + detail) under 1 KiB; room for "and N more" is always
    # reserved, and no entry is cut in half.
    entries = [f'line {n}: {why}' for n, why in sorted(problems)]
    budget = min(700, 1024 - len(f'plebian-os-update: session.env unchanged: {src} ()'.encode()))
    reserve = len(f'; and {len(entries)} more')   # sized from the real count, any number of digits
    shown, used = [], 0
    for i, e in enumerate(entries):
        cost = len(e.encode()) + (2 if shown else 0)
        left = len(entries) - i
        if len(shown) < 8 and used + cost + (0 if left == 1 else reserve) <= budget:
            shown.append(e); used += cost
        else:
            break
    detail = '; '.join(shown)
    if len(shown) < len(entries):
        more = f'and {len(entries) - len(shown)} more'
        detail = (detail + '; ' + more) if shown else more
    print('uncertain|' + detail); sys.exit(0)
text = data.decode('utf-8')
migrate = bool(inherited) and not operator
out = text
if migrate:
    parts = re.findall(r'[^\n]*\n|[^\n]+', text)
    out = ''.join((NEW + ('\n' if p.endswith('\n') else '')) if p.rstrip('\n') == OLD else p for p in parts)
added = [(n, v) for n, v in WANT if n not in defined and not (n == IDLE and operator)]
# The file's end keeps the state it had (terminated or not); a newline is added
# before the additions only because shell needs it between two lines.
terminated = data.endswith(b'\n') or data == b''
if added:
    block = ['# Added by plebian-os-update — session defaults.'] + [guard(n, v) for n, v in added]
    sep = '\n' if out and not out.endswith('\n') else ''
    out = out + sep + '\n'.join(block) + ('\n' if terminated else '')
raw = out.encode('utf-8')
again = analyze(raw)
if again[0] or (migrate and OLD in out.split('\n')) or raw.endswith(b'\n') != terminated:
    print('uncertain|result-verification'); sys.exit(0)
if raw == data:
    print('unchanged'); sys.exit(0)
open(dst, 'wb').write(raw)
print('write|' + (' '.join(n for n, _ in added) or '-') + '|' + ('migrated' if migrate else 'kept'))
PY_SESSION_GATE
)" || exit 1
case "$decision" in
    uncertain\|*)
        detail="${decision#uncertain|}"
        note="$env_path was not changed: it is outside the grammar this update can read safely ($detail); no session defaults were added and PLEB_IDLE_LOCK_SECONDS was left as is. To have no automatic screen lock, make sure it sets PLEB_IDLE_LOCK_SECONDS=0 (the new default); any positive value keeps locking on."
        printf 'plebian-os-update: NOTE: %s\n' "$note" >&2
        # Durable record: the system journal, which rotates, bounds and protects
        # it (no file of our own). One bounded message, each attempt bounded in
        # time; a failure or timeout is not fatal and the stderr NOTE stays.
        msg="plebian-os-update: session.env unchanged: $env_path ($detail)"
        msg="${msg:0:1024}"
        # timeout (coreutils, an Essential package) runs the command in its own
        # process group; at the deadline it sends KILL to that whole group. A
        # hard kill rather than TERM then KILL, because `-k` only escalates while
        # the direct child is alive: a tool that exits on TERM would leave a
        # TERM-ignoring descendant running.
        bounded() {
            local secs="$1"
            shift
            timeout -s KILL "$secs" "$@"
        }
        recorded=0 tried='' skipped=0
        if ! command -v timeout >/dev/null 2>&1; then
            skipped=1
        elif command -v logger >/dev/null 2>&1; then
            tried="logger"
            bounded 5 logger -t plebian-os-update -p user.notice -- "$msg" 2>/dev/null && recorded=1
        fi
        if [ "$skipped" = 0 ] && [ "$recorded" = 0 ] && command -v systemd-cat >/dev/null 2>&1; then
            tried="${tried:+$tried, }systemd-cat"
            bounded 5 systemd-cat -t plebian-os-update -p notice <<<"$msg" 2>/dev/null && recorded=1
        fi
        if [ "$recorded" = 1 ]; then
            printf 'plebian-os-update: this note is also recorded in the system journal (journalctl -t plebian-os-update)\n' >&2
        elif [ "$skipped" = 1 ]; then
            printf 'plebian-os-update: timeout unavailable; no additional record was made\n' >&2
        elif [ -n "$tried" ]; then
            printf 'plebian-os-update: %s failed or timed out (5 s limit each); no additional record was made\n' "$tried" >&2
        else
            printf 'plebian-os-update: neither logger nor systemd-cat is installed; no additional record was made\n' >&2
        fi
        exit 0 ;;
    unchanged) exit 0 ;;
    write\|*) ;;
    *) exit 1 ;;
esac
chmod 0644 "$tmp"
expected="$(sha256sum -- "$tmp")" || exit 1
expected="${expected%% *}"
mv -fT -- "$tmp" "$env_path"
trap - EXIT
actual="$(sha256sum -- "$env_path")" || exit 1
[ "${actual%% *}" = "$expected" ] || { echo "plebian-os-update: $env_path does not match what was written" >&2; exit 1; }
IFS='|' read -r _ added migrated <<<"$decision"
[ "$added" = - ] || printf 'plebian-os-update: added %s to %s\n' "$added" "$env_path"
[ "$migrated" != migrated ] || printf 'plebian-os-update: PLEB_IDLE_LOCK_SECONDS 600 -> 0 (no automatic lock) in %s\n' "$env_path"
ROOT_SESSION_ENV
}

validate_checkout_origin() {
    local dir="$1" repo="$2" label="$3" remote
    [ -d "$dir/.git" ] || return 0
    remote="$(git -C "$dir" config --get remote.origin.url 2>/dev/null || true)"
    if [ -n "$remote" ] && [ "$remote" != "$repo" ] \
        && [ "${PLEBIAN_OS_TRUST_EXISTING_CHECKOUT:-0}" != 1 ]; then
        die "$label checkout at $dir has origin '$remote', expected '$repo' (set PLEBIAN_OS_TRUST_EXISTING_CHECKOUT=1 to override)"
    fi
}

require_clean_pinned_checkout() {
    local dir="$1" label="$2" dirty
    dirty="$(git -C "$dir" status --porcelain --untracked-files=normal 2>/dev/null)" \
        || die "could not inspect pinned $label checkout at $dir"
    [ -z "$dirty" ] \
        || die "pinned $label checkout at $dir has local changes; refusing to overwrite or execute it"
}

checkout_pinned_ref() {
    local dir="$1" ref="$2" label="$3" resolved actual
    local candidate_tag="${_PLEBIAN_OS_LOCAL_CANDIDATE_TAG:-v$PLEBIAN_OS_VERSION}"
    require_clean_pinned_checkout "$dir" "$label"
    if [ "$label" = plebian-os ] \
        && [ "$dir" = "$PLEBIAN_OS_DIR" ] \
        && { [ "$ref" = "$candidate_tag" ] \
            || [ "$ref" = "$_PLEBIAN_OS_LOCAL_CANDIDATE_COMMIT" ]; } \
        && [ -n "${_PLEBIAN_OS_LOCAL_CANDIDATE_TAG_OBJECT:-}" ] \
        && [ -n "${_PLEBIAN_OS_LOCAL_CANDIDATE_COMMIT:-}" ]; then
        # The stable tag deliberately does not exist on origin during release
        # qualification. The earlier candidate gate bound its annotated tag,
        # manifest and deployed handoff bytes. Recheck both immutable object
        # identities here so a changed local tag cannot cross that boundary.
        [ "$(git -C "$dir" rev-parse --verify "refs/tags/$candidate_tag" 2>/dev/null)" \
            = "$_PLEBIAN_OS_LOCAL_CANDIDATE_TAG_OBJECT" ] \
            || die "validated local Plebian-OS candidate tag $candidate_tag changed before checkout"
        resolved="$(git -C "$dir" rev-parse --verify "${candidate_tag}^{commit}" 2>/dev/null)" \
            || die "validated local Plebian-OS candidate $candidate_tag no longer resolves to a commit"
        [ "$resolved" = "$_PLEBIAN_OS_LOCAL_CANDIDATE_COMMIT" ] \
            || die "validated local Plebian-OS candidate commit changed before checkout"
        log "using already-validated unpublished Plebian-OS candidate $ref at $resolved"
    else
        # FETCH_HEAD binds resolution to the object returned by this origin
        # fetch. Component refs and ordinary OS refs never inherit the local
        # prepublication exception.
        git -C "$dir" fetch --force origin "$ref" \
            || die "$label fetch of pinned ref $ref failed"
        resolved="$(git -C "$dir" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null)" \
            || die "pinned $label ref $ref did not resolve to a commit"
    fi
    git -C "$dir" checkout --detach "$resolved" \
        || die "could not check out pinned $label ref $ref ($resolved)"
    actual="$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null)" \
        || die "could not verify pinned $label checkout HEAD"
    [ "$actual" = "$resolved" ] \
        || die "pinned $label checkout resolved to $resolved but HEAD is $actual"
    require_clean_pinned_checkout "$dir" "$label"
    log "$label pinned ref $ref verified at $actual"
}

update_pleb_checkout() {
    validate_checkout_origin "$PLEB_DIR" "$PLEB_REPO" "pleb"
    if [ -n "$PLEB_REF" ]; then
        log "checking out pinned pleb ref $PLEB_REF"
        checkout_pinned_ref "$PLEB_DIR" "$PLEB_REF" "pleb"
        return
    fi

    if [ -n "$PLEB_BRANCH" ]; then
        log "updating pleb branch $PLEB_BRANCH"
        git -C "$PLEB_DIR" fetch --prune origin "$PLEB_BRANCH"
        current="$(git -C "$PLEB_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)"
        if [ "$current" != "$PLEB_BRANCH" ]; then
            if git -C "$PLEB_DIR" show-ref --verify --quiet "refs/heads/$PLEB_BRANCH"; then
                git -C "$PLEB_DIR" checkout "$PLEB_BRANCH"
            else
                git -C "$PLEB_DIR" checkout --track -b "$PLEB_BRANCH" "origin/$PLEB_BRANCH"
            fi
        fi
        git -C "$PLEB_DIR" merge --ff-only "origin/$PLEB_BRANCH"
        return
    fi

    git -C "$PLEB_DIR" pull --ff-only
}

# Refresh (or clone) the plebian-os checkout, honoring an exact PLEBIAN_OS_REF
# pin or a branch, mirroring update_pleb_checkout. Any enabled self-update
# failure aborts the command; reporting success after a partial OS redeploy is
# worse than leaving the previous coherent layer in place.
update_os_checkout() {
    local current
    if [ -d "$PLEBIAN_OS_DIR/.git" ]; then
        local remote
        remote="$(git -C "$PLEBIAN_OS_DIR" config --get remote.origin.url 2>/dev/null || true)"
        if [ -n "$remote" ] && [ "$remote" != "$PLEBIAN_OS_REPO" ] \
            && [ "${PLEBIAN_OS_TRUST_EXISTING_CHECKOUT:-0}" != 1 ]; then
            warn "plebian-os checkout at $PLEBIAN_OS_DIR has origin '$remote', expected '$PLEBIAN_OS_REPO' — skipping self-update"
            return 1
        fi
    else
        log "cloning plebian-os -> $PLEBIAN_OS_DIR"
        local clone_args=()
        [ -n "$PLEBIAN_OS_BRANCH" ] && clone_args=(--branch "$PLEBIAN_OS_BRANCH")
        git clone "${clone_args[@]}" "$PLEBIAN_OS_REPO" "$PLEBIAN_OS_DIR" || return 1
    fi
    if [ -n "$PLEBIAN_OS_REF" ]; then
        checkout_pinned_ref "$PLEBIAN_OS_DIR" "$PLEBIAN_OS_REF" "plebian-os"
        return 0
    fi
    if [ -n "$PLEBIAN_OS_BRANCH" ]; then
        git -C "$PLEBIAN_OS_DIR" fetch --prune origin "$PLEBIAN_OS_BRANCH" || return 1
        current="$(git -C "$PLEBIAN_OS_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)"
        if [ "$current" != "$PLEBIAN_OS_BRANCH" ]; then
            if git -C "$PLEBIAN_OS_DIR" show-ref --verify --quiet "refs/heads/$PLEBIAN_OS_BRANCH"; then
                git -C "$PLEBIAN_OS_DIR" checkout "$PLEBIAN_OS_BRANCH" || return 1
            else
                git -C "$PLEBIAN_OS_DIR" checkout --track -b "$PLEBIAN_OS_BRANCH" "origin/$PLEBIAN_OS_BRANCH" || return 1
            fi
        fi
        git -C "$PLEBIAN_OS_DIR" merge --ff-only "origin/$PLEBIAN_OS_BRANCH" || return 1
        return 0
    fi
    git -C "$PLEBIAN_OS_DIR" pull --ff-only || return 1
}

# Resolve only stable semantic release tags.  A plain update is a release
# update, not merely a revalidation of whatever closure happens to be selected
# already.  Non-release tags such as media-v1 and prerelease spellings are
# deliberately ignored.
latest_published_release() {
    local refs latest
    refs="$(git ls-remote --refs --tags "$PLEBIAN_OS_REPO" 'refs/tags/v*')" \
        || die "could not query published Plebian-OS releases from $PLEBIAN_OS_REPO"
    latest="$(printf '%s\n' "$refs" \
        | awk '$2 ~ /^refs\/tags\/v[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$/ {
                   sub(/^refs\/tags\/v/, "", $2); print $2
               }' \
        | LC_ALL=C sort -V \
        | tail -n 1)"
    [ -n "$latest" ] \
        || die "no published stable vX.Y.Z or vX.Y.Z.N release tags were found at $PLEBIAN_OS_REPO"
    printf '%s\n' "$latest"
}

# The exact candidate tag the selected closure records, or nothing. Selectors
# from 0.2.3 on record PLEBIAN_OS_RELEASE_TAG and its tag object; a closure
# written earlier records neither and is judged by PLEBIAN_OS_VERSION alone.
recorded_release_candidate_tag() {
    local version="$1" tag="${PLEBIAN_OS_RELEASE_TAG:-}"
    local object="${PLEBIAN_OS_RELEASE_TAG_OBJECT:-}"
    [ -n "$tag" ] || return 0
    if ! valid_release_tag "$version" "$tag" || [[ ! "$object" =~ ^[0-9a-f]{40}$ ]]; then
        warn "ignoring recorded release tag '$tag': it does not identify a tag object of release $version"
        return 0
    fi
    [ "$tag" = "v$version" ] || printf '%s\n' "$tag"
}

release_is_newer() {
    local candidate="$1" installed="$2" highest
    [[ "$candidate" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 1
    [[ "$installed" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 1
    [ "$candidate" != "$installed" ] || return 1
    highest="$(printf '%s\n%s\n' "$installed" "$candidate" \
        | LC_ALL=C sort -V | tail -n 1)"
    [ "$highest" = "$candidate" ]
}

# Permit the current, locally tagged release candidate to continue updating
# while publication is pending. The tag must describe the exact installed
# closure and the deployed handoff tools must still be its bytes.
local_candidate_matches_selected_closure() {
    local version="$1" tag manifest key line value
    local selector="${PLEBIAN_OS_INSTALLED_SELECTOR:-$PLEBIAN_OS_BINDIR/plebian-os-select-closure}"
    local updater="${PLEBIAN_OS_INSTALLED_UPDATER:-$PLEBIAN_OS_BINDIR/plebian-os-update}"
    local temp tag_object tag_commit
    _PLEBIAN_OS_LOCAL_CANDIDATE_TAG=""
    _PLEBIAN_OS_LOCAL_CANDIDATE_TAG_OBJECT=""
    _PLEBIAN_OS_LOCAL_CANDIDATE_COMMIT=""
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] \
        && [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        && [ "${PLEBIAN_OS_RELEASE:-}" = "$version" ] || return 1
    tag="${PLEBIAN_OS_REF:-v$version}"
    if [[ "$tag" =~ ^[0-9a-f]{40}$ ]]; then
        # The installed closure persists a peeled commit. Recover its one exact
        # manifest tag, rather than guessing stable or scanning mutable tags.
        tag="$(git -C "$PLEBIAN_OS_DIR" show "$tag:releases/$version.env" 2>/dev/null \
            | awk -F= '$1 == "PLEBIAN_OS_REF" { value=$2; count++ } END { if (count != 1) exit 1; print value }')" || return 1
    fi
    valid_release_tag "$version" "$tag" || return 1
    [ "$(git -C "$PLEBIAN_OS_DIR" cat-file -t "refs/tags/$tag" 2>/dev/null)" = tag ] || return 1
    tag_object="$(git -C "$PLEBIAN_OS_DIR" rev-parse --verify "refs/tags/$tag" 2>/dev/null)" \
        || return 1
    tag_commit="$(git -C "$PLEBIAN_OS_DIR" rev-parse --verify "$tag^{commit}" 2>/dev/null)" \
        || return 1
    [[ "$tag_object" =~ ^[0-9a-f]{40}$ ]] \
        && [[ "$tag_commit" =~ ^[0-9a-f]{40}$ ]] || return 1
    case "${PLEBIAN_OS_REF:-}" in
        "$tag"|"$tag_commit") ;;
        *) return 1 ;;
    esac
    [ "$(git -C "$PLEBIAN_OS_DIR" show "$tag:VERSION" 2>/dev/null)" = "$version" ] || return 1
    manifest="$(git -C "$PLEBIAN_OS_DIR" show "$tag:releases/$version.env" 2>/dev/null)" || return 1
    temp="$(mktemp -d "${TMPDIR:-/tmp}/plebian-os-candidate.XXXXXX")" || return 1
    if ! git -C "$PLEBIAN_OS_DIR" show "$tag:provision/plebian-os-select-closure.sh" >"$temp/selector" \
        || ! git -C "$PLEBIAN_OS_DIR" show "$tag:provision/plebian-os-update.sh" >"$temp/updater" \
        || ! cmp -s "$temp/selector" "$selector" \
        || ! cmp -s "$temp/updater" "$updater"; then
        rm -rf -- "$temp"
        return 1
    fi
    # --show is the installed selector's authoritative list of closure keys.
    local keys
    keys="$("$selector" --show 2>/dev/null)" || { rm -rf -- "$temp"; return 1; }
    while IFS= read -r line; do
        key="$(printf '%s\n' "$line" | sed -n -e 's/^  \([A-Z][A-Z0-9_]*\)=.*/\1/p' -e 's/^  \([A-Z][A-Z0-9_]*\) (not set)$/\1/p')"
        [ -n "$key" ] || continue
        # PLEBIAN_OS_RELEASE is the selector's runtime identity for the chosen
        # manifest, not a manifest pin. Its exact equality to version was
        # already required above.
        [ "$key" != PLEBIAN_OS_RELEASE ] || continue
        # The selection records the tag it resolved and that tag's object; a
        # manifest never pins either. The tag binding was checked above.
        case "$key" in PLEBIAN_OS_RELEASE_TAG|PLEBIAN_OS_RELEASE_TAG_OBJECT) continue ;; esac
        value="${!key-}"
        # Closure selection resolves pins before writing the root-owned
        # session file. For the OS candidate, the selected value is therefore
        # the peeled commit while the signed-off manifest retains its annotated
        # tag spelling. Their equality was bound above; compare the manifest
        # with that spelling here.
        if [ "$key" = PLEBIAN_OS_REF ] && [ "$value" = "$tag_commit" ]; then
            value="$tag"
        fi
        if ! printf '%s\n' "$manifest" | awk -v k="$key" -v v="$value" '
            index($0, "#") == 1 || $0 == "" { next }
            index($0, "=") { name=substr($0,1,index($0,"=")-1); val=substr($0,index($0,"=")+1); gsub(/^\"|\"$/, "", val); if (name==k && val==v) found=1 }
            END { exit !found }
        '; then rm -rf -- "$temp"; return 1; fi
    done <<<"$keys"
    rm -rf -- "$temp"
    _PLEBIAN_OS_LOCAL_CANDIDATE_TAG="$tag"
    _PLEBIAN_OS_LOCAL_CANDIDATE_TAG_OBJECT="$tag_object"
    _PLEBIAN_OS_LOCAL_CANDIDATE_COMMIT="$tag_commit"
    return 0
}

ensure_os_source_checkout_for_selection() {
    local parent remote
    case "$PLEBIAN_OS_DIR" in
        /*) ;;
        *) die "PLEBIAN_OS_DIR must be absolute before selecting a release: $PLEBIAN_OS_DIR" ;;
    esac
    if [ -d "$PLEBIAN_OS_DIR/.git" ]; then
        remote="$(git -C "$PLEBIAN_OS_DIR" config --get remote.origin.url 2>/dev/null || true)"
        if [ "$remote" != "$PLEBIAN_OS_REPO" ] \
            && [ "${PLEBIAN_OS_TRUST_EXISTING_CHECKOUT:-0}" != 1 ]; then
            die "Plebian-OS checkout at $PLEBIAN_OS_DIR has origin '${remote:-unset}', expected '$PLEBIAN_OS_REPO' (set PLEBIAN_OS_TRUST_EXISTING_CHECKOUT=1 to override)"
        fi
        return 0
    fi
    [ ! -e "$PLEBIAN_OS_DIR" ] \
        || die "Plebian-OS source path exists but is not a git checkout: $PLEBIAN_OS_DIR"
    parent="$(dirname -- "$PLEBIAN_OS_DIR")"
    mkdir -p -- "$parent" \
        || die "could not create Plebian-OS source parent: $parent"
    log "cloning Plebian-OS release source -> $PLEBIAN_OS_DIR"
    git clone --no-recurse-submodules "$PLEBIAN_OS_REPO" "$PLEBIAN_OS_DIR" \
        || die "could not clone Plebian-OS release source"
}

# Called from the EXIT trap armed once the closure has been selected but the
# target updater has not yet taken over. A non-zero exit there means the machine
# is pinned to the new release with the old one installed, which is the state
# an operator most needs named.
warn_release_hop_split_state() {
    [ "${1:-0}" -eq 0 ] && return 0
    warn "the selected closure was already advanced ${_RELEASE_HOP_FROM:-?} -> ${_RELEASE_HOP_TO:-?} before this failure"
    warn "the previous release is still installed; /etc/pleb/session.env now names the target"
    warn "to put the previous closure back, run 'pleb update --rollback' (or 'pleb update --to <version>' to go forward); a 0.2.3 or later Pleb also recovers the hop with a plain 'pleb update'"
    warn "or look at 'plebian-os-select-closure --show' first: a manual --rollback restores the newest record not yet restored, which can be an older hop"
    return 0
}

select_latest_release_if_needed() {
    local latest target_commit stage selector rc release_keys key candidate_tag
    local -a relaunch_args=() relaunch_env=(env)
    [ "$select_latest_release" = 1 ] || {
        log "explicitly revalidating selected release $PLEBIAN_OS_VERSION"
        return 0
    }
    [[ "$PLEBIAN_OS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        || die "selected PLEBIAN_OS_VERSION '$PLEBIAN_OS_VERSION' is not a release version; use --revalidate-current only for recovery"
    latest="$(latest_published_release)"
    candidate_tag="$(recorded_release_candidate_tag "$PLEBIAN_OS_VERSION")"
    if [ "$latest" = "$PLEBIAN_OS_VERSION" ] && [ -n "$candidate_tag" ]; then
        # Same VERSION, but the closure records a candidate and the final is
        # published: select it through the final's own selector below.
        log "release candidate $candidate_tag is selected and final release v$latest is published"
    elif [ "$latest" = "$PLEBIAN_OS_VERSION" ]; then
        log "Plebian-OS $PLEBIAN_OS_VERSION is the latest published release"
        return 0
    elif ! release_is_newer "$latest" "$PLEBIAN_OS_VERSION"; then
        if [ "$restart_arg" = --restart ] \
            && local_candidate_matches_selected_closure "$PLEBIAN_OS_VERSION"; then
            log "unpublished candidate v$PLEBIAN_OS_VERSION matches the selected release closure; continuing update"
            return 0
        fi
        die "published release $latest is not newer than selected release $PLEBIAN_OS_VERSION; refusing an implicit downgrade"
    fi

    if [ -n "$candidate_tag" ] && [ "$latest" = "$PLEBIAN_OS_VERSION" ]; then
        log "new published release found: $candidate_tag -> v$latest"
    else
        log "new published release found: $PLEBIAN_OS_VERSION -> $latest"
    fi
    ensure_os_source_checkout_for_selection
    git -C "$PLEBIAN_OS_DIR" fetch --force origin "refs/tags/v$latest" \
        || die "could not fetch target release tag v$latest"
    target_commit="$(git -C "$PLEBIAN_OS_DIR" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null)" \
        || die "target release tag v$latest did not resolve to a commit"
    stage="$(mktemp -d "${TMPDIR:-/tmp}/plebian-os-latest.XXXXXX")" \
        || die "could not allocate target-selector staging"
    selector="$stage/plebian-os-select-closure"
    if ! git -C "$PLEBIAN_OS_DIR" show \
            "$target_commit:provision/plebian-os-select-closure.sh" >"$selector"; then
        rm -rf -- "$stage"
        die "published release v$latest does not contain its closure selector"
    fi
    chmod 0700 -- "$selector"
    if ! bash -n "$selector"; then
        rm -rf -- "$stage"
        die "published release v$latest contains an invalid closure selector"
    fi

    log "validating and selecting the complete $latest release closure"
    if "$selector" "$latest" --source "$PLEBIAN_OS_DIR"; then
        rc=0
    else
        rc=$?
    fi
    rm -rf -- "$stage"
    [ "$rc" -eq 0 ] \
        || die "target release $latest closure selection failed (status $rc)"
    # From here the closure IS selected while the previous release is still
    # installed. Every failure between this point and the exec below leaves the
    # machine in that split state, and each one is a plain `die` that exits
    # before any rollback boundary exists. Warn from an EXIT trap so no future
    # failure added in this window can be silent about it. The trap does not
    # survive the exec, so a successful hop says nothing.
    _RELEASE_HOP_FROM="$PLEBIAN_OS_VERSION"
    _RELEASE_HOP_TO="$latest"
    trap 'warn_release_hop_split_state $?' EXIT
    [ -x $PLEBIAN_OS_BINDIR/plebian-os-update ] \
        || die "target release $latest did not deploy an executable updater"
    [ "$restart_arg" != --restart ] || relaunch_args+=(--restart)
    release_keys="$(selected_release_environment_keys)" \
        || die "could not prepare a clean target-release environment"
    while IFS= read -r key; do
        [ -n "$key" ] || continue
        relaunch_env+=(-u "$key")
    done <<<"$release_keys"
    log "release $latest selected; relaunching its updater"
    # Tell the relaunched updater that the closure was already moved. Selection
    # commits before any rollback boundary exists, so a later failure -- even
    # one whose stack rollback succeeds completely -- leaves the machine pinned
    # to the target with the previous release still installed. Without this the
    # successful-rollback path reports full restoration and says nothing about
    # the closure, which is the one thing it did not restore.
    relaunch_env+=("PLEBIAN_OS_RELEASE_HOP_FROM=$PLEBIAN_OS_VERSION")
    # Replacing this process is the transaction boundary.
    # shellcheck disable=SC2093
    exec "${relaunch_env[@]}" $PLEBIAN_OS_BINDIR/plebian-os-update "${relaunch_args[@]}"
    die "could not relaunch the $latest updater"
}

# Copy every required OS-layer file into an unprivileged staging directory and
# validate the complete set before any privileged destination is touched.
stage_and_validate_os_layer() {
    local prov="$PLEBIAN_OS_DIR/provision" stage="$1" file
    local wallpaper_expected wallpaper_update_expected wallpaper_actual
    local attribution_expected attribution_update_expected attribution_actual
    local license_expected license_update_expected license_actual
    local required=(
        "$prov/plebian-os-provision.sh"
        "$prov/install-deps.sh"
        "$prov/plebian-os-install-ollama-converter"
        "$prov/plebian-os-install-diarization-converter"
        "$prov/plebian-os-install-encodec-converter"
        "$prov/plebian-os-install-kilix-vulkan-tts"
        "$prov/plebian-os-install-kilix-ollama-runtime"
        "$prov/plebian-os-native-runtime"
        "$prov/plebian-os-source-carrier"
        "$prov/plebian-os-qt-runtime"
        "$prov/plebian-os-mpv-runtime"
        "$prov/native_package.py"
        "$prov/native_state.py"
        "$prov/native_process.py"
        "$prov/native_runtime.py"
        "$prov/plebian-os-passwd"
        "$prov/plebian-os-update.sh"
        "$prov/plebian-os-firstboot.service"
        "$prov/plebian-os-firstboot-attempt"
        "$PLEBIAN_OS_DIR/VERSION"
        "$PLEBIAN_OS_DIR/assets/desktop/plebian-os.png"
        "$PLEBIAN_OS_DIR/assets/installer/ATTRIBUTION.md"
        "$PLEBIAN_OS_DIR/assets/COPYING.GPL-2"
        "$prov/lightdm-gtk-greeter.conf"
        "$prov/plebian-os-select-closure.sh"
        "$prov/plebian-os-nvidia-driver"
        "$prov/plebian-os-ssh-server"
    )
    for file in "${required[@]}"; do
        [ -f "$file" ] || die "OS-layer checkout is incomplete; required file missing: $file"
    done
    [ ! -L "$PLEBIAN_OS_DIR/assets/desktop/plebian-os.png" ] \
        || die "OS-layer checkout has an unsafe wallpaper symlink"
    [ ! -L "$PLEBIAN_OS_DIR/assets/installer/ATTRIBUTION.md" ] \
        || die "OS-layer checkout has an unsafe attribution symlink"
    [ ! -L "$PLEBIAN_OS_DIR/assets/COPYING.GPL-2" ] \
        || die "OS-layer checkout has an unsafe GPL license symlink"
    [ ! -L "$prov/lightdm-gtk-greeter.conf" ] \
        || die "OS-layer checkout has an unsafe LightDM greeter configuration symlink"

    install -m 0755 "$prov/plebian-os-provision.sh" "$stage/plebian-os-provision"
    install -m 0755 "$prov/install-deps.sh" "$stage/plebian-os-install-deps"
    install -m 0755 "$prov/plebian-os-install-ollama-converter" \
        "$stage/plebian-os-install-ollama-converter"
    install -m 0755 "$prov/plebian-os-install-diarization-converter" \
        "$stage/plebian-os-install-diarization-converter"
    install -m 0755 "$prov/plebian-os-install-encodec-converter" \
        "$stage/plebian-os-install-encodec-converter"
    install -m 0755 "$prov/plebian-os-install-kilix-vulkan-tts" \
        "$stage/plebian-os-install-kilix-vulkan-tts"
    install -m 0755 "$prov/plebian-os-install-kilix-ollama-runtime" \
        "$stage/plebian-os-install-kilix-ollama-runtime"
    [ ! -L "$prov/plebian-os-native-runtime" ] || die "unsafe native helper entry-point symlink"
    install -m 0755 "$prov/plebian-os-native-runtime" "$stage/plebian-os-native-runtime"
    [ ! -L "$prov/plebian-os-source-carrier" ] || die "unsafe source carrier helper symlink"
    install -m 0755 "$prov/plebian-os-source-carrier" "$stage/plebian-os-source-carrier"
    [ ! -L "$prov/plebian-os-qt-runtime" ] || die "unsafe Qt runtime helper symlink"
    install -m 0755 "$prov/plebian-os-qt-runtime" "$stage/plebian-os-qt-runtime"
    [ ! -L "$prov/plebian-os-mpv-runtime" ] || die "unsafe mpv runtime helper symlink"
    install -m 0755 "$prov/plebian-os-mpv-runtime" "$stage/plebian-os-mpv-runtime"
    for file in native_package.py native_state.py native_process.py native_runtime.py; do
        [ ! -L "$prov/$file" ] || die "unsafe native helper source symlink: $file"
        install -m 0644 "$prov/$file" "$stage/$file"
    done
    install -m 0755 "$prov/plebian-os-passwd" "$stage/plebian-os-passwd"
    [ ! -L "$prov/plebian-os-ssh-server" ] || die "unsafe SSH server helper symlink"
    install -m 0755 "$prov/plebian-os-ssh-server" "$stage/plebian-os-ssh-server"
    install -m 0755 "$prov/plebian-os-update.sh" "$stage/plebian-os-update"
    install -m 0644 "$prov/plebian-os-firstboot.service" "$stage/plebian-os-firstboot.service"
    install -m 0755 "$prov/plebian-os-firstboot-attempt" "$stage/plebian-os-firstboot-attempt"
    install -m 0644 "$PLEBIAN_OS_DIR/VERSION" "$stage/VERSION"
    local manifest_version manifest_source
    manifest_version="$(cat "$stage/VERSION")"
    [[ "$manifest_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        || die "invalid selected Ollama manifest version: $manifest_version"
    [ "$manifest_version" = "$PLEBIAN_OS_VERSION" ] \
        || die "checkout VERSION differs from the selected update version"
    manifest_source="$PLEBIAN_OS_DIR/releases/$manifest_version.env"
    python3 "$stage/plebian-os-install-kilix-ollama-runtime" \
        --check-manifest --manifest "$manifest_source" --expected-version "$manifest_version" \
        || die "selected update Ollama manifest is missing, unsafe or mismatched"
    install -m 0644 "$manifest_source" "$stage/ollama-release.env"
    install -m 0644 "$PLEBIAN_OS_DIR/assets/desktop/plebian-os.png" "$stage/desktop-wallpaper.png"
    install -m 0644 "$PLEBIAN_OS_DIR/assets/installer/ATTRIBUTION.md" "$stage/ATTRIBUTION.md"
    install -m 0644 "$PLEBIAN_OS_DIR/assets/COPYING.GPL-2" "$stage/COPYING.GPL-2"
    install -m 0644 "$prov/lightdm-gtk-greeter.conf" "$stage/lightdm-gtk-greeter.conf"
    install -m 0755 "$prov/plebian-os-select-closure.sh" "$stage/plebian-os-select-closure"
    [ ! -L "$prov/plebian-os-nvidia-driver" ] || die "unsafe NVIDIA driver helper symlink"
    install -m 0755 "$prov/plebian-os-nvidia-driver" "$stage/plebian-os-nvidia-driver"

    # Stage only the first-use boundary, never the optional app or Android.
    # The root deployment binds these bytes and the outer snapshot rolls them
    # back with the rest of the OS layer if a subsequent update step fails.
    for file in plebian-os-waydroid-setup waydroid-closure.env waydroid-closure.sha256; do
        [ -f "$prov/$file" ] && [ ! -L "$prov/$file" ] \
            || die "missing or unsafe Waydroid first-use file: $file"
        install -m 0644 "$prov/$file" "$stage/$file"
    done
    local waydroid_pin waydroid_actual
    IFS= read -r waydroid_pin <"$stage/waydroid-closure.sha256" \
        || die "could not read Waydroid closure pin"
    printf '%s\n' "$waydroid_pin" | cmp -s - "$stage/waydroid-closure.sha256" \
        || die "Waydroid closure pin has trailing data"
    waydroid_actual="$(sha256sum "$stage/waydroid-closure.env")" \
        || die "could not hash Waydroid closure"
    [[ "$waydroid_pin" =~ ^[0-9a-f]{64}$ ]] \
        && [ "${waydroid_actual%% *}" = "$waydroid_pin" ] \
        || die "Waydroid closure checksum mismatch"
    [ -z "$PLEBIAN_OS_WAYDROID_CLOSURE_SHA256" ] \
        || [ "$waydroid_pin" = "$PLEBIAN_OS_WAYDROID_CLOSURE_SHA256" ] \
        || die "Waydroid closure differs from the selected release"
    chmod 0755 "$stage/plebian-os-waydroid-setup"
    bash -n "$stage/plebian-os-waydroid-setup" \
        || die "invalid Waydroid first-use helper"

    for file in "$stage/plebian-os-provision" "$stage/plebian-os-install-deps" \
        "$stage/plebian-os-update" "$stage/plebian-os-firstboot-attempt" \
        "$stage/plebian-os-select-closure" \
        "$stage/plebian-os-nvidia-driver" \
        "$stage/plebian-os-native-runtime"; do
        bash -n "$file" || die "staged OS-layer shell validation failed: $file"
    done
    python3 - "$stage/plebian-os-qt-runtime" "$stage/plebian-os-source-carrier" "$stage/plebian-os-mpv-runtime" "$stage/plebian-os-passwd" \
        "$stage/plebian-os-ssh-server" \
        "$stage/plebian-os-install-ollama-converter" \
        "$stage/plebian-os-install-diarization-converter" \
        "$stage/plebian-os-install-encodec-converter" \
        "$stage/plebian-os-install-kilix-vulkan-tts" \
        "$stage/plebian-os-install-kilix-ollama-runtime" \
        "$stage/native_package.py" "$stage/native_state.py" \
        "$stage/native_process.py" "$stage/native_runtime.py" <<'PY' \
        || die "staged Python helper validation failed"
import pathlib
import sys
for name in sys.argv[1:]:
    compile(pathlib.Path(name).read_text(), name, "exec")
PY
    if ! grep -q '^\[Unit\]$' "$stage/plebian-os-firstboot.service" \
        || ! grep -q '^\[Service\]$' "$stage/plebian-os-firstboot.service" \
        || ! grep -q "^ExecStart=$PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt run $PLEBIAN_OS_SBINDIR/plebian-os-provision$" "$stage/plebian-os-firstboot.service" \
        || ! grep -q '^ExecStopPost=-/bin/rm -f /etc/sudoers.d/plebian-os-provision$' "$stage/plebian-os-firstboot.service" \
        || ! grep -q "^ExecCondition=$PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt check$" "$stage/plebian-os-firstboot.service"; then
        die "staged firstboot unit is missing required lifecycle directives"
    fi
    if command -v systemd-analyze >/dev/null 2>&1; then
        systemd-analyze verify "$stage/plebian-os-firstboot.service" >/dev/null 2>&1 \
            || die "staged firstboot unit failed systemd-analyze verification"
    fi
    grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$' "$stage/VERSION" \
        || die "staged VERSION is not MAJOR.MINOR.PATCH[.MAINTENANCE]"
    python3 - "$stage/desktop-wallpaper.png" <<'PY' \
        || die "staged desktop wallpaper is not a 1920x1080 RGB PNG"
import pathlib
import struct
import sys

data = pathlib.Path(sys.argv[1]).read_bytes()
if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
    raise SystemExit(1)
ihdr = struct.unpack(">IIBBBBB", data[16:29])
if ihdr != (1920, 1080, 8, 2, 0, 0, 0):
    raise SystemExit(1)
PY
    wallpaper_expected="$(sed -n \
        's/^DESKTOP_WALLPAPER_SHA256=\([0-9a-f]\{64\}\)$/\1/p' \
        "$stage/plebian-os-provision")"
    [[ "$wallpaper_expected" =~ ^[0-9a-f]{64}$ ]] \
        || die "staged provisioner has no exact desktop wallpaper checksum"
    wallpaper_update_expected="$(sed -n \
        's/^DESKTOP_WALLPAPER_SHA256=\([0-9a-f]\{64\}\)$/\1/p' \
        "$stage/plebian-os-update")"
    [[ "$wallpaper_update_expected" =~ ^[0-9a-f]{64}$ ]] \
        || die "staged updater has no exact desktop wallpaper checksum"
    wallpaper_actual="$(sha256sum "$stage/desktop-wallpaper.png" | awk '{print $1}')"
    [ "$wallpaper_actual" = "$wallpaper_expected" ] \
        || die "staged desktop wallpaper does not match the staged provisioner"
    [ "$wallpaper_actual" = "$wallpaper_update_expected" ] \
        || die "staged desktop wallpaper does not match the staged updater"

    python3 - "$stage/ATTRIBUTION.md" "$stage/COPYING.GPL-2" <<'PY' \
        || die "staged artwork attribution/license text contract failed"
import pathlib
import sys

attribution = pathlib.Path(sys.argv[1]).read_bytes()
license_text = pathlib.Path(sys.argv[2]).read_bytes()
for data in (attribution, license_text):
    if not data or b"\x00" in data or not data.endswith(b"\n"):
        raise SystemExit(1)
    data.decode("utf-8")
if b"../COPYING.GPL-2" not in attribution or b"GPL-2.0-or-later" not in attribution:
    raise SystemExit(1)
if b"GNU GENERAL PUBLIC LICENSE" not in license_text or b"Version 2, June 1991" not in license_text:
    raise SystemExit(1)
PY
    attribution_expected="$(sed -n \
        's/^INSTALLER_ATTRIBUTION_SHA256=\([0-9a-f]\{64\}\)$/\1/p' \
        "$stage/plebian-os-provision")"
    attribution_update_expected="$(sed -n \
        's/^INSTALLER_ATTRIBUTION_SHA256=\([0-9a-f]\{64\}\)$/\1/p' \
        "$stage/plebian-os-update")"
    license_expected="$(sed -n \
        's/^GPL2_LICENSE_SHA256=\([0-9a-f]\{64\}\)$/\1/p' \
        "$stage/plebian-os-provision")"
    license_update_expected="$(sed -n \
        's/^GPL2_LICENSE_SHA256=\([0-9a-f]\{64\}\)$/\1/p' \
        "$stage/plebian-os-update")"
    for file in "$attribution_expected" "$attribution_update_expected" \
        "$license_expected" "$license_update_expected"; do
        [[ "$file" =~ ^[0-9a-f]{64}$ ]] \
            || die "staged provisioner/updater has no exact artwork notice checksum"
    done
    attribution_actual="$(sha256sum "$stage/ATTRIBUTION.md" | awk '{print $1}')"
    license_actual="$(sha256sum "$stage/COPYING.GPL-2" | awk '{print $1}')"
    [ "$attribution_actual" = "$attribution_expected" ] \
        && [ "$attribution_actual" = "$attribution_update_expected" ] \
        || die "staged artwork attribution does not match the staged provisioner/updater"
    [ "$license_actual" = "$license_expected" ] \
        && [ "$license_actual" = "$license_update_expected" ] \
        || die "staged GPL license does not match the staged provisioner/updater"
    python3 - "$stage/lightdm-gtk-greeter.conf" <<'PY' \
        || die "staged LightDM greeter configuration contract failed"
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
lines = {line.strip() for line in text.splitlines()
         if line.strip() and not line.lstrip().startswith("#")}
if lines != {
    "[greeter]",
    "background=/usr/share/plebian-os/wallpapers/plebian-os.png",
    "user-background=false",
} or "Debian" in text:
    raise SystemExit(1)
PY
}

# Privileged deployment is transactional: first place every new file beside its
# destination, then back up every old file, and only then atomically rename each
# staged inode into place. Any error restores the previous complete set and
# exits nonzero; success is logged only after systemd has reloaded the new unit.
deploy_staged_os_layer() {
    local stage="$1"
    local staged_count="$2"
    shift 2
    local -a expected_hashes=("$@")
    local -a root_command
    # One expected hash per staged file. The count comes from the caller's own
    # staged-name list instead of a number typed here: this guard was a
    # hand-maintained literal, and adding a file to the staged set without also
    # editing it made every plebian-os-update die on this line before deploying
    # anything. The root block below independently checks the same count
    # against its own file list, and tests/test_os_layer_deploy_set.py checks
    # that the two lists agree at source level.
    [ "${#expected_hashes[@]}" -eq "$staged_count" ] \
        || die "OS-layer deployment requires one expected hash per staged file"
    if [ "$EUID" = 0 ]; then
        # A root-run updater stages root-owned files. Clear inherited sudo
        # metadata so the inner boundary cannot mistake the original login UID
        # for the owner of this root-created stage.
        root_command=(env -u SUDO_UID -u SUDO_GID -u SUDO_USER)
    else
        root_command=(sudo)
    fi
    "${root_command[@]}" bash -s -- "$stage" "${expected_hashes[@]}" <<'ROOT_DEPLOY'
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
stage="$1"
shift
expected_hashes=("$@")
caller_uid="${SUDO_UID:-0}"
[[ "$caller_uid" =~ ^[0-9]+$ ]] || exit 2
[ "$EUID" = 0 ] || exit 2
if [ -n "${SUDO_UID:-}" ]; then
    [ "$caller_uid" -gt 0 ] || exit 2
else
    [ "$caller_uid" = 0 ] || exit 2
fi
[ -d "$stage" ] && [ ! -L "$stage" ] \
    && [ "$(stat -c '%u' "$stage")" = "$caller_uid" ] \
    && [ "$(stat -c '%a' "$stage")" = 700 ] || exit 2
names=(
    plebian-os-provision
    plebian-os-install-deps
    plebian-os-passwd
    plebian-os-update
    plebian-os-firstboot.service
    plebian-os-firstboot-attempt
    VERSION
    desktop-wallpaper.png
    ATTRIBUTION.md
    COPYING.GPL-2
    lightdm-gtk-greeter.conf
    plebian-os-select-closure
    plebian-os-install-ollama-converter
    plebian-os-install-diarization-converter
    plebian-os-install-encodec-converter
    plebian-os-install-kilix-vulkan-tts
    plebian-os-install-kilix-ollama-runtime
    plebian-os-native-runtime
    plebian-os-source-carrier
    native_package.py
    native_state.py
    native_process.py
    native_runtime.py
    plebian-os-qt-runtime
    plebian-os-mpv-runtime
    plebian-os-nvidia-driver
    plebian-os-waydroid-setup
    waydroid-closure.env
    waydroid-closure.sha256
    ollama-release.env
    plebian-os-ssh-server
)
dests=(
    $PLEBIAN_OS_SBINDIR/plebian-os-provision
    $PLEBIAN_OS_SBINDIR/plebian-os-install-deps
    $PLEBIAN_OS_SBINDIR/plebian-os-passwd
    $PLEBIAN_OS_BINDIR/plebian-os-update
    $PLEBIAN_OS_UNITDIR/plebian-os-firstboot.service
    $PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt
    $PLEBIAN_OS_DATADIR/VERSION
    $PLEBIAN_OS_DATADIR/wallpapers/plebian-os.png
    $PLEBIAN_OS_NOTICEDIR/installer/ATTRIBUTION.md
    $PLEBIAN_OS_NOTICEDIR/COPYING.GPL-2
    /etc/lightdm/lightdm-gtk-greeter.conf.d/50-plebian-os.conf
    $PLEBIAN_OS_BINDIR/plebian-os-select-closure
    $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier
    $PLEBIAN_OS_LIBEXECDIR/native_package.py
    $PLEBIAN_OS_LIBEXECDIR/native_state.py
    $PLEBIAN_OS_LIBEXECDIR/native_process.py
    $PLEBIAN_OS_LIBEXECDIR/native_runtime.py
    $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime
    $PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime
    $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver
    /usr/lib/plebian-os/waydroid/plebian-os-waydroid-setup
    /usr/lib/plebian-os/waydroid/waydroid-closure.env
    /usr/lib/plebian-os/waydroid/waydroid-closure.sha256
    $PLEBIAN_OS_DATADIR/ollama-release.env
    $PLEBIAN_OS_SBINDIR/plebian-os-ssh-server
)
modes=(0755 0755 0755 0755 0644 0755 0644 0644 0644 0644 0644 0755 0755 0755 0755 0755 0755 0755 0755 0644 0644 0644 0644 0755 0755 0755 0755 0644 0644 0644 0755)
max_sizes=(33554432 33554432 33554432 33554432 33554432 33554432 33554432 33554432 1048576 1048576 1048576 33554432 1048576 1048576 1048576 1048576 1048576 131072 131072 131072 131072 131072 131072 131072 131072 131072 1048576 65536 65 65536 131072)
new_paths=() backup_paths=() existed=() changed=() created_dirs=()
[ "${#expected_hashes[@]}" -eq "${#names[@]}" ] || exit 2
[ "${#dests[@]}" -eq "${#names[@]}" ] || exit 2
[ "${#modes[@]}" -eq "${#names[@]}" ] || exit 2
[ "${#max_sizes[@]}" -eq "${#names[@]}" ] || exit 2
for hash in "${expected_hashes[@]}"; do
    [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || exit 2
done

cleanup_transaction_files() {
    local path i
    for path in "${new_paths[@]:-}" "${backup_paths[@]:-}"; do
        [ -n "$path" ] && rm -f -- "$path"
    done
    for ((i=${#created_dirs[@]}-1; i>=0; i--)); do
        rmdir -- "${created_dirs[$i]}" 2>/dev/null || true
    done
}

rollback() {
    local rc=$? i rollback_ok=1
    # BASH_COMMAND still names the command that tripped the trap; it is the only
    # description of the failure this script ever has, so capture it first.
    _STACK_FAIL_COMMAND="${BASH_COMMAND:-<unknown>}"
    [ "$rc" -ne 0 ] || rc=1
    trap - ERR INT TERM HUP PIPE
    trap '' PIPE
    set +e
    for ((i=${#dests[@]}-1; i>=0; i--)); do
        [ "${changed[$i]:-0}" = 1 ] || continue
        if [ "${existed[$i]:-0}" = 1 ]; then
            if mv -fT -- "${backup_paths[$i]}" "${dests[$i]}"; then
                backup_paths[$i]=""
            else
                rollback_ok=0
                printf 'plebian-os-update: rollback could not restore %s; backup retained at %s\n' \
                    "${dests[$i]}" "${backup_paths[$i]}" >&2
            fi
        else
            rm -f -- "${dests[$i]}" || rollback_ok=0
        fi
    done
    systemctl daemon-reload >/dev/null 2>&1 || true
    if [ "$rollback_ok" = 1 ]; then
        cleanup_transaction_files
    else
        printf '%s\n' 'plebian-os-update: rollback was incomplete; recovery files were preserved' >&2
        rc=70
    fi
    exit "$rc"
}
trap rollback ERR INT TERM HUP PIPE

# Distribution assets live below fixed root-owned directories. Reject any
# symlink or user-writable fixed ancestor before root stages bytes beneath it.
for dir in / /usr "$PLEBIAN_OS_BINDIR" "$PLEBIAN_OS_SBINDIR" /usr/libexec /usr/share \
    /usr/lib /usr/lib/systemd "$PLEBIAN_OS_UNITDIR" /etc /etc/lightdm; do
    if [ ! -d "$dir" ] || [ -L "$dir" ]; then
        printf 'plebian-os-update: unsafe distribution asset destination ancestor: %s\n' "$dir" >&2
        false
    fi
    owner="$(stat -c '%u' "$dir")"
    mode="$(stat -c '%a' "$dir")"
    if [ "$owner" != 0 ] || (( (8#$mode & 8#22) != 0 )); then
        printf 'plebian-os-update: unsafe distribution asset ancestor ownership/mode: %s\n' "$dir" >&2
        false
    fi
done

# The managed children may be created here, but must remain root-controlled and
# traversable by the desktop user.
for dir in \
    /usr/lib/plebian-os \
    /usr/lib/plebian-os/waydroid \
    $PLEBIAN_OS_LIBEXECDIR \
    $PLEBIAN_OS_DATADIR \
    $PLEBIAN_OS_DATADIR/wallpapers \
    $PLEBIAN_OS_NOTICEDIR \
    $PLEBIAN_OS_NOTICEDIR/installer \
    /etc/lightdm/lightdm-gtk-greeter.conf.d; do
    if [ -L "$dir" ]; then
        printf 'plebian-os-update: unsafe distribution asset destination symlink: %s\n' "$dir" >&2
        false
    elif [ -e "$dir" ] && [ ! -d "$dir" ]; then
        printf 'plebian-os-update: distribution asset destination is not a directory: %s\n' "$dir" >&2
        false
    elif [ ! -e "$dir" ]; then
        install -d -o root -g root -m 0755 -- "$dir"
        created_dirs+=("$dir")
    fi
    owner="$(stat -c '%u' "$dir")"
    mode="$(stat -c '%a' "$dir")"
    if [ "$owner" != 0 ] || (( (8#$mode & 8#22) != 0 )) \
        || (( (8#$mode & 8#1) == 0 )); then
        printf 'plebian-os-update: unsafe distribution asset destination ownership/mode: %s\n' "$dir" >&2
        false
    fi
done

# Root-stage every file privately on the destination filesystem before changing
# anything. Open each caller-owned source exactly once with O_NOFOLLOW, reject
# non-regular or writable inputs and bound the read, so a same-user path race
# cannot make root follow a FIFO/device/symlink or disclose substituted bytes.
for i in "${!dests[@]}"; do
    dest="${dests[$i]}"
    mkdir -p -- "$(dirname "$dest")"
    new="$(dirname "$dest")/.$(basename "$dest").plebian-os-new.$$"
    new_paths[$i]="$new"
    python3 - "$stage/${names[$i]}" "$new" "$caller_uid" "${max_sizes[$i]}" <<'PY'
import os
import stat
import sys

source, destination, caller_uid_text, limit_text = sys.argv[1:]
caller_uid = int(caller_uid_text)
limit = int(limit_text)
read_flags = os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK | os.O_NOFOLLOW
source_fd = os.open(source, read_flags)
destination_fd = None
try:
    source_stat = os.fstat(source_fd)
    if not stat.S_ISREG(source_stat.st_mode):
        raise RuntimeError("OS-layer source is not a regular file")
    if source_stat.st_uid != caller_uid:
        raise RuntimeError("OS-layer source is not owned by the invoking updater")
    if source_stat.st_mode & 0o022:
        raise RuntimeError("OS-layer source is group/world writable")
    if source_stat.st_size > limit:
        raise RuntimeError("OS-layer source exceeds its copy limit")
    write_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC | os.O_NOFOLLOW
    destination_fd = os.open(destination, write_flags, 0o600)
    os.fchown(destination_fd, 0, 0)
    os.fchmod(destination_fd, 0o600)
    total = 0
    while True:
        chunk = os.read(source_fd, min(1024 * 1024, limit + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            raise RuntimeError("OS-layer source grew beyond its copy limit")
        view = memoryview(chunk)
        while view:
            written = os.write(destination_fd, view)
            view = view[written:]
    os.fsync(destination_fd)
except BaseException:
    if destination_fd is not None:
        os.close(destination_fd)
        destination_fd = None
    try:
        os.unlink(destination)
    except FileNotFoundError:
        pass
    raise
finally:
    os.close(source_fd)
    if destination_fd is not None:
        os.close(destination_fd)
PY
done

# Re-validate the root-owned copies, not only the user-owned staging directory.
# Expected hashes were computed before entering sudo. Verify the exact bytes of
# every root-owned copy first, closing a same-user replacement race while the
# caller is waiting at the privilege prompt.
for i in "${!new_paths[@]}"; do
    actual="$(sha256sum "${new_paths[$i]}" | awk '{print $1}')"
    [ "$actual" = "${expected_hashes[$i]}" ] || {
        printf 'plebian-os-update: staged %s changed before privileged deployment\n' \
            "${names[$i]}" >&2
        false
    }
done
# Recheck executable syntax before any installed file is backed up or replaced.
for file in "${new_paths[0]}" "${new_paths[1]}" "${new_paths[3]}" \
    "${new_paths[5]}" "${new_paths[11]}" "${new_paths[17]}" "${new_paths[25]}" \
    "${new_paths[26]}"; do
    bash -n "$file"
done
python3 - "${new_paths[2]}" "${new_paths[12]}" "${new_paths[13]}" "${new_paths[14]}" \
    "${new_paths[15]}" "${new_paths[16]}" "${new_paths[18]}" \
    "${new_paths[19]}" "${new_paths[20]}" "${new_paths[21]}" \
    "${new_paths[22]}" "${new_paths[23]}" "${new_paths[24]}" "${new_paths[30]}" <<'PY'
import pathlib
import sys
for name in sys.argv[1:]:
    compile(pathlib.Path(name).read_text(), name, "exec")
PY
# Validate service and other data formats separately.
grep -q '^\[Unit\]$' "${new_paths[4]}" \
    && grep -q '^\[Service\]$' "${new_paths[4]}" \
    && grep -q "^ExecStart=$PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt run $PLEBIAN_OS_SBINDIR/plebian-os-provision$" "${new_paths[4]}" \
    && grep -q "^ExecCondition=$PLEBIAN_OS_SBINDIR/plebian-os-firstboot-attempt check$" "${new_paths[4]}"
grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$' "${new_paths[6]}"
# Find the manifest in the fixed deployment set by name: the set grows, and its
# last member is not always the manifest. Validate its inert data here; never
# execute a caller-supplied helper with root privileges.
manifest_index=-1
for index in "${!names[@]}"; do
    [ "${names[$index]}" != ollama-release.env ] || manifest_index=$index
done
[ "$manifest_index" -ge 0 ] || false
python3 "-" "${new_paths[$manifest_index]}" "${new_paths[6]}" <<'PY_MANIFEST'
import pathlib
import re
import sys

version = pathlib.Path(sys.argv[2]).read_text().strip()
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:\.[1-9][0-9]*)?", version):
    raise SystemExit("invalid selected Ollama manifest version")
values = {}
required = {"PLEBIAN_OS_VERSION", "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES",
            "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256"}
# Optional: 0.2.2 manifests and the earliest 0.2.3 candidates name no download.
optional = {"PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL"}
for line in pathlib.Path(sys.argv[1]).read_text().splitlines():
    key, separator, value = line.partition("=")
    if separator and key in required | optional:
        if key in values:
            raise SystemExit("duplicate selected Ollama manifest field")
        values[key] = value
if values.get("PLEBIAN_OS_VERSION") != version:
    raise SystemExit("selected Ollama manifest version mismatch")
size = values.get("PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES", "")
digest = values.get("PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256", "")
if not re.fullmatch(r"[1-9][0-9]{0,8}", size) or int(size) > 64 * 1024 * 1024:
    raise SystemExit("invalid selected Ollama carrier byte pin")
if not re.fullmatch(r"[0-9a-f]{64}", digest):
    raise SystemExit("invalid selected Ollama carrier SHA-256 pin")
url = values.get("PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL")
if url is not None and not re.fullmatch(
        r"https://github\.com/itsmygithubacct/plebian-os/releases/download/"
        r"[A-Za-z0-9._-]+/ollama-(0\.32\.14-kilix-unix-vulkan-r1|0\.40\.16-kilix-unix-vulkan-amd64-r1)\.tar\.xz", url):
    raise SystemExit("invalid selected Ollama carrier URL pin")
PY_MANIFEST
python3 - "${new_paths[7]}" <<'PY'
import pathlib
import struct
import sys

data = pathlib.Path(sys.argv[1]).read_bytes()
if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
    raise SystemExit(1)
if struct.unpack(">IIBBBBB", data[16:29]) != (1920, 1080, 8, 2, 0, 0, 0):
    raise SystemExit(1)
PY
python3 - "${new_paths[8]}" "${new_paths[9]}" <<'PY'
import pathlib
import sys

attribution = pathlib.Path(sys.argv[1]).read_bytes()
license_text = pathlib.Path(sys.argv[2]).read_bytes()
for data in (attribution, license_text):
    if not data or b"\x00" in data or not data.endswith(b"\n"):
        raise SystemExit(1)
    data.decode("utf-8")
if b"../COPYING.GPL-2" not in attribution or b"GPL-2.0-or-later" not in attribution:
    raise SystemExit(1)
if b"GNU GENERAL PUBLIC LICENSE" not in license_text or b"Version 2, June 1991" not in license_text:
    raise SystemExit(1)
PY
python3 - "${new_paths[10]}" <<'PY'
import pathlib
import sys

text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
lines = {line.strip() for line in text.splitlines()
         if line.strip() and not line.lstrip().startswith("#")}
if lines != {
    "[greeter]",
    "background=/usr/share/plebian-os/wallpapers/plebian-os.png",
    "user-background=false",
} or "Debian" in text:
    raise SystemExit(1)
PY

# Nothing becomes destination-readable until all private root-owned copies have
# passed their exact hashes and type-specific validation.
for i in "${!new_paths[@]}"; do
    [ "$(stat -c '%u' "${new_paths[$i]}")" = 0 ] \
        && [ "$(stat -c '%g' "${new_paths[$i]}")" = 0 ] \
        && [ "$(stat -c '%a' "${new_paths[$i]}")" = 600 ]
    chmod "${modes[$i]}" -- "${new_paths[$i]}"
done

# Back up the complete old set before the first rename.
for i in "${!dests[@]}"; do
    dest="${dests[$i]}"
    backup="$(dirname "$dest")/.$(basename "$dest").plebian-os-old.$$"
    backup_paths[$i]="$backup"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        cp -a -- "$dest" "$backup"
        existed[$i]=1
    else
        existed[$i]=0
    fi
done

for i in "${!dests[@]}"; do
    changed[$i]=1
    mv -fT -- "${new_paths[$i]}" "${dests[$i]}"
    new_paths[$i]=""
done
systemctl daemon-reload
trap - ERR INT TERM HUP PIPE
cleanup_transaction_files
ROOT_DEPLOY
}

# Redeploy the OS-layer scripts from the checkout into their system locations, so
# the next boot/run uses the updated code. Replacing this running script's own
# inode is safe; the current shell keeps reading the already-open script.
self_update_os_layer() {
    case "$PLEBIAN_OS_SELF_UPDATE" in
        1|yes|true|on) ;;
        *) log "OS-layer self-update disabled (PLEBIAN_OS_SELF_UPDATE=$PLEBIAN_OS_SELF_UPDATE)"; return 0 ;;
    esac
    log "refreshing the Plebian-OS layer ($PLEBIAN_OS_DIR)"
    update_os_checkout || die "OS-layer checkout refresh failed"
    command -v sha256sum >/dev/null 2>&1 \
        || die "sha256sum is required to bind the validated OS-layer stage"
    local stage file
    local -a stage_names stage_hashes
    stage_names=(
        plebian-os-provision
        plebian-os-install-deps
        plebian-os-passwd
        plebian-os-update
        plebian-os-firstboot.service
        plebian-os-firstboot-attempt
        VERSION
        desktop-wallpaper.png
        ATTRIBUTION.md
        COPYING.GPL-2
        lightdm-gtk-greeter.conf
        plebian-os-select-closure
        plebian-os-install-ollama-converter
        plebian-os-install-diarization-converter
        plebian-os-install-encodec-converter
        plebian-os-install-kilix-vulkan-tts
        plebian-os-install-kilix-ollama-runtime
        plebian-os-native-runtime
        plebian-os-source-carrier
        native_package.py
        native_state.py
        native_process.py
        native_runtime.py
        plebian-os-qt-runtime
        plebian-os-mpv-runtime
        plebian-os-nvidia-driver
        plebian-os-waydroid-setup
        waydroid-closure.env
        waydroid-closure.sha256
        ollama-release.env
        plebian-os-ssh-server
    )
    mkdir -p "$PLEBIAN_OS_SESSION_HOME"
    stage="$(mktemp -d "$PLEBIAN_OS_SESSION_HOME/os-layer.XXXXXX")"
    _OS_LAYER_STAGE="$stage"
    stage_and_validate_os_layer "$stage"
    for file in "${stage_names[@]}"; do
        stage_hashes+=("$(sha256sum "$stage/$file" | awk '{print $1}')")
    done
    log "atomically redeploying the validated OS layer (needs root)"
    deploy_staged_os_layer "$stage" "${#stage_names[@]}" "${stage_hashes[@]}" \
        || die "OS-layer deployment failed and was rolled back"
    _DEPLOYED_DESKTOP_WALLPAPER_SHA256="${stage_hashes[7]}"
    rm -rf "$stage"
    _OS_LAYER_STAGE=""
    log "OS layer refreshed to $(cat "$PLEBIAN_OS_DIR/VERSION" 2>/dev/null || echo unknown)"
    log "  (the selected dependency policy is reconciled next; full reprovisioning is not required)"
}

# A 0.2.0 machine may still have the historical shared password. Once the new
# helper is deployed, contain that credential before any later update boundary:
# password and keyboard-interactive SSH are disabled for the invoking account
# only. Fresh 0.2.1 identity profiles never enter this legacy transition.
reconcile_legacy_remote_login() {
    case "$PLEBIAN_OS_SELF_UPDATE" in
        1|yes|true|on) ;;
        *) return 0 ;;
    esac

    local helper=$PLEBIAN_OS_SBINDIR/plebian-os-passwd
    local identity_record=/etc/plebian-os/identity-profile
    local installed_user_record=/etc/plebian-os/installed-user
    local metadata profile user entry
    local -a uid1000_users=()

    if [ -e "$identity_record" ] || [ -L "$identity_record" ]; then
        [ -f "$identity_record" ] && [ ! -L "$identity_record" ] \
            || die "identity-profile record is not a safe regular file"
        metadata="$(stat -c '%u:%a:%h' -- "$identity_record" 2>/dev/null)" \
            || die "could not inspect identity-profile record"
        [ "$metadata" = 0:644:1 ] \
            || die "identity-profile record must be root-owned mode 0644 with one link"
        [ "$(wc -l < "$identity_record")" = 1 ] \
            || die "identity-profile record must contain exactly one line"
        IFS= read -r profile < "$identity_record" \
            || die "identity-profile record is empty"
        case "$profile" in
            interactive-v1|automated-v1)
                log "fresh identity profile has no legacy remote credential to reconcile"
                return 0
                ;;
            *) die "unknown identity-profile record: $profile" ;;
        esac
    fi

    [ -f "$helper" ] && [ ! -L "$helper" ] \
        || die "legacy password helper is missing or unsafe: $helper"
    metadata="$(stat -c '%u:%a:%h' -- "$helper" 2>/dev/null)" \
        || die "could not inspect legacy password helper"
    [ "$metadata" = 0:755:1 ] \
        || die "legacy password helper must be root-owned mode 0755 with one link"

    if [ "$(id -u)" != 0 ]; then
        user="$(id -un)" || die "could not resolve the invoking account"
    elif [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != root ]; then
        user="$SUDO_USER"
    elif [ -e "$installed_user_record" ] || [ -L "$installed_user_record" ]; then
        [ -f "$installed_user_record" ] && [ ! -L "$installed_user_record" ] \
            || die "installed-user record is not a safe regular file"
        metadata="$(stat -c '%u:%a:%h' -- "$installed_user_record" 2>/dev/null)" \
            || die "could not inspect installed-user record"
        [ "$metadata" = 0:644:1 ] \
            || die "installed-user record must be root-owned mode 0644 with one link"
        [ "$(wc -l < "$installed_user_record")" = 1 ] \
            || die "installed-user record must contain exactly one line"
        IFS= read -r user < "$installed_user_record" \
            || die "installed-user record is empty"
    else
        while IFS=: read -r entry _ uid _; do
            [ "$uid" = 1000 ] && uid1000_users+=("$entry")
        done < <(getent passwd)
        [ "${#uid1000_users[@]}" = 1 ] \
            || die "root-run legacy reconciliation requires exactly one uid-1000 account"
        user="${uid1000_users[0]}"
    fi
    [[ "$user" =~ ^[a-z][-a-z0-9_]{0,31}$ ]] && [ "$user" != root ] \
        || die "legacy account violates Debian adduser policy: $user"
    entry="$(getent passwd "$user" 2>/dev/null)" \
        || die "legacy account no longer exists: $user"
    [ "$(cut -d: -f3 <<<"$entry")" -ge 1000 ] \
        && [ "$(cut -d: -f3 <<<"$entry")" -lt 65534 ] \
        || die "legacy account is not a regular user: $user"

    log "reconciling legacy remote-login policy for $user (needs root)"
    if [ "$(id -u)" = 0 ]; then
        SUDO_USER="$user" "$helper" reconcile-remote \
            || die "legacy remote-login policy could not be reconciled"
    else
        sudo "$helper" reconcile-remote \
            || die "legacy remote-login policy could not be reconciled"
    fi
}

# Apply the dependency policy shipped by the selected target. The selector
# installs the target updater before this command starts, and the OS-layer
# refresh deploys the matching dependency helper before it is invoked here.
# Packages this transaction newly installs are removed on rollback when apt can
# remove them without taking anything else. Packages already installed,
# packages the operator installs between steps, and Debian upgrades stay. The
# two system uv binaries are included in the root snapshot because they are
# directly selected on PATH. Apt source changes happen only after commit.
install_model_setup_software() {
    local helper arch
    local -a elevate=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    arch="$(dpkg --print-architecture)" && [ -n "$arch" ] \
        || die "could not read the system architecture"
    for helper in $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter \
                  $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter; do
        # The speaker separation converter is published for amd64 only.
        if [ "$arch" != amd64 ] && [ "${helper##*/}" = plebian-os-install-diarization-converter ]; then
            log "speaker separation conversion software is not available for $arch; skipping it"
            continue
        fi
        if [ "${DRY_RUN:-0}" = 1 ]; then
            log "would install model conversion software with $helper (no model weights)"
            continue
        fi
        [ -x "$helper" ] && [ ! -L "$helper" ] \
            || die "required model software installer is missing or unsafe: $helper"
        "${elevate[@]}" "$helper" \
            || die "required model conversion software installation failed: $helper"
    done
}

# The pinned Ollama runtime (no model weights) on a machine that has none: one
# installed from an ISO built before Ollama shipped has the installer and the
# manifest but no runtime, no carrier and no service, so the wizard's
# system-local LLM cannot install. The provisioner this update just deployed
# does the work as root, with first boot's own install function, sourced in
# library mode exactly as the lid defaults below (same safety gate, same
# elevation): an installed runtime whose receipt matches is only enabled and
# started; otherwise a retained carrier that verifies is installed; otherwise
# the manifest's pinned release asset is downloaded, held to the pinned size,
# verified for size and SHA-256, retained and installed.
#
# A download that fails changes nothing: the update warns and carries on, and
# the next update tries again (the wizard reports the missing Ollama with the
# reason and a command that declines the page). A downloaded carrier that fails
# verification, or a failed install, fails the update. The stack snapshot
# restores the installer and the manifest; the runtime generation, launcher,
# unit, PATH client, account, retained carrier and receipt stay installed after
# a rollback, like the Ollama converter beside them. Apt packages this
# transaction newly installed are removed when that is safe. The bytes that
# stay are the ones 0.2.2 and every 0.2.3 candidate pin.
OLLAMA_RUNTIME_UNAVAILABLE=75
# A machine whose administrator runs a newer Ollama than the release carrier
# (for example the upstream installer's server, which current registry
# manifests need) marks it with this root-owned file. The update then leaves
# the runtime, its unit drop-ins and its files alone instead of failing on the
# carrier's closure check and rolling the whole update back.
OLLAMA_RUNTIME_HOST_MANAGED_MARKER=/etc/plebian-os/ollama-runtime-host-managed

ollama_runtime_is_host_managed() {
    local marker="$OLLAMA_RUNTIME_HOST_MANAGED_MARKER"
    if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" = 1 ]; then
        # A library test names the marker it means. An unset name is absent:
        # the check must not read the machine where the suite is running.
        marker="${PLEBIAN_OS_UPDATE_TEST_OLLAMA_MARKER:-}"
        [ -n "$marker" ] && [ -f "$marker" ] && [ ! -L "$marker" ]
        return
    fi
    [ -f "$marker" ] && [ ! -L "$marker" ] && [ "$(stat -c %u -- "$marker")" = 0 ]
}

install_ollama_runtime_update() {
    local provisioner="$AUDIO_HOLDOFF_PROVISIONER" test_mode=0 rc=0
    local -a elevate=()
    if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" = 1 ]; then
        test_mode=1
        provisioner="${PLEBIAN_OS_UPDATE_TEST_PROVISION_SCRIPT:-$provisioner}"
    fi
    if ollama_runtime_is_host_managed; then
        log "the Ollama runtime is managed by this machine's administrator ($OLLAMA_RUNTIME_HOST_MANAGED_MARKER); leaving it as it is"
        return 0
    fi
    if [ "${DRY_RUN:-0}" = 1 ]; then
        log "would install the pinned Ollama runtime when this machine has none (no model weights)"
        return 0
    fi
    audio_holdoff_provisioner_is_safe "$provisioner" "$test_mode" \
        || die "installed provisioner is missing or unsafe: $provisioner"
    if ! grep -q '^install_ollama_runtime_for_update() {' "$provisioner" \
        || ! grep -q '^if \[ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 \]; then' \
            "$provisioner"; then
        rc=98
    else
        [ "$(id -u)" = 0 ] || elevate=(sudo)
        log "checking the pinned Ollama runtime (installed from its carrier when missing; no model weights)"
        # $0 is the provisioner, so its SELF_DIR is the directory it was deployed to.
        "${elevate[@]}" env PLEBIAN_OS_PROVISION_LIB_ONLY=1 \
            PLEBIAN_OS_PROVISION_LOG_ACTIVE=1 \
            "PLEBIAN_OS_VERSION=$PLEBIAN_OS_VERSION" bash -c '
            set -uo pipefail
            . "$0" || exit 97
            declare -F install_ollama_runtime_for_update >/dev/null || exit 98
            DRY_RUN=0
            install_ollama_runtime_for_update
        ' "$provisioner" || rc=$?
    fi
    case "$rc" in
        0) return 0 ;;
        "$OLLAMA_RUNTIME_UNAVAILABLE")
            warn "the Ollama runtime is not installed (see above); this update carries on and the next one tries again"
            return 0
            ;;
        98)
            warn "the installed provisioner ($provisioner) cannot install the Ollama"
            warn "  runtime on upgrade; the runtime was not checked by this update"
            return 0
            ;;
        97) die "the installed provisioner could not be loaded to install the Ollama runtime: $provisioner" ;;
        *) die "the Ollama runtime installation failed (exit $rc): see its message above" ;;
    esac
}

# Install the exact Secrets source selected by the closure, as provisioning
# does. The root transaction owns all package files and socket enablement.
# Run before Zell so its bundled daemon keeps the same unit precedence as a
# fresh installation. Neither step restarts an existing user's vault daemon.
install_kilix_secrets_update() {
    [ -n "$KILIX_SECRETS_REF" ] || return 0
    [[ "$KILIX_SECRETS_REF" =~ ^[0-9a-f]{40}$ ]] \
        || die "Kilix Secrets requires an exact KILIX_SECRETS_REF commit"
    [ -z "$KILIX_SECRETS_BRANCH" ] \
        || die "Kilix Secrets does not accept a mutable branch"
    [ "$KILIX_SECRETS_REPO" = https://github.com/itsmygithubacct/kilix-secrets.git ] \
        || die "Kilix Secrets requires the canonical KILIX_SECRETS_REPO"
    if [ "${DRY_RUN:-0}" = 1 ]; then
        log "would build exact Kilix Secrets $KILIX_SECRETS_REF into /usr/local"
        return 0
    fi
    validate_root_transaction_dir "$_STACK_ROOT_TXN_DIR" \
        || die "Kilix Secrets installation requires the stack recovery snapshot"
    local -a elevate=()
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    log "installing exact Kilix Secrets $KILIX_SECRETS_REF (needs root)"
    "${elevate[@]}" bash -s -- "$_STACK_ROOT_TXN_DIR" "$KILIX_SECRETS_REF" \
        "$KILIX_SECRETS_REPO" <<'ROOT_SECRETS_INSTALL'
set -euo pipefail
umask 022
txn="$1"; ref="$2"; repo="$3"
case "$txn" in /var/lib/plebian-os/update-rollback.*) ;; *) exit 2 ;; esac
[ -d "$txn" ] && [ ! -L "$txn" ] && [ "$(stat -c '%u' "$txn")" = 0 ] || exit 2
[ "$(stat -c '%a' "$txn")" = 700 ] \
    && [ -f "$txn/kilix-secrets" ] && [ -f "$txn/zell-runtime" ] || exit 2
[[ "$ref" =~ ^[0-9a-f]{40}$ ]] || exit 2
[ "$repo" = https://github.com/itsmygithubacct/kilix-secrets.git ] || exit 2
for dir in / /usr /usr/local /usr/local/bin /usr/local/include /usr/local/lib \
    /usr/local/lib/pkgconfig /usr/local/lib/systemd /usr/local/lib/systemd/user \
    /usr/local/share /usr/local/share/doc /usr/local/share/doc/kilix-secrets \
    /usr/local/share/kilix-secrets /etc /etc/systemd /etc/systemd/user \
    /etc/systemd/user/sockets.target.wants; do
    if [ -e "$dir" ] || [ -L "$dir" ]; then
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] || exit 2
        mode="$(stat -c '%a' "$dir")"
        (( (8#$mode & 8#22) == 0 )) && (( (8#$mode & 8#1) != 0 )) || exit 2
    fi
done
package_files=(
    bin/kilix-secrets
    bin/kilix-secretsd
    include/kilix_secrets.h
    lib/libkilix-secrets.a
    lib/libkilix-secrets.so.0
    lib/pkgconfig/kilix-secrets.pc
    lib/systemd/user/kilix-secrets.service
    lib/systemd/user/kilix-secrets.socket
    share/doc/kilix-secrets/DEPENDENCIES.md
    share/doc/kilix-secrets/F113-CUSTODY-INTERFACE.md
    share/doc/kilix-secrets/LICENSE
    share/doc/kilix-secrets/THIRD_PARTY_NOTICES.md
)
for file in "${package_files[@]}" share/kilix-secrets/source.tar share/kilix-secrets/provenance.env; do
    [ ! -L "/usr/local/$file" ] \
        && { [ ! -e "/usr/local/$file" ] || [ -f "/usr/local/$file" ]; } || exit 2
done
[ ! -d /usr/local/lib/libkilix-secrets.so ] || exit 2
stage="$(mktemp -d "$txn/kilix-secrets.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
git init -q "$stage/repo"
git -C "$stage/repo" fetch --depth=1 "$repo" "$ref"
actual="$(git -C "$stage/repo" rev-parse 'FETCH_HEAD^{commit}')"
[ "$actual" = "$ref" ] || { echo 'Kilix Secrets commit mismatch' >&2; exit 2; }
git -C "$stage/repo" archive --format=tar "$actual" >"$stage/source.tar"
mkdir "$stage/source"
tar -xf "$stage/source.tar" -C "$stage/source"
make -j2 -C "$stage/source" all PREFIX=/usr/local
make -C "$stage/source" install DESTDIR="$stage/package" PREFIX=/usr/local
printf '%s\n' "${package_files[@]}" | LC_ALL=C sort >"$stage/expected"
(cd "$stage/package/usr/local" && find . -type f -printf '%P\n' | LC_ALL=C sort) >"$stage/actual"
cmp -s "$stage/expected" "$stage/actual" \
    || { echo 'unexpected Kilix Secrets package layout' >&2; exit 2; }
link="$stage/package/usr/local/lib/libkilix-secrets.so"
[ -L "$link" ] && [ "$(readlink -- "$link")" = libkilix-secrets.so.0 ] || exit 2
[ "$(find "$stage/package" -type l -print)" = "$link" ] || exit 2
[ -z "$(find "$stage/package" ! -type f ! -type d ! -type l -print -quit)" ] || exit 2
: >"$txn/kilix-secrets-installed"
for file in "${package_files[@]}"; do
    case "$file" in
        bin/*|lib/libkilix-secrets.so.0) mode=0755 ;;
        *) mode=0644 ;;
    esac
    install -D -o root -g root -m "$mode" "$stage/package/usr/local/$file" "/usr/local/$file"
done
ln -sfn libkilix-secrets.so.0 /usr/local/lib/libkilix-secrets.so
source_sha="$(sha256sum "$stage/source.tar")"; source_sha="${source_sha%% *}"
printf 'KILIX_SECRETS_REF=%s\nKILIX_SECRETS_SOURCE_SHA256=%s\n' \
    "$actual" "$source_sha" >"$stage/provenance.env"
install -D -o root -g root -m 0644 "$stage/source.tar" /usr/local/share/kilix-secrets/source.tar
install -D -o root -g root -m 0644 "$stage/provenance.env" /usr/local/share/kilix-secrets/provenance.env
ldconfig
systemctl daemon-reload
systemctl --global enable kilix-secrets.socket
ROOT_SECRETS_INSTALL
}

# Install the same offline Zell carrier used by provisioning. The outer root
# snapshot owns the runtime, launcher, helper, pin, archive and global user
# units. Keep this step independent of other desktop runtime installers.
install_zell_runtime() {
    local prov="$PLEBIAN_OS_DIR/provision" file digest
    local -a elevate=() hashes=()
    local -a sources=(install-zell-runtime.py zell-runtime.json bundles/zell-0.1.1-x86_64.tar.xz)
    for file in "${sources[@]}"; do
        [ -f "$prov/$file" ] && [ ! -L "$prov/$file" ] \
            || die "Zell carrier is missing or unsafe: $prov/$file"
        digest="$(sha256sum "$prov/$file")" || die "could not hash Zell carrier: $file"
        hashes+=("${digest%% *}")
    done
    validate_root_transaction_dir "$_STACK_ROOT_TXN_DIR" \
        || die "Zell installation requires the stack recovery snapshot"
    log "installing the selected Zell runtime and launcher (needs root)"
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    "${elevate[@]}" bash -s -- "$_STACK_ROOT_TXN_DIR" "$prov" "${hashes[@]}" <<'ROOT_ZELL_INSTALL'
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
umask 022
txn="$1"; prov="$2"; shift 2
expected=("$@")
files=(bin/zell install-zell-runtime.py zell-runtime.json zell-0.1.1-x86_64.tar.xz
       units/kilix-secrets.service units/kilix-secrets.socket)
dests=(/usr/local/bin/zell $PLEBIAN_OS_SBINDIR/install-zell-runtime.py
       $PLEBIAN_OS_DATADIR/zell-runtime.json
       $PLEBIAN_OS_PAYLOADDIR/zell-0.1.1-x86_64.tar.xz
       /usr/local/lib/systemd/user/kilix-secrets.service
       /usr/local/lib/systemd/user/kilix-secrets.socket)
modes=(0755 0755 0644 0644 0644 0644)
case "$txn" in /var/lib/plebian-os/update-rollback.*) ;; *) exit 2 ;; esac
[ -d "$txn" ] && [ ! -L "$txn" ] && [ "$(stat -c '%u' "$txn")" = 0 ] || exit 2
[ "$(stat -c '%a' "$txn")" = 700 ] \
    && [ -f "$txn/zell-runtime" ] && [ -f "$txn/zell-usr-sbin" ] || exit 2
[ "${#expected[@]}" = 3 ] || exit 2
# Validate parents before creating directories or publishing any object. Leaf
# files are replaced by rename, so a previous launcher/unit symlink is not followed.
for dir in / /usr "$PLEBIAN_OS_SBINDIR" /usr/share /usr/local /usr/local/bin /usr/local/share \
    "$PLEBIAN_OS_DATADIR" /var /var/lib /var/lib/plebian-os "$PLEBIAN_OS_PAYLOADDIR" \
    /usr/local/lib /usr/local/lib/systemd /usr/local/lib/systemd/user; do
    if [ -e "$dir" ] || [ -L "$dir" ]; then
        [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' "$dir")" = 0 ] || exit 2
        mode="$(stat -c '%a' "$dir")"
        (( (8#$mode & 8#22) == 0 )) && (( (8#$mode & 8#1) != 0 )) || exit 2
    fi
done
for dest in "${dests[@]}"; do
    [ ! -e "$dest" ] || [ -f "$dest" ] || [ -L "$dest" ] || exit 2
done
stage="$(mktemp -d "$txn/zell-install.XXXXXX")"
sources=(install-zell-runtime.py zell-runtime.json bundles/zell-0.1.1-x86_64.tar.xz)
names=(install-zell-runtime.py zell-runtime.json zell-0.1.1-x86_64.tar.xz)
for i in "${!sources[@]}"; do
    [[ "${expected[$i]}" =~ ^[0-9a-f]{64}$ ]] || exit 2
    install -m 0600 -- "$prov/${sources[$i]}" "$stage/${names[$i]}"
    actual="$(sha256sum "$stage/${names[$i]}")"
    [ "${actual%% *}" = "${expected[$i]}" ] || exit 2
done
# Only the root-owned, hash-bound copies run with privilege. The helper verifies
# the complete carrier before replacing the app; ancillary files are staged here.
python3 -I "$stage/install-zell-runtime.py" \
    --archive "$stage/zell-0.1.1-x86_64.tar.xz" --pin "$stage/zell-runtime.json" \
    --destination /usr/local/share/kilix-zell --bin-dir "$stage/bin" --unit-dir "$stage/units"
for i in "${!files[@]}"; do
    mkdir -p -- "$(dirname "${dests[$i]}")"
    chmod "${modes[$i]}" -- "$stage/${files[$i]}"
    mv -fT -- "$stage/${files[$i]}" "${dests[$i]}"
done
ROOT_ZELL_INSTALL
}

install_kilix_needle() {
    env "${stack_env[@]}" KILIX_APP_AUTO_INSTALL=1 \
        "$KILIX_DIR/kilix" app install kilix-needle \
        || die "required Needle application installation failed"
}

# `kilix app install kilix-claudex` writes one managed git checkout at
# $KILIX_DATA_HOME/desktop-apps/kilix-claudex. The entrypoint is that tree's
# `claudex` file. The bookkeeping is its `.git` directory (origin and HEAD).
# Stage directories are the short-lived `.kilix-claudex.install-*` siblings.
# `.kilix-claudex.lock` is the catalog installer's flock mutex, not checkout
# data. Snapshot and restore take that mutex nonblocking and never copy,
# replace, or delete a lock they do not own. The mutex is released before
# `kilix app install` runs. Other applications, model assets, user config,
# browser profiles, credentials, and usage state are not part of this set.
# Snapshot the owned checkout and abandoned stages, including original
# absence. A transaction recorded before this snapshot exists has no
# kilix-claudex-managed marker and is left untouched.
kilix_claudex_refuse() {
    printf 'refusing unsafe Claudex installation path: %s\n' "$*" >&2
}

kilix_claudex_require_user_dir() {
    local path="$1" label="$2" resolved owner mode
    resolved="$(readlink -m -- "$path" 2>/dev/null)" || {
        kilix_claudex_refuse "could not resolve $label: $path"
        return 1
    }
    [ "$resolved" = "$path" ] || {
        kilix_claudex_refuse "$label must not contain symlinks or non-normal components: $path"
        return 1
    }
    [ -d "$path" ] && [ ! -L "$path" ] || {
        kilix_claudex_refuse "$label is not a safe directory: $path"
        return 1
    }
    owner="$(stat -c '%u' -- "$path" 2>/dev/null)" || {
        kilix_claudex_refuse "could not inspect $label: $path"
        return 1
    }
    mode="$(stat -c '%a' -- "$path" 2>/dev/null)" || {
        kilix_claudex_refuse "could not inspect $label mode: $path"
        return 1
    }
    if ! { [ "$owner" = "$EUID" ] && (( (8#$mode & 8#22) == 0 )); }; then
        kilix_claudex_refuse "$label must be user-owned and not group/world writable: $path"
        return 1
    fi
}

kilix_claudex_install_paths_are_safe() {
    local data root checkout lock stage base count owner mode links
    data="${KILIX_DATA_HOME:-}"
    case "$data" in
        /*) ;;
        *) kilix_claudex_refuse "KILIX_DATA_HOME must be absolute: $data"; return 1 ;;
    esac
    case "$data" in
        *$'\n'*|*$'\r'*) kilix_claudex_refuse "KILIX_DATA_HOME contains a break"; return 1 ;;
    esac
    kilix_claudex_require_user_dir "$data" "KILIX_DATA_HOME" || return 1
    root="$data/desktop-apps"
    checkout="$root/kilix-claudex"
    lock="$root/.kilix-claudex.lock"
    if [ -e "$root" ] || [ -L "$root" ]; then
        kilix_claudex_require_user_dir "$root" "Claudex install parent" || return 1
    fi
    if [ -e "$checkout" ] || [ -L "$checkout" ]; then
        kilix_claudex_require_user_dir "$checkout" "Claudex checkout" || return 1
    fi
    if [ -e "$lock" ] || [ -L "$lock" ]; then
        if [ ! -f "$lock" ] || [ -L "$lock" ]; then
            kilix_claudex_refuse "Claudex install lock is not a regular file: $lock"
            return 1
        fi
        owner="$(stat -c '%u' -- "$lock" 2>/dev/null)" || {
            kilix_claudex_refuse "could not inspect Claudex install lock: $lock"
            return 1
        }
        mode="$(stat -c '%a' -- "$lock" 2>/dev/null)" || {
            kilix_claudex_refuse "could not inspect Claudex install lock mode: $lock"
            return 1
        }
        links="$(stat -c '%h' -- "$lock" 2>/dev/null)" || {
            kilix_claudex_refuse "could not inspect Claudex install lock links: $lock"
            return 1
        }
        if [ "$owner" != "$EUID" ] || [ "$links" != 1 ] \
            || ! (( (8#$mode & 8#22) == 0 )); then
            kilix_claudex_refuse "Claudex install lock must be one user-owned, unshared, non-writable link: $lock"
            return 1
        fi
    fi
    count=0
    if [ -d "$root" ] && [ ! -L "$root" ]; then
        while IFS= read -r -d '' stage; do
            base="${stage##*/}"
            [[ "$base" =~ ^\.kilix-claudex\.install-[A-Za-z0-9._-]+$ ]] || {
                kilix_claudex_refuse "Claudex staging name is not owned: $base"
                return 1
            }
            [ "$stage" = "$root/$base" ] || {
                kilix_claudex_refuse "Claudex staging path escapes its parent: $stage"
                return 1
            }
            kilix_claudex_require_user_dir "$stage" "Claudex install stage" || return 1
            count=$((count + 1))
            [ "$count" -le 32 ] || {
                kilix_claudex_refuse "too many Claudex install staging directories"
                return 1
            }
        done < <(find "$root" -mindepth 1 -maxdepth 1 -name '.kilix-claudex.install-*' -print0)
    fi
}

# Drop a guard-created mutex inode while its flock is still held. A mutex that
# already existed is left untouched. Replies are only "unlinked" or "kept".
kilix_claudex_guard_unlink_created() {
    local reply
    [[ "${_KILIX_CLAUDEX_GUARD_W:-}" =~ ^[0-9]+$ ]] || return 1
    [[ "${_KILIX_CLAUDEX_GUARD_R:-}" =~ ^[0-9]+$ ]] || return 1
    printf 'unlink-created\n' >&"$_KILIX_CLAUDEX_GUARD_W" || return 1
    IFS= read -r -t 5 reply <&"$_KILIX_CLAUDEX_GUARD_R" || return 1
    case "$reply" in
        unlinked|kept) return 0 ;;
        *) return 1 ;;
    esac
}

# Stop one child without waiting forever. A zombie is already gone for lock
# purposes; wait collects it. A live process gets SIGTERM, then SIGKILL.
# Always return 0: a failing wait must not replace the callback's exit status.
kilix_claudex_guard_kill() {
    local pid="$1" i state
    [ -n "$pid" ] || return 0
    i=0
    while [ "$i" -lt 10 ]; do
        [ -d "/proc/$pid" ] || break
        state="$(cat "/proc/$pid/stat" 2>/dev/null || true)"
        case "$state" in
            *') Z'*) break ;;
        esac
        sleep 0.05
        i=$((i + 1))
    done
    if [ -d "/proc/$pid" ]; then
        state="$(cat "/proc/$pid/stat" 2>/dev/null || true)"
        case "$state" in
            *') Z'*) ;;
            *)
                kill -TERM "$pid" 2>/dev/null || true
                sleep 0.05
                if [ -d "/proc/$pid" ]; then
                    state="$(cat "/proc/$pid/stat" 2>/dev/null || true)"
                    case "$state" in
                        *') Z'*) ;;
                        *) kill -KILL "$pid" 2>/dev/null || true ;;
                    esac
                fi
                ;;
        esac
    fi
    wait "$pid" 2>/dev/null || true
    return 0
}

# Release the guardian. Close the control descriptors before waiting so a
# helper blocked on its stdin sees EOF, then bound the reap. Safe to call
# more than once, including from the private subshell's EXIT trap.
kilix_claudex_guard_finish() {
    local w r pid watch
    [ "${_KILIX_CLAUDEX_GUARD_REAPED:-0}" = 1 ] && return 0
    _KILIX_CLAUDEX_GUARD_REAPED=1
    watch="${_KILIX_CLAUDEX_GUARD_WATCH:-}"
    if [[ "$watch" =~ ^[0-9]+$ ]]; then
        kill -TERM "$watch" 2>/dev/null || true
        wait "$watch" 2>/dev/null || true
    fi
    _KILIX_CLAUDEX_GUARD_WATCH=
    w="${_KILIX_CLAUDEX_GUARD_W:-}"
    r="${_KILIX_CLAUDEX_GUARD_R:-}"
    if [ "${_KILIX_CLAUDEX_GUARD_HELD:-0}" = 1 ] && [[ "$w" =~ ^[0-9]+$ ]]; then
        printf 'release\n' 1>&"$w" 2>/dev/null || true
    fi
    _KILIX_CLAUDEX_GUARD_HELD=0
    if [[ "$w" =~ ^[0-9]+$ ]]; then
        eval "exec ${w}>&-"
        _KILIX_CLAUDEX_GUARD_W=
    fi
    if [[ "$r" =~ ^[0-9]+$ ]]; then
        eval "exec ${r}>&-"
        _KILIX_CLAUDEX_GUARD_R=
    fi
    pid="${_KILIX_CLAUDEX_GUARD_PID:-}"
    _KILIX_CLAUDEX_GUARD_PID=
    kilix_claudex_guard_kill "$pid" || true
    if [ -n "${_KILIX_CLAUDEX_GUARD_DIR:-}" ]; then
        rm -rf -- "$_KILIX_CLAUDEX_GUARD_DIR" || true
        _KILIX_CLAUDEX_GUARD_DIR=
    fi
    return 0
}

# The helper is exec'd so the background pid is the Python process itself.
# It closes inherited control descriptors, so the parent's later close is
# what produces EOF. A dead parent also delivers SIGTERM.
kilix_claudex_guard_helper() {
    # Drop traps inherited from the private guard subshell before exec.
    # The helper must not run that subshell's cleanup, and exec itself
    # does not run an EXIT trap.
    trap - EXIT INT TERM HUP PIPE
    exec /usr/bin/python3 -I -B -u /dev/fd/3 "$1" 3<<'PY'
import ctypes
import fcntl
import os
import signal
import stat
import sys

def close_inherited_descriptors():
    try:
        names = os.listdir("/proc/self/fd")
    except OSError:
        names = []
    for name in names:
        try:
            number = int(name)
        except ValueError:
            continue
        if number > 2:
            try:
                os.close(number)
            except OSError:
                pass

close_inherited_descriptors()

lock_path = sys.argv[1]
state = {"fd": None, "created": False}

def same_inode(fd, path):
    try:
        current = os.lstat(path)
    except FileNotFoundError:
        return False
    owned = os.fstat(fd)
    return (
        stat.S_ISREG(current.st_mode)
        and (current.st_dev, current.st_ino) == (owned.st_dev, owned.st_ino)
    )

def drop_lock():
    fd = state["fd"]
    if fd is None:
        return
    if state["created"] and same_inode(fd, lock_path):
        try:
            os.unlink(lock_path)
        except OSError:
            pass
    try:
        os.close(fd)
    except OSError:
        pass
    state["fd"] = None

def on_signal(_signum, _frame):
    drop_lock()
    raise SystemExit(0)

signal.signal(signal.SIGTERM, on_signal)
signal.signal(signal.SIGHUP, on_signal)
try:
    libc = ctypes.CDLL(None, use_errno=True)
    libc.prctl.argtypes = [
        ctypes.c_int,
        ctypes.c_ulong,
        ctypes.c_ulong,
        ctypes.c_ulong,
        ctypes.c_ulong,
    ]
    libc.prctl.restype = ctypes.c_int
    libc.prctl(1, signal.SIGTERM, 0, 0, 0)
except (AttributeError, OSError):
    pass
if os.getppid() == 1:
    on_signal(signal.SIGTERM, None)

if (
    not lock_path.startswith("/")
    or lock_path != os.path.abspath(lock_path)
    or not lock_path.endswith("/.kilix-claudex.lock")
    or "\n" in lock_path
    or ".." in lock_path.split("/")
):
    print("error", flush=True)
    raise SystemExit(0)

def lock_is_valid(fd):
    owned = os.fstat(fd)
    if not stat.S_ISREG(owned.st_mode):
        return False
    if owned.st_nlink != 1 or owned.st_uid != os.geteuid():
        return False
    if owned.st_mode & 0o022:
        return False
    return same_inode(fd, lock_path)

def acquire():
    for _attempt in (1, 2):
        try:
            before = os.lstat(lock_path)
        except FileNotFoundError:
            before = None
        if before is not None and stat.S_ISLNK(before.st_mode):
            print("error", flush=True)
            raise SystemExit(0)
        try:
            fd = os.open(
                lock_path,
                os.O_RDWR | os.O_CREAT | os.O_CLOEXEC | os.O_NOFOLLOW,
                0o600,
            )
        except OSError:
            print("error", flush=True)
            raise SystemExit(0)
        owned = os.fstat(fd)
        created = before is None or (
            (before.st_dev, before.st_ino) != (owned.st_dev, owned.st_ino)
        )
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            os.close(fd)
            print("busy", flush=True)
            raise SystemExit(0)
        except OSError:
            os.close(fd)
            print("error", flush=True)
            raise SystemExit(0)
        if not same_inode(fd, lock_path):
            os.close(fd)
            continue
        if not lock_is_valid(fd):
            state["fd"] = fd
            state["created"] = created
            drop_lock()
            print("error", flush=True)
            raise SystemExit(0)
        return fd, created
    print("error", flush=True)
    raise SystemExit(0)

fd, created = acquire()
state["fd"] = fd
state["created"] = created
print("owned", flush=True)
while True:
    line = sys.stdin.readline()
    if not line:
        break
    command = line.strip()
    if command == "unlink-created":
        if created and same_inode(fd, lock_path):
            try:
                os.unlink(lock_path)
            except OSError:
                print("kept", flush=True)
                continue
            created = False
            state["created"] = False
            print("unlinked", flush=True)
        else:
            print("kept", flush=True)
    elif command == "release":
        break
    else:
        print("error", flush=True)
        break
drop_lock()
PY
}

# Run one fixed callback while the install mutex is held. The action is only
# snapshot or restore; it is not read from the environment. The guardian
# receives the lock path and the words unlink-created and release.
# The callback runs in a private subshell. die/exit inside snapshot_stack_path
# leaves that subshell only, and its EXIT trap reaps the guardian. The trap
# command must succeed: a failing EXIT trap would replace the callback status.
# These traps do not replace the updater traps in the caller.
kilix_claudex_guard_run() {
    local action="$1" root lock
    case "$action" in
        snapshot|restore) ;;
        *) printf 'refusing Claudex guard action\n' >&2; return 1 ;;
    esac
    [ -x /usr/bin/python3 ] || {
        printf 'could not lock the Claudex installation\n' >&2
        return 1
    }
    root="$KILIX_DATA_HOME/desktop-apps"
    lock="$root/.kilix-claudex.lock"
    # Record parent absence before the guard can create the directory.
    # The private subshell inherits the record.
    _KILIX_CLAUDEX_PARENT_WAS_PRESENT=0
    _KILIX_CLAUDEX_PARENT_CREATED=0
    _KILIX_CLAUDEX_GUARD_HELD=0
    _KILIX_CLAUDEX_GUARD_PID=
    _KILIX_CLAUDEX_GUARD_W=
    _KILIX_CLAUDEX_GUARD_R=
    _KILIX_CLAUDEX_GUARD_DIR=
    _KILIX_CLAUDEX_GUARD_WATCH=
    _KILIX_CLAUDEX_GUARD_REAPED=0
    if [ -d "$root" ] && [ ! -L "$root" ]; then
        kilix_claudex_require_user_dir "$root" "Claudex install parent" || return 1
        _KILIX_CLAUDEX_PARENT_WAS_PRESENT=1
    elif [ -e "$root" ] || [ -L "$root" ]; then
        kilix_claudex_refuse "Claudex install parent is not a safe directory: $root"
        return 1
    else
        mkdir -m 0700 -- "$root" || {
            kilix_claudex_require_user_dir "$root" "Claudex install parent" || return 1
            _KILIX_CLAUDEX_PARENT_WAS_PRESENT=1
        }
        if [ "$_KILIX_CLAUDEX_PARENT_WAS_PRESENT" != 1 ]; then
            _KILIX_CLAUDEX_PARENT_CREATED=1
        fi
    fi
    # Bash does not update PPID inside a subshell, so record the caller here.
    # SIGKILL of this process does not run its traps; the watcher uses this pid.
    _KILIX_CLAUDEX_GUARD_PARENT=$BASHPID
    (
        trap 'kilix_claudex_guard_finish || true' EXIT
        trap 'kilix_claudex_guard_finish || true; exit 130' INT
        trap 'kilix_claudex_guard_finish || true; exit 143' TERM
        trap 'kilix_claudex_guard_finish || true; exit 129' HUP
        trap 'kilix_claudex_guard_finish || true; exit 141' PIPE
        _KILIX_CLAUDEX_GUARD_REAPED=0
        _KILIX_CLAUDEX_GUARD_HELD=0
        _KILIX_CLAUDEX_GUARD_PID=
        _KILIX_CLAUDEX_GUARD_W=
        _KILIX_CLAUDEX_GUARD_R=
        _KILIX_CLAUDEX_GUARD_WATCH=
        dir="$(mktemp -d "${TMPDIR:-/tmp}/kilix-claudex-guard.XXXXXX")" || exit 1
        _KILIX_CLAUDEX_GUARD_DIR=$dir
        mkfifo "$dir/ctl" "$dir/status" "$dir/tick" || exit 1
        exec {_KILIX_CLAUDEX_GUARD_W}<>"$dir/ctl" || exit 1
        exec {_KILIX_CLAUDEX_GUARD_R}<>"$dir/status" || exit 1
        # Held open so the watcher's timed read blocks instead of seeing EOF.
        exec {_KILIX_CLAUDEX_GUARD_TICK}<>"$dir/tick" || exit 1
        kilix_claudex_guard_helper "$lock" <"$dir/ctl" >"$dir/status" &
        _KILIX_CLAUDEX_GUARD_PID=$!
        # This subshell's own pid. The caller pid was saved before the fork.
        _KILIX_CLAUDEX_GUARD_SHELL=$BASHPID
        (
            trap - EXIT INT TERM HUP PIPE
            set +e
            set +u
            if [[ "${_KILIX_CLAUDEX_GUARD_W:-}" =~ ^[0-9]+$ ]] \
                && [ "$_KILIX_CLAUDEX_GUARD_W" -gt 2 ]; then
                eval "exec ${_KILIX_CLAUDEX_GUARD_W}>&-"
            fi
            if [[ "${_KILIX_CLAUDEX_GUARD_R:-}" =~ ^[0-9]+$ ]] \
                && [ "$_KILIX_CLAUDEX_GUARD_R" -gt 2 ]; then
                eval "exec ${_KILIX_CLAUDEX_GUARD_R}>&-"
            fi
            while [ -d "/proc/${_KILIX_CLAUDEX_GUARD_PARENT}" ]; do
                state="$(cat "/proc/${_KILIX_CLAUDEX_GUARD_PARENT}/stat" 2>/dev/null || true)"
                case "$state" in
                    *') Z'*) break ;;
                esac
                read -r -t 0.05 _guard_wait <&"${_KILIX_CLAUDEX_GUARD_TICK}" || true
            done
            kill -TERM "$_KILIX_CLAUDEX_GUARD_SHELL" 2>/dev/null || true
        ) &
        _KILIX_CLAUDEX_GUARD_WATCH=$!
        status=error
        IFS= read -r -t 5 status <&"$_KILIX_CLAUDEX_GUARD_R" || status=error
        if [ "$status" != owned ]; then
            if [ "$status" = busy ]; then
                printf 'Claudex install lock is held: %s\n' "$lock" >&2
            else
                printf 'could not lock the Claudex installation: %s\n' "$lock" >&2
            fi
            # Drop a guard-created lock before removing an empty parent we made.
            kilix_claudex_guard_finish || true
            if [ "$_KILIX_CLAUDEX_PARENT_CREATED" = 1 ]; then
                rmdir -- "$root" 2>/dev/null || true
            fi
            exit 1
        fi
        _KILIX_CLAUDEX_GUARD_HELD=1
        rc=0
        # The callback is selected here, from the fixed action, while the guardian
        # still holds the mutex. It is not a command string from the caller.
        case "$action" in
            snapshot) kilix_claudex_snapshot_locked || rc=$? ;;
            restore) kilix_claudex_restore_locked || rc=$? ;;
        esac
        exit "$rc"
    )
}
kilix_claudex_snapshot_locked() {
    local root stage base index
    kilix_claudex_install_paths_are_safe || return 1
    root="$KILIX_DATA_HOME/desktop-apps"
    if [ "${_KILIX_CLAUDEX_PARENT_WAS_PRESENT:-0}" = 1 ]; then
        : >"$_STACK_TXN_DIR/kilix-claudex-parent.present" || return 1
    fi
    snapshot_stack_path "$root/kilix-claudex" kilix-claudex-checkout
    : >"$_STACK_TXN_DIR/kilix-claudex-stages" || return 1
    index=0
    if [ -d "$root" ] && [ ! -L "$root" ]; then
        while IFS= read -r -d '' stage; do
            base="${stage##*/}"
            printf '%s\n' "$base" >>"$_STACK_TXN_DIR/kilix-claudex-stages" \
                || return 1
            snapshot_stack_path "$stage" "kilix-claudex-stage-$index"
            index=$((index + 1))
        done < <(find "$root" -mindepth 1 -maxdepth 1 -name '.kilix-claudex.install-*' -print0)
    fi
    printf '%s\n' "$index" >"$_STACK_TXN_DIR/kilix-claudex-stage.count" \
        || return 1
    : >"$_STACK_TXN_DIR/kilix-claudex-managed" || return 1
}

kilix_claudex_restore_locked() {
    local root checkout count recorded base found keep index
    kilix_claudex_install_paths_are_safe || return 1
    root="$KILIX_DATA_HOME/desktop-apps"
    checkout="$root/kilix-claudex"
    count="$(cat "$_STACK_TXN_DIR/kilix-claudex-stage.count" 2>/dev/null)" || return 1
    [[ "$count" =~ ^[0-9]+$ ]] && [ "$count" -le 32 ] || return 1
    recorded=0
    if [ -s "$_STACK_TXN_DIR/kilix-claudex-stages" ]; then
        recorded="$(grep -c '' "$_STACK_TXN_DIR/kilix-claudex-stages")" || return 1
    fi
    [ "$recorded" = "$count" ] || return 1
    restore_stack_path "$checkout" kilix-claudex-checkout || return 1
    if [ -d "$root" ] && [ ! -L "$root" ]; then
        while IFS= read -r -d '' found; do
            base="${found##*/}"
            [[ "$base" =~ ^\.kilix-claudex\.install-[A-Za-z0-9._-]+$ ]] || return 1
            [ "$found" = "$root/$base" ] || return 1
            [ -d "$found" ] && [ ! -L "$found" ] || return 1
            keep=0
            if [ "$count" -gt 0 ] && grep -Fxq -- "$base" "$_STACK_TXN_DIR/kilix-claudex-stages"; then
                keep=1
            fi
            if [ "$keep" = 0 ]; then
                rm -rf -- "$found" || return 1
            fi
        done < <(find "$root" -mindepth 1 -maxdepth 1 -name '.kilix-claudex.install-*' -print0)
    fi
    index=0
    while IFS= read -r base || [ -n "$base" ]; do
        [ -n "$base" ] || continue
        [[ "$base" =~ ^\.kilix-claudex\.install-[A-Za-z0-9._-]+$ ]] || return 1
        restore_stack_path "$root/$base" "kilix-claudex-stage-$index" || return 1
        index=$((index + 1))
    done <"$_STACK_TXN_DIR/kilix-claudex-stages"
    [ "$index" = "$count" ] || return 1
    if [ ! -f "$_STACK_TXN_DIR/kilix-claudex-parent.present" ] \
        && [ -d "$root" ] && [ ! -L "$root" ]; then
        kilix_claudex_guard_unlink_created || return 1
        if [ -z "$(find "$root" -mindepth 1 -maxdepth 1 -print -quit)" ]; then
            rmdir -- "$root" || return 1
        fi
    fi
}

snapshot_kilix_claudex_install() {
    kilix_claudex_install_paths_are_safe \
        || die "refusing unsafe Claudex installation path"
    kilix_claudex_guard_run snapshot \
        || die "could not snapshot the Claudex installation"
}

restore_kilix_claudex_install() {
    # An older updater never wrote this marker. Do not delete a checkout it
    # did not snapshot, and do not take the install mutex to do so.
    [ -f "$_STACK_TXN_DIR/kilix-claudex-managed" ] || return 0
    kilix_claudex_install_paths_are_safe || return 1
    kilix_claudex_guard_run restore
}

install_kilix_claudex() {
    env "${stack_env[@]}" KILIX_APP_AUTO_INSTALL=1 \
        "$KILIX_DIR/kilix" app install kilix-claudex \
        || die "required Claudex application installation failed"
}

# The same kilix-llm closure provisioning installs: the launcher and pinned
# llama.cpp source at the updated Kilix's pin. Nothing is compiled; a runtime
# built for an older pin is rebuilt once by its next first use.
install_kilix_llm() {
    local installer="$KILIX_DIR/scripts/install-kilix-llm.sh"
    [ -f "$installer" ] && [ -x "$installer" ] && [ ! -L "$installer" ] \
        || die "required kilix-llm installer is missing or unsafe: $installer"
    env "${stack_env[@]}" "$installer" \
        || die "required kilix-llm installation failed"
}

# Kilix 95's bytecode and font caches for the updated Kilix 95, Kilix SDK and
# Neuronte, as the desktop user (this updater already runs as that user):
# provisioning's prepare_kilix95_caches. It runs after the stack transaction
# has committed, so the caches match the committed sources and a failure here
# cannot touch the update. Every failure is a warning; the next desktop start
# builds whatever is missing.
KILIX95_PREPARE_CACHE_TIMEOUT=600s
prepare_kilix95_caches_update() {
    local main="$KILIX95_DIR/main.py" launcher
    [ -f "$main" ] && [ ! -L "$main" ] || return 0
    launcher="$(readlink -f -- "$KILIX_DIR/kilix" 2>/dev/null)" && [ -f "$launcher" ] || {
        warn "Kilix 95 caches not prepared: no kilix launcher in $KILIX_DIR"
        return 0
    }
    log "preparing Kilix 95 bytecode and font caches"
    env "${stack_env[@]}" "KILIX_HOME=${launcher%/*}" \
        /usr/bin/timeout --signal=TERM --kill-after=10s "$KILIX95_PREPARE_CACHE_TIMEOUT" \
        /usr/bin/python3 "$main" --prepare-cache \
        || warn "Kilix 95 cache preparation did not complete; the desktop will retry at launch"
    return 0
}

# The Neuronte faces at the selected NEURONTE_REF, as the desktop user, in
# $GPU_TERMINAL_SOURCE_HOME/neuronte: provisioning's install_neuronte, for a
# machine installed before 0.2.3 or one whose pin moved. The image's archive is
# used when this machine has the one for this ref; otherwise only the pinned
# files are fetched (blob-less, runtime files only) and each is checked against its
# pinned git blob id. A failed download leaves the installed tree as it is and
# the next update tries again; a refused or failed install fails the update.
install_neuronte_update() {
    [ -n "$NEURONTE_REF" ] || return 0
    [[ "$NEURONTE_REF" =~ ^[0-9a-f]{40}$ ]] \
        || die "Neuronte requires an exact NEURONTE_REF commit"
    [ "$NEURONTE_REPO" = https://github.com/itsmygithubacct/neuronte-v2.git ] \
        || die "Neuronte requires the canonical NEURONTE_REPO"
    local file installer="$PLEBIAN_OS_DIR/provision/install-neuronte.py"
    local manifest="$PLEBIAN_OS_DIR/provision/neuronte-payload.json"
    for file in "$installer" "$manifest"; do
        [ -f "$file" ] && [ ! -L "$file" ] \
            || die "required Neuronte installer file is missing or unsafe: $file"
    done
    log "installing Neuronte ${NEURONTE_REF:0:12} in $GPU_TERMINAL_SOURCE_HOME/neuronte"
    env "${stack_env[@]}" /usr/bin/python3 "$installer" install \
        --manifest "$manifest" --ref "$NEURONTE_REF" --repo "$NEURONTE_REPO" \
        --destination "$GPU_TERMINAL_SOURCE_HOME/neuronte" \
        --archive "$PLEBIAN_OS_PAYLOADDIR/neuronte-$NEURONTE_REF.tar.xz" \
        --fetch-failure warn \
        || die "required Neuronte installation failed"
    # Kilix 95's caches are prepared once, by prepare_kilix95_caches_update,
    # after the stack transaction has committed.
}

# The commit the installed Neuronte tree records, or nothing.
installed_neuronte_commit() {
    local record="$GPU_TERMINAL_SOURCE_HOME/neuronte/.plebian-os-neuronte.json"
    [ -f "$record" ] && [ ! -L "$record" ] || return 0
    python3 -I -c 'import json, re, sys
commit = json.load(open(sys.argv[1])).get("commit", "")
print(commit if re.fullmatch("[0-9a-f]{40}", str(commit)) else "")' "$record" 2>/dev/null || true
}

run_encodec_converter_installer() {
    local -a elevate=()
    [ "$(/usr/bin/id -u)" = 0 ] || elevate=(/usr/bin/sudo)
    "${elevate[@]}" "$PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter" --refresh
}

refresh_os_dependencies() {
    local helper=$PLEBIAN_OS_SBINDIR/plebian-os-install-deps
    local -a elevate=()
    if [ ! -x "$helper" ] || [ -L "$helper" ]; then
        die "selected OS dependency helper is missing or unsafe: $helper"
    fi
    [ "$(id -u)" = 0 ] || elevate=(sudo)
    log "reconciling the selected OS dependency closure (needs root)"
    run_package_step_in_its_own_session \
    "${elevate[@]}" env \
        "PLEBIAN_OS_RELEASE_MODE=$PLEBIAN_OS_RELEASE_MODE" \
        "APT_PROVENANCE_PHASE=lifetime" \
        "PLEBIAN_OS_APT_SNAPSHOT=${PLEBIAN_OS_APT_SNAPSHOT:-}" \
        "PLEBIAN_OS_APT_SOURCES_ROOT=${PLEBIAN_OS_APT_SOURCES_ROOT:-/etc/apt}" \
        "PLEBIAN_OS_INSTALL_UV=$PLEBIAN_OS_INSTALL_UV" \
        "PLEBIAN_OS_UV_VERSION=$PLEBIAN_OS_UV_VERSION" \
        "PLEBIAN_OS_UV_INSTALLER_SHA256=$PLEBIAN_OS_UV_INSTALLER_SHA256" \
        "PLEBIAN_OS_UV_INSTALLER_MAX_BYTES=$PLEBIAN_OS_UV_INSTALLER_MAX_BYTES" \
        ${PLEBIAN_OS_RELEASE_APT_CONFIG:+"PLEBIAN_OS_RELEASE_APT_CONFIG=$PLEBIAN_OS_RELEASE_APT_CONFIG"} \
        PLEBIAN_OS_ROOT_SESSION_HOME=/var/lib/plebian-os/session \
        /usr/bin/setsid --wait /bin/bash -c \
        'trap "" INT HUP QUIT; exec "$@"' plebian-os-package-step \
        "$helper" --model-converters \
        || die "selected OS dependency closure could not be installed"
    if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        # The state directory is root-only. The updater is unprivileged, so
        # this verify has to be elevated or every release update fails here
        # and rolls back. The same elevate array already ran install-deps.
        if ! "${elevate[@]}" $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime --verify; then
            die "Plebian Qt runtime verification failed after the release dependency install"
        fi
    fi
}

# The private Qt pin is taken when the release apt configuration is prepared.
# A hop that changes Qt rewrites the operator pin later. Copy that one file
# again, with the same owner and mode checks, before install-deps. This does
# not rebuild the private sources. An absent pin is not an error. A qualifying
# pin that cannot be copied fails the stage.
refresh_release_qt_pin() {
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] || return 0
    if [ -z "${RELEASE_APT_CONFIG:-}" ] || [ ! -d "$RELEASE_APT_CONFIG" ] \
            || [ -L "$RELEASE_APT_CONFIG" ]; then
        return 1
    fi
    copy_release_qt_pin "${PLEBIAN_OS_APT_SOURCES_ROOT:-/etc/apt}" "$RELEASE_APT_CONFIG"
}

# An update installs packages at four sites — the OS dependency closure above,
# the selected native runtime .deb, `pleb install`, and the component update
# that runs the pinned Kilix's own build-dependency installer. Any of them can
# bring a package whose systemd *user* unit Debian enables for every login, and
# one that opens the default sound card holds the same card dictation records
# from. A hold-off that ran only at provisioning time would be undone by the
# first update that installs such a package, which is not a remedy at all: it
# is a remedy with an expiry date nobody is told about.
#
# Run the installed provisioner's own rule rather than a second copy that could
# drift — the same rule the image's acceptance check asks. WHICH provisioner
# that is depends on PLEBIAN_OS_SELF_UPDATE, and the step has to be honest
# about both cases:
#   * self-update on (the default): self_update_os_layer above has just
#     deployed the TARGET release's provisioner, so this runs the rule the
#     release being installed ships. If that file does not carry the rule, the
#     OS layer that was just deployed is not the one this updater belongs to,
#     and the update fails saying so.
#   * self-update off (PLEBIAN_OS_SELF_UPDATE=0, documented in this file's
#     header): the installed provisioner is whatever the machine already had.
#     Every provisioner released before this hold-off — every v0.1.x, v0.2.0
#     and v0.2.1 tag — lacks the function, and v0.1.0's has no library-only
#     mode either, so SOURCING it would run a whole provisioning pass as root.
#     So the file is inspected before it is sourced, the function is checked
#     with `declare -F` before it is called, and when either is missing the
#     step warns — truthfully: the card was NOT re-checked, and why — and the
#     update carries on. Failing the update there would fail every update on
#     every shipped machine that runs with self-update disabled, for a check
#     the operator's own setting means this updater cannot make.
#
# That inspection is TEXTUAL. It is a compatibility check, not a sandbox and
# not a proof that sourcing runs nothing. It is two greps, each for one line
# anywhere in the file: one beginning `disable_audio_holding_user_units() {`,
# and the library-only `if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ]; then`.
# It is right for every provisioner ever released: v0.1.0 has no library-only
# guard, and v0.1.1 through v0.2.1 have no hold-off function, so on a shipped
# machine nothing is sourced at all. But a file that carries both lines is
# sourced as root and runs whatever its top level runs. Six shapes pass the
# inspection and still run code as root through this step:
#   1. a command placed before the guard;
#   2. an EXIT trap;
#   3. a DEBUG trap;
#   4. a RETURN trap (with functrace);
#   5. the guard's text placed after the work it should have stopped;
#   6. the guard's text inside a heredoc.
# The ownership bar below is what keeps this from being an escalation: only
# root can put a file there, and root has nothing to escalate to. The greps
# are POSIX basic regular expressions, read by the `grep` on PATH. GNU grep
# matches both lines in the shipped provisioner. A grep that reads them
# differently misses a line, and the step then refuses to source the file:
# it takes the rc 98 branch below. ugrep 7.8.4 in its `-G` basic-regex mode
# is one such grep, and misses the second line.
#
# Only on the success path. An update that fails after refresh_os_dependencies
# rolls back the OS layer and the checkouts, and removes apt packages this
# transaction newly installed when that removal is safe. A package apt would
# not remove by itself is kept, enablement link included, and nothing on the
# rollback path re-checks the card. The next update that completes, or a
# reprovision, runs this step and clears it. Running the rule from the rollback
# path itself was not done: it would source a provisioner the rollback has just
# restored, as root, at the moment the update is already failing.
#
# A *fluidsynth upgrade* was never the exposure: once the enablement link is
# gone, deb-systemd-helper's `was-enabled` is false and the postinst takes its
# update-state branch. The exposure is a package installed here for the first
# time. That is narrow, and it is exactly the kind of narrow thing that is
# invisible until someone cannot dictate.
#
# The step runs as root, so the file it sources is held to the same bar the
# root-sourced session config is: a regular file, not a symlink, owned by
# root, writable by nobody else, in root-owned directories nobody else can
# write. The one override, PLEBIAN_OS_UPDATE_TEST_PROVISION_SCRIPT, exists so
# the end-to-end arm can drive this step against a fixture root, and it is
# honoured ONLY under PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY=1 — the mode in which
# this file refuses to run an update at all. Outside it the variable is
# ignored, and the default path is the one deploy_staged_os_layer writes.
#
# PLEBIAN_OS_PROVISION_LOG_ACTIVE=1 is passed because the provisioner opens its
# own log at source time: without it, every update would append a false
# "plebian-os-provision starting" banner to /var/log/plebian-os-provision.log
# and tee this step into it. Current provisioners also skip that in library-only
# mode; the variable is what stops an OLD installed one from doing it.
AUDIO_HOLDOFF_PROVISIONER=$PLEBIAN_OS_SBINDIR/plebian-os-provision

audio_holdoff_provisioner_is_safe() {
    local path="$1" test_mode="$2" owner mode dir
    [ -f "$path" ] && [ ! -L "$path" ] || return 1
    owner="$(stat -c '%u' "$path" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' "$path" 2>/dev/null)" || return 1
    (( (8#$mode & 8#22) == 0 )) || return 1
    if [ "$test_mode" = 1 ]; then
        # A fixture is owned by whoever runs the suite; nothing else is.
        [ "$owner" = 0 ] || [ "$owner" = "$(id -u)" ] || return 1
        return 0
    fi
    [ "$owner" = 0 ] || return 1
    dir="$(dirname "$path")"
    while [ "$dir" != / ]; do
        owner="$(stat -c '%u' "$dir" 2>/dev/null)" || return 1
        mode="$(stat -c '%a' "$dir" 2>/dev/null)" || return 1
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) || return 1
        dir="$(dirname "$dir")"
    done
}

reapply_audio_holdoff() {
    local provisioner="$AUDIO_HOLDOFF_PROVISIONER" test_mode=0 rc=0 self_update
    local -a elevate=()
    if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" = 1 ]; then
        test_mode=1
        provisioner="${PLEBIAN_OS_UPDATE_TEST_PROVISION_SCRIPT:-$provisioner}"
    fi
    case "${PLEBIAN_OS_SELF_UPDATE:-1}" in
        1|yes|true|on) self_update=1 ;;
        *) self_update=0 ;;
    esac
    audio_holdoff_provisioner_is_safe "$provisioner" "$test_mode" \
        || die "installed provisioner is missing or unsafe: $provisioner"
    # Inspected before it is sourced: a provisioner without a library-only
    # return would run a full provisioning pass here, as root. A textual
    # check only; see the header for the six shapes it does not stop.
    if ! grep -q '^disable_audio_holding_user_units() {' "$provisioner" \
        || ! grep -q '^if \[ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 \]; then' \
            "$provisioner"; then
        rc=98
    else
        [ "$(id -u)" = 0 ] || elevate=(sudo)
        log "re-checking for login-time daemons that would hold the default sound card"
        "${elevate[@]}" env PLEBIAN_OS_PROVISION_LIB_ONLY=1 \
            PLEBIAN_OS_PROVISION_LOG_ACTIVE=1 bash -c '
            set -uo pipefail
            . "$1" || exit 97
            declare -F disable_audio_holding_user_units >/dev/null || exit 98
            DRY_RUN=0
            disable_audio_holding_user_units
        ' reapply-audio-holdoff "$provisioner" || rc=$?
    fi
    case "$rc:$self_update" in
        0:*) return 0 ;;
        98:0)
            warn "the installed provisioner ($provisioner) predates the login-time"
            warn "  audio hold-off, and OS-layer self-update is disabled"
            warn "  (PLEBIAN_OS_SELF_UPDATE=${PLEBIAN_OS_SELF_UPDATE:-}), so this update"
            warn "  did NOT check whether a package it installed now holds the default"
            warn "  sound card that dictation records from. Update with OS-layer"
            warn "  self-update enabled to install the hold-off."
            return 0
            ;;
        98:*) die "the provisioner this update just deployed ($provisioner) does not carry the audio hold-off; the OS layer on this machine is not the one this updater belongs to" ;;
        97:*) die "the installed provisioner could not be loaded to re-check the default sound card: $provisioner" ;;
        *) die "the audio hold-off did not complete (exit $rc): see its message above" ;;
    esac
}

# Closing the lid does nothing by default. A machine provisioned before that
# default has no 50-plebian-lid.conf, firstboot does not rerun on it, and the
# managed `pleb install` leaves logind policy to this layer, so the update
# applies it: the provisioner's own install_lid_defaults, sourced in library mode
# exactly as the audio hold-off above (same safety gate, same elevation), inside
# the update's root snapshot so a later failure restores the old object and
# removes a directory this created. logind is neither restarted nor signalled;
# the drop-in applies at the next boot.
reapply_lid_defaults() {
    local provisioner="$AUDIO_HOLDOFF_PROVISIONER" test_mode=0 rc=0 self_update
    local -a elevate=()
    if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" = 1 ]; then
        test_mode=1
        provisioner="${PLEBIAN_OS_UPDATE_TEST_PROVISION_SCRIPT:-$provisioner}"
    fi
    case "${PLEBIAN_OS_SELF_UPDATE:-1}" in
        1|yes|true|on) self_update=1 ;;
        *) self_update=0 ;;
    esac
    audio_holdoff_provisioner_is_safe "$provisioner" "$test_mode" \
        || die "installed provisioner is missing or unsafe: $provisioner"
    if ! grep -q '^install_lid_defaults() {' "$provisioner" \
        || ! grep -q '^if \[ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 \]; then' \
            "$provisioner"; then
        rc=98
    else
        [ "$(id -u)" = 0 ] || elevate=(sudo)
        log "making lid close do nothing by default (applies at next boot)"
        "${elevate[@]}" env PLEBIAN_OS_PROVISION_LIB_ONLY=1 \
            PLEBIAN_OS_PROVISION_LOG_ACTIVE=1 bash -c '
            set -uo pipefail
            . "$1" || exit 97
            declare -F install_lid_defaults >/dev/null || exit 98
            DRY_RUN=0
            install_lid_defaults
        ' reapply-lid-defaults "$provisioner" || rc=$?
    fi
    case "$rc:$self_update" in
        0:*) return 0 ;;
        98:0)
            warn "the installed provisioner ($provisioner) predates the lid default,"
            warn "  and OS-layer self-update is disabled, so closing the lid may"
            warn "  still suspend; update with OS-layer self-update enabled."
            return 0
            ;;
        98:*) die "the provisioner this update just deployed ($provisioner) does not carry the lid default" ;;
        97:*) die "the installed provisioner could not be loaded to apply the lid default: $provisioner" ;;
        *) die "the lid default did not complete (exit $rc)" ;;
    esac
}

# Mirrors refuse_amd64_only_inputs in plebian-os-provision.sh for the pins this
# update hands to `pleb install`. On any other architecture the x86_64 Vosk
# wheel and the fallback amd64 kitty bundle checksum fail late, inside the
# component update; refuse them before the stack transaction begins.
refuse_amd64_only_stack_inputs() {
    local machine
    machine="$(uname -m)"
    case "$machine" in
        x86_64|amd64) return 0 ;;
    esac
    # The required converter is embedded in this OS source, not an optional
    # session feature. Do not let feature overrides certify a partial release.
    if [[ "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]]; then
        die "0.2.2 has no source-qualified ARM64 closure: required EnCodec converter, native runtime and patched Qt/player artifacts must be selected together; installed stack unchanged"
    fi
    [ "${PLEBIAN_OS_INSTALL_WAYDROID:-0}" != 1 ] \
        || die "selected Waydroid closure is amd64-only on $machine"
    if [ "$PLEBIAN_OS_INSTALL_VOICE_MODEL" = 1 ] && [[ "$KILIX_VOICE_LIB_URL" == *_x86_64.whl ]]; then
        die "KILIX_VOICE_LIB_URL is the x86_64 Vosk wheel, but this machine is $machine; set KILIX_VOICE_LIB_URL and KILIX_VOICE_LIB_SHA256 to the wheel for $machine"
    fi
    [ "$KILIX_PREBUILT_SHA256" != bc230142b2bd27f2a4bf1b1b67575f3d397a4ea2cc83f4ac2b912c306a939693 ] \
        && [ "$KILIX_PREBUILT_SHA256" != 967a1958e7fc67b495d279c0963bcd1a0482097151817ce6506fabc822689af7 ] \
        || die "KILIX_PREBUILT_SHA256 is the amd64 kitty $KILIX_PREBUILT_VERSION bundle checksum, but this machine is $machine; set KILIX_PREBUILT_VERSION and KILIX_PREBUILT_SHA256 for the $machine bundle"
    case "${PLEBIAN_OS_MPV_URL:-} ${PLEBIAN_OS_NATIVE_DEB_URL:-}" in
        *_amd64.deb*) die "selected native/player package is amd64-only on $machine" ;;
    esac
    [ "${PLEBIAN_OS_QT_RUNTIME_SHA256:-}" != 623b5f2669fbf42679694ca5c8d3f841536a1f2bc449d66166f057650c8f4ad1 ] \
        || die "selected patched Qt bundle is amd64-only on $machine"

}

stack_env=(
    "PLEBIAN_OS_NATIVE_DEB_URL=$PLEBIAN_OS_NATIVE_DEB_URL"
    "PLEBIAN_OS_NATIVE_DEB_SHA256=$PLEBIAN_OS_NATIVE_DEB_SHA256"
    "PLEBIAN_OS_NATIVE_DEB_BYTES=$PLEBIAN_OS_NATIVE_DEB_BYTES"
    "PLEBIAN_OS_NATIVE_SOURCE_REF=$PLEBIAN_OS_NATIVE_SOURCE_REF"
    "PLEBIAN_OS_NATIVE_CONTENT_REF=$PLEBIAN_OS_NATIVE_CONTENT_REF"
    "PLEBIAN_OS_QT_RUNTIME_URL=$PLEBIAN_OS_QT_RUNTIME_URL"
    "PLEBIAN_OS_QT_RUNTIME_SHA256=$PLEBIAN_OS_QT_RUNTIME_SHA256"
    "PLEBIAN_OS_QT_RUNTIME_BYTES=$PLEBIAN_OS_QT_RUNTIME_BYTES"
    "PLEBIAN_OS_MPV_URL=$PLEBIAN_OS_MPV_URL"
    "PLEBIAN_OS_MPV_SHA256=$PLEBIAN_OS_MPV_SHA256"
    "PLEBIAN_OS_MPV_BYTES=$PLEBIAN_OS_MPV_BYTES"
    "PLEBIAN_OS_MPV_VERSION=$PLEBIAN_OS_MPV_VERSION"
    "PLEBIAN_OS_MPV_SOURCE_REF=$PLEBIAN_OS_MPV_SOURCE_REF"
    "PLEBIAN_OS_MPV_LAUNCHER_REF=$PLEBIAN_OS_MPV_LAUNCHER_REF"
    "GPU_TERMINAL_SOURCE_HOME=$GPU_TERMINAL_SOURCE_HOME"
    "GPU_TERMINAL_HOME=$GPU_TERMINAL_HOME"
    "GPU_TERMINAL_SETTINGS_FILE=$GPU_TERMINAL_SETTINGS_FILE"
    "PLEBIAN_OS_MANAGED_INSTALL=1"
    "PLEBIAN_OS_DIR=$PLEBIAN_OS_DIR"
    "PLEBIAN_OS_STORAGE_HOME=$PLEBIAN_OS_STORAGE_HOME"
    "PLEBIAN_OS_SESSION_HOME=$PLEBIAN_OS_SESSION_HOME"
    "PLEBIAN_OS_VERSION=$PLEBIAN_OS_VERSION"
    "PLEBIAN_OS_RELEASE=$PLEBIAN_OS_RELEASE"
    "PLEBIAN_OS_RELEASE_MODE=$PLEBIAN_OS_RELEASE_MODE"
    # Plebs and Kilix refuse system apt only on an installed Plebian OS. Pin the
    # marker so a caller cannot point it at another file and fall back to system apt.
    "PLEBIAN_OS_MACHINE_MARKER=/etc/plebian-os/build-info.env"
    "PLEBIAN_OS_APT_SNAPSHOT=$PLEBIAN_OS_APT_SNAPSHOT"
    "PLEBIAN_OS_INSTALL_UV=$PLEBIAN_OS_INSTALL_UV"
    "PLEBIAN_OS_UV_VERSION=$PLEBIAN_OS_UV_VERSION"
    "PLEBIAN_OS_UV_INSTALLER_SHA256=$PLEBIAN_OS_UV_INSTALLER_SHA256"
    "PLEBIAN_OS_UV_INSTALLER_MAX_BYTES=$PLEBIAN_OS_UV_INSTALLER_MAX_BYTES"
    "PLEB_DIR=$PLEB_DIR"
    "PLEB_STORAGE_HOME=$PLEB_STORAGE_HOME"
    "PLEB_CONFIG_HOME=$PLEB_CONFIG_HOME"
    "PLEB_STATE_HOME=$PLEB_STATE_HOME"
    "PLEB_CACHE_HOME=$PLEB_CACHE_HOME"
    "PLEB_SESSION_HOME=$PLEB_SESSION_HOME"
    "PLEB_DATA_HOME=$PLEB_DATA_HOME"
    "PLEB_UPDATE_LOCK_FD=9"
    # These children apply components within this live outer transaction; they
    # must not recover its release-hop marker or move the OS-owned Pleb tree.
    "PLEB_RELEASE_HOP_APPLY=1"
    "PLEB_SELF_UPDATE=0"
    "KILIX_DIR=$KILIX_DIR"
    "KILIX_STORAGE_HOME=$KILIX_STORAGE_HOME"
    "KILIX_CONFIG_HOME=$KILIX_CONFIG_HOME"
    "KILIX_STATE_DIRECTORY=$KILIX_STATE_DIRECTORY"
    "KILIX_TRANSACTION_LOCK_FD=${KILIX_TRANSACTION_LOCK_FD:-}"
    "KILIX_TRANSACTION_LOCK_PATH=${KILIX_TRANSACTION_LOCK_PATH:-}"
    "KILIX_CACHE_HOME=$KILIX_CACHE_HOME"
    "KILIX_SESSION_HOME=$KILIX_SESSION_HOME"
    "KILIX_BUILD_DIRECTORY=$KILIX_BUILD_DIRECTORY"
    "KILIX_DATA_HOME=$KILIX_DATA_HOME"
    "KILIX_DESKTOP_DIR=$KILIX_DESKTOP_DIR"
    "KILIX_PREBUILT_HOME=$KILIX_PREBUILT_HOME"
    "KILIX_REPO=$KILIX_REPO"
    "KILIX_BRANCH=$KILIX_BRANCH"
    "KILIX_REF=$KILIX_REF"
    "KILIX_PREBUILT_VERSION=$KILIX_PREBUILT_VERSION"
    "KILIX_PREBUILT_SHA256=$KILIX_PREBUILT_SHA256"
    "KILIX_VOICE_REF=$KILIX_VOICE_REF"
    "KILIX_VOICE_LIB_VERSION=$KILIX_VOICE_LIB_VERSION"
    "KILIX_VOICE_LIB_URL=$KILIX_VOICE_LIB_URL"
    "KILIX_VOICE_LIB_SHA256=$KILIX_VOICE_LIB_SHA256"
    "KILIX_VOICE_MODEL_URL=$KILIX_VOICE_MODEL_URL"
    "KILIX_VOICE_MODEL_SHA256=$KILIX_VOICE_MODEL_SHA256"
    # OD-BB: PLEBIAN_OS_INSTALL_VOICE_MODEL advertises a first-use pull; it is
    # not an instruction to download weights. An update must not acquire a
    # model the user was never shown a licence for, so the handoff is 0 — the
    # same read-aloud-only leg firstboot takes. A model the user already
    # accepted and installed is untouched: `kilix voice install
    # --without-dictation` leaves an existing dictation closure in place.
    "PLEB_INSTALL_VOICE_MODEL=0"
    "PLEBIAN_OS_BUILD_KILIX_FORK=$PLEBIAN_OS_BUILD_KILIX_FORK"
    "PLEBIAN_OS_KILIX_GO_MIN_VERSION=$PLEBIAN_OS_KILIX_GO_MIN_VERSION"
    "PLEBIAN_OS_KILIX_GO_VERSION=$PLEBIAN_OS_KILIX_GO_VERSION"
    "PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION=$PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION"
    "PLEBIAN_OS_KILIX_GO_SHA256_AMD64=$PLEBIAN_OS_KILIX_GO_SHA256_AMD64"
    "PLEBIAN_OS_KILIX_GO_SHA256_ARM64=$PLEBIAN_OS_KILIX_GO_SHA256_ARM64"
    "PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE=$PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE"
    "PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES=$PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES"
    "PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256=$PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256"
    "PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE=$PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE"
    "PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES=$PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES"
    "PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256=$PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256"
    "PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT=$PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT"
    "PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL=$PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL"
    "KILIX_DESKTOP_PROVIDER=$KILIX_DESKTOP_PROVIDER"
    "KILIX_DESKTOP_COMMAND=$KILIX_DESKTOP_COMMAND"
    "KILIX_DESKTOP_NAME=$KILIX_DESKTOP_NAME"
    "KILIX_DESKTOP_FLAVOR=$KILIX_DESKTOP_FLAVOR"
    "KILIX_CAP_AUTO_INSTALL=$KILIX_CAP_AUTO_INSTALL"
    "KILIX_CAP_DIR=$KILIX_CAP_DIR"
    "KILIX_CAP_REPO=$KILIX_CAP_REPO"
    "KILIX_CAP_REF=$KILIX_CAP_REF"
    "KILIX_CAP_TRUST_EXISTING_CHECKOUT=$KILIX_CAP_TRUST_EXISTING_CHECKOUT"
    "KILIX_CAP_ALLOW_MUTABLE_REF=$KILIX_CAP_ALLOW_MUTABLE_REF"
    "KILIX_TUI_UTILS_AUTO_INSTALL=$KILIX_TUI_UTILS_AUTO_INSTALL"
    "KILIX_TUI_UTILS_DIR=$KILIX_TUI_UTILS_DIR"
    "KILIX_TUI_UTILS_REPO=$KILIX_TUI_UTILS_REPO"
    "KILIX_TUI_UTILS_REF=$KILIX_TUI_UTILS_REF"
    "KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT=$KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT"
    "KILIX_TUI_UTILS_ALLOW_MUTABLE_REF=$KILIX_TUI_UTILS_ALLOW_MUTABLE_REF"
    "KILIX_LAND_DESKTOP_AUTO_INSTALL=$KILIX_LAND_DESKTOP_AUTO_INSTALL"
    "KILIX_LAND_DESKTOP_DIR=$KILIX_LAND_DESKTOP_DIR"
    "KILIX_LAND_DESKTOP_REPO=$KILIX_LAND_DESKTOP_REPO"
    "KILIX_LAND_DESKTOP_REF=$KILIX_LAND_DESKTOP_REF"
    "KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT=$KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT"
    "KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF=$KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF"
    "KILIX_LAND_DESKTOP_ASSETS=$KILIX_LAND_DESKTOP_ASSETS"
    "KILIX_LAND_DESKTOP_CONFIG_HOME=$KILIX_LAND_DESKTOP_CONFIG_HOME"
    "KILIX_LAND_DESKTOP_EXTERNAL_APPS=$KILIX_LAND_DESKTOP_EXTERNAL_APPS"
    "KILIX_LAND_DESKTOP_AUDIO=$KILIX_LAND_DESKTOP_AUDIO"
    "PLEB_DESKTOP=$PLEB_DESKTOP"
    "PLEB_WM=$PLEB_WM"
    "KILIX_RUN_ALIASES=$KILIX_RUN_ALIASES"
    "KILIX95_AUTO_INSTALL=$KILIX95_AUTO_INSTALL"
    "KILIX95_STORAGE_HOME=$KILIX95_STORAGE_HOME"
    "KILIX95_CONFIG_HOME=$KILIX95_CONFIG_HOME"
    "KILIX95_STATE_HOME=$KILIX95_STATE_HOME"
    "KILIX95_CACHE_HOME=$KILIX95_CACHE_HOME"
    "KILIX95_SESSION_HOME=$KILIX95_SESSION_HOME"
    "KILIX95_DATA_HOME=$KILIX95_DATA_HOME"
    "KILIX95_DIR=$KILIX95_DIR"
    "KILIX95_REPO=$KILIX95_REPO"
    "KILIX95_BRANCH=$KILIX95_BRANCH"
    "KILIX95_REF=$KILIX95_REF"
    "KILIX_SYSTEM_MONITOR_REPO=$KILIX_SYSTEM_MONITOR_REPO"
    "KILIX_SYSTEM_MONITOR_BRANCH=$KILIX_SYSTEM_MONITOR_BRANCH"
    "KILIX_SYSTEM_MONITOR_REF=$KILIX_SYSTEM_MONITOR_REF"
    "KILIX_DESKTOP_SDK_REPO=$KILIX_DESKTOP_SDK_REPO"
    "KILIX_DESKTOP_SDK_BRANCH=$KILIX_DESKTOP_SDK_BRANCH"
    "KILIX_DESKTOP_SDK_REF=$KILIX_DESKTOP_SDK_REF"
    "KILIX_ICEWM_REPO=$KILIX_ICEWM_REPO"
    "KILIX_ICEWM_BRANCH=$KILIX_ICEWM_BRANCH"
    "KILIX_ICEWM_REF=$KILIX_ICEWM_REF"
    "KILIX_MEDIA_SDK_REPO=$KILIX_MEDIA_SDK_REPO"
    "KILIX_MEDIA_SDK_BRANCH=$KILIX_MEDIA_SDK_BRANCH"
    "KILIX_MEDIA_SDK_REF=$KILIX_MEDIA_SDK_REF"
    "KILIX_WAYDROID_REPO=$KILIX_WAYDROID_REPO"
    "KILIX_WAYDROID_BRANCH=$KILIX_WAYDROID_BRANCH"
    "KILIX_WAYDROID_REF=$KILIX_WAYDROID_REF"
    "KILIX_SECRETS_REPO=$KILIX_SECRETS_REPO"
    "KILIX_SECRETS_BRANCH=$KILIX_SECRETS_BRANCH"
    "KILIX_SECRETS_REF=$KILIX_SECRETS_REF"
    "NEURONTE_REPO=$NEURONTE_REPO"
    "NEURONTE_REF=$NEURONTE_REF"
)

# Release apt index provenance has two phases, and the provisioner and updater
# must agree on both (a test holds their copies byte-identical). The run that
# records a release install resolves every index from the exact install
# snapshot; afterwards the machine tracks live Debian, and every index must still
# come from the official Debian archive for its codename. The codename's
# backports suite counts only from deb.debian.org/debian. Returns 2 for an empty
# index list and 1, naming the index, for any other violation.
validate_release_apt_provenance() {
    local file="$1" phase="$2" snapshot="$3" codename="$4" line site release suite_ok
    [ -s "$file" ] || return 2
    while IFS= read -r line || [ -n "$line" ]; do
        read -r site release _ <<<"$line"
        [ -n "$site" ] || continue
        case "$phase" in
            install)
                if [ -z "$snapshot" ] \
                    || { [ "$site" != "https://snapshot.debian.org/archive/debian/$snapshot" ] \
                        && [ "$site" != "https://snapshot.debian.org/archive/debian-security/$snapshot" ]; }; then
                    printf 'apt index outside the install snapshot: %s\n' "$line" >&2
                    return 1
                fi
                ;;
            lifetime)
                # $codename-backports is part of the official archive only when
                # it comes from deb.debian.org/debian. The same suite on the
                # security or snapshot archive is not.
                suite_ok=0
                case "$release" in
                    "$codename"|"$codename-updates"|"$codename-security") suite_ok=1 ;;
                    "$codename-backports") suite_ok=2 ;;
                esac
                if [ "$suite_ok" = 0 ] \
                    || ! [[ "$site" =~ ^https?://(deb\.debian\.org/debian|deb\.debian\.org/debian-security|security\.debian\.org/debian-security|snapshot\.debian\.org/archive/debian(-security)?/[0-9]{8}(T[0-9]{6}Z)?)/?$ ]] \
                    || { [ "$suite_ok" = 2 ] && ! [[ "$site" =~ ^https?://deb\.debian\.org/debian/?$ ]]; }; then
                    printf 'apt index outside the Debian archive for %s: %s\n' "$codename" "$line" >&2
                    return 1
                fi
                ;;
            *) return 1 ;;
        esac
    done <"$file"
    return 0
}

# Release apt operations use a private configuration. A source file is copied
# into it only when every index that file contributes passes
# validate_release_apt_provenance for this phase. Indexes come from
# `apt-get update --print-uris` on that file alone, against an empty list
# cache, so a target counts whether or not this machine has already downloaded
# it and nothing is fetched while classifying. Any other file, including a
# signed third-party repository, stays where the operator put it and is not
# consulted. A private package-list cache keeps a higher version from that
# repository from becoming a candidate, and the real dpkg status is what apt
# reads, so a package already installed from the operator source is not removed
# or downgraded. $1 is an absolute directory this function fills. $2 is install
# or lifetime. $3 is the install snapshot id, empty outside that phase. $4 is
# the codename. $5 is the operator apt directory, the one that contains
# sources.list. On success, $1/indexes lists the release indexes. On failure,
# $1/failure names the provenance refusal and the function returns 1.

# Copy the one Plebian Qt pin into a private apt configuration.
# $1 is the operator apt directory. $2 is the private configuration
# directory; its preferences.d must already exist. A regular non-symlink
# file owned by uid 0 and not group- or world-writable is copied, then
# mode 0644. Anything else is left alone, including an absent file. A
# qualifying file that cannot be copied is a failure. Operator pins and
# the Qt verify hook are not copied.
copy_release_qt_pin() {
    local apt_dir="$1" dest="$2"
    local qt_pin="" qt_owner="" qt_mode=""
    qt_pin="$apt_dir/preferences.d/plebian-os-qt-runtime"
    if [ -f "$qt_pin" ] && [ ! -L "$qt_pin" ]; then
        qt_owner="$(stat -c '%u' -- "$qt_pin" 2>/dev/null || true)"
        qt_mode="$(stat -c '%a' -- "$qt_pin" 2>/dev/null || true)"
        case "$qt_mode" in
            ''|*[!0-9]*) qt_mode="" ;;
        esac
        if [ "$qt_owner" = 0 ] && [ -n "$qt_mode" ] \
                && [ $(( 8#$qt_mode & 022 )) -eq 0 ]; then
            cp -- "$qt_pin" "$dest/preferences.d/plebian-os-qt-runtime" || return 1
            chmod 0644 -- "$dest/preferences.d/plebian-os-qt-runtime" || return 1
        fi
    fi
}
prepare_release_apt_config() {
    local dest="$1" phase="$2" snapshot="$3" codename="$4" apt_dir="$5"
    local work="" reason_file="" file="" base="" rel="" staged=""
    local list_arg="" parts_arg="" uris="" line="" uri="" site="" release=""
    local apt_rc=0 vrc=0 rc=0 parsed=0 bad_line=0 saw_failure=0
    local main_ok=0 snapshot_only=0 trust_disabled=0
    local proxy_line="" proxy_key="" proxy_value="" proxy_host="" proxy_ok=0
    local proxy_userinfo=0 proxy_mode=0644
    case "$dest" in
        /*) ;;
        *) return 1 ;;
    esac
    case "$apt_dir" in
        /*) ;;
        *) printf '%s\n' "apt source directory must be absolute" >"$dest/failure"
           return 1 ;;
    esac
    case "$phase" in
        install|lifetime) ;;
        *) printf '%s\n' "unknown apt provenance phase" >"$dest/failure"
           return 1 ;;
    esac
    [ -d "$dest" ] && [ ! -L "$dest" ] || return 1
    case "$dest/" in
        "$apt_dir"/*)
            printf '%s\n' "release apt configuration must stay outside the operator apt directory" >"$dest/failure"
            return 1 ;;
    esac
    work="$(mktemp -d)" || {
        printf '%s\n' "could not stage the release apt configuration" >"$dest/failure"
        return 1
    }
    case "$work" in
        /*) ;;
        *) work="$PWD/$work" ;;
    esac
    reason_file="$dest/failure"
    mkdir -p -- "$dest/sources.list.d" "$dest/lists/partial" "$dest/archives/partial" \
        "$dest/cache" "$dest/preferences.d" "$dest/apt.conf.d" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    : >"$dest/sources.list"
    : >"$dest/preferences"
    : >"$dest/extended_states"
    : >"$dest/indexes"
    # Apt's default Dir::Etc::main is /etc/apt/apt.conf even when APT_CONFIG
    # names this file, and a command-line -o Dir::Etc::parts is applied after
    # apt.conf.d has already been read. Set both in this file: main is
    # /dev/null, and Parts is an empty directory, so the operator apt.conf and
    # apt.conf.d snippets, including APT::Sources::With, are not part of this
    # configuration. Validated proxy values are appended afterwards.
    printf '%s\n' \
        'Dir::Etc::main "/dev/null";' \
        "Dir::Etc::Parts \"$dest/apt.conf.d\";" \
        'APT::Get::AllowUnauthenticated "false";' \
        'Acquire::AllowInsecureRepositories "false";' \
        'Acquire::AllowWeakRepositories "false";' \
        'Acquire::AllowDowngradeToInsecureRepositories "false";' \
        'Acquire::Check-Valid-Until "true";' \
        >"$dest/apt.conf" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    # apt-config dump only parses the operator configuration. Copy string
    # values of Acquire::{http,https,ftp}::Proxy and a per-host form whose
    # host matches [A-Za-z0-9.-]+. The value must be DIRECT or an http://,
    # https://, or socks5h:// URL, with an optional userinfo
    # [A-Za-z0-9._~%!$&()*+,=:-]+@ before the host. Quotes, semicolons,
    # braces, backslashes, and whitespace are dropped. The warning names the
    # key and never prints the value. Any other key, including a proxy
    # auto-detect program, is left out. A copied proxy cannot forge a
    # package: the signed Release check still applies.
    while IFS= read -r proxy_line || [ -n "$proxy_line" ]; do
        [ -n "$proxy_line" ] || continue
        case "$proxy_line" in
            *$'\t'*) ;;
            *) continue ;;
        esac
        proxy_key="${proxy_line%%$'\t'*}"
        proxy_value="${proxy_line#*$'\t'}"
        case "$proxy_key" in
            Acquire::http::Proxy|Acquire::https::Proxy|Acquire::ftp::Proxy)
                ;;
            Acquire::http::Proxy::*|Acquire::https::Proxy::*|Acquire::ftp::Proxy::*)
                proxy_host="${proxy_key#*::Proxy::}"
                case "$proxy_host" in
                    ''|*::*|*[!A-Za-z0-9.-]*)
                        printf 'release apt: dropping proxy setting %s\n' "$proxy_key" >&2
                        continue
                        ;;
                esac
                ;;
            *)
                continue
                ;;
        esac
        proxy_ok=0
        case "$proxy_value" in
            *"'"*|*'\"'*|*'"'*|*';'*|*'{'*|*'}'*|*[[:space:]]*|*\\*)
                ;;
            DIRECT)
                proxy_ok=1
                ;;
            *)
                if [[ "$proxy_value" =~ ^(http|https|socks5h)://([A-Za-z0-9._~%!$&()*+,=:-]+@)?[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~:/?#@!$&()*+,=%-]*)?$ ]]; then
                    proxy_ok=1
                    # Group 2 is the optional userinfo, including its @. A
                    # later @ in the path is not a credential.
                    if [ -n "${BASH_REMATCH[2]:-}" ]; then
                        proxy_userinfo=1
                    fi
                fi
                ;;
        esac
        if [ "$proxy_ok" -ne 1 ]; then
            printf 'release apt: dropping proxy setting %s\n' "$proxy_key" >&2
            continue
        fi
        printf '%s "%s";\n' "$proxy_key" "$proxy_value" >>"$dest/apt.conf" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
    done < <(LC_ALL=C env -u APT_CONFIG apt-config dump --no-empty --format '%f%N%v%n' 2>/dev/null || true)
    # The Plebian Qt pin is part of the release closure. Copy that one
    # root-owned file when it is a regular file and not group- or
    # world-writable. Operator pins stay where they are. The updater
    # copies the pin again after a Qt hop, before install-deps.
    if ! copy_release_qt_pin "$apt_dir" "$dest"; then
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    fi
    : >"$work/files"
    : >"$work/accepted.idx"
    : >"$work/all.idx"
    if [ -f "$apt_dir/sources.list" ] && [ ! -L "$apt_dir/sources.list" ]; then
        printf '%s\n' "$apt_dir/sources.list" >>"$work/files"
    fi
    if [ -d "$apt_dir/sources.list.d" ] && [ ! -L "$apt_dir/sources.list.d" ]; then
        for file in "$apt_dir/sources.list.d"/*; do
            if [ ! -f "$file" ] || [ -L "$file" ]; then
                continue
            fi
            base="${file##*/}"
            case "$base" in
                .*|*~|*.disabled|*.dpkg-old|*.dpkg-new|*.dpkg-dist|*.dpkg-bak) continue ;;
                *.list|*.sources) ;;
                *) continue ;;
            esac
            printf '%s\n' "$file" >>"$work/files"
        done
    fi
    LC_ALL=C sort -o "$work/files.sorted" "$work/files" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    while IFS= read -r file || [ -n "$file" ]; do
        [ -n "$file" ] || continue
        case "$file" in
            "$apt_dir/sources.list"|"$apt_dir"/sources.list.d/*) ;;
            *)
                rm -rf -- "$work"
                printf '%s\n' "refusing an apt source path outside the operator apt directory" >"$reason_file"
                return 1 ;;
        esac
        rel="${file#"$apt_dir"/}"
        case "$rel" in
            *'..'*|*$'\n'*)
                rm -rf -- "$work"
                printf '%s\n' "refusing an apt source path outside the operator apt directory" >"$reason_file"
                return 1 ;;
        esac
        rm -rf -- "$work/one"
        mkdir -p -- "$work/one/parts" "$work/one/lists/partial" "$work/one/cache" \
            "$work/one/apt.conf.d" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        printf '%s\n' \
            'Dir::Etc::main "/dev/null";' \
            "Dir::Etc::Parts \"$work/one/apt.conf.d\";" \
            >"$work/one/apt.conf" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        : >"$work/one/empty.list" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        if [ "$file" = "$apt_dir/sources.list" ]; then
            staged="$work/one/sources.list"
            if ! cp -a -- "$file" "$staged"; then
                rm -rf -- "$work"
                printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
                return 1
            fi
            list_arg="$staged"
            parts_arg="$work/one/parts"
        else
            base="${file##*/}"
            staged="$work/one/parts/$base"
            if ! cp -a -- "$file" "$staged"; then
                rm -rf -- "$work"
                printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
                return 1
            fi
            list_arg="$work/one/empty.list"
            parts_arg="$work/one/parts"
        fi
        # mktemp is mode 0700. Classification runs apt-get, and a root
        # caller fetches as the unprivileged _apt user, which cannot
        # traverse 0700. These files are Debian source lines only.
        chmod 0755 -- "$work" "$work/one" "$work/one/parts" "$work/one/lists" \
            "$work/one/lists/partial" "$work/one/cache" "$work/one/apt.conf.d" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        chmod 0644 -- "$staged" "$work/one/apt.conf" "$work/one/empty.list" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        apt_rc=0
        uris="$(env -u APT_CONFIG APT_CONFIG="$work/one/apt.conf" \
            apt-get update --print-uris \
            -o "Dir::Etc::SourceList=$list_arg" \
            -o "Dir::Etc::SourceParts=$parts_arg" \
            -o "Dir::State::lists=$work/one/lists" \
            -o "Dir::Cache=$work/one/cache" \
            -o "Dir::Cache::archives=$work/one/cache" \
            2>"$work/one/err")" || apt_rc=$?
        if [ "$apt_rc" != 0 ]; then
            saw_failure=1
            log "operator apt source $file is left unchanged and is not used to install release packages"
            continue
        fi
        printf '%s\n' "$uris" >"$work/one/uris" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        : >"$work/one/idx"
        parsed=0
        bad_line=0
        while IFS= read -r line || [ -n "$line" ]; do
            [ -n "$line" ] || continue
            case "$line" in
                \'*) ;;
                *://*) bad_line=1; continue ;;
                *) continue ;;
            esac
            uri="${line#\'}"
            uri="${uri%%\'*}"
            case "$uri" in
                *[[:space:]]*|*$'\n'*|'') bad_line=1; continue ;;
            esac
            case "$uri" in
                *'/dists/'*)
                    site="${uri%%/dists/*}"
                    release="${uri#*/dists/}"
                    release="${release%%/*}"
                    case "$site" in
                        *[[:space:]]*|*$'\n'*|'') bad_line=1; continue ;;
                    esac
                    case "$release" in
                        *[[:space:]]*|*$'\n'*|'') bad_line=1; continue ;;
                    esac
                    printf '%s %s main amd64\n' "$site" "$release" >>"$work/one/idx"
                    parsed=1
                    ;;
                *)
                    site="${uri%/*}"
                    case "$site" in
                        *[[:space:]]*|*$'\n'*|'') bad_line=1; continue ;;
                    esac
                    printf '%s flat main amd64\n' "$site" >>"$work/one/idx"
                    parsed=1
                    ;;
            esac
        done <"$work/one/uris"
        if [ "$bad_line" = 1 ] || [ "$parsed" = 0 ]; then
            if [ "$bad_line" = 1 ]; then
                saw_failure=1
                log "operator apt source $file is left unchanged and is not used to install release packages"
            fi
            continue
        fi
        LC_ALL=C sort -u -o "$work/one/sorted" "$work/one/idx" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        cat -- "$work/one/sorted" >>"$work/all.idx" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
        vrc=0
        validate_release_apt_provenance "$work/one/sorted" "$phase" "$snapshot" "$codename" >/dev/null 2>&1 || vrc=$?
        if [ "$vrc" != 0 ]; then
            log "operator apt source $file is left unchanged and is not used to install release packages"
            continue
        fi
        # trusted=yes, allow-insecure, allow-weak, and allow-downgrade-to-insecure
        # turn signature checks off. check-valid-until=no and check-date=no turn
        # replay protection off. The install snapshot's own source is the one
        # exception: its Release files are already expired, so the provisioner
        # sets Check-Valid-Until: no on snapshot.debian.org and nowhere else.
        trust_disabled=0
        if grep -Eiq -e '(^|[^[:alnum:]_-])trusted[[:space:]]*[:=][[:space:]]*(yes|true|on|with|enable|1)([^[:alnum:]_-]|$)' \
                -e '(^|[^[:alnum:]_-])allow-insecure[[:space:]]*[:=][[:space:]]*(yes|true|on|with|enable|1)([^[:alnum:]_-]|$)' \
                -e '(^|[^[:alnum:]_-])allow-weak[[:space:]]*[:=][[:space:]]*(yes|true|on|with|enable|1)([^[:alnum:]_-]|$)' \
                -e '(^|[^[:alnum:]_-])allow-downgrade-to-insecure[[:space:]]*[:=][[:space:]]*(yes|true|on|with|enable|1)([^[:alnum:]_-]|$)' \
                -- "$staged"; then
            trust_disabled=1
        elif grep -Eiq -e '(^|[^[:alnum:]_-])check-valid-until[[:space:]]*[:=][[:space:]]*(no|false|off|without|disable|0)([^[:alnum:]_-]|$)' \
                -e '(^|[^[:alnum:]_-])check-date[[:space:]]*[:=][[:space:]]*(no|false|off|without|disable|0)([^[:alnum:]_-]|$)' \
                -- "$staged"; then
            snapshot_only=1
            while IFS= read -r line || [ -n "$line" ]; do
                [ -n "$line" ] || continue
                read -r site release _ <<<"$line"
                case "$site" in
                    http://snapshot.debian.org/*|https://snapshot.debian.org/*) ;;
                    *) snapshot_only=0 ;;
                esac
            done <"$work/one/sorted"
            [ "$snapshot_only" = 1 ] || trust_disabled=1
        fi
        if [ "$trust_disabled" = 1 ]; then
            log "operator apt source $file is left unchanged and is not used to install release packages"
            continue
        fi
        if [ "$file" = "$apt_dir/sources.list" ]; then
            if ! cp -a -- "$staged" "$dest/sources.list"; then
                rm -rf -- "$work"
                printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
                return 1
            fi
        else
            if [ -e "$dest/sources.list.d/$base" ]; then
                rm -rf -- "$work"
                printf '%s\n' "refusing an apt source path outside the operator apt directory" >"$reason_file"
                return 1
            fi
            if ! cp -a -- "$staged" "$dest/sources.list.d/$base"; then
                rm -rf -- "$work"
                printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
                return 1
            fi
        fi
        cat -- "$work/one/sorted" >>"$work/accepted.idx" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
    done <"$work/files.sorted"
    LC_ALL=C sort -u -o "$dest/indexes" "$work/accepted.idx" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    LC_ALL=C sort -u -o "$work/all.sorted" "$work/all.idx" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    rc=0
    if [ ! -s "$dest/indexes" ]; then
        rc=2
    elif ! validate_release_apt_provenance "$dest/indexes" "$phase" "$snapshot" "$codename" >/dev/null 2>&1; then
        rc=1
    fi
    if [ "$rc" != 0 ]; then
        if [ -s "$work/all.sorted" ]; then
            validate_release_apt_provenance "$work/all.sorted" "$phase" "$snapshot" "$codename" >/dev/null || rc=$?
        elif [ "$saw_failure" = 1 ]; then
            printf '%s\n' "could not list the configured apt indexes" >"$reason_file"
            rm -rf -- "$work"
            return 1
        else
            rc=2
        fi
        if [ "$rc" = 0 ]; then
            rc=2
        fi
        if [ "$rc" = 2 ]; then
            printf '%s\n' "release apt index provenance is empty" >"$reason_file"
        elif [ "$phase" = install ]; then
            printf '%s\n' "release install closure resolved from an index other than snapshot $snapshot" >"$reason_file"
        else
            printf '%s\n' "release apt provenance contains an index outside the Debian archive" >"$reason_file"
        fi
        rm -rf -- "$work"
        return 1
    fi
    # Security alone must not pass. The accepted set has to include the
    # codename's main suite, from the Debian archive in the lifetime phase and
    # from the install snapshot in the install phase. A mixed file that was
    # excluded can otherwise leave only trixie-security behind.
    main_ok=0
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        read -r site release _ <<<"$line"
        [ "$release" = "$codename" ] || continue
        case "$phase" in
            install)
                [ "$site" = "https://snapshot.debian.org/archive/debian/$snapshot" ] && main_ok=1
                ;;
            lifetime)
                case "$site" in
                    http://deb.debian.org/debian|https://deb.debian.org/debian|http://deb.debian.org/debian/|https://deb.debian.org/debian/)
                        main_ok=1 ;;
                    http://snapshot.debian.org/archive/debian/*|https://snapshot.debian.org/archive/debian/*)
                        main_ok=1 ;;
                esac
                ;;
        esac
    done <"$dest/indexes"
    if [ "$main_ok" != 1 ]; then
        printf 'release apt provenance is missing the %s main archive\n' "$codename" >"$reason_file"
        rm -rf -- "$work"
        return 1
    fi
    # The finished directory is handed to root apt. _apt must be able to
    # traverse it. apt.conf is mode 0600 when a copied proxy contains
    # userinfo, because that value is a credential. The other files stay
    # mode 0644.
    if [ "$proxy_userinfo" = 1 ]; then
        proxy_mode=0600
    fi
    chmod 0755 -- "$dest" "$dest/sources.list.d" "$dest/lists" "$dest/lists/partial" \
        "$dest/archives" "$dest/archives/partial" "$dest/cache" "$dest/preferences.d" \
        "$dest/apt.conf.d" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    chmod 0644 -- "$dest/sources.list" "$dest/preferences" "$dest/extended_states" \
        "$dest/indexes" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    chmod "$proxy_mode" -- "$dest/apt.conf" || {
        rm -rf -- "$work"
        printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
        return 1
    }
    for file in "$dest/sources.list.d"/*; do
        if [ ! -f "$file" ] || [ -L "$file" ]; then
            continue
        fi
        chmod 0644 -- "$file" || {
            rm -rf -- "$work"
            printf '%s\n' "could not stage the release apt configuration" >"$reason_file"
            return 1
        }
    done
    rm -rf -- "$work"
    return 0
}

# apt-get for a configuration prepare_release_apt_config built. The operator's
# sources, pins, and list cache are not on this command line.
release_apt_get() {
    local config="$1"
    shift
    env -u APT_CONFIG APT_CONFIG="$config/apt.conf" \
    apt-get \
        -o DPkg::Lock::Timeout=600 \
        -o "Dir::Etc::SourceList=$config/sources.list" \
        -o "Dir::Etc::SourceParts=$config/sources.list.d" \
        -o "Dir::State::lists=$config/lists" \
        -o "Dir::State::status=${PLEBIAN_OS_DPKG_STATUS:-/var/lib/dpkg/status}" \
        -o "Dir::State::extended_states=${PLEBIAN_OS_APT_EXTENDED_STATES:-/var/lib/apt/extended_states}" \
        -o "Dir::Cache=$config/cache" \
        -o "Dir::Cache::archives=$config/archives" \
        -o "Dir::Cache::pkgcache=$config/cache/pkgcache.bin" \
        -o "Dir::Cache::srcpkgcache=$config/cache/srcpkgcache.bin" \
        -o "Dir::Etc::Preferences=$config/preferences" \
        -o "Dir::Etc::PreferencesParts=$config/preferences.d" \
        "$@"
}

# A machine being updated already has a recorded install closure, so its apt
# indexes are held to the lifetime phase: the official Debian archive only.
require_lifetime_release_apt_provenance() {
    local rc=0 refused
    refused="$(validate_release_apt_provenance "$1" lifetime "${PLEBIAN_OS_APT_SNAPSHOT:-}" \
        "$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-trixie}")" \
        2>&1 >/dev/null)" || rc=$?
    [ "$rc" != 2 ] || die "release apt index provenance is empty"
    if [ "$rc" != 0 ]; then
        [ -z "$refused" ] || printf '%s\n' "$refused" >&2
        # Operator sources are left in place. There is no rename step: a file
        # that is outside the archive is simply not copied into the release
        # configuration, and a release set that itself fails the gate refuses.
        die "release apt provenance contains an index outside the Debian archive"
    fi
}

# The lifetime gate above runs again when the final provenance is written, at
# the very end of the update. Check the release apt configuration before the
# release hop and the stack transaction too. An operator source that is not
# copied into that configuration does not block the update; a release set that
# is empty or itself outside the Debian archive still refuses up front.
# (Only the update lock and private storage directories exist by then.)
# Prepare the private configuration once and keep it until the update exits.
# Later installs, rollbacks, and the final provenance record all use this
# directory. Re-reading the operator tree at the end would be a different
# configuration from the one that installed the packages.
ensure_release_apt_config() {
    local reason=""
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] || return 0
    if [ -n "${RELEASE_APT_CONFIG:-}" ] && [ -d "$RELEASE_APT_CONFIG" ] \
            && [ ! -L "$RELEASE_APT_CONFIG" ] \
            && [ -f "$RELEASE_APT_CONFIG/apt.conf" ] \
            && [ -f "$RELEASE_APT_CONFIG/indexes" ]; then
        export PLEBIAN_OS_RELEASE_APT_CONFIG="$RELEASE_APT_CONFIG"
        return 0
    fi
    RELEASE_APT_CONFIG="$(mktemp -d)" || return 1
    export PLEBIAN_OS_RELEASE_APT_CONFIG="$RELEASE_APT_CONFIG"
    if ! prepare_release_apt_config "$RELEASE_APT_CONFIG" lifetime "${PLEBIAN_OS_APT_SNAPSHOT:-}" \
            "$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-trixie}")" \
            "${PLEBIAN_OS_APT_SOURCES_ROOT:-/etc/apt}"; then
        reason="$(cat -- "$RELEASE_APT_CONFIG/failure" 2>/dev/null || true)"
        discard_release_apt_config
        printf '%s\n' "${reason:-could not prepare the release apt configuration}" >&2
        return 1
    fi
}

preflight_release_apt_provenance() {
    local rc=0
    [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] || return 0
    ensure_release_apt_config || die "could not prepare the release apt configuration"
    ( require_lifetime_release_apt_provenance "$RELEASE_APT_CONFIG/indexes" ) || rc=$?
    if [ "$rc" != 0 ]; then
        discard_release_apt_config
        exit "$rc"
    fi
}

# Fill the private list cache before the stack transaction. A failure here
# refuses the update before anything is installed. Qt, mpv, and install-deps
# then resolve dependencies from these lists, not from the operator cache.
warm_release_apt_indexes() {
    [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] || return 0
    ensure_release_apt_config || die "could not prepare the release apt configuration"
    # apt-get update exits 0 when a fetch fails. --error-on=any makes that
    # failure visible. The message names no proxy value.
    release_apt_get "$RELEASE_APT_CONFIG" update --error-on=any \
        || die "could not reach the Debian archive; check the network connection and the apt proxy"
}

# Build the same final source/tool manifest as the provisioner, but only after
# every checkout, build, dependency, install, and session migration has
# succeeded. The files remain user-owned private staging inputs until a bounded
# root transaction verifies their hashes and atomically replaces the installed
# provenance set. The outer root snapshot restores the old set after any later
# failure.
stage_final_provenance() {
    local stage="$1"
    local plebian_os_commit pleb_commit kilix_commit kilix_source_commit
    local kilix95_commit pleb_version kilix_version kilix95_version neuronte_commit
    local go_version engine engine_version uv_version

    command -v dpkg-query >/dev/null 2>&1 \
        || die "dpkg-query is unavailable; cannot record final package provenance"
    LC_ALL=C dpkg-query -W -f='${Package}=${Version}\n' 2>/dev/null \
        | LC_ALL=C sort >"$stage/packages.list" \
        || die "could not record final installed package set"
    [ -s "$stage/packages.list" ] \
        || die "final installed package provenance is empty"

    plebian_os_commit="$(git -C "$PLEBIAN_OS_DIR" rev-parse HEAD 2>/dev/null || true)"
    pleb_commit="$(git -C "$PLEB_DIR" rev-parse HEAD 2>/dev/null || true)"
    kilix_commit="$(git -C "$KILIX_DIR" rev-parse HEAD 2>/dev/null || true)"
    kilix_source_commit="$(git -C "$KILIX_DIR/src" rev-parse HEAD 2>/dev/null || true)"
    kilix95_commit="$(git -C "$KILIX95_DIR" rev-parse HEAD 2>/dev/null || true)"
    neuronte_commit="$(installed_neuronte_commit)"
    pleb_version="$(env "${stack_env[@]}" "$PLEB_DIR/bin/pleb" --version 2>/dev/null || true)"
    kilix_version="$(env "${stack_env[@]}" "$KILIX_DIR/kilix" --kilix-version 2>/dev/null || true)"
    if [ -f "$KILIX95_DIR/main.py" ]; then
        kilix95_version="$(env "${stack_env[@]}" python3 "$KILIX95_DIR/main.py" --version 2>/dev/null || true)"
    else
        kilix95_version=""
    fi
    if [ -n "${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}" ]; then
        go_version="$(GOTOOLCHAIN=local /usr/lib/go-1.27/bin/go version 2>/dev/null || true)"
    else
        go_version="$(bash -lc 'go version' 2>/dev/null || true)"
    fi
    uv_version="$(/usr/local/bin/uv --version 2>/dev/null || true)"
    engine="$(env "${stack_env[@]}" "$KILIX_DIR/kilix" --which 2>/dev/null | head -1 || true)"
    if [ -n "$engine" ] && [ -x "$engine" ]; then
        engine_version="$(env "${stack_env[@]}" "$engine" --version 2>/dev/null | head -1 || true)"
    else
        engine_version=""
    fi

    {
        echo "# Final resolved Plebian-OS source/tool provenance."
        provenance_kv PLEBIAN_OS_VERSION "$PLEBIAN_OS_VERSION"
        provenance_kv PLEBIAN_OS_RELEASE "$PLEBIAN_OS_RELEASE"
        provenance_kv PLEBIAN_OS_RELEASE_MODE "$PLEBIAN_OS_RELEASE_MODE"
        provenance_kv PLEBIAN_OS_NATIVE_DEB_URL "$PLEBIAN_OS_NATIVE_DEB_URL"
        provenance_kv PLEBIAN_OS_NATIVE_DEB_SHA256 "$PLEBIAN_OS_NATIVE_DEB_SHA256"
        provenance_kv PLEBIAN_OS_NATIVE_DEB_BYTES "$PLEBIAN_OS_NATIVE_DEB_BYTES"
        provenance_kv PLEBIAN_OS_NATIVE_SOURCE_REF "$PLEBIAN_OS_NATIVE_SOURCE_REF"
        provenance_kv PLEBIAN_OS_NATIVE_CONTENT_REF "$PLEBIAN_OS_NATIVE_CONTENT_REF"
        provenance_kv PLEBIAN_OS_QT_RUNTIME_URL "$PLEBIAN_OS_QT_RUNTIME_URL"
        provenance_kv PLEBIAN_OS_QT_RUNTIME_SHA256 "$PLEBIAN_OS_QT_RUNTIME_SHA256"
        provenance_kv PLEBIAN_OS_QT_RUNTIME_BYTES "$PLEBIAN_OS_QT_RUNTIME_BYTES"
        provenance_kv PLEBIAN_OS_MPV_URL "$PLEBIAN_OS_MPV_URL"
        provenance_kv PLEBIAN_OS_MPV_SHA256 "$PLEBIAN_OS_MPV_SHA256"
        provenance_kv PLEBIAN_OS_MPV_BYTES "$PLEBIAN_OS_MPV_BYTES"
        provenance_kv PLEBIAN_OS_MPV_VERSION "$PLEBIAN_OS_MPV_VERSION"
        provenance_kv PLEBIAN_OS_MPV_SOURCE_REF "$PLEBIAN_OS_MPV_SOURCE_REF"
        provenance_kv PLEBIAN_OS_MPV_LAUNCHER_REF "$PLEBIAN_OS_MPV_LAUNCHER_REF"
        provenance_kv PLEBIAN_OS_APT_SNAPSHOT "$PLEBIAN_OS_APT_SNAPSHOT"
        provenance_kv GPU_TERMINAL_SOURCE_HOME "$GPU_TERMINAL_SOURCE_HOME"
        provenance_kv GPU_TERMINAL_HOME "$GPU_TERMINAL_HOME"
        provenance_kv GPU_TERMINAL_SETTINGS_FILE "$GPU_TERMINAL_SETTINGS_FILE"
        provenance_kv PLEBIAN_OS_REPO "$PLEBIAN_OS_REPO"
        provenance_kv PLEBIAN_OS_BRANCH "$PLEBIAN_OS_BRANCH"
        provenance_kv PLEBIAN_OS_REF "$PLEBIAN_OS_REF"
        provenance_kv PLEBIAN_OS_COMMIT "$plebian_os_commit"
        provenance_kv PLEBIAN_OS_DIR "$PLEBIAN_OS_DIR"
        provenance_kv PLEBIAN_OS_STORAGE_HOME "$PLEBIAN_OS_STORAGE_HOME"
        provenance_kv PLEBIAN_OS_SESSION_HOME "$PLEBIAN_OS_SESSION_HOME"
        provenance_kv PLEB_DIR "$PLEB_DIR"
        provenance_kv PLEB_STORAGE_HOME "$PLEB_STORAGE_HOME"
        provenance_kv PLEB_CONFIG_HOME "$PLEB_CONFIG_HOME"
        provenance_kv PLEB_STATE_HOME "$PLEB_STATE_HOME"
        provenance_kv PLEB_CACHE_HOME "$PLEB_CACHE_HOME"
        provenance_kv PLEB_SESSION_HOME "$PLEB_SESSION_HOME"
        provenance_kv PLEB_DATA_HOME "$PLEB_DATA_HOME"
        provenance_kv PLEB_REF "$PLEB_REF"
        provenance_kv PLEB_COMMIT "$pleb_commit"
        provenance_kv PLEB_VERSION "$pleb_version"
        provenance_kv KILIX_REF "$KILIX_REF"
        provenance_kv KILIX_DIR "$KILIX_DIR"
        provenance_kv KILIX_STORAGE_HOME "$KILIX_STORAGE_HOME"
        provenance_kv KILIX_CONFIG_HOME "$KILIX_CONFIG_HOME"
        provenance_kv KILIX_STATE_DIRECTORY "$KILIX_STATE_DIRECTORY"
        provenance_kv KILIX_CACHE_HOME "$KILIX_CACHE_HOME"
        provenance_kv KILIX_SESSION_HOME "$KILIX_SESSION_HOME"
        provenance_kv KILIX_BUILD_DIRECTORY "$KILIX_BUILD_DIRECTORY"
        provenance_kv KILIX_DATA_HOME "$KILIX_DATA_HOME"
        if [ -f "$KILIX_DATA_HOME/voicebox/selection.json" ]; then
            provenance_kv KILIX_VOICEBOX_SELECTION_SHA256 "$(sha256sum "$KILIX_DATA_HOME/voicebox/selection.json" | awk '{print $1}')"
        fi
        provenance_kv KILIX_DESKTOP_DIR "$KILIX_DESKTOP_DIR"
        provenance_kv KILIX_PREBUILT_HOME "$KILIX_PREBUILT_HOME"
        provenance_kv KILIX_COMMIT "$kilix_commit"
        provenance_kv KILIX_SOURCE_COMMIT "$kilix_source_commit"
        provenance_kv KILIX_VERSION "$kilix_version"
        provenance_kv KILIX_ENGINE "$engine"
        provenance_kv KILIX_ENGINE_VERSION "$engine_version"
        provenance_kv KILIX_VOICE_REF "$KILIX_VOICE_REF"
        provenance_kv KILIX_VOICE_LIB_VERSION "$KILIX_VOICE_LIB_VERSION"
        provenance_kv KILIX_VOICE_LIB_URL "$KILIX_VOICE_LIB_URL"
        provenance_kv KILIX_VOICE_LIB_SHA256 "$KILIX_VOICE_LIB_SHA256"
        provenance_kv KILIX_VOICE_MODEL_URL "$KILIX_VOICE_MODEL_URL"
        provenance_kv KILIX_VOICE_MODEL_SHA256 "$KILIX_VOICE_MODEL_SHA256"
        provenance_kv PLEBIAN_OS_INSTALL_VOICE_MODEL "$PLEBIAN_OS_INSTALL_VOICE_MODEL"
        provenance_kv PLEBIAN_OS_INSTALL_WAYDROID "$PLEBIAN_OS_INSTALL_WAYDROID"
        provenance_kv PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 "$PLEBIAN_OS_WAYDROID_CLOSURE_SHA256"
        provenance_kv KILIX_CAP_DIR "$KILIX_CAP_DIR"
        provenance_kv KILIX_CAP_REPO "$KILIX_CAP_REPO"
        provenance_kv KILIX_CAP_REF "$KILIX_CAP_REF"
        provenance_kv KILIX_TUI_UTILS_DIR "$KILIX_TUI_UTILS_DIR"
        provenance_kv KILIX_TUI_UTILS_REPO "$KILIX_TUI_UTILS_REPO"
        provenance_kv KILIX_TUI_UTILS_REF "$KILIX_TUI_UTILS_REF"
        provenance_kv KILIX_LAND_DESKTOP_DIR "$KILIX_LAND_DESKTOP_DIR"
        provenance_kv KILIX_LAND_DESKTOP_REPO "$KILIX_LAND_DESKTOP_REPO"
        provenance_kv KILIX_LAND_DESKTOP_REF "$KILIX_LAND_DESKTOP_REF"
        provenance_kv KILIX95_REF "$KILIX95_REF"
        provenance_kv KILIX95_DIR "$KILIX95_DIR"
        provenance_kv KILIX95_STORAGE_HOME "$KILIX95_STORAGE_HOME"
        provenance_kv KILIX95_CONFIG_HOME "$KILIX95_CONFIG_HOME"
        provenance_kv KILIX95_STATE_HOME "$KILIX95_STATE_HOME"
        provenance_kv KILIX95_CACHE_HOME "$KILIX95_CACHE_HOME"
        provenance_kv KILIX95_SESSION_HOME "$KILIX95_SESSION_HOME"
        provenance_kv KILIX95_DATA_HOME "$KILIX95_DATA_HOME"
        provenance_kv KILIX95_COMMIT "$kilix95_commit"
        provenance_kv KILIX95_VERSION "$kilix95_version"
        provenance_kv KILIX_SYSTEM_MONITOR_REPO "$KILIX_SYSTEM_MONITOR_REPO"
        provenance_kv KILIX_SYSTEM_MONITOR_BRANCH "$KILIX_SYSTEM_MONITOR_BRANCH"
        provenance_kv KILIX_SYSTEM_MONITOR_REF "$KILIX_SYSTEM_MONITOR_REF"
        provenance_kv KILIX_DESKTOP_SDK_REPO "$KILIX_DESKTOP_SDK_REPO"
        provenance_kv KILIX_DESKTOP_SDK_BRANCH "$KILIX_DESKTOP_SDK_BRANCH"
        provenance_kv KILIX_DESKTOP_SDK_REF "$KILIX_DESKTOP_SDK_REF"
        provenance_kv KILIX_ICEWM_REPO "$KILIX_ICEWM_REPO"
        provenance_kv KILIX_ICEWM_BRANCH "$KILIX_ICEWM_BRANCH"
        provenance_kv KILIX_ICEWM_REF "$KILIX_ICEWM_REF"
        provenance_kv KILIX_MEDIA_SDK_REPO "$KILIX_MEDIA_SDK_REPO"
        provenance_kv KILIX_MEDIA_SDK_BRANCH "$KILIX_MEDIA_SDK_BRANCH"
        provenance_kv KILIX_MEDIA_SDK_REF "$KILIX_MEDIA_SDK_REF"
        provenance_kv KILIX_WAYDROID_REPO "$KILIX_WAYDROID_REPO"
        provenance_kv KILIX_WAYDROID_BRANCH "$KILIX_WAYDROID_BRANCH"
        provenance_kv KILIX_WAYDROID_REF "$KILIX_WAYDROID_REF"
        provenance_kv KILIX_SECRETS_REPO "$KILIX_SECRETS_REPO"
        provenance_kv KILIX_SECRETS_BRANCH "$KILIX_SECRETS_BRANCH"
        provenance_kv KILIX_SECRETS_REF "$KILIX_SECRETS_REF"
        provenance_kv NEURONTE_REPO "$NEURONTE_REPO"
        provenance_kv NEURONTE_REF "$NEURONTE_REF"
        provenance_kv NEURONTE_COMMIT "$neuronte_commit"
        # Lazy catalog delivery has no system source archive until requested.
        # Preserve provenance for legacy system installs, checking hash failure
        # directly rather than hiding it inside provenance_kv's arguments.
        if [ -e /usr/local/share/kilix-waydroid/source.tar ] \
                || [ -L /usr/local/share/kilix-waydroid/source.tar ]; then
            [ -f /usr/local/share/kilix-waydroid/source.tar ] \
                && [ ! -L /usr/local/share/kilix-waydroid/source.tar ] \
                || die "unsafe installed Waydroid source archive"
            local waydroid_source_sha
            waydroid_source_sha="$(sha256sum /usr/local/share/kilix-waydroid/source.tar)" \
                || die "could not hash installed Waydroid source archive"
            provenance_kv KILIX_WAYDROID_SOURCE_ARCHIVE /usr/local/share/kilix-waydroid/source.tar
            provenance_kv KILIX_WAYDROID_SOURCE_SHA256 "${waydroid_source_sha%% *}"
        fi
        provenance_kv PLEBIAN_OS_KILIX_GO_VERSION "$PLEBIAN_OS_KILIX_GO_VERSION"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION "$PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION"
        provenance_kv PLEBIAN_OS_KILIX_GO_SHA256_AMD64 "$PLEBIAN_OS_KILIX_GO_SHA256_AMD64"
        provenance_kv PLEBIAN_OS_KILIX_GO_SHA256_ARM64 "$PLEBIAN_OS_KILIX_GO_SHA256_ARM64"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE "$PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES "$PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256 "$PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT "$PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL "$PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL"
        provenance_kv GO_VERSION "$go_version"
        provenance_kv PLEBIAN_OS_INSTALL_UV "$PLEBIAN_OS_INSTALL_UV"
        provenance_kv PLEBIAN_OS_UV_VERSION "$PLEBIAN_OS_UV_VERSION"
        provenance_kv PLEBIAN_OS_UV_INSTALLER_SHA256 "$PLEBIAN_OS_UV_INSTALLER_SHA256"
        provenance_kv PLEBIAN_OS_UV_INSTALLER_MAX_BYTES "$PLEBIAN_OS_UV_INSTALLER_MAX_BYTES"
        provenance_kv UV_VERSION "$uv_version"
        provenance_kv GIT_VERSION "$(git --version 2>/dev/null || true)"
        provenance_kv PYTHON3_VERSION "$(python3 --version 2>&1 || true)"
        provenance_kv KERNEL_VERSION "$(uname -srmo 2>/dev/null || true)"
    } >"$stage/versions.env"

    if [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ]; then
        # Record the indexes this update actually used. Do not prepare a
        # second configuration from the operator tree, and do not fall back
        # to the system list cache.
        if [ -z "${RELEASE_APT_CONFIG:-}" ] || [ -L "$RELEASE_APT_CONFIG" ] \
                || [ ! -f "$RELEASE_APT_CONFIG/indexes" ]; then
            die "release apt configuration is missing; refusing to record system apt indexes"
        fi
        cp -a -- "$RELEASE_APT_CONFIG/indexes" "$stage/apt-sources.list" \
            || die "could not record final apt source indexes"
    else
        apt-get indextargets \
            --format '$(SITE) $(RELEASE) $(COMPONENT) $(ARCHITECTURE)' 2>/dev/null \
            | sed '/^[[:space:]]*$/d' | LC_ALL=C sort -u \
            >"$stage/apt-sources.list" \
            || die "could not record final apt source indexes"
    fi

    if [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ]; then
        require_lifetime_release_apt_provenance "$stage/apt-sources.list"
        [ "$plebian_os_commit" = "${PLEBIAN_OS_REF,,}" ] \
            || die "resolved plebian-os commit $plebian_os_commit does not match PLEBIAN_OS_REF=$PLEBIAN_OS_REF"
        [ "$pleb_commit" = "${PLEB_REF,,}" ] \
            || die "resolved pleb commit $pleb_commit does not match PLEB_REF=$PLEB_REF"
        [ "$kilix_commit" = "${KILIX_REF,,}" ] \
            || die "resolved kilix commit $kilix_commit does not match KILIX_REF=$KILIX_REF"
        [ "$kilix95_commit" = "${KILIX95_REF,,}" ] \
            || die "resolved kilix 95 commit $kilix95_commit does not match KILIX95_REF=$KILIX95_REF"
        [ "$pleb_version" = "pleb $PLEBIAN_OS_VERSION" ] \
            || die "pleb reports '$pleb_version', expected exactly 'pleb $PLEBIAN_OS_VERSION'"
        [ "$kilix_version" = "$PLEBIAN_OS_VERSION" ] \
            || die "kilix reports '$kilix_version', expected exactly '$PLEBIAN_OS_VERSION'"
        [ "$kilix95_version" = "kilix-95 $PLEBIAN_OS_VERSION" ] \
            || die "kilix 95 reports '$kilix95_version', expected exactly 'kilix-95 $PLEBIAN_OS_VERSION'"
        if [ "$PLEBIAN_OS_INSTALL_UV" = 1 ]; then
            uv_version_matches_pin "$uv_version" "$PLEBIAN_OS_UV_VERSION" \
                || die "release uv provenance mismatch: expected 'uv $PLEBIAN_OS_UV_VERSION', got '${uv_version:-<missing>}'"
        fi
    fi
    chmod 0600 "$stage/packages.list" "$stage/versions.env" \
        "$stage/apt-sources.list"
}

deploy_staged_provenance() {
    local stage="$1"
    shift
    local -a expected_hashes=("$@") root_command
    [ "${#expected_hashes[@]}" -eq 3 ] \
        || die "provenance deployment requires one expected hash per staged file"
    if [ "$EUID" = 0 ]; then
        root_command=(env -u SUDO_UID -u SUDO_GID -u SUDO_USER)
    else
        root_command=(sudo)
    fi
    "${root_command[@]}" bash -s -- "$stage" "${expected_hashes[@]}" <<'ROOT_PROVENANCE'
set -euo pipefail
stage="$1"; shift; expected_hashes=("$@")
caller_uid="${SUDO_UID:-0}"
[[ "$caller_uid" =~ ^[0-9]+$ ]] || exit 2
[ "$EUID" = 0 ] || exit 2
if [ -n "${SUDO_UID:-}" ]; then
    [ "$caller_uid" -gt 0 ] || exit 2
else
    [ "$caller_uid" = 0 ] || exit 2
fi
[ -d "$stage" ] && [ ! -L "$stage" ] \
    && [ "$(stat -c '%u:%a' -- "$stage")" = "$caller_uid:700" ] || exit 2
names=(packages.list versions.env apt-sources.list)
dests=(
    /var/lib/plebian-os/packages.list
    /var/lib/plebian-os/versions.env
    /var/lib/plebian-os/apt-sources.list
)
max_sizes=(67108864 2097152 8388608 1048576 65536 65)
new_paths=() backup_paths=() existed=() changed=()
[ "${#expected_hashes[@]}" -eq "${#names[@]}" ] || exit 2
for hash in "${expected_hashes[@]}"; do
    [[ "$hash" =~ ^[0-9a-f]{64}$ ]] || exit 2
done
for dir in / /var /var/lib /var/lib/plebian-os; do
    [ -d "$dir" ] && [ ! -L "$dir" ] && [ "$(stat -c '%u' -- "$dir")" = 0 ] \
        || exit 2
    mode="$(stat -c '%a' -- "$dir")"
    (( (8#$mode & 8#22) == 0 )) || exit 2
done

cleanup_transaction_files() {
    local path
    for path in "${new_paths[@]:-}" "${backup_paths[@]:-}"; do
        [ -n "$path" ] && rm -f -- "$path"
    done
}
rollback() {
    local rc=$? i rollback_ok=1
    # BASH_COMMAND still names the command that tripped the trap; it is the only
    # description of the failure this script ever has, so capture it first.
    _STACK_FAIL_COMMAND="${BASH_COMMAND:-<unknown>}"
    [ "$rc" -ne 0 ] || rc=1
    trap - ERR INT TERM HUP PIPE
    trap '' PIPE
    set +e
    for ((i=${#dests[@]}-1; i>=0; i--)); do
        [ "${changed[$i]:-0}" = 1 ] || continue
        if [ "${existed[$i]:-0}" = 1 ]; then
            if mv -fT -- "${backup_paths[$i]}" "${dests[$i]}"; then
                backup_paths[$i]=""
            else
                rollback_ok=0
            fi
        else
            rm -f -- "${dests[$i]}" || rollback_ok=0
        fi
    done
    if [ "$rollback_ok" = 1 ]; then
        cleanup_transaction_files
    else
        printf '%s\n' 'plebian-os-update: final provenance rollback was incomplete' >&2
        rc=70
    fi
    exit "$rc"
}
trap rollback ERR INT TERM HUP PIPE

for i in "${!dests[@]}"; do
    dest="${dests[$i]}"
    new="$(dirname -- "$dest")/.$(basename -- "$dest").plebian-os-new.$$"
    new_paths[$i]="$new"
    python3 - "$stage/${names[$i]}" "$new" "$caller_uid" "${max_sizes[$i]}" <<'PY'
import os
import stat
import sys

source, destination, caller_uid_text, limit_text = sys.argv[1:]
caller_uid = int(caller_uid_text)
limit = int(limit_text)
source_fd = os.open(
    source, os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK | os.O_NOFOLLOW)
destination_fd = None
try:
    source_stat = os.fstat(source_fd)
    if not stat.S_ISREG(source_stat.st_mode):
        raise RuntimeError("provenance source is not a regular file")
    if source_stat.st_uid != caller_uid or source_stat.st_nlink != 1:
        raise RuntimeError("provenance source identity is unsafe")
    if source_stat.st_mode & 0o022 or source_stat.st_size > limit:
        raise RuntimeError("provenance source mode or size is unsafe")
    destination_fd = os.open(
        destination,
        os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC | os.O_NOFOLLOW,
        0o600,
    )
    os.fchown(destination_fd, 0, 0)
    total = 0
    while True:
        chunk = os.read(source_fd, min(1024 * 1024, limit + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            raise RuntimeError("provenance source grew beyond its copy limit")
        view = memoryview(chunk)
        while view:
            view = view[os.write(destination_fd, view):]
    os.fsync(destination_fd)
except BaseException:
    if destination_fd is not None:
        os.close(destination_fd)
        destination_fd = None
    try:
        os.unlink(destination)
    except FileNotFoundError:
        pass
    raise
finally:
    os.close(source_fd)
    if destination_fd is not None:
        os.close(destination_fd)
PY
    [ "$(sha256sum -- "$new" | awk '{print $1}')" = "${expected_hashes[$i]}" ] \
        || exit 3
    [ "$(stat -c '%u:%g:%a' -- "$new")" = 0:0:600 ] || exit 2
done
[ -s "${new_paths[0]}" ] && [ -s "${new_paths[1]}" ] || exit 3
python3 - "${new_paths[1]}" <<'PY'
import pathlib
import sys

data = pathlib.Path(sys.argv[1]).read_bytes()
if not data.endswith(b"\n") or b"\0" in data:
    raise SystemExit(1)
text = data.decode("utf-8")
if not text.startswith("# Final resolved Plebian-OS source/tool provenance.\n"):
    raise SystemExit(1)
PY
for i in "${!dests[@]}"; do
    dest="${dests[$i]}"
    backup="$(dirname -- "$dest")/.$(basename -- "$dest").plebian-os-old.$$"
    backup_paths[$i]="$backup"
    if [ -e "$dest" ] || [ -L "$dest" ]; then
        [ -f "$dest" ] && [ ! -L "$dest" ] || exit 2
        cp -a -- "$dest" "$backup"
        existed[$i]=1
    else
        existed[$i]=0
    fi
done
for i in "${!dests[@]}"; do
    chmod 0644 -- "${new_paths[$i]}"
    changed[$i]=1
    mv -fT -- "${new_paths[$i]}" "${dests[$i]}"
    new_paths[$i]=""
done
trap - ERR INT TERM HUP PIPE
cleanup_transaction_files
ROOT_PROVENANCE
}

write_final_provenance() {
    local stage file
    local -a names=(packages.list versions.env apt-sources.list) hashes=()
    mkdir -p -- "$PLEBIAN_OS_SESSION_HOME"
    stage="$(mktemp -d "$PLEBIAN_OS_SESSION_HOME/provenance.XXXXXX")" \
        || die "could not allocate final provenance staging"
    chmod 0700 -- "$stage"
    _PROVENANCE_STAGE="$stage"
    stage_final_provenance "$stage"
    for file in "${names[@]}"; do
        hashes+=("$(sha256sum "$stage/$file" | awk '{print $1}')")
    done
    log "atomically recording final package, source, and tool provenance (needs root)"
    deploy_staged_provenance "$stage" "${hashes[@]}" \
        || die "final provenance deployment failed and was rolled back"
    rm -rf -- "$stage"
    _PROVENANCE_STAGE=""
}

# Focused regression harnesses source the transaction functions without
# executing an update. This hook is deliberately test-namespaced and checked
# only after all production functions have been parsed.
if [ "${PLEBIAN_OS_UPDATE_TEST_LIBRARY_ONLY:-0}" = 1 ]; then
    return 0
fi
if [ "$check_source_checkouts" = 1 ]; then
    GIT_OPTIONAL_LOCKS=0 check_stack_source_checkouts
    exit 0
fi

# A normal update first moves to the newest published coordinated closure.  Do
# this before the outer stack transaction: the target selector has its own
# atomic configuration/tool transaction, then exec above starts the target
# updater from a fresh environment.  If no newer release exists, this returns
# and the already-selected closure is revalidated normally.
# Before the release hop below: that already changes the selected closure.
if [ "$recover_interrupted" = 1 ]; then
    recover_interrupted_stack_transaction
    rc=$?
    discard_release_apt_config
    exit "$rc"
fi
note_legacy_stack_leftovers
refuse_interrupted_stack_transaction
note_retained_failed_rollbacks
refuse_per_user_source_layout
preflight_release_apt_provenance
warm_release_apt_indexes
select_latest_release_if_needed
validate_mpv_release_closure || die "invalid mpv closure"
validate_qt_release_closure "${PLEBIAN_OS_RELEASE:-$PLEBIAN_OS_VERSION}" "$PLEBIAN_OS_RELEASE_MODE" || die "invalid Qt runtime closure"
validate_native_release_closure "${PLEBIAN_OS_RELEASE:-$PLEBIAN_OS_VERSION}" \
    "$PLEBIAN_OS_RELEASE_MODE" || die "invalid native runtime closure"

# Pleb does its system writes via sudo; on a non-passwordless box a clickable
# "update" action would silently prompt or fail. Warn early rather than hang.
if [ "$(id -u)" != 0 ] && ! sudo -n true 2>/dev/null; then
    # A warning is enough only if something can answer the prompt. With no
    # terminal there is nothing to answer it: sudo prompts into the void, the
    # step fails, and the failure lands MID-TRANSACTION -- which is how a real
    # bare-metal upgrade ended pinned-new/installed-old. Refusing here leaves
    # the machine untouched; proceeding risks splitting it. The update also
    # elevates repeatedly over several minutes, so even an answered prompt can
    # be followed by an expired timestamp later in the run.
    if [ ! -t 0 ] && [ "${PLEBIAN_OS_ALLOW_UNATTENDED_SUDO:-0}" != 1 ]; then
        echo "plebian-os-update: sudo needs a password and there is no terminal to ask on." >&2
        echo "  This update elevates repeatedly over several minutes; starting it now would" >&2
        echo "  fail part-way and leave the closure selected but not installed." >&2
        echo "  Run it from a terminal, or grant passwordless sudo, or set" >&2
        echo "  PLEBIAN_OS_ALLOW_UNATTENDED_SUDO=1 to accept that risk deliberately." >&2
        exit 1
    fi
    warn "passwordless sudo unavailable — this update elevates repeatedly; if the sudo"
    warn "timestamp expires part-way it will fail mid-transaction. Keep this terminal focused."
fi

# Refuse before taking the privileged snapshot rather than discovering a missing
# mandatory checkout after the OS layer has already changed.
if [ ! -d "$PLEB_DIR/.git" ]; then
    die "no pleb checkout at $PLEB_DIR — cannot update stack"
fi

# Capture the complete old runtime boundary before the first checkout or
# deployed file is changed. The inherited fd keeps Pleb's nested component
# transaction under the same serialization lock.
refuse_amd64_only_stack_inputs
require_consistent_package_database
begin_stack_transaction

# Refresh the OS layer itself (provisioner/deps/update helper) first, then pleb.
self_update_os_layer
reconcile_legacy_remote_login
test_fail_after_boundary os-layer
apply_selected_qt_runtime "$_STACK_TXN_DIR" 0 \
    || die "selected Qt runtime could not be installed/verified"
refresh_release_qt_pin \
    || die "could not copy the selected Qt pin into the release apt configuration"
test_fail_after_boundary qt-runtime
apply_selected_mpv_runtime "$_STACK_TXN_DIR" 0 \
    || die "selected mpv runtime could not be installed/verified"
test_fail_after_boundary mpv-runtime
begin_package_addition_window
refresh_os_dependencies
end_package_addition_window
test_fail_after_boundary dependencies
install_kilix_secrets_update
test_fail_after_boundary kilix-secrets
install_zell_runtime
test_fail_after_boundary zell-runtime
# This verified software remains available after a later stack rollback; it
# carries no models, receipts or active selection. Apt packages the installer
# newly adds are tracked with the other package steps.
begin_package_addition_window
run_encodec_converter_installer \
    || die "could not refresh the requested EnCodec converter"
end_package_addition_window
begin_package_addition_window
install_model_setup_software
end_package_addition_window
test_fail_after_boundary model-setup-software
begin_package_addition_window
install_ollama_runtime_update
end_package_addition_window
test_fail_after_boundary ollama-runtime
apply_selected_native_runtime "$_STACK_TXN_DIR" 0 \
    || die "selected native runtime could not be prepared/applied"
test_fail_after_boundary native-runtime

log "updating pleb   ($PLEB_DIR)"
update_pleb_checkout
test_fail_after_boundary pleb-checkout

if [ -x "$PLEB_DIR/bin/pleb" ]; then
    log "re-running 'pleb install' (re-links commands + refreshes the session)"
    # The freshly updated Pleb may learn about a submodule that the pre-update
    # Kilix commit does not have yet. Defer only this build until the immediately
    # following component update advances Kilix to its pinned broker commit.
    begin_package_addition_window
    env "${stack_env[@]}" PLEB_DEFER_PTY_BROKER=1 \
        "$PLEB_DIR/bin/pleb" install
    end_package_addition_window
    test_fail_after_boundary pleb-install
    log "updating kilix, submodules, fork engine, and optional desktop provider"
    begin_package_addition_window
    env "${stack_env[@]}" "$PLEB_DIR/bin/pleb" update --no-restart
    end_package_addition_window
    test_fail_after_boundary component-update
    install_kilix_needle
    test_fail_after_boundary needle
    install_kilix_claudex
    test_fail_after_boundary claudex
    install_kilix_llm
    test_fail_after_boundary kilix-llm
    # The Kilix Ask command model (LFM2) is a first-use download: the update
    # neither downloads nor stages it. The desktop user's image-model step
    # below installs the current delivery from an installed v9 without a
    # download, when v9 and its receipt are there; otherwise Kilix Ask offers
    # the download on first use. It does not rewrite an existing Ask
    # selection, and an earlier delivery's directory, any archive an earlier
    # release staged, and its licence documents stay for rollback. That step
    # also installs Kilix Playalong's missing default models unless the machine
    # declined them, downloading Whisper medium.en (and Demucs, when the image
    # did not supply it) from their pinned sources; a failed download does not
    # fail the update.
    command_model_elevate=()
    [ "$(id -u)" = 0 ] || command_model_elevate=(sudo)
    env "${stack_env[@]}" /usr/bin/python3 \
        "$PLEBIAN_OS_DIR/provision/install-default-models.py" --kilix "$KILIX_DIR" \
        || die "required default model installation failed"
    test_fail_after_boundary default-models
    # A machine installed without the image's Paradee and en_core_web_sm
    # archives, as one installed from 0.2.2 is, gets them here: as root, the
    # pinned files and wheels are downloaded, built into the same archives and
    # checked against the image pins before anything is placed. A failed
    # download changes nothing, and the next update tries again. The same
    # step adds the espeak-ng source and the espeakng-loader texts the image
    # installs beside libespeak-ng. It runs under umask 0022, so a 0077 umask
    # kept by sudo cannot leave the runtime root-only.
    "${command_model_elevate[@]}" /usr/bin/python3 \
        "$PLEBIAN_OS_DIR/provision/install-image-models.py" --install-paradee-runtime \
        --no-ollama-runtime \
        || die "required Paradee runtime staging failed"
    test_fail_after_boundary paradee-runtime
    env "${stack_env[@]}" /usr/bin/python3 \
        "$PLEBIAN_OS_DIR/provision/install-image-models.py" --kilix "$KILIX_DIR" \
        || die "required image model installation failed"
    test_fail_after_boundary image-models
    install_neuronte_update
    test_fail_after_boundary neuronte
    # Last, after every step above that can install a package. See the
    # function's own header for why an update needs this at all.
    reapply_audio_holdoff
    test_fail_after_boundary audio-holdoff
    reapply_lid_defaults
    test_fail_after_boundary lid-defaults
    # Only now — after the dependency install and the whole component update
    # have succeeded — may the persisted session select the new window manager.
    # `pleb install` is the step that adds the openbox package and installs the
    # Pleb profile, and it runs unguarded under `set -euo pipefail`, so a failed
    # package install aborts above and the transaction rolls back with
    # /etc/pleb/session.env still selecting the previous session shape.
    migrate_pleb_session_env \
        || die "could not apply the window manager session defaults to /etc/pleb/session.env"
    test_fail_after_boundary session-env
    install_optional_voicebox_update
    test_fail_after_boundary voicebox
    write_final_provenance
    test_fail_after_boundary provenance
else
    warn "no pleb at $PLEB_DIR/bin/pleb — cannot run 'pleb install'"
    exit 1
fi

commit_stack_transaction
apt_reconcile_rc=0
reconcile_release_apt_sources_after_commit || apt_reconcile_rc=1
if ! seed_desktop_wallpaper_after_commit; then
    warn "stack committed, but wallpaper state seeding failed; existing state was not changed"
fi
prepare_kilix95_caches_update
log "Plebian-OS stack updated."
restart_session_after_commit
if [ "$restart_arg" = --no-restart ]; then
    if [ "$apt_reconcile_rc" = 0 ]; then
        notify_system_voice_update_complete || warn "stack updated, but the system voice notice could not be recorded"
    fi
    log "restart the session to load the changes when ready:  sudo systemctl restart lightdm"
fi
# Inlined so a test that executes this tail without the function still
# releases the directory, and so set -u is safe when it was never created.
if [ -n "${RELEASE_APT_CONFIG:-}" ]; then
    rm -rf -- "$RELEASE_APT_CONFIG"
    RELEASE_APT_CONFIG=""
fi
exit "$apt_reconcile_rc"
