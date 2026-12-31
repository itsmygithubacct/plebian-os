#!/usr/bin/env bash
# plebian-os-provision.sh — turn a stock graphical Debian into Plebian-OS.
#
# Plebian-OS is a regular Debian install whose desktop session is Pleb — a
# single screen-filling Kilix with visible chrome as the whole "desktop" — in
# place of XFCE/GNOME.
# First boot installs runtime dependencies and configures the Pleb session.
# With the pleb and kilix Debian packages installed, it uses their launchers
# and kilix-engine. Otherwise it clones or updates Pleb, runs pleb install
# to set up Kilix and the session, and builds and verifies the checkout engine.
# Both paths reconcile autologin, sudo policy, and final provenance on reruns.
# Run as root (the firstboot service does) or via sudo. --dry-run prints the
# plan without touching anything.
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


# Keep all existing source/rollback operations inside one bounded offline Git
# environment when a digest-bound carrier is installed or explicitly selected.
# The helper owns its temporary source pool for this invocation and cleans it.
if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" != 1 ] && [ "${KILIX_SOURCE_CARRIER_SESSION:-0}" != 1 ] \
    && { [ -n "${KILIX_SOURCE_CARRIER_MANIFEST:-}${KILIX_SOURCE_CARRIER_SHA256:-}" ] \
         || [ -e "$PLEBIAN_OS_PAYLOADDIR/source-carrier/manifest.json" ]; }; then
    _source_carrier_helper="$(dirname "${BASH_SOURCE[0]}")/plebian-os-source-carrier"
    [ -f "$_source_carrier_helper" ] || _source_carrier_helper=$PLEBIAN_OS_SBINDIR/plebian-os-source-carrier
    [ -f "$_source_carrier_helper" ] || { echo 'source carrier bootstrap is missing' >&2; exit 1; }
    exec /usr/bin/python3 "$_source_carrier_helper" run /bin/bash "${BASH_SOURCE[0]}" "$@"
fi

# Waydroid cleanup names. Assigned before the first die so an inherited
# environment cannot choose a path for rm. Release removes a path only after
# this run records it.
WAYDROID_PRIVATE_STAGE=""
WAYDROID_PUBLISH_TEMPS=""
WAYDROID_RECORDED_PRIVATE_STAGE=""
WAYDROID_RECORDED_STAGE_PARENT=""
WAYDROID_RECORDED_PUBLISH_TEMPS=""
WAYDROID_RECORDED_PUBLISH_DIR=""

# ── what a release closure controls ──────────────────────────────────────────
# This list is plebian-os-select-closure.sh's RELEASE_CONTROLLED_KEYS, which
# UPGRADING.md defines: "the coordinated version/release mode, the four source
# refs, the Debian snapshot and installer input, the Kilix engine and Go pins,
# and enabled optional-closure pins such as Kilix Voice". That tool moves all of
# them as one unit; this one must not move a single one of them by accident,
# because step 5 below rewrites /etc/pleb/session.env — where an installed
# machine keeps them — wholesale on every run.
#
# Both scripts declare the set, and neither can read the other's copy at the
# moment it needs it: this provisioner is installed as one file in
# /usr/sbin (the preseed's late_command and the updater's OS layer both
# copy exactly this file, with no siblings to source), and UPGRADING.md has the
# operator run the selector as a standalone file extracted straight out of the
# target release's tag. tests/test_provision_pin_integrity.py reads both
# declarations and refuses to pass unless they are identical, so neither side
# can move alone. Add a key in one place and that test names the other.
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

# Optional desktop-provider checkouts this script also positions by ref. A
# release closure does not pin them, but a re-run that dropped them would move
# those checkouts off whatever the machine was installed with just the same.
PROVIDER_PIN_KEYS=(
    KILIX_CAP_REF
    KILIX_TUI_UTILS_REF
    KILIX_LAND_DESKTOP_REF
)

# The desktop selection. plebian-os-select-closure classifies these as
# operator-controlled and copies them through byte for byte; the reason they
# must survive a re-provision is the same one, and the release image pins them
# too (the 0.1.8 closure ships KILIX_DESKTOP_PROVIDER=external). PLEB_WM and
# KILIX_RUN_ALIASES are the same family and already have
# resolve_session_wm_defaults.
SESSION_SELECTION_KEYS=(
    KILIX_DESKTOP_PROVIDER
    KILIX_DESKTOP_COMMAND
    KILIX_DESKTOP_NAME
    KILIX_DESKTOP_FLAVOR
)

# These switches are operator policy stored in session.env. Merging that file
# preserves their written values, but the values also have to be restored before
# `pleb install` runs; otherwise a bare re-provision acts on the built-in `1`
# while leaving an honest-looking `0` in the file.
OPTIONAL_DESKTOP_AUTO_INSTALL_KEYS=(
    KILIX_CAP_AUTO_INSTALL
    KILIX_TUI_UTILS_AUTO_INSTALL
    KILIX_LAND_DESKTOP_AUTO_INSTALL
)

# The release manifest supplies these as fresh-image defaults. Once installed,
# they are operator policy persisted in /etc/default/plebian-os; a closure hop
# validates but never moves them. The selector carries the identical list.
# shellcheck disable=SC2034  # Static contract mirror checked by the test suite.
OPERATOR_INSTALL_POLICY_KEYS=(
    PLEBIAN_OS_DESKTOP
    PLEBIAN_OS_KIOSK
)

# Release-controlled, but this run is its authority rather than its reader: the
# installed version comes from the VERSION marker deployed beside this script,
# and plebian-os-update replaces the two together. Reading it back out of
# session.env would pin a machine to the version it already had and no update
# could ever move it.
PROVISION_OWNED_KEYS=(
    PLEBIAN_OS_VERSION
)

# session.env key -> the variable this script keeps its value in, where the two
# names differ. Everything else is stored under its own name.
declare -A PERSISTED_KEY_VARS=(
    [PLEBIAN_OS_BUILD_KILIX_FORK]=BUILD_KILIX_FORK
    [PLEBIAN_OS_KILIX_GO_MIN_VERSION]=KILIX_GO_MIN_VERSION
    [PLEBIAN_OS_KILIX_GO_VERSION]=KILIX_GO_VERSION
    [PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION]=KILIX_GO_DEBIAN_VERSION
    [PLEBIAN_OS_KILIX_GO_SHA256_AMD64]=KILIX_GO_SHA256_AMD64
    [PLEBIAN_OS_KILIX_GO_SHA256_ARM64]=KILIX_GO_SHA256_ARM64
    [PLEBIAN_OS_INSTALL_VOICE_MODEL]=INSTALL_VOICE_MODEL
    [PLEBIAN_OS_INSTALL_UV]=INSTALL_UV
    [PLEBIAN_OS_UV_VERSION]=UV_VERSION_PIN
    [PLEBIAN_OS_UV_INSTALLER_SHA256]=UV_INSTALLER_SHA256
    [PLEBIAN_OS_UV_INSTALLER_MAX_BYTES]=UV_INSTALLER_MAX_BYTES
    [PLEBIAN_OS_INSTALL_WAYDROID]=INSTALL_WAYDROID
    [PLEBIAN_OS_WAYDROID_CLOSURE_SHA256]=WAYDROID_CLOSURE_SHA256
)

# Everything a re-run must reproduce from the machine it is re-running on, and
# which of those this run was told about explicitly. Explicitness has to be read
# here, before the defaults below fill the same names in: afterwards a built-in
# default (KILIX_DESKTOP_PROVIDER=auto, the fallback engine version, the Go
# minimum) is indistinguishable from a value an operator passed.
PERSISTED_SESSION_KEYS=()
declare -A PERSISTED_KEY_EXPLICIT=()
declare -A PERSISTED_KEY_RESTORED=()
for _persisted_key in "${RELEASE_CONTROLLED_KEYS[@]}" "${PROVIDER_PIN_KEYS[@]}" \
                      "${SESSION_SELECTION_KEYS[@]}" \
                      "${OPTIONAL_DESKTOP_AUTO_INSTALL_KEYS[@]}"; do
    case " ${PROVISION_OWNED_KEYS[*]} " in *" $_persisted_key "*) continue ;; esac
    PERSISTED_SESSION_KEYS+=("$_persisted_key")
    if [ "$_persisted_key" = PLEBIAN_OS_APT_SNAPSHOT ]; then
        # An explicitly empty snapshot selects live Debian sources.
        [ -z "${!_persisted_key+x}" ] || PERSISTED_KEY_EXPLICIT["$_persisted_key"]=1
    else
        [ -z "${!_persisted_key:-}" ] || PERSISTED_KEY_EXPLICIT["$_persisted_key"]=1
    fi
done
unset _persisted_key

# ── what this run owns in /etc/pleb/session.env ─────────────────────────────
# The storage layout this run resolves from the target account and then creates
# on disk, plus the marker it stamps into every managed install. These are the
# only keys whose value a re-provision decides for itself: it just built those
# directories, so the file it leaves behind has to describe the ones that are
# there. `--user` changes all of them at once, and nothing else does.
#
# Everything NOT named here — and not named in PROVISION_OWNED_KEYS, and not
# handed to this run explicitly — belongs to whoever put it in the file. That
# includes the release closure (restored above), the desktop selection, the
# optional-component switches, and keys this script has never heard of. Which
# way an unclassified key falls is the whole point: it is preserved.
SESSION_LAYOUT_KEYS=(
    GPU_TERMINAL_SOURCE_HOME
    GPU_TERMINAL_HOME
    GPU_TERMINAL_SETTINGS_FILE
    PLEBIAN_OS_MANAGED_INSTALL
    PLEB_DIR
    PLEB_STORAGE_HOME
    PLEB_CONFIG_HOME
    PLEB_STATE_HOME
    PLEB_CACHE_HOME
    PLEB_SESSION_HOME
    PLEB_DATA_HOME
    KILIX
    KILIX_DIR
    KILIX_STORAGE_HOME
    KILIX_CONFIG_HOME
    KILIX_STATE_DIRECTORY
    KILIX_CACHE_HOME
    KILIX_SESSION_HOME
    KILIX_BUILD_DIRECTORY
    KILIX_DATA_HOME
    KILIX_DESKTOP_DIR
    KILIX_PREBUILT_HOME
    KILIX_CAP_DIR
    KILIX_TUI_UTILS_DIR
    KILIX_LAND_DESKTOP_DIR
    KILIX95_DIR
    KILIX95_STORAGE_HOME
    KILIX95_CONFIG_HOME
    KILIX95_STATE_HOME
    KILIX95_CACHE_HOME
    KILIX95_SESSION_HOME
    KILIX95_DATA_HOME
    PLEBIAN_OS_DIR
    PLEBIAN_OS_STORAGE_HOME
    PLEBIAN_OS_SESSION_HOME
)

# session.env key -> the flag that records "an operator asked for this on this
# run", where the operator does not set the key by its own name. Everything
# else is explicit exactly when the environment carried it, which is what
# SESSION_ENV_EXPLICIT captures immediately below.
declare -A SESSION_KEY_EXPLICIT_FLAG=(
    [PLEB_DESKTOP]=DESKTOP_EXPLICIT
    [PLEB_RESPAWN]=KIOSK_EXPLICIT
)

# Which session.env keys this run was handed in its environment. Read here for
# the same reason PERSISTED_KEY_EXPLICIT is: once the config block below runs,
# a built-in default is indistinguishable from an operator's value. `sudo`
# resets the environment, so a bare `sudo plebian-os-provision` records nothing
# and every key in the installed file stays the machine's own.
declare -A SESSION_ENV_EXPLICIT=()
_session_explicit_names=()
mapfile -t _session_explicit_names < <(compgen -e)
for _session_explicit_name in "${_session_explicit_names[@]}"; do
    [ -n "${!_session_explicit_name:-}" ] || continue
    SESSION_ENV_EXPLICIT["$_session_explicit_name"]=1
done
unset _session_explicit_name _session_explicit_names

# ── config (env-overridable) ─────────────────────────────────────────────────
PLEB_REPO="${PLEB_REPO:-https://github.com/itsmygithubacct/pleb.git}"
KILIX_REPO="${KILIX_REPO:-https://github.com/itsmygithubacct/kilix.git}"
KILIX95_REPO="${KILIX95_REPO:-https://github.com/itsmygithubacct/kilix-95.git}"
PLEB_BRANCH="${PLEB_BRANCH:-}"                 # empty = repo default
PLEB_REF="${PLEB_REF:-}"                       # optional exact commit/tag
KILIX_BRANCH="${KILIX_BRANCH:-}"
KILIX_REF="${KILIX_REF:-}"
KILIX_PREBUILT_VERSION="${KILIX_PREBUILT_VERSION:-0.47.4}" # verified amd64 fallback
KILIX_PREBUILT_SHA256="${KILIX_PREBUILT_SHA256:-bc230142b2bd27f2a4bf1b1b67575f3d397a4ea2cc83f4ac2b912c306a939693}"
# Read-aloud/dictation. Empty pins mean "use the ones the Kilix checkout carries"
# outside release mode. A release that advertises dictation must state the
# entire network-fetched closure explicitly, including both URLs and checksums.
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
# PLEBIAN_OS_INSTALL_VOICE_MODEL keeps its name and no longer means "install the
# speech model while provisioning". Under OD-BB (OQ-C1) it means: *this release
# advertises the dictation model as a first-use pull*. The pins below are the
# advertisement — the identity, source and digest a later, user-initiated
# install is verified against — not an instruction to fetch anything here.
INSTALL_VOICE_MODEL="${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}"
# Read indirectly by restore_persisted_policy through PERSISTED_POLICY.
# shellcheck disable=SC2034
INSTALL_VOICE_MODEL_EXPLICIT="${PLEBIAN_OS_INSTALL_VOICE_MODEL:+1}"
# The policy handed to `pleb install`, and a constant on purpose. OD-S: no model
# weights are bundled, vendored, published or preinstalled by any Plebian
# artefact, and the image performs no unattended model download. Provisioning
# therefore always takes the read-aloud-only leg
# (`kilix voice install --without-dictation`), which fetches neither the Vosk
# wheel nor the acoustic model. Weights are acquired later, by the user,
# through kilix-content's first-use flow, which shows the licence and records
# an acceptance receipt before any byte is fetched. Nothing may make this 1:
# a value of 1 here is exactly the unattended firstboot download OD-BB removed.
readonly PROVISION_VOICE_WEIGHTS=0
# ── telling a model this run installed from one the machine already had ──────
# OD-BB asks two different things of this machine, and presence alone cannot
# answer both, because an image-shipped model and a model the user accepted at
# first use land in exactly the same place under $KILIX_DATA_HOME/voice:
#
#   * the image must ship no optional dictation assets and provisioning
#     must fetch none. Content verifies the separate default bundle.
#   * this script documents itself as idempotent (see the header), so a
#     re-provision of a machine whose user accepted the licence and installed
#     the model must still succeed. OD-BB's own success state is a machine with
#     an accepted model on it.
#
# Two pieces of evidence separate them, and both are things this codebase can
# honestly check.
#
#   1. The census. record_voice_dictation_census records existing dictation
#      assets before first boot chooses the package or checkout path.
#      Anything present afterwards that was not in the census was installed by
#      this provisioning run, and is refused whatever else is true. That is the
#      direct check of "provisioning performs no unattended model download".
#   2. A prior verified run. Only plebian-os-firstboot.service writes the
#      completion marker after successful provisioning. An offline install
#      permits login earlier, so the installer separately records a clean
#      read-aloud verification before that login. With either record and
#      the census, we can say assets carried into this run came from
#      the machine's own history. Neither record proves consent.
#
#      That attribution is deliberately weaker than "the user accepted them at
#      first use", because on an upgraded machine it would be false: 0.2.1 set
#      PLEBIAN_OS_INSTALL_VOICE_MODEL=1 (releases/0.2.1.env) and its firstboot
#      fetched small-en-us with no acceptance step, and the marker is older
#      still, so a machine upgraded from 0.2.1 carries both. Keeping those
#      weights is right and owner-sanctioned (UPGRADING.md: upgrade with a
#      model, keep dictation), and OD-BB's "no unattended model download" holds
#      because this run downloads nothing and the census proves it. What this
#      run cannot honestly attest is an acceptance that happened before the
#      first-use flow existed, so it does not claim one.
#
# Unverified assets that appear during this run always fail verification.
# Assign both paths here so the environment cannot supply a different record.
PROVISION_COMPLETED_MARKER=/var/lib/plebian-os/provisioned
PROVISION_OFFLINE_VOICE_BASELINE=/var/lib/plebian-os/offline-voice-prepared
PROVISION_VOICE_ASSETS_BEFORE=()
PROVISION_VOICE_CENSUS_TAKEN=0
PROVISION_DEFAULT_MODELS_VERIFIED=0
# Android is an explicit release feature because its verified images are large.
# The 0.2.0 release requirements enable it; uncoordinated provisioning stays
# opt-in instead of silently downloading roughly a gigabyte.
INSTALL_WAYDROID="${PLEBIAN_OS_INSTALL_WAYDROID:-0}"
WAYDROID_CLOSURE_SHA256="${PLEBIAN_OS_WAYDROID_CLOSURE_SHA256:-}"
# Read indirectly by restore_persisted_policy through PERSISTED_POLICY.
# shellcheck disable=SC2034
INSTALL_WAYDROID_EXPLICIT="${PLEBIAN_OS_INSTALL_WAYDROID:+1}"
KILIX_DESKTOP_PROVIDER="${KILIX_DESKTOP_PROVIDER:-auto}"
KILIX_DESKTOP_COMMAND="${KILIX_DESKTOP_COMMAND:-}"
KILIX_DESKTOP_NAME="${KILIX_DESKTOP_NAME:-desktop}"
KILIX_DESKTOP_FLAVOR="${KILIX_DESKTOP_FLAVOR:-95}"
KILIX_CAP_REPO="${KILIX_CAP_REPO:-https://github.com/itsmygithubacct/kilix-cap.git}"
KILIX_CAP_REF="${KILIX_CAP_REF:-}"
KILIX_CAP_AUTO_INSTALL="${KILIX_CAP_AUTO_INSTALL:-1}"
KILIX_CAP_TRUST_EXISTING_CHECKOUT="${KILIX_CAP_TRUST_EXISTING_CHECKOUT:-0}"
KILIX_CAP_ALLOW_MUTABLE_REF="${KILIX_CAP_ALLOW_MUTABLE_REF:-0}"
KILIX_TUI_UTILS_REPO="${KILIX_TUI_UTILS_REPO:-https://github.com/itsmygithubacct/kilix-tui-utils.git}"
KILIX_TUI_UTILS_REF="${KILIX_TUI_UTILS_REF:-}"
KILIX_TUI_UTILS_AUTO_INSTALL="${KILIX_TUI_UTILS_AUTO_INSTALL:-1}"
KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT="${KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT:-0}"
KILIX_TUI_UTILS_ALLOW_MUTABLE_REF="${KILIX_TUI_UTILS_ALLOW_MUTABLE_REF:-0}"
KILIX_LAND_DESKTOP_REPO="${KILIX_LAND_DESKTOP_REPO:-https://github.com/itsmygithubacct/kilix-land-desktop.git}"
KILIX_LAND_DESKTOP_REF="${KILIX_LAND_DESKTOP_REF:-}"
KILIX_LAND_DESKTOP_AUTO_INSTALL="${KILIX_LAND_DESKTOP_AUTO_INSTALL:-1}"
KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT="${KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT:-0}"
KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF="${KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF:-0}"
KILIX_LAND_DESKTOP_ASSETS="${KILIX_LAND_DESKTOP_ASSETS:-}"
KILIX_LAND_DESKTOP_CONFIG_HOME="${KILIX_LAND_DESKTOP_CONFIG_HOME:-}"
KILIX_LAND_DESKTOP_EXTERNAL_APPS="${KILIX_LAND_DESKTOP_EXTERNAL_APPS:-}"
KILIX_LAND_DESKTOP_AUDIO="${KILIX_LAND_DESKTOP_AUDIO:-}"
BUILD_KILIX_FORK="${PLEBIAN_OS_BUILD_KILIX_FORK:-1}"
KILIX_GO_MIN_VERSION="${PLEBIAN_OS_KILIX_GO_MIN_VERSION:-1.26}"
KILIX_GO_VERSION="${PLEBIAN_OS_KILIX_GO_VERSION:-}"
KILIX_GO_DEBIAN_VERSION="${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}"
KILIX_GO_SHA256_AMD64="${PLEBIAN_OS_KILIX_GO_SHA256_AMD64:-}"
KILIX_GO_SHA256_ARM64="${PLEBIAN_OS_KILIX_GO_SHA256_ARM64:-}"
# Exact Debian Go package files and their fallback sources; empty without Debian Go.
PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE:-}"
PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES:-}"
PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256:-}"
PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE="${PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE:-}"
PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES="${PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES:-}"
PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256="${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:-}"
PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT="${PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT:-}"
PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL="${PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL:-}"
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
# Neuronte: the desktop faces Kilix 95 reads from $GPU_TERMINAL_SOURCE_HOME/neuronte.
NEURONTE_REPO="${NEURONTE_REPO:-https://github.com/itsmygithubacct/neuronte-v2.git}"
NEURONTE_REF="${NEURONTE_REF:-}"
# Plebian-OS layer itself: where the provisioner/update-helper/deps script come
# from, so `plebian-os-update` can refresh the OS layer (not just pleb/kilix).
PLEBIAN_OS_REPO="${PLEBIAN_OS_REPO:-https://github.com/itsmygithubacct/plebian-os.git}"
PLEBIAN_OS_BRANCH="${PLEBIAN_OS_BRANCH:-}"     # empty = repo default
PLEBIAN_OS_REF="${PLEBIAN_OS_REF:-}"           # optional exact commit/tag
# The exact release tag (v<x.y.z> or v<x.y.z>-rcN) and tag object an image was
# built from, or that the last closure selection resolved. Empty when unknown.
PLEBIAN_OS_RELEASE_TAG="${PLEBIAN_OS_RELEASE_TAG:-}"
PLEBIAN_OS_RELEASE_TAG_OBJECT="${PLEBIAN_OS_RELEASE_TAG_OBJECT:-}"
PLEBIAN_OS_DIR="${PLEBIAN_OS_DIR:-}"           # default after target user is known
PLEBIAN_OS_VERSION="${PLEBIAN_OS_VERSION:-}"   # resolved from the VERSION file below if empty
PLEBIAN_OS_RELEASE="${PLEBIAN_OS_RELEASE:-}"
PLEBIAN_OS_RELEASE_MODE="${PLEBIAN_OS_RELEASE_MODE:-0}"
# Held from configure_apt_snapshot through cleanup. install-deps reuses it,
# Qt and mpv inherit it, and the final record copies its indexes.
PROVISION_RELEASE_APT_CONFIG=""
# Read indirectly by restore_persisted_policy through PERSISTED_POLICY.
# shellcheck disable=SC2034
PLEBIAN_OS_APT_SNAPSHOT_EXPLICIT="${PLEBIAN_OS_APT_SNAPSHOT+1}"
PLEBIAN_OS_APT_SNAPSHOT="${PLEBIAN_OS_APT_SNAPSHOT:-}" # empty = live Debian; timestamp = reproducible apt
INSTALL_UV="${PLEBIAN_OS_INSTALL_UV:-0}"
# Read indirectly by restore_persisted_policy through PERSISTED_POLICY.
# shellcheck disable=SC2034
INSTALL_UV_EXPLICIT="${PLEBIAN_OS_INSTALL_UV:+1}"
# Release mode always implies this apt lifecycle. A non-release image, such as
# the instrumented acceptance derivative, opts into the same one here so the
# installed security policy it verifies is the one a release installs.
LIVE_SECURITY_UPDATES="${PLEBIAN_OS_LIVE_SECURITY_UPDATES:-0}"
# Read indirectly by restore_persisted_policy through PERSISTED_POLICY.
# shellcheck disable=SC2034
LIVE_SECURITY_UPDATES_EXPLICIT="${PLEBIAN_OS_LIVE_SECURITY_UPDATES:+1}"
UV_VERSION_PIN="${PLEBIAN_OS_UV_VERSION:-}"
UV_INSTALLER_SHA256="${PLEBIAN_OS_UV_INSTALLER_SHA256:-}"
UV_INSTALLER_MAX_BYTES="${PLEBIAN_OS_UV_INSTALLER_MAX_BYTES:-}"
# The apt root is overridable only to exercise snapshot transactions in an
# isolated test tree. Production and firstboot leave it at /etc.
APT_ETC_ROOT="${PLEBIAN_OS_APT_ETC_ROOT:-/etc}"
# A recorded install closure ends a release machine's install phase: from then
# on its apt sources track live Debian rather than the install snapshot.
APT_INSTALL_RECORD=/var/lib/plebian-os/versions.env
# Seconds to wait for another apt source transaction; tests shorten it.
APT_SOURCES_LOCK_TIMEOUT=300
APT_PROVENANCE_PHASE=lifetime
RECONCILE_APT_ONLY=0
PLEB_DIR="${PLEB_DIR:-}"                       # defaults after target user is known
KILIX_DIR="${KILIX_DIR:-}"                     # default after target user is known
KILIX95_DIR="${KILIX95_DIR:-}"                 # default after target user is known
KILIX_CAP_DIR="${KILIX_CAP_DIR:-}"              # default after target user is known
KILIX_TUI_UTILS_DIR="${KILIX_TUI_UTILS_DIR:-}"  # default after target user is known
KILIX_LAND_DESKTOP_DIR="${KILIX_LAND_DESKTOP_DIR:-}" # default after target user is known
KIOSK="${PLEBIAN_OS_KIOSK:-0}"                 # 1 = autologin straight into Pleb
KIOSK_EXPLICIT="${PLEBIAN_OS_KIOSK:+1}"
NOPASSWD_SUDO="${PLEBIAN_OS_NOPASSWD_SUDO:-0}" # 1 = passwordless sudo for the user
NOPASSWD_SUDO_EXPLICIT="${PLEBIAN_OS_NOPASSWD_SUDO:+1}"
DESKTOP="${PLEBIAN_OS_DESKTOP:-1}"             # 1 = desktop provider in Kilix page 1
DESKTOP_EXPLICIT="${PLEBIAN_OS_DESKTOP:+1}"
PLEB_WM="${PLEB_WM:-}"                         # empty = keep an existing pin, else openbox
KILIX_RUN_ALIASES="${KILIX_RUN_ALIASES:-}"     # empty = keep an existing pin, else 1
TARGET_USER="${PLEBIAN_OS_USER:-}"             # empty = DI record, then unique regular-user fallback
TARGET_USER_EXPLICIT="${PLEBIAN_OS_USER:+1}"
INSTALLED_USER_RECORD="${PLEBIAN_OS_INSTALLED_USER_RECORD:-/etc/plebian-os/installed-user}"
IDENTITY_PROFILE_RECORD="${PLEBIAN_OS_IDENTITY_PROFILE_RECORD:-/etc/plebian-os/identity-profile}"
DRY_RUN=0
PACKAGED_PLEB=0
PACKAGED_VOICE_BUNDLE=""
# Where the kilix package keeps its program files. Fixed; not taken from the environment.
PACKAGED_KILIX_HOME=/usr/share/kilix
PACKAGED_KILIX95_HOME=/usr/share/kilix-95
PLEB_BRANCH_EXPLICIT=0                         # 1 = --branch given on the command line

# Stable, distribution-owned wallpaper path shared by the builtin Kilix desktop
# and the external Kilix 95 provider.  Keep this checksum in sync with the
# tracked asset: firstboot and in-repo bootstrap fail closed rather than seed a
# desktop state that points at missing or substituted artwork.
DESKTOP_WALLPAPER_DST=$PLEBIAN_OS_DATADIR/wallpapers/plebian-os.png
DESKTOP_WALLPAPER_SHA256=8291496ec91ba107537a2649458bc167e2a6c8700504a1e019ae4563ae5625da
DESKTOP_WALLPAPER_MAX_BYTES=$((32 * 1024 * 1024))
VERSION_MARKER_DST=$PLEBIAN_OS_DATADIR/VERSION
LIGHTDM_GREETER_CONFIG_DST=/etc/lightdm/lightdm-gtk-greeter.conf.d/50-plebian-os.conf
LIGHTDM_GREETER_CONFIG_SHA256=4c888bb55fbd2e0d8ae60f8cca06bb606879fb3168168174156d0952a931564b
INSTALLER_ATTRIBUTION_DST=$PLEBIAN_OS_NOTICEDIR/installer/ATTRIBUTION.md
INSTALLER_ATTRIBUTION_SHA256=3503192cf57c91e7f6ebc9fe9e0b3109e84ff5ce850abab4991cdd0c2e39ad35
GPL2_LICENSE_DST=$PLEBIAN_OS_NOTICEDIR/COPYING.GPL-2
GPL2_LICENSE_SHA256=8177f97513213526df2cf6184d8ff986c675afb514d4e68a404010521b880643
ARTWORK_NOTICE_MAX_BYTES=$((1024 * 1024))

# Where this script lives (deployed as $PLEBIAN_OS_SBINDIR/plebian-os-provision, or
# run in-repo from provision/). The runtime dependency set now lives beside us
# in install-deps.sh (deployed as plebian-os-install-deps) — the single source
# of truth — which step 1 below calls.
SELF_DIR="$(cd "$(dirname "$0")" && pwd)"

# Release version: prefer an explicit env (the builders bake it into
# /etc/default/plebian-os); otherwise read the VERSION file shipped beside us.
if [ -z "$PLEBIAN_OS_VERSION" ]; then
    for _vf in "$SELF_DIR/../VERSION" "$SELF_DIR/VERSION" $PLEBIAN_OS_DATADIR/VERSION; do
        [ -r "$_vf" ] && { PLEBIAN_OS_VERSION="$(cat "$_vf" 2>/dev/null)"; break; }
    done
fi
# A failed or not-yet-completed firstboot can still leave the immutable ISO
# provenance available before the installed VERSION marker exists. Read only
# the version field as inert data; never source the provenance file.
if [ -z "$PLEBIAN_OS_VERSION" ] && [ -r /etc/plebian-os/build-info.env ]; then
    _build_info_version="$(
        sed -n 's/^PLEBIAN_OS_VERSION=//p' /etc/plebian-os/build-info.env 2>/dev/null
    )"
    if [[ "$_build_info_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]]; then
        PLEBIAN_OS_VERSION="$_build_info_version"
    fi
fi
: "${PLEBIAN_OS_VERSION:=unknown}"

usage() {
    sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'
    cat <<EOF

Usage: $0 [--user NAME] [--kiosk] [--nopasswd-sudo] [--desktop|--no-desktop] [--branch REF] [--ollama-carrier PATH] [--dry-run]
  --user NAME    provision for this user (default: recorded Debian Installer account)
  --kiosk        enable autologin straight into Pleb (no greeter)
  --nopasswd-sudo grant the target user passwordless sudo
  --desktop      load the configured desktop provider in Kilix page 1 (default)
  --no-desktop   load a shell in the first screen-filling Kilix page
  --branch REF   pleb branch/tag to clone (default: repo default)
  --ollama-carrier PATH  use the selected release's local Ollama asset (no download)
  --dry-run      print what would happen; change nothing
  --reconcile-apt-sources internal: called by plebian-os-update after a committed update
  --version      print the Plebian-OS version and exit
EOF
}

log()  { printf '\033[1;36m[plebian-os]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[plebian-os]\033[0m %s\n' "$*" >&2; }

# Drop a private Waydroid stage and any unpublished destination temps. Safe to
# call more than once. die and cleanup both use it so a failed first boot does
# not leave a temp that makes the transaction rmdir return 70.
#
# Only a path this run recorded is removed. The record is cleared at startup,
# so a name inherited from the environment is not a record.
waydroid_remove_recorded_publish_temp() {
    local path="$1" base parent recorded
    [ -n "$path" ] || return 0
    case "$path" in
        *$'\n'*|*$'\r'*) return 0 ;;
    esac
    recorded="${WAYDROID_RECORDED_PUBLISH_TEMPS:-}"
    case $'\n'"$recorded"$'\n' in
        *$'\n'"$path"$'\n'*) ;;
        *) return 0 ;;
    esac
    parent="${path%/*}"
    [ -n "${WAYDROID_RECORDED_PUBLISH_DIR:-}" ] || return 0
    [ "$parent" = "$WAYDROID_RECORDED_PUBLISH_DIR" ] || return 0
    base="${path##*/}"
    case "$base" in
        ".plebian-os-waydroid-setup.plebian-os-new.$$"|\
        ".waydroid-closure.env.plebian-os-new.$$"|\
        ".waydroid-closure.sha256.plebian-os-new.$$")
            ;;
        *) return 0 ;;
    esac
    [ -f "$path" ] && [ ! -L "$path" ] || return 0
    rm -f -- "$path" || true
}

waydroid_remove_recorded_private_stage() {
    local stage="${WAYDROID_PRIVATE_STAGE:-}" base parent
    [ -n "$stage" ] || return 0
    [ "$stage" = "${WAYDROID_RECORDED_PRIVATE_STAGE:-}" ] || return 0
    case "$stage" in
        *$'\n'*|*$'\r'*) return 0 ;;
    esac
    base="${stage##*/}"
    parent="${stage%/*}"
    [[ "$base" =~ ^plebian-os-waydroid\.[A-Za-z0-9]{6}$ ]] || return 0
    [ -n "${WAYDROID_RECORDED_STAGE_PARENT:-}" ] || return 0
    [ "$parent" = "$WAYDROID_RECORDED_STAGE_PARENT" ] || return 0
    [ "$stage" = "$parent/$base" ] || return 0
    [ -d "$stage" ] && [ ! -L "$stage" ] || return 0
    rm -rf -- "$stage" || true
}

waydroid_release_private_stage() {
    local path
    if [ -n "${WAYDROID_PUBLISH_TEMPS:-}" ]; then
        while IFS= read -r path; do
            [ -z "$path" ] || waydroid_remove_recorded_publish_temp "$path"
        done <<<"$WAYDROID_PUBLISH_TEMPS"
    fi
    WAYDROID_PUBLISH_TEMPS=""
    WAYDROID_RECORDED_PUBLISH_TEMPS=""
    WAYDROID_RECORDED_PUBLISH_DIR=""
    if [ -n "${WAYDROID_PRIVATE_STAGE:-}" ]; then
        waydroid_remove_recorded_private_stage
    fi
    WAYDROID_PRIVATE_STAGE=""
    WAYDROID_RECORDED_PRIVATE_STAGE=""
    WAYDROID_RECORDED_STAGE_PARENT=""
}

die() {
    waydroid_release_private_stage || true
    printf '\033[1;31m[plebian-os] %s\033[0m\n' "$*" >&2
    exit 1
}

PLEBIAN_OS_OLLAMA_CARRIER_ARG=""
OLLAMA_PREFLIGHT_SKIP=0
scan_ollama_carrier_arguments() {
    local argument
    while [ "$#" -gt 0 ]; do
        argument="$1"
        case "$argument" in
            --ollama-carrier)
                [ "$#" -ge 2 ] || die "--ollama-carrier requires a local archive path"
                [ -n "$2" ] || die "--ollama-carrier requires a local archive path"
                [ -z "$PLEBIAN_OS_OLLAMA_CARRIER_ARG" ] \
                    || die "--ollama-carrier may be supplied only once"
                PLEBIAN_OS_OLLAMA_CARRIER_ARG="$2"
                shift 2
                ;;
            --dry-run) DRY_RUN=1; shift ;;
            --help|-h|--version|--reconcile-apt-sources)
                OLLAMA_PREFLIGHT_SKIP=1
                shift
                ;;
            *) shift ;;
        esac
    done
}

# Numeric OS versions select manifests; source tags (including RC tags) do not.
# Keep this policy identical in remaster and provision (covered by tests).
ollama_carrier_required() {
    local version="$1"
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        || { echo "invalid Ollama release version: $version" >&2; exit 1; }
    command -v awk >/dev/null 2>&1 \
        || { echo "required preflight tool missing: awk" >&2; exit 1; }
    awk -v version="$version" 'BEGIN {
        split(version, v, ".")
        exit !(v[1] + 0 > 0 || v[2] + 0 > 2 || (v[2] + 0 == 2 && v[3] + 0 >= 2))
    }'
}

# The carried Ollama runtime is an amd64 build. Other architectures have none
# to install, so their first boot and updates skip it.
ollama_carrier_applies() {
    local arch
    ollama_carrier_required "$1" || return 1
    command -v dpkg >/dev/null 2>&1 \
        || { echo "required preflight tool missing: dpkg" >&2; exit 1; }
    arch="$(dpkg --print-architecture)" && [ -n "$arch" ] \
        || { echo "could not read the system architecture" >&2; exit 1; }
    [ "$arch" = amd64 ] && return 0
    if [ "${OLLAMA_SKIP_SAID:-0}" = 0 ]; then
        echo "the release's Ollama runtime is for amd64 only; skipping it on $arch"
        OLLAMA_SKIP_SAID=1
    fi
    return 1
}

# The one download location a release manifest may name for the carrier: a
# Plebian-OS release asset whose file name is the pinned runtime generation.
OLLAMA_CARRIER_URL_PATTERN='^https://github\.com/itsmygithubacct/plebian-os/releases/download/[A-Za-z0-9._-]+/ollama-(0\.32\.14-kilix-unix-vulkan-r1|0\.40\.16-kilix-unix-vulkan-amd64-r1)\.tar\.xz$'

# Print the manifest's carrier URL; fail unless there is exactly one line and
# it names the canonical release asset.
ollama_carrier_url_from_manifest() {
    local manifest="$1" count url
    count="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL" { n++ } END { print n + 0 }' "$manifest")" \
        || return 1
    [ "$count" = 1 ] || return 1
    url="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL" { print substr($0, index($0, "=") + 1) }' "$manifest")" \
        || return 1
    [[ "$url" =~ $OLLAMA_CARRIER_URL_PATTERN ]] || return 1
    printf '%s\n' "$url"
}

ollama_carrier_generation_from_manifest() {
    local url generation=ollama-0.32.14-kilix-unix-vulkan-r1
    if url="$(ollama_carrier_url_from_manifest "$1")"; then
        generation="${url##*/}"
        generation="${generation%.tar.xz}"
    fi
    printf '%s\n' "$generation"
}

# The 0.2.2 Ollama runtime is mandatory and offline. Resolve and verify its
# release inputs before the log file, apt, users, services, or checkouts change.
ollama_carrier_receipt_matches_manifest() {
    local receipt="$1" manifest="$2" metadata
    local expected_bytes expected_digest receipt_bytes receipt_digest
    local schema runtime service active weights expected_runtime
    [ -f "$receipt" ] && [ ! -L "$receipt" ] || return 1
    metadata="$(stat -c '%u:%a:%h' -- "$receipt" 2>/dev/null)" || return 1
    [ "$metadata" = 0:644:1 ] || return 1

    expected_bytes="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$manifest")"
    expected_digest="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$manifest")"
    receipt_bytes="$(awk -F= '$1 == "carrier_bytes" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"
    receipt_digest="$(awk -F= '$1 == "carrier_sha256" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"
    schema="$(awk -F= '$1 == "schema" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"
    runtime="$(awk -F= '$1 == "runtime" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"
    service="$(awk -F= '$1 == "service" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"
    active="$(awk -F= '$1 == "service_active" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"
    weights="$(awk -F= '$1 == "model_weights_carried" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$receipt")"

    expected_runtime="$(ollama_carrier_generation_from_manifest "$manifest")"
    [[ "$expected_bytes" =~ ^[1-9][0-9]*$ ]] \
        && [[ "$expected_digest" =~ ^[0-9a-f]{64}$ ]] \
        && [ "$receipt_bytes" = "$expected_bytes" ] \
        && [ "$receipt_digest" = "$expected_digest" ] \
        && [ "$schema" = plebian.ollama-runtime-carrier-install/v1 ] \
        && [ "$runtime" = "$expected_runtime" ] \
        && [ "$service" = plebian-os-ollama.service ] \
        && [ "$active" = yes ] \
        && [ "$weights" = false ]
}

ollama_verify_carrier_pins() {
    local manifest="$1" carrier="$2" label="$3"
    local bytes_count digest_count expected_bytes expected_digest
    local actual_bytes actual_digest_output actual_digest

    bytes_count="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES" { n++ } END { print n + 0 }' "$manifest")"
    [ "$bytes_count" = 1 ] \
        || die "$PLEBIAN_OS_VERSION release manifest must contain exactly one PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES entry"
    expected_bytes="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES" { value=substr($0, index($0, "=") + 1) } END { print value }' "$manifest")"
    [[ "$expected_bytes" =~ ^[0-9]+$ ]] \
        || die "$PLEBIAN_OS_VERSION release manifest carrier byte count must be decimal"

    digest_count="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256" { n++ } END { print n + 0 }' "$manifest")"
    [ "$digest_count" = 1 ] \
        || die "$PLEBIAN_OS_VERSION release manifest must contain exactly one PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256 entry"
    expected_digest="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256" { value=substr($0, index($0, "=") + 1) } END { print value }' "$manifest")"
    [[ "$expected_digest" =~ ^[0-9a-f]{64}$ ]] \
        || die "$PLEBIAN_OS_VERSION release manifest carrier SHA-256 must be 64 lowercase hexadecimal characters"

    [ -f "$carrier" ] && [ ! -L "$carrier" ] \
        || die "$label is not a regular non-symlink file: $carrier"
    actual_bytes="$(stat -c '%s' -- "$carrier" 2>/dev/null)" \
        || die "could not inspect $label size: $carrier"
    [[ "$actual_bytes" =~ ^[0-9]+$ ]] \
        || die "could not read $label size: $carrier"
    [ "$actual_bytes" = "$expected_bytes" ] \
        || die "$label size does not match the $PLEBIAN_OS_VERSION release manifest: $carrier"

    # Hash the file on stdin. GNU sha256sum prefixes the line with '\' when
    # the name contains a backslash or a newline, and a split on the first
    # space then treats that marker as part of the digest. A standalone path
    # was refused before any change for that reason alone. Spaces, quotes and
    # '$' stay in the name, which this check does not parse. A NUL cannot
    # travel in an argument or in the environment, so this interface cannot
    # name a path that contains one.
    actual_digest_output="$(sha256sum < "$carrier" 2>/dev/null)" \
        || die "could not calculate $label SHA-256: $carrier"
    actual_digest="${actual_digest_output%% *}"
    [[ "$actual_digest" =~ ^[0-9a-f]{64}$ ]] \
        || die "could not read $label SHA-256: $carrier"
    [ "$actual_digest" = "$expected_digest" ] \
        || die "$label SHA-256 does not match the $PLEBIAN_OS_VERSION release manifest: $carrier"
}

# Succeed when the manifest selects the runtime that the image package supplies
# and that package's files verify. The service, its account and the receipt may
# not exist yet: the install step creates them, and needs no archive.
ollama_packaged_runtime_ready() {
    local installer="$1" manifest="$2" generation
    generation="$(ollama_carrier_generation_from_manifest "$manifest")"
    [ "$generation" = ollama-0.40.16-kilix-unix-vulkan-amd64-r1 ] || return 1
    [ "$(python3 "$installer" --verify-package 2>/dev/null)" = "$generation" ]
}

# Return success only when provisioning needs no archive: the image package
# supplies the runtime, or the install step can take its installed-runtime
# fast path. A missing Python interpreter or any mismatch leaves the caller to
# report the ordinary missing-carrier error.
ollama_installed_runtime_matches_manifest() {
    local manifest="$1"
    local installed_helper=$PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    local source_helper="$SELF_DIR/plebian-os-install-kilix-ollama-runtime"
    local receipt=/var/lib/plebian-os/ollama-runtime-carrier.receipt
    local helper_metadata

    OLLAMA_PREFLIGHT_RETRY_REASON="installed runtime helper is missing or unsafe"
    [ -f "$source_helper" ] && [ ! -L "$source_helper" ] && [ -x "$source_helper" ] \
        || return 1
    [ -f "$installed_helper" ] && [ ! -L "$installed_helper" ] && [ -x "$installed_helper" ] \
        || return 1
    helper_metadata="$(stat -c '%u:%a:%h' -- "$installed_helper" 2>/dev/null)" \
        || return 1
    [ "$helper_metadata" = 0:755:1 ] || return 1
    command -v cmp >/dev/null 2>&1 \
        || die "required preflight tool missing: cmp"
    cmp -s -- "$installed_helper" "$source_helper" \
        || { OLLAMA_PREFLIGHT_RETRY_REASON="installed runtime helper differs from the release payload"; return 1; }

    if ! command -v python3 >/dev/null 2>&1; then
        OLLAMA_PREFLIGHT_RETRY_REASON="python3 is unavailable to verify the installed runtime"
        return 1
    fi
    if ollama_packaged_runtime_ready "$installed_helper" "$manifest"; then
        OLLAMA_PREFLIGHT_RETRY_REASON=""
        return 0
    fi
    if ! python3 "$installed_helper" --verify >/dev/null 2>&1; then
        OLLAMA_PREFLIGHT_RETRY_REASON="installed Ollama runtime verification failed"
        return 1
    fi
    if ! ollama_carrier_receipt_matches_manifest "$receipt" "$manifest"; then
        OLLAMA_PREFLIGHT_RETRY_REASON="installed Ollama carrier receipt does not match the selected manifest"
        return 1
    fi
    OLLAMA_PREFLIGHT_RETRY_REASON=""
    return 0
}

preflight_ollama_carrier() {
    ollama_carrier_applies "$PLEBIAN_OS_VERSION" || return 0
    # The release manifest is a small installed file. The tar.xz is payload
    # bytes. They no longer share a directory, so each side is checked and
    # created on its own.
    local manifest_dir="$PLEBIAN_OS_DATADIR"
    local carrier_dir="$PLEBIAN_OS_PAYLOADDIR"
    local manifest_target="$manifest_dir/ollama-release.env"
    # Older 0.2.2 installations carried this exact name. Never use it for a
    # maintenance or newer release, or to bypass a present selected manifest.
    if [ "$PLEBIAN_OS_VERSION" = 0.2.2 ] && [ ! -e "$manifest_target" ] \
        && [ ! -L "$manifest_target" ] && [ -e "$manifest_dir/0.2.2.env" ]; then
        manifest_target="$manifest_dir/0.2.2.env"
    fi
    local carrier_target="$carrier_dir/ollama-runtime-carrier.tar.xz"
    local checkout_manifest="$SELF_DIR/../releases/$PLEBIAN_OS_VERSION.env"
    local cli_carrier="${PLEBIAN_OS_OLLAMA_CARRIER_ARG:-}"
    local env_carrier="${PLEBIAN_OS_OLLAMA_CARRIER:-}"
    local manifest_source="" carrier_source=""
    local staged_manifest_present=0 checkout_manifest_present=0
    local manifest_needs_stage=0 carrier_needs_stage=0
    local manifest_count manifest_version metadata cli_real env_real
    local temporary_manifest temporary_carrier

    local required_tool
    for required_tool in awk stat sha256sum; do
        command -v "$required_tool" >/dev/null 2>&1 \
            || die "required preflight tool missing: $required_tool"
    done

    local staging_dir
    for staging_dir in "$manifest_dir" "$carrier_dir"; do
        if [ -e "$staging_dir" ] || [ -L "$staging_dir" ]; then
            [ -d "$staging_dir" ] && [ ! -L "$staging_dir" ] \
                || die "Ollama carrier staging path is not a real directory: $staging_dir"
            metadata="$(stat -c '%u:%a' -- "$staging_dir" 2>/dev/null)" \
                || die "could not inspect Ollama carrier staging directory: $staging_dir"
            [ "$metadata" = 0:755 ] \
                || die "Ollama carrier staging directory must be root-owned mode 0755: $staging_dir"
        fi
    done

    if [ -e "$manifest_target" ] || [ -L "$manifest_target" ]; then
        [ -f "$manifest_target" ] && [ ! -L "$manifest_target" ] \
            || die "staged Ollama release manifest is not a regular file: $manifest_target"
        metadata="$(stat -c '%u:%a:%h' -- "$manifest_target" 2>/dev/null)" \
            || die "could not inspect staged Ollama release manifest: $manifest_target"
        [ "$metadata" = 0:644:1 ] \
            || die "staged Ollama release manifest must be root-owned mode 0644: $manifest_target"
        staged_manifest_present=1
    fi

    if [ -e "$checkout_manifest" ] || [ -L "$checkout_manifest" ]; then
        [ -f "$checkout_manifest" ] && [ ! -L "$checkout_manifest" ] \
            || die "checkout Ollama release manifest is not a regular file: $checkout_manifest"
        checkout_manifest_present=1
    fi
    if [ "$staged_manifest_present" = 1 ] && [ "$checkout_manifest_present" = 1 ]; then
        command -v cmp >/dev/null 2>&1 \
            || die "required preflight tool missing: cmp"
        cmp -s -- "$manifest_target" "$checkout_manifest" \
            || die "staged and checkout $PLEBIAN_OS_VERSION release manifests differ"
    fi
    if [ "$staged_manifest_present" = 1 ]; then
        manifest_source="$manifest_target"
    elif [ "$checkout_manifest_present" = 1 ]; then
        manifest_source="$checkout_manifest"
        manifest_needs_stage=1
    else
        die "$PLEBIAN_OS_VERSION Ollama release manifest is missing; provide the source checkout's releases/$PLEBIAN_OS_VERSION.env"
    fi

    manifest_count="$(awk -F= '$1 == "PLEBIAN_OS_VERSION" { count++ } END { print count + 0 }' "$manifest_source")"
    manifest_version="$(awk -F= '$1 == "PLEBIAN_OS_VERSION" { value=substr($0, index($0, "=") + 1) } END { print value }' "$manifest_source")"
    [ "$manifest_count" = 1 ] && [ "$manifest_version" = "$PLEBIAN_OS_VERSION" ] \
        || die "Ollama release manifest version does not match PLEBIAN_OS_VERSION=$PLEBIAN_OS_VERSION"

    if [ -n "$cli_carrier" ] && [ -n "$env_carrier" ]; then
        command -v readlink >/dev/null 2>&1 \
            || die "required preflight tool missing: readlink"
        [ -f "$cli_carrier" ] && [ ! -L "$cli_carrier" ] \
            || die "--ollama-carrier is not a regular non-symlink file: $cli_carrier"
        [ -f "$env_carrier" ] && [ ! -L "$env_carrier" ] \
            || die "PLEBIAN_OS_OLLAMA_CARRIER is not a regular non-symlink file: $env_carrier"
        # readlink's ordinary newline delimiter cannot survive a name that
        # itself ends in a newline. NUL-delimited output keeps every byte the
        # argument or the environment was able to carry.
        cli_real=""
        IFS= read -r -d '' cli_real < <(readlink -e -z -- "$cli_carrier") \
            || die "could not resolve --ollama-carrier path: $cli_carrier"
        env_real=""
        IFS= read -r -d '' env_real < <(readlink -e -z -- "$env_carrier") \
            || die "could not resolve PLEBIAN_OS_OLLAMA_CARRIER path: $env_carrier"
        [ "$cli_real" = "$env_real" ] \
            || die "--ollama-carrier and PLEBIAN_OS_OLLAMA_CARRIER name different files"
        carrier_source="$cli_real"
    elif [ -n "$cli_carrier" ]; then
        carrier_source="$cli_carrier"
    elif [ -n "$env_carrier" ]; then
        carrier_source="$env_carrier"
    elif [ -e "$carrier_target" ] || [ -L "$carrier_target" ]; then
        carrier_source="$carrier_target"
    else
        if ! ollama_installed_runtime_matches_manifest "$manifest_source"; then
            local carrier_url carrier_file=""
            if carrier_url="$(ollama_carrier_url_from_manifest "$manifest_source")"; then
                carrier_file="${carrier_url##*/}"
            elif [ "$PLEBIAN_OS_VERSION" = 0.2.2 ]; then
                # The original 0.2.2 manifest predates the carrier URL.
                carrier_file=ollama-0.32.14-kilix-unix-vulkan-r1.tar.xz
            fi
            die "$PLEBIAN_OS_VERSION Ollama carrier is missing; supply the offline $PLEBIAN_OS_VERSION release asset${carrier_file:+ $carrier_file} with --ollama-carrier PATH or PLEBIAN_OS_OLLAMA_CARRIER=PATH${OLLAMA_PREFLIGHT_RETRY_REASON:+; carrier-free retry rejected: $OLLAMA_PREFLIGHT_RETRY_REASON}"
        fi
    fi
    if [ -n "$carrier_source" ]; then
        ollama_verify_carrier_pins "$manifest_source" "$carrier_source" "Ollama carrier"
    fi

    if [ -n "$carrier_source" ]; then
        if [ -e "$carrier_target" ] || [ -L "$carrier_target" ]; then
            [ -f "$carrier_target" ] && [ ! -L "$carrier_target" ] \
                || die "staged Ollama carrier is not a regular file: $carrier_target"
            metadata="$(stat -c '%u:%a:%h' -- "$carrier_target" 2>/dev/null)" \
                || die "could not inspect staged Ollama carrier: $carrier_target"
            [ "$metadata" = 0:644:1 ] \
                || die "staged Ollama carrier must be root-owned mode 0644: $carrier_target"
            ollama_verify_carrier_pins "$manifest_source" "$carrier_target" "staged Ollama carrier"
        else
            carrier_needs_stage=1
        fi
    fi

    if [ "$DRY_RUN" = 1 ]; then
        if [ -n "$carrier_source" ]; then
            log "offline Ollama carrier preflight passed for release $PLEBIAN_OS_VERSION"
        else
            log "the verified installed Ollama runtime for release $PLEBIAN_OS_VERSION needs no separate archive"
        fi
        echo "    + verify release manifest: $manifest_source"
        if [ -n "$carrier_source" ]; then
            echo "    + verify carrier: $carrier_source"
        else
            echo "    + verify the installed runtime; no archive is required"
        fi
        [ "$manifest_needs_stage" = 1 ] \
            && echo "    + stage release manifest as root:root mode 0644 at $manifest_target"
        [ "$carrier_needs_stage" = 1 ] \
            && echo "    + stage carrier as root:root mode 0644 at $carrier_target"
        return 0
    fi

    for required_tool in install mktemp mv rm; do
        command -v "$required_tool" >/dev/null 2>&1 \
            || die "required preflight tool missing: $required_tool"
    done

    if [ "$manifest_needs_stage" = 1 ]; then
        install -d -o root -g root -m 0755 "$manifest_dir" \
            || die "could not create Ollama carrier staging directory"
        temporary_manifest="$(mktemp "$manifest_dir/.ollama-release.env.XXXXXX")" \
            || die "could not stage the $PLEBIAN_OS_VERSION release manifest"
        if ! install -o root -g root -m 0644 -- "$manifest_source" "$temporary_manifest" \
            || ! mv -fT -- "$temporary_manifest" "$manifest_target"; then
            rm -f -- "$temporary_manifest"
            die "could not install the $PLEBIAN_OS_VERSION release manifest"
        fi
    fi
    if [ "$carrier_needs_stage" = 1 ]; then
        install -d -o root -g root -m 0755 "$carrier_dir" \
            || die "could not create Ollama carrier staging directory"
        temporary_carrier="$(mktemp "$carrier_dir/.ollama-runtime-carrier.XXXXXX")" \
            || die "could not stage the $PLEBIAN_OS_VERSION Ollama carrier"
        if ! install -o root -g root -m 0644 -- "$carrier_source" "$temporary_carrier" \
            || ! mv -fT -- "$temporary_carrier" "$carrier_target"; then
            rm -f -- "$temporary_carrier"
            die "could not install the $PLEBIAN_OS_VERSION Ollama carrier"
        fi
    fi

    [ -f "$manifest_target" ] && [ ! -L "$manifest_target" ] \
        && [ "$(stat -c '%u:%a:%h' -- "$manifest_target")" = 0:644:1 ] \
        || die "staged $PLEBIAN_OS_VERSION release manifest is not a root-owned regular mode-0644 file"
    if [ -n "$carrier_source" ]; then
        [ -f "$carrier_target" ] && [ ! -L "$carrier_target" ] \
            && [ "$(stat -c '%u:%a:%h' -- "$carrier_target")" = 0:644:1 ] \
            || die "staged $PLEBIAN_OS_VERSION Ollama carrier is not a root-owned regular mode-0644 file"
        ollama_verify_carrier_pins "$manifest_target" "$carrier_target" "staged Ollama carrier"
        log "offline Ollama carrier and release manifest are ready before provisioning changes"
    else
        log "the verified installed Ollama runtime needs no separate archive"
    fi
}

scan_ollama_carrier_arguments "$@"
if [ "$OLLAMA_PREFLIGHT_SKIP" = 0 ] \
    && [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" != 1 ] \
    && ollama_carrier_applies "$PLEBIAN_OS_VERSION"; then
    preflight_ollama_carrier
fi

# Keep a copy of this script's own output where it cannot be lost.
#
# Measured on two independently installed machines: a failed first boot leaves
# 1517 journal lines for plebian-os-firstboot.service containing *zero* of this
# script's messages, while its children's output (git, pleb, the Kilix build)
# comes through normally. The line naming the cause is among the missing ones,
# so an operator is left with `status=1/FAILURE` and nothing to act on. The one
# real blocker in the 0.2.1 candidate -- `kilix reports '0.2.0', expected
# exactly '0.2.1'` -- was recoverable only by re-running this script by hand
# with the unit's EnvironmentFile loaded and stdout redirected to a file.
#
# Rather than depend on why the journal loses it, write our own copy. Appended,
# not truncated, because the retry runner makes three attempts and the first
# failure is usually the informative one.
#
# Not in library-only mode: that is someone sourcing these functions — a test,
# the image's acceptance check, or plebian-os-update re-running the audio
# hold-off — and nothing is being provisioned. Opening the log there would
# write a false "plebian-os-provision starting" banner into it on every update
# and tee an unrelated step's output after it.
PROVISION_LOG="${PLEBIAN_OS_PROVISION_LOG:-/var/log/plebian-os-provision.log}"
if [ "${PLEBIAN_OS_PROVISION_LOG_ACTIVE:-0}" != 1 ] \
    && [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" != 1 ] \
    && [ "$DRY_RUN" != 1 ] \
    && mkdir -p -- "$(dirname "$PROVISION_LOG")" 2>/dev/null \
    && touch -- "$PROVISION_LOG" 2>/dev/null; then
    chmod 0600 -- "$PROVISION_LOG" 2>/dev/null || true
    printf '\n===== %s plebian-os-provision starting (pid %s) =====\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$$" >>"$PROVISION_LOG" 2>/dev/null || true
    # Marked in the environment so a nested invocation does not tee twice.
    export PLEBIAN_OS_PROVISION_LOG_ACTIVE=1
    # The tee outlives a stop. A TERM sent to the whole process group used to
    # kill it with everything else, and the rollback that followed then wrote
    # into a pipe nobody read: dpkg, removing a package for that rollback, died
    # of SIGPIPE on its first line of output and left dpkg interrupted. Ignoring
    # the stop signals keeps the rollback's output (and its dpkg) alive; tee
    # still ends at end of input, and SIGKILL still ends it.
    exec > >(trap '' INT TERM HUP; exec tee -a -- "$PROVISION_LOG") 2>&1
    log "provisioning output is also being written to $PROVISION_LOG"
fi

# Modern uv binaries append their Rust target triple to `uv --version` (for
# example, `uv 0.12.3 (x86_64-unknown-linux-gnu)`). Keep release provenance
# bound to the exact semantic pin while accepting only that structured suffix.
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
run()  { if [ "$DRY_RUN" = 1 ]; then echo "    + $*"; else "$@"; fi; }

# ── the installed closure ────────────────────────────────────────────────────
# The installed refs live in /etc/pleb/closure.env after 0.2.2 selection, or
# in the legacy /etc/pleb/session.env. Read both in login order so a re-run
# uses the installed closure rather than the image the disk shipped with.
#
# Nothing fed those refs back into a *re-run* of this provisioner. It received
# them only from its environment, and the only thing that ever set that
# environment was plebian-os-firstboot.service via
# EnvironmentFile=/etc/default/plebian-os — a unit gated on
# ConditionPathExists=!/var/lib/plebian-os/provisioned, so it never runs twice.
# A later `sudo plebian-os-provision` — which plebian-os-update recommends for
# OS-layer changes — therefore started with no pins at all and fell through to
# `git pull --ff-only`, which cannot work on the detached HEAD every pinned
# install has. Read the pins back so a re-run reproduces the installed closure.
PLEBIAN_OS_SESSION_ENV="${PLEBIAN_OS_SESSION_ENV:-/etc/pleb/session.env}"
PLEBIAN_OS_CLOSURE_ENV="${PLEBIAN_OS_CLOSURE_ENV:-$(dirname -- "$PLEBIAN_OS_SESSION_ENV")/closure.env}"

# Refuse to source root configuration that a non-root account could have
# written. Mirrors plebian-os-update.sh; both run as root.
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

restore_installed_closure() {
    local key var value state cfg values skip="${1:-}"
    local -a candidates=() restored=() missing=() configs=()
    # Legacy installs keep pins in session.env; the 0.2.2 selector moves them
    # into the adjacent closure.env. Match the login reader's file order.
    for cfg in "$PLEBIAN_OS_SESSION_ENV" "$PLEBIAN_OS_CLOSURE_ENV"; do
        if [ -e "$cfg" ] || [ -L "$cfg" ]; then
            root_config_safe_to_source "$cfg" \
                || die "refusing to source unsafe $cfg as root"
            [ -r "$cfg" ] || die "installed configuration $cfg is not readable"
            configs+=("$cfg")
        fi
    done
    [ "${#configs[@]}" -gt 0 ] || return 0
    # An explicit value from the environment or the command line always wins —
    # that is how a pin is deliberately changed — so only the keys this run was
    # not told about are candidates.
    for key in "${PERSISTED_SESSION_KEYS[@]}"; do
        [ "$key" != "$skip" ] || continue
        [ -z "${PERSISTED_KEY_EXPLICIT[$key]:-}" ] || continue
        candidates+=("$key")
    done
    [ "${#candidates[@]}" -gt 0 ] || return 0
    # session.env assigns only what the environment leaves unset
    # (`if [ -z "${NAME+x}" ]`), and the config block above already set every one
    # of these names to at least the empty string. Unset the candidates and
    # source the file in a subshell, so it can fill them without any of its other
    # assignments reaching this run: the storage paths, the install policy and
    # the window-manager choice stay exactly as resolved here.
    values="$(
        for key in "${candidates[@]}"; do unset "$key"; done
        for cfg in "${configs[@]}"; do
            # shellcheck source=/dev/null
            . "$cfg" >/dev/null 2>&1 || exit 1
        done
        for key in "${candidates[@]}"; do
            printf '%s\t%s\t%s\n' "$key" "${!key+set}" "${!key-}"
        done
    )" || die "could not read the installed closure from ${configs[*]}"
    while IFS=$'\t' read -r key state value; do
        case " ${candidates[*]} " in *" $key "*) ;; *) continue ;; esac
        if [ "$state" != set ]; then
            [ "$key" != PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION ] || continue
            [[ "$key" != PLEBIAN_OS_KILIX_GO_DEB_* ]] || continue
            # A machine installed or selected before 0.2.3 records no release
            # tag. Empty is the honest value: it is not a pin to default.
            [[ "$key" != PLEBIAN_OS_RELEASE_TAG* ]] || continue
            missing+=("$key")
            continue
        fi
        [ -n "$value" ] || [[ "$key" = PLEBIAN_OS_APT_SNAPSHOT || "$key" = PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION || "$key" = PLEBIAN_OS_KILIX_GO_SHA256_* || "$key" = PLEBIAN_OS_KILIX_GO_DEB_* ]] || continue
        # The machine answered for this key, so /etc/default must not answer for
        # it again below, even where the value matches what this run already had.
        PERSISTED_KEY_RESTORED["$key"]=1
        var="${PERSISTED_KEY_VARS[$key]:-$key}"
        [ "${!var-}" != "$value" ] || continue
        declare -g "$var=$value"
        restored+=("$key=$value")
    done <<<"$values"
    if [ "${#restored[@]}" -gt 0 ]; then
        log "restored the installed closure from ${configs[*]}: ${restored[*]}"
    fi
    # A key the machine has no answer for is not a key to quietly default: the
    # built-in fallback would be written back over the pin as if it were one.
    if [ "${#missing[@]}" -gt 0 ]; then
        warn "${configs[*]} records no value for ${#missing[@]} key(s) this run must otherwise default: ${missing[*]}"
        warn "Defaults can apply to unrecorded values. Check the matching release manifest and restore lost settings from a verified backup."
    fi
}

# ── persisted install policy ─────────────────────────────────────────────────
# The session mode, sudo grant and optional components a machine was installed
# with. These are not refs and updates never move them, so they do not belong
# in session.env; they live where firstboot read them —
# EnvironmentFile=/etc/default/plebian-os, written by the image builder.
#
# This script reconciles all of them on every run, and a run that saw none of
# them reconciled to the defaults: a kiosk image re-provisioned with a plain
# `sudo plebian-os-provision` lost its autologin and had its passwordless sudo
# revoked, silently, at the very end. That never surfaced only because the run
# died earlier, on the detached checkout. Read them back so a re-run reproduces
# the install, which is what "idempotent" is supposed to mean here.
#
# Values are matched against a strict pattern and taken as inert data; this
# file is never sourced. An explicit environment value or command-line flag
# still wins — those are how you deliberately change policy.
#
# Some of these keys are release-controlled as well, and for those this file is
# the older witness: it records the install, while a closure selection moves the
# same key in closure.env and never touches /etc/default. The two keys in
# OPERATOR_INSTALL_POLICY_KEYS are different: their manifest values are image
# defaults only, and /etc/default remains authoritative after installation.
PLEBIAN_OS_FIRSTBOOT_ENV="${PLEBIAN_OS_FIRSTBOOT_ENV:-/etc/default/plebian-os}"

# key, the variable it feeds, and the only values accepted for it.
PERSISTED_POLICY=(
    "PLEBIAN_OS_USER"               "TARGET_USER"            '^[a-z][-a-z0-9_]{0,31}$'
    "PLEBIAN_OS_KIOSK"              "KIOSK"                  '^[01]$'
    "PLEBIAN_OS_NOPASSWD_SUDO"      "NOPASSWD_SUDO"          '^[01]$'
    "PLEBIAN_OS_DESKTOP"            "DESKTOP"                '^[01]$'
    "PLEBIAN_OS_INSTALL_UV"         "INSTALL_UV"             '^[01]$'
    "PLEBIAN_OS_INSTALL_VOICE_MODEL" "INSTALL_VOICE_MODEL"   '^[01]$'
    "PLEBIAN_OS_INSTALL_WAYDROID"   "INSTALL_WAYDROID"      '^[01]$'
    "PLEBIAN_OS_APT_SNAPSHOT"       "PLEBIAN_OS_APT_SNAPSHOT" '^([0-9]{8}(T[0-9]{6}Z)?)?$'
    "PLEBIAN_OS_LIVE_SECURITY_UPDATES" "LIVE_SECURITY_UPDATES" '^[01]$'
)

read_firstboot_env_value() {
    local key="$1" value
    value="$(sed -n "s/^[[:space:]]*$key=//p" "$PLEBIAN_OS_FIRSTBOOT_ENV" \
        2>/dev/null | tail -1)" || return 1
    value="${value%\"}"; value="${value#\"}"
    value="${value%\'}"; value="${value#\'}"
    [ -n "$value" ] || {
        [ "$key" = PLEBIAN_OS_APT_SNAPSHOT ] \
            && grep -q "^[[:space:]]*$key=" "$PLEBIAN_OS_FIRSTBOOT_ENV"
    } || return 1
    printf '%s\n' "$value"
}

restore_persisted_policy() {
    local i key var pattern value explicit restored=()
    [ -r "$PLEBIAN_OS_FIRSTBOOT_ENV" ] || return 0
    for ((i = 0; i < ${#PERSISTED_POLICY[@]}; i += 3)); do
        key="${PERSISTED_POLICY[i]}"
        var="${PERSISTED_POLICY[i + 1]}"
        pattern="${PERSISTED_POLICY[i + 2]}"
        explicit="${var}_EXPLICIT"
        [ "${!explicit:-0}" != 1 ] || continue
        [ -z "${PERSISTED_KEY_RESTORED[$key]:-}" ] || continue
        value="$(read_firstboot_env_value "$key")" || continue
        [[ "$value" =~ $pattern ]] || continue
        [ "$value" != "${!var}" ] || continue
        declare -g "$var=$value"
        restored+=("$key=$value")
    done
    [ "${#restored[@]}" -gt 0 ] || return 0
    log "restored install policy from $PLEBIAN_OS_FIRSTBOOT_ENV: ${restored[*]}"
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
    local arch
    arch="$(dpkg --print-architecture)" || return 1
    stage="/var/lib/plebian-os/mpv-runtime/packages/kilix-mpv_${PLEBIAN_OS_MPV_VERSION}_${arch}.deb"
    if [ -f "$stage" ] && [ ! -L "$stage" ]; then
        log "verifying the cached kilix-mpv package against the selected release"
    else
        stage="$(mktemp "$outer/mpv-runtime.XXXXXX")" || return 1
        chmod 0600 -- "$stage" || return 1
        mpv_download_archive "$stage" || return 1
    fi
    # Snapshot packages before installation. The root helper checks held bundle
    # bytes independently; the outer transaction retains the prior packages.
    mpv_runtime_command --snapshot "$PROVISION_ROOT_TRANSACTION_DIR/mpv-runtime" || return 1
    (umask 077; set -C; printf '1\n' >"$outer/mpv-runtime-transaction") || return 1
    MPV_TRANSACTION_STARTED=1
    mpv_runtime_command --install-package "$stage" \
        --sha256 "$PLEBIAN_OS_MPV_SHA256" --bytes "$PLEBIAN_OS_MPV_BYTES" \
        --version "$PLEBIAN_OS_MPV_VERSION" --source-commit "$PLEBIAN_OS_MPV_SOURCE_REF" \
        --launcher-commit "$PLEBIAN_OS_MPV_LAUNCHER_REF"
}

rollback_mpv_runtime_transaction() {
    local snapshot="$PROVISION_ROOT_TRANSACTION_DIR/mpv-runtime"
    [ "$MPV_TRANSACTION_STARTED" = 1 ] || return 0
    [ "$PROVISION_ROOT_TRANSACTION_DIR" != "" ] || return 1
    test -f "$snapshot/SNAPSHOT.json" || return 1
    mpv_runtime_command --restore "$snapshot" || {
        warn "mpv package rollback failed; retaining the current helper and root recovery snapshots"
        return 1
    }
    MPV_TRANSACTION_STARTED=0
}

mpv_runtime_command() {
    if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        if [ -z "${PROVISION_RELEASE_APT_CONFIG:-}" ] || [ -L "$PROVISION_RELEASE_APT_CONFIG" ] \
                || [ ! -f "$PROVISION_RELEASE_APT_CONFIG/apt.conf" ]; then
            warn "release apt configuration is missing; refusing the system apt configuration"
            return 1
        fi
        env PLEBIAN_OS_RELEASE_MODE=1 \
            "PLEBIAN_OS_RELEASE_APT_CONFIG=$PROVISION_RELEASE_APT_CONFIG" \
            $PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime "$@"
        return $?
    fi
    $PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime "$@"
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
    # The bundle is for checkout installs. On a packaged machine the patched Qt
    # libraries are ordinary packages, and plebian-desktop-base ships their pin.
    # The bundle's older build would replace that pin and leave unowned files.
    if packages_provide_pleb_and_kilix; then
        log "apt supplies the Qt libraries on this packaged install; not using the Qt bundle"
        return 0
    fi
    [ "$QT_RUNTIME_TRANSACTION_STARTED" = 0 ] || return 1
    stage="$(mktemp "$outer/qt-runtime.XXXXXX")" || return 1
    chmod 0600 -- "$stage" || return 1
    qt_download_archive "$stage" || return 1
    # Snapshot packages before installation. The root helper checks held bundle
    # bytes independently; the outer transaction retains the prior packages.
    qt_runtime_command --snapshot "$PROVISION_ROOT_TRANSACTION_DIR/qt-runtime" || return 1
    (umask 077; set -C; printf '1\n' >"$outer/qt-runtime-transaction") || return 1
    QT_RUNTIME_TRANSACTION_STARTED=1
    qt_runtime_command --install-bundle "$stage" \
        --sha256 "$PLEBIAN_OS_QT_RUNTIME_SHA256" --bytes "$PLEBIAN_OS_QT_RUNTIME_BYTES" \
        --snapshot-path "$PROVISION_ROOT_TRANSACTION_DIR/qt-runtime"
}

rollback_qt_runtime_transaction() {
    local snapshot="$PROVISION_ROOT_TRANSACTION_DIR/qt-runtime"
    [ "$QT_RUNTIME_TRANSACTION_STARTED" = 1 ] || return 0
    [ "$PROVISION_ROOT_TRANSACTION_DIR" != "" ] || return 1
    test -f "$snapshot/SNAPSHOT.json" || return 1
    qt_runtime_command --restore "$snapshot" || {
        warn "Qt package rollback failed; retaining the current helper and root recovery snapshots"
        return 1
    }
    QT_RUNTIME_TRANSACTION_STARTED=0
}

qt_runtime_command() {
    if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        if [ -z "${PROVISION_RELEASE_APT_CONFIG:-}" ] || [ -L "$PROVISION_RELEASE_APT_CONFIG" ] \
                || [ ! -f "$PROVISION_RELEASE_APT_CONFIG/apt.conf" ]; then
            warn "release apt configuration is missing; refusing the system apt configuration"
            return 1
        fi
        env PLEBIAN_OS_RELEASE_MODE=1 \
            "PLEBIAN_OS_RELEASE_APT_CONFIG=$PROVISION_RELEASE_APT_CONFIG" \
            $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime "$@"
        return $?
    fi
    $PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime "$@"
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
    $PLEBIAN_OS_SBINDIR/plebian-os-native-runtime "$@"
}

release_requires_f120_roots() {
    [ "${PLEBIAN_OS_RELEASE:-}" = 0.2.1 ]
}

release_requires_secrets_root() {
    [ "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" = 0.2.3 ]
}

# The 0.2.3 and 0.2.4 releases install the pinned Neuronte faces.
release_requires_neuronte() {
    case "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" in
        0.2.3|0.2.4) return 0 ;;
        *) return 1 ;;
    esac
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

# The recorded release identity is both values or neither: a stable tag or a
# numbered candidate of this VERSION, and a full tag-object SHA.
validate_release_identity() {
    local version="${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" tag="$PLEBIAN_OS_RELEASE_TAG" suffix
    if [ -z "$tag" ] && [ -z "$PLEBIAN_OS_RELEASE_TAG_OBJECT" ]; then
        return 0
    fi
    [[ "$PLEBIAN_OS_RELEASE_TAG_OBJECT" =~ ^[0-9a-f]{40}$ ]] \
        || die "PLEBIAN_OS_RELEASE_TAG_OBJECT must be a full 40-character lowercase object SHA beside PLEBIAN_OS_RELEASE_TAG"
    [ "$tag" = "v$version" ] && return 0
    suffix="${tag#"v$version-rc"}"
    [ -n "$tag" ] && [ "$suffix" != "$tag" ] && [[ "$suffix" =~ ^[1-9][0-9]*$ ]] \
        || die "PLEBIAN_OS_RELEASE_TAG must be v$version or v$version-rcN (got '$tag')"
}

validate_release_inputs() {
    validate_mpv_release_closure || return 1
    validate_qt_release_closure "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" "${PLEBIAN_OS_RELEASE_MODE:-0}" || return 1
    validate_native_release_closure "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" \
        "${PLEBIAN_OS_RELEASE_MODE:-0}" || die "invalid native runtime closure"
    [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] || return 0
    local key
    for key in PLEBIAN_OS_REF PLEB_REF KILIX_REF KILIX95_REF; do
        [[ "${!key}" =~ ^[0-9a-fA-F]{40}$ ]] \
            || die "release mode requires $key to be a full 40-character commit SHA"
    done
    validate_release_identity
    if release_requires_f120_roots; then
        for key in KILIX_SYSTEM_MONITOR_REF KILIX_DESKTOP_SDK_REF \
            KILIX_ICEWM_REF KILIX_MEDIA_SDK_REF KILIX_WAYDROID_REF; do
            [[ "${!key}" =~ ^[0-9a-f]{40}$ ]] \
                || die "release mode requires $key to be a full 40-character lowercase commit SHA"
        done
        [ "$KILIX_SYSTEM_MONITOR_REPO" = https://github.com/itsmygithubacct/kilix-system-monitor.git ] \
            || die "release mode requires the canonical KILIX_SYSTEM_MONITOR_REPO"
        [ "$KILIX_DESKTOP_SDK_REPO" = https://github.com/itsmygithubacct/kilix-desktop-sdk.git ] \
            || die "release mode requires the canonical KILIX_DESKTOP_SDK_REPO"
        [ "$KILIX_ICEWM_REPO" = https://github.com/itsmygithubacct/kilix-icewm.git ] \
            || die "release mode requires the canonical KILIX_ICEWM_REPO"
        [ "$KILIX_MEDIA_SDK_REPO" = https://github.com/itsmygithubacct/kilix-media-sdk.git ] \
            || die "release mode requires the canonical KILIX_MEDIA_SDK_REPO"
        [ "$KILIX_WAYDROID_REPO" = https://github.com/itsmygithubacct/kilix-waydroid.git ] \
            || die "release mode requires the canonical KILIX_WAYDROID_REPO"
        for key in KILIX_SYSTEM_MONITOR_BRANCH KILIX_DESKTOP_SDK_BRANCH \
            KILIX_ICEWM_BRANCH KILIX_MEDIA_SDK_BRANCH KILIX_WAYDROID_BRANCH; do
            [ -z "${!key}" ] || die "release mode requires $key to be empty"
        done
    fi
    if release_requires_secrets_root; then
        [[ "$KILIX_SECRETS_REF" =~ ^[0-9a-f]{40}$ ]] \
            || die "release mode requires KILIX_SECRETS_REF to be a full 40-character lowercase commit SHA"
        [ "$KILIX_SECRETS_REPO" = https://github.com/itsmygithubacct/kilix-secrets.git ] \
            || die "release mode requires the canonical KILIX_SECRETS_REPO"
        [ -z "$KILIX_SECRETS_BRANCH" ] \
            || die "release mode requires KILIX_SECRETS_BRANCH to be empty"
    fi
    if release_requires_neuronte; then
        [[ "$NEURONTE_REF" =~ ^[0-9a-f]{40}$ ]] \
            || die "release mode requires NEURONTE_REF to be a full 40-character lowercase commit SHA"
        [ "$NEURONTE_REPO" = https://github.com/itsmygithubacct/neuronte-v2.git ] \
            || die "release mode requires the canonical NEURONTE_REPO"
    fi
    for key in KILIX_PREBUILT_SHA256 KILIX_GO_SHA256_AMD64 KILIX_GO_SHA256_ARM64; do
        if [[ "$key" == KILIX_GO_SHA256_* ]] && [ -n "$KILIX_GO_DEBIAN_VERSION" ]; then continue; fi
        [[ "${!key}" =~ ^[0-9a-fA-F]{64}$ ]] \
            || die "release mode requires a 64-character $key"
    done
    [[ "$KILIX_GO_VERSION" =~ ^(go)?[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || die "release mode requires an exact PLEBIAN_OS_KILIX_GO_VERSION"
    if [ -n "$KILIX_GO_DEBIAN_VERSION" ]; then
        [[ "$KILIX_GO_DEBIAN_VERSION" =~ ^1\.27\.[0-9]+-[0-9]+~bpo13\+[0-9]+$ ]] \
            && [[ "$KILIX_GO_DEBIAN_VERSION" == "${KILIX_GO_VERSION#go}-"* ]] \
            && [ -z "$PLEBIAN_OS_APT_SNAPSHOT" ] \
            || die "Debian Go requires matching compiler/package pins and live trixie-backports"
        [ "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE" = "golang-1.27-go_${KILIX_GO_DEBIAN_VERSION}_amd64.deb" ] \
            && [ "$PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE" = "golang-1.27-src_${KILIX_GO_DEBIAN_VERSION}_all.deb" ] \
            && [[ "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES" =~ ^[1-9][0-9]{0,9}$ ]] \
            && [[ "$PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES" =~ ^[1-9][0-9]{0,9}$ ]] \
            && [[ "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256" =~ ^[0-9a-f]{64}$ ]] \
            && [[ "$PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256" =~ ^[0-9a-f]{64}$ ]] \
            && [[ "$PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] \
            && [[ "$PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~%+-]+)*$ ]] \
            || die "release mode requires exact Debian Go package file pins, a snapshot.debian.org timestamp and a release mirror URL"
    else
        [ -z "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE$PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES$PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256$PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE$PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES$PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256$PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT$PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL" ] \
            || die "Debian Go package file pins require PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION"
    fi
    if [ "$INSTALL_UV" = 1 ]; then
        [[ "$UV_VERSION_PIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
            || die "release mode requires an exact PLEBIAN_OS_UV_VERSION when uv is enabled"
        [[ "$UV_INSTALLER_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] \
            || die "release mode requires a 64-character PLEBIAN_OS_UV_INSTALLER_SHA256 when uv is enabled"
        if release_requires_f120_roots; then
            [[ "$UV_INSTALLER_MAX_BYTES" =~ ^[1-9][0-9]*$ ]] \
                || die "release mode requires a positive PLEBIAN_OS_UV_INSTALLER_MAX_BYTES when uv is enabled"
        fi
    fi
    # An advertised first-use pull still has to name what it advertises. These
    # are the values the later user-initiated install verifies against; the
    # image itself downloads none of them.
    case "$INSTALL_VOICE_MODEL" in
        0) ;;
        1)
            [[ "$KILIX_VOICE_REF" =~ ^[0-9a-fA-F]{40}$ ]] \
                || die "release mode requires KILIX_VOICE_REF to be a full 40-character commit SHA when a first-use dictation pull is advertised"
            [[ "$KILIX_VOICE_LIB_VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
                || die "release mode requires an exact KILIX_VOICE_LIB_VERSION when a first-use dictation pull is advertised"
            [[ "$KILIX_VOICE_LIB_URL" == https://* ]] \
                || die "release mode requires an HTTPS KILIX_VOICE_LIB_URL when a first-use dictation pull is advertised"
            [[ "$KILIX_VOICE_LIB_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] \
                || die "release mode requires a 64-character KILIX_VOICE_LIB_SHA256 when a first-use dictation pull is advertised"
            [[ "$KILIX_VOICE_MODEL_URL" == https://* ]] \
                || die "release mode requires an HTTPS KILIX_VOICE_MODEL_URL when a first-use dictation pull is advertised"
            [[ "$KILIX_VOICE_MODEL_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] \
                || die "release mode requires a 64-character KILIX_VOICE_MODEL_SHA256 when a first-use dictation pull is advertised"
            ;;
        *) die "invalid PLEBIAN_OS_INSTALL_VOICE_MODEL=$INSTALL_VOICE_MODEL (expected 0/1)" ;;
    esac
    case "$INSTALL_WAYDROID" in
        0)
            ! release_requires_f120_roots \
                || die "0.2.1 release mode requires PLEBIAN_OS_INSTALL_WAYDROID=1 so the accepted first-use helper is staged"
            [ -z "$WAYDROID_CLOSURE_SHA256" ] \
                || die "release mode refuses a Waydroid closure hash when installation is disabled"
            ;;
        1)
            [[ "$WAYDROID_CLOSURE_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] \
                || die "release mode requires PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 when Waydroid is enabled"
            ;;
        *) die "invalid PLEBIAN_OS_INSTALL_WAYDROID=$INSTALL_WAYDROID (expected 0/1)" ;;
    esac
}

# Release closures pin amd64 artifacts: the Waydroid runtime and images, the
# x86_64 Vosk wheel, and this script's fallback kitty bundle checksum. On any
# other architecture they fail late, as a checksum or ELF mismatch deep inside
# `pleb install`. Refuse them before anything is downloaded, and name the
# per-architecture override instead.
refuse_amd64_only_inputs() {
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
    [ "$INSTALL_WAYDROID" != 1 ] \
        || die "PLEBIAN_OS_INSTALL_WAYDROID=1 selects the amd64-only Waydroid closure, but this machine is $machine; set PLEBIAN_OS_INSTALL_WAYDROID=0 and an empty PLEBIAN_OS_WAYDROID_CLOSURE_SHA256"
    if [ "$INSTALL_VOICE_MODEL" = 1 ] && [[ "$KILIX_VOICE_LIB_URL" == *_x86_64.whl ]]; then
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

as_user() {
    if [ "$DRY_RUN" = 1 ]; then echo "    + (as $TARGET_USER) $*"; return 0; fi
    command -v setpriv >/dev/null 2>&1 \
        || die "setpriv is required to run provisioning commands as $TARGET_USER"
    setpriv --reuid "$TARGET_UID" --regid "$TARGET_GID" --init-groups \
        --reset-env -- env \
        ${GIT_CONFIG_GLOBAL:+"GIT_CONFIG_GLOBAL=$GIT_CONFIG_GLOBAL"} \
        ${GIT_ALLOW_PROTOCOL:+"GIT_ALLOW_PROTOCOL=$GIT_ALLOW_PROTOCOL"} \
        ${GIT_CONFIG_NOSYSTEM:+"GIT_CONFIG_NOSYSTEM=$GIT_CONFIG_NOSYSTEM"} \
        ${GIT_TERMINAL_PROMPT:+"GIT_TERMINAL_PROMPT=$GIT_TERMINAL_PROMPT"} \
        ${KILIX_SOURCE_CARRIER_MANIFEST:+"KILIX_SOURCE_CARRIER_MANIFEST=$KILIX_SOURCE_CARRIER_MANIFEST"} \
        ${KILIX_SOURCE_CARRIER_SHA256:+"KILIX_SOURCE_CARRIER_SHA256=$KILIX_SOURCE_CARRIER_SHA256"} \
        "$@"
}

validate_target_user() {
    local entry shell home_uid
    [[ "$TARGET_USER" =~ ^[a-z][-a-z0-9_]{0,31}$ ]] \
        || die "target username must match Debian adduser policy: $TARGET_USER"
    entry="$(getent passwd "$TARGET_USER" 2>/dev/null)" \
        || die "no such user: $TARGET_USER"
    IFS=: read -r _ _ TARGET_UID TARGET_GID _ USER_HOME shell <<<"$entry"
    case "$TARGET_UID" in ''|*[!0-9]*) die "invalid uid for $TARGET_USER" ;; esac
    if [ "$TARGET_UID" -lt 1000 ] || [ "$TARGET_UID" -ge 65534 ]; then
        die "target user $TARGET_USER must be a regular non-root account (uid 1000-65533)"
    fi
    case "$USER_HOME" in
        /*) ;;
        *) die "target user $TARGET_USER has a non-absolute home: $USER_HOME" ;;
    esac
    if [ "$USER_HOME" = / ] || [ "$USER_HOME" = /root ]; then
        die "target user $TARGET_USER has a system home: $USER_HOME"
    fi
    if [ ! -d "$USER_HOME" ] || [ -L "$USER_HOME" ]; then
        die "home for $TARGET_USER must be an existing non-symlink directory: $USER_HOME"
    fi
    home_uid="$(stat -c '%u' "$USER_HOME" 2>/dev/null)" \
        || die "could not inspect home for $TARGET_USER: $USER_HOME"
    [ "$home_uid" = "$TARGET_UID" ] \
        || die "home for $TARGET_USER is not owned by that user: $USER_HOME"
    case "$shell" in ''|*/false|*/nologin) die "target user $TARGET_USER has a non-login shell: ${shell:-<empty>}" ;; esac
    [ -x "$shell" ] || die "target user $TARGET_USER has an unusable login shell: $shell"
}

ensure_private_storage_root() {
    local path="$1" anchor="$2" label="$3"
    local secure_intermediates="${4:-0}"
    local resolved anchor_real path_real metadata current remaining component
    local -a allocations
    case "$path" in
        /*) ;;
        *) die "$label must be an absolute path: $path" ;;
    esac
    case "$path" in
        "$anchor"/*) ;;
        *) die "$label must be a strict descendant of $anchor: $path" ;;
    esac

    # readlink -m resolves both dot components and every existing symlink.  An
    # exact match therefore establishes a normal, symlink-free path before an
    # as-user mkdir/chmod can touch it.  Repeat the check after creation to
    # catch a path that changed during allocation.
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
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + (as $TARGET_USER) install -d -m 0700 $current"
            continue
        fi
        as_user install -d -m 0700 -- "$current" \
            || die "could not create or secure $label as $TARGET_USER: $current"
        resolved="$(readlink -m -- "$current" 2>/dev/null)" \
            || die "could not resolve allocated $label component: $current"
        if [ "$resolved" != "$current" ] || [ ! -d "$current" ] \
            || [ -L "$current" ]; then
            die "$label acquired an unsafe directory component: $current"
        fi
        metadata="$(stat -c '%u:%a' -- "$current" 2>/dev/null)" \
            || die "could not inspect allocated $label component: $current"
        [ "$metadata" = "$TARGET_UID:700" ] \
            || die "$label components must be owned by $TARGET_USER with mode 0700: $current ($metadata)"
    done
    [ "$DRY_RUN" != 1 ] || return 0

    resolved="$(readlink -m -- "$path" 2>/dev/null)" \
        || die "could not resolve allocated $label: $path"
    if [ "$resolved" != "$path" ] || [ ! -d "$path" ] || [ -L "$path" ]; then
        die "$label became an unsafe directory during allocation: $path"
    fi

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
    # KILIX_DESKTOP_DIR can deliberately point at operator-shared storage for
    # custom providers.  Only the canonical Pleb-owned location (or a child of
    # it) is ours to create or chmod.
    case "$state_dir" in
        "$PLEB_DATA_HOME")
            ensure_private_storage_root "$PLEB_DATA_HOME" \
                "$PLEB_STORAGE_HOME" PLEB_DATA_HOME 1
            ;;
        "$PLEB_DATA_HOME"/*)
            ensure_private_storage_root "$PLEB_DATA_HOME" \
                "$PLEB_STORAGE_HOME" PLEB_DATA_HOME 1
            ensure_private_storage_root "$state_dir" "$PLEB_DATA_HOME" \
                KILIX_DESKTOP_DIR 1
            ;;
        *) return 0 ;;
    esac
}

allocate_coordinated_private_storage() {
    local resolved home_real data_real i
    local -a labels roots category_labels category_roots category_paths
    case "$GPU_TERMINAL_HOME" in
        /*) ;;
        *) die "GPU_TERMINAL_HOME must be an absolute path: $GPU_TERMINAL_HOME" ;;
    esac
    case "$GPU_TERMINAL_HOME" in
        "$USER_HOME"/*) ;;
        *) die "GPU_TERMINAL_HOME must be a strict descendant of $USER_HOME: $GPU_TERMINAL_HOME" ;;
    esac
    resolved="$(readlink -m -- "$GPU_TERMINAL_HOME" 2>/dev/null)" \
        || die "could not resolve GPU_TERMINAL_HOME: $GPU_TERMINAL_HOME"
    [ "$resolved" = "$GPU_TERMINAL_HOME" ] \
        || die "GPU_TERMINAL_HOME must not contain symlinks or non-normal components: $GPU_TERMINAL_HOME"

    # Treat the target user's existing home as the trust anchor.  The generic
    # helper establishes the shared data root first; component roots can then
    # be proven to remain strict real-path descendants of it.
    ensure_private_storage_root "$GPU_TERMINAL_HOME" "$USER_HOME" \
        "GPU_TERMINAL_HOME"
    if [ "$DRY_RUN" != 1 ]; then
        home_real="$(readlink -f -- "$USER_HOME" 2>/dev/null)" \
            || die "could not resolve target home: $USER_HOME"
        data_real="$(readlink -f -- "$GPU_TERMINAL_HOME" 2>/dev/null)" \
            || die "could not resolve allocated GPU_TERMINAL_HOME: $GPU_TERMINAL_HOME"
        case "$data_real" in
            "$home_real"/*) ;;
            *) die "GPU_TERMINAL_HOME escaped $TARGET_USER's home: $GPU_TERMINAL_HOME" ;;
        esac
    fi

    labels=(
        PLEB_STORAGE_HOME
        KILIX_STORAGE_HOME
        KILIX95_STORAGE_HOME
        PLEBIAN_OS_STORAGE_HOME
    )
    roots=(
        "$PLEB_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$PLEBIAN_OS_STORAGE_HOME"
    )
    for i in "${!roots[@]}"; do
        ensure_private_storage_root "${roots[$i]}" "$GPU_TERMINAL_HOME" \
            "${labels[$i]}" 1
    done

    # Secure every app-owned category before the provision lock or a version
    # probe can become its first writer.  Each category has its own component
    # root as the trust anchor: a misplaced override is rejected instead of
    # chmodding an operator-managed directory elsewhere.  KILIX_DESKTOP_DIR is
    # handled separately below: its canonical PLEB_DATA_HOME location is
    # private, while a cross-provider/shared-data override remains untouched.
    category_labels=(
        PLEB_CONFIG_HOME
        PLEB_STATE_HOME
        PLEB_CACHE_HOME
        PLEB_SESSION_HOME
        PLEB_DATA_HOME
        KILIX_CONFIG_HOME
        KILIX_STATE_DIRECTORY
        KILIX_CACHE_HOME
        KILIX_SESSION_HOME
        KILIX_BUILD_DIRECTORY
        KILIX_DATA_HOME
        KILIX_PREBUILT_HOME
        KILIX95_CONFIG_HOME
        KILIX95_STATE_HOME
        KILIX95_CACHE_HOME
        KILIX95_SESSION_HOME
        KILIX95_DATA_HOME
        PLEBIAN_OS_SESSION_HOME
    )
    category_roots=(
        "$PLEB_STORAGE_HOME"
        "$PLEB_STORAGE_HOME"
        "$PLEB_STORAGE_HOME"
        "$PLEB_STORAGE_HOME"
        "$PLEB_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$KILIX95_STORAGE_HOME"
        "$PLEBIAN_OS_STORAGE_HOME"
    )
    category_paths=(
        "$PLEB_CONFIG_HOME"
        "$PLEB_STATE_HOME"
        "$PLEB_CACHE_HOME"
        "$PLEB_SESSION_HOME"
        "$PLEB_DATA_HOME"
        "$KILIX_CONFIG_HOME"
        "$KILIX_STATE_DIRECTORY"
        "$KILIX_CACHE_HOME"
        "$KILIX_SESSION_HOME"
        "$KILIX_BUILD_DIRECTORY"
        "$KILIX_DATA_HOME"
        "$KILIX_PREBUILT_HOME"
        "$KILIX95_CONFIG_HOME"
        "$KILIX95_STATE_HOME"
        "$KILIX95_CACHE_HOME"
        "$KILIX95_SESSION_HOME"
        "$KILIX95_DATA_HOME"
        "$PLEBIAN_OS_SESSION_HOME"
    )
    for i in "${!category_paths[@]}"; do
        ensure_private_storage_root "${category_paths[$i]}" \
            "${category_roots[$i]}" "${category_labels[$i]}" 1
    done
    secure_managed_pleb_desktop_dir "$KILIX_DESKTOP_DIR"
}

PROVISION_LOCK_FD=""
KILIX_PROVISION_LOCK_FD=""
KILIX_PROVISION_LOCK_PATH=""
DESKTOP_WALLPAPER_TMP=""
DESKTOP_WALLPAPER_CREATED_DIRS=()
VERSION_MARKER_TMP=""
ARTWORK_NOTICE_TMP=""
ARTWORK_NOTICE_CREATED_DIRS=()
SUDOERS=/etc/sudoers.d/plebian-os-provision

# Everything below is a root-managed file that this provisioner may replace.
# Keep the list explicit: rollback must never accept a caller-provided path or
# recursively restore a broad system directory. The temporary all-sudo grant is
# deliberately absent; cleanup always removes it, including after rollback.
PROVISION_ROOT_TRANSACTION_BASE_DEFAULT=/var/lib/plebian-os
PROVISION_ROOT_TRANSACTION_BASE="$PROVISION_ROOT_TRANSACTION_BASE_DEFAULT"
PROVISION_ROOT_TRANSACTION_DIR=""
PROVISION_ROOT_TRANSACTION_ACTIVE=0
PROVISION_ROOT_TRANSACTION_COMMITTED=0
PROVISION_ROOT_TRANSACTION_BUILDING=0
PROVISION_VOICEBOX_SNAPSHOT_READY=0
PROVISION_VOICEBOX_ROOT=""
KILIX_SECRETS_PACKAGE_FILES=(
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
KILIX_SECRETS_INSTALL_STARTED=0
PROVISION_ROOT_TRANSACTION_PATHS=(
    /etc/modprobe.d/plebian-os-no-beep.conf
    /etc/systemd/system.conf.d/50-plebian-os-quiet-console.conf
    /etc/systemd/logind.conf.d/50-plebian-lid.conf
    /etc/systemd/logind.conf.d/.50-plebian-lid.conf.stage
    "$DESKTOP_WALLPAPER_DST"
    "$VERSION_MARKER_DST"
    "$LIGHTDM_GREETER_CONFIG_DST"
    "$GPL2_LICENSE_DST"
    "$INSTALLER_ATTRIBUTION_DST"
    "$PLEBIAN_OS_BINDIR/plebian-os-update"
    "$PLEBIAN_OS_BINDIR/plebian-os-select-closure"
    "$PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter"
    "$PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter"
    "$PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter"
    "$PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts"
    "$PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime"
    "$PLEBIAN_OS_SBINDIR/plebian-os-native-runtime"
    "$PLEBIAN_OS_SBINDIR/plebian-os-source-carrier"
    "$PLEBIAN_OS_SBINDIR/plebian-os-qt-runtime"
    "$PLEBIAN_OS_SBINDIR/plebian-os-mpv-runtime"
    "$PLEBIAN_OS_LIBEXECDIR/native_package.py"
    "$PLEBIAN_OS_LIBEXECDIR/native_state.py"
    "$PLEBIAN_OS_LIBEXECDIR/native_process.py"
    "$PLEBIAN_OS_LIBEXECDIR/native_runtime.py"
    "$PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver"
    /usr/lib/plebian-os/waydroid/plebian-os-waydroid-setup
    /usr/lib/plebian-os/waydroid/waydroid-closure.env
    /usr/lib/plebian-os/waydroid/waydroid-closure.sha256
    "$PLEBIAN_OS_SBINDIR/plebian-os-passwd"
    /etc/sudoers.d/plebian-os-passwd
    "$PLEBIAN_OS_SBINDIR/plebian-os-ssh-server"
    /var/lib/plebian-os/ssh-server-offer
    /usr/local/bin/pleb-session
    /usr/local/bin/pleb-lock
    /usr/local/lib/pleb/displays.py
    /usr/local/lib/pleb/capture_sources.py
    /usr/local/lib/pleb/capture_registry.py
    /usr/local/lib/pleb/capture_session.py
    /usr/local/lib/pleb/capture_screenshot.py
    /usr/local/lib/pleb/capture_worker.py
    /usr/local/lib/pleb/capture_portal.py
    /usr/local/lib/pleb/displays_gui.py
    /usr/local/lib/pleb/screenlock.py
    /usr/local/lib/pleb/screenlock_gui.py
    /usr/local/lib/pleb/capture_transport.so
    /usr/local/share/xdg-desktop-portal/portals/pleb.portal
    /usr/local/share/dbus-1/services/org.freedesktop.impl.portal.desktop.pleb.service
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
    /etc/lightdm/lightdm.conf.d/50-plebian-os.conf
    /etc/lightdm/lightdm.conf.d/50-pleb-autologin.conf
    /etc/xdg-desktop-portal/pleb-portals.conf
    /etc/xdg/mimeapps.list
    /etc/pleb/session.env
    /etc/sudoers.d/plebian-os-nopasswd
    /var/lib/plebian-os/packages.list
    /var/lib/plebian-os/versions.env
    /var/lib/plebian-os/apt-sources.list
    /etc/systemd/system/kilix-private-bus-supervisor@.service
    /usr/share/polkit-1/rules.d/90-kilix-private-bus.rules
    /usr/local/lib/pleb/screensaver.py
    /usr/local/lib/pleb/.screensaver.py.new
    /usr/local/lib/pleb/session-bin/xdg-screensaver
    /usr/local/lib/pleb/session-bin/.xdg-screensaver.new
    /usr/local/lib/libkilix-secrets.so
    /usr/local/share/kilix-secrets/source.tar
    /usr/local/share/kilix-secrets/provenance.env
    /etc/systemd/user/sockets.target.wants/kilix-secrets.socket
    /usr/local/lib/pleb/notification_center.py
    /usr/local/lib/pleb/.notification_center.py.new
)
for secrets_file in "${KILIX_SECRETS_PACKAGE_FILES[@]}"; do
    PROVISION_ROOT_TRANSACTION_PATHS+=("/usr/local/$secrets_file")
done
unset secrets_file

# These fixed ancestors must already be safe. They are never removed by a
# rollback. Tests that source this file replace the arrays with an isolated
# tree; normal execution cannot redirect the transaction away from /var/lib.
PROVISION_ROOT_TRANSACTION_TRUSTED_DIRS=(
    /
    /etc
    /etc/systemd
    /etc/systemd/system
    /etc/lightdm
    /etc/sudoers.d
    /usr
    /usr/bin
    /usr/sbin
    /usr/libexec
    /usr/local
    /usr/local/bin
    /usr/local/sbin
    /usr/local/share
    /usr/share
    /usr/share/polkit-1
    /usr/share/polkit-1/rules.d
    /var
    /var/lib
)

# A directory absent at snapshot time is removed leaf-first after its managed
# files are removed. rmdir is intentional: unexpected contents are retained
# and turn the rollback into a reported, inspectable failure.
PROVISION_ROOT_TRANSACTION_MANAGED_DIRS=(
    /usr/local/lib
    /usr/local/lib/pleb
    /usr/local/lib/kilix-waydroid
    /usr/local/lib/kilix-waydroid/kilix_waydroid
    /usr/local/share/kilix-waydroid
    /usr/local/share/xdg-desktop-portal
    /usr/local/share/xdg-desktop-portal/portals
    /usr/local/share/dbus-1
    /usr/local/share/dbus-1/services
    /etc/wireplumber
    /etc/wireplumber/wireplumber.conf.d
    /etc/systemd/user
    "$PLEBIAN_OS_LIBEXECDIR"
    /etc/modprobe.d
    /etc/systemd/system.conf.d
    /etc/systemd/logind.conf.d
    /etc/lightdm/lightdm-gtk-greeter.conf.d
    /etc/lightdm/lightdm.conf.d
    /etc/xdg-desktop-portal
    /etc/xdg
    /etc/pleb
    /usr/share/xsessions
    "$PLEBIAN_OS_DATADIR"
    "$PLEBIAN_OS_DATADIR/wallpapers"
    /usr/local/share/doc
    "$PLEBIAN_OS_NOTICEDIR"
    "$PLEBIAN_OS_NOTICEDIR/installer"
    "$PLEBIAN_OS_PAYLOADDIR"
    /usr/local/share/doc/pleb
    /usr/local/share/pleb
    /usr/local/share/pleb/openbox
    /usr/local/share/themes
    /usr/local/share/themes/Smoke
    /usr/local/share/themes/Smoke/xfce-notify-4.0
    /usr/lib/plebian-os
    /usr/lib/plebian-os/waydroid
    /var/lib/AccountsService
    /var/lib/AccountsService/users
    /usr/local/lib/pleb/session-bin
    /usr/local/include
    /usr/local/lib/pkgconfig
    /usr/local/lib/systemd
    /usr/local/lib/systemd/user
    /usr/local/share/doc/kilix-secrets
    /usr/local/share/kilix-secrets
    /etc/systemd/user/sockets.target.wants
)

validate_provision_transaction_directory() {
    local path="$1" required="${2:-1}" owner mode
    if [ ! -e "$path" ] && [ ! -L "$path" ]; then
        [ "$required" = 0 ] && return 0
        return 1
    fi
    [ -d "$path" ] && [ ! -L "$path" ] || return 1
    owner="$(stat -c '%u' -- "$path" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' -- "$path" 2>/dev/null)" || return 1
    [ "$owner" = "$(id -u)" ] \
        && (( (8#$mode & 8#022) == 0 )) \
        && (( (8#$mode & 8#100) != 0 ))
}

# The optional root argument is used by sourced library fixtures only.
# shellcheck disable=SC2120
normalize_accounts_service_package_directory() {
    local root=/ result
    # Only library fixtures can relocate the fixed package path.
    if [ "$#" != 0 ]; then
        [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] && [ "$#" = 1 ] \
            || die "AccountsService package normalization has a fixed root"
        root="$1"
    fi
    [ "$(id -u)" = 0 ] || [ "$DRY_RUN" = 1 ] \
        || [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
        || die "AccountsService package normalization requires root"
    # Debian supplies this parent as root:root 0775. Tighten that exact package
    # mode during dependency setup, before taking the root-files snapshot. Like
    # the dependency installation itself, this normalization survives a later
    # root-file rollback. Never relax the transaction's no-group-write guard.
    result="$(python3 - "$root" "$DRY_RUN" "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" <<'ACCOUNTS_SERVICE_DIRECTORY'
import os
import stat
import sys

access = os.O_PATH if sys.argv[2] == "1" else os.O_RDONLY
flags = access | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_CLOEXEC
owner = os.geteuid() if sys.argv[3] == "1" else 0
group = 0 if owner == 0 else os.getegid()

def protected(fd):
    info = os.fstat(fd)
    mode = stat.S_IMODE(info.st_mode)
    if info.st_uid != owner or mode & 0o022 or not mode & 0o100:
        raise ValueError("unsafe AccountsService package ancestor")

fd = None
try:
    fd = os.open(sys.argv[1], flags)
    protected(fd)
    for component in ("var", "lib"):
        previous = fd
        fd = os.open(component, flags, dir_fd=previous)
        os.close(previous)
        protected(fd)
    try:
        package = os.open("AccountsService", flags, dir_fd=fd)
    except FileNotFoundError:
        sys.exit(0)  # Optional package path: do not create it before snapshot.
    os.close(fd)
    fd = package
    info = os.fstat(fd)
    mode = stat.S_IMODE(info.st_mode)
    if info.st_uid == owner and info.st_gid == group and mode == 0o775:
        if sys.argv[2] == "1":
            print("would normalize AccountsService package directory mode 0775 -> 0755")
        else:
            os.fchmod(fd, 0o755)
            protected(fd)
            print("normalized AccountsService package directory mode 0775 -> 0755")
    else:
        protected(fd)
except (OSError, ValueError) as error:
    print("AccountsService package directory: " + str(error), file=sys.stderr)
    sys.exit(1)
finally:
    if fd is not None:
        os.close(fd)
ACCOUNTS_SERVICE_DIRECTORY
    )" || die "could not validate AccountsService package directory"
    [ -z "$result" ] || log "$result"
}

prepare_provision_root_transaction_paths() {
    local account_path path
    [ -n "${TARGET_USER:-}" ] || return 0
    case "$TARGET_USER" in
        */*|*$'\n'*|*$'\r'*|*$'\t'*)
            die "unsafe target user in root transaction: $TARGET_USER" ;;
    esac
    account_path="/var/lib/AccountsService/users/$TARGET_USER"
    for path in "${PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        [ "$path" != "$account_path" ] || return 0
    done
    PROVISION_ROOT_TRANSACTION_PATHS+=("$account_path")
}

validate_provision_root_transaction_layout() {
    local path parent allowed
    local -A seen=()

    [ "$PROVISION_ROOT_TRANSACTION_BASE" = "$PROVISION_ROOT_TRANSACTION_BASE_DEFAULT" ] \
        || [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
        || die "the provisioning transaction base is fixed at $PROVISION_ROOT_TRANSACTION_BASE_DEFAULT"
    case "$PROVISION_ROOT_TRANSACTION_BASE" in
        /*) ;;
        *) die "provisioning transaction base must be absolute" ;;
    esac
    [ "$PROVISION_ROOT_TRANSACTION_BASE" != / ] \
        || die "refusing the filesystem root as a provisioning transaction base"

    for path in "${PROVISION_ROOT_TRANSACTION_TRUSTED_DIRS[@]}"; do
        validate_provision_transaction_directory "$path" 1 \
            || die "unsafe provisioning transaction ancestor: $path"
    done
    for path in "${PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[@]}"; do
        validate_provision_transaction_directory "$path" 0 \
            || die "unsafe provisioning transaction directory: $path"
    done

    for path in "${PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        case "$path" in
            /*) ;;
            *) die "provisioning transaction path must be absolute: $path" ;;
        esac
        case "$path" in
            /|*//*|*/./*|*/../*|*/.|*/..|*$'\n'*|*$'\r'*|*$'\t'*)
                die "unsafe provisioning transaction path: $path" ;;
        esac
        [ -z "${seen[$path]+x}" ] \
            || die "duplicate provisioning transaction path: $path"
        seen[$path]=1
        if [ -d "$path" ] && [ ! -L "$path" ]; then
            die "managed provisioning file path is a directory: $path"
        fi
        parent="$(dirname -- "$path")"
        allowed=0
        for candidate in \
            "${PROVISION_ROOT_TRANSACTION_TRUSTED_DIRS[@]}" \
            "${PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[@]}" \
            "$PROVISION_ROOT_TRANSACTION_BASE"; do
            if [ "$parent" = "$candidate" ]; then
                allowed=1
                break
            fi
        done
        [ "$allowed" = 1 ] \
            || die "unaccounted provisioning transaction parent: $parent"
    done
}

validate_provision_root_transaction_dir() {
    local txn="$1" name owner mode
    [ -n "$txn" ] && [ "${txn%/*}" = "$PROVISION_ROOT_TRANSACTION_BASE" ] \
        || return 1
    name="${txn##*/}"
    [[ "$name" =~ ^provision-rollback\.[A-Za-z0-9]{6}$ ]] || return 1
    [ -d "$txn" ] && [ ! -L "$txn" ] || return 1
    owner="$(stat -c '%u' -- "$txn" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' -- "$txn" 2>/dev/null)" || return 1
    [ "$owner" = "$(id -u)" ] && [ "$mode" = 700 ]
}

write_provision_root_transaction_inventory() {
    local txn="$1" i
    : >"$txn/paths.list"
    for i in "${!PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        printf '%s\t%s\n' "$i" "${PROVISION_ROOT_TRANSACTION_PATHS[$i]}" \
            >>"$txn/paths.list"
    done
    : >"$txn/dirs.list"
    for i in "${!PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[@]}"; do
        printf '%s\t%s\n' "$i" "${PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[$i]}" \
            >>"$txn/dirs.list"
    done
}

provision_root_transaction_inventory_matches() {
    local txn="$1" i
    {
        for i in "${!PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
            printf '%s\t%s\n' "$i" "${PROVISION_ROOT_TRANSACTION_PATHS[$i]}"
        done
    } | cmp -s - "$txn/paths.list" || return 1
    {
        for i in "${!PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[@]}"; do
            printf '%s\t%s\n' "$i" "${PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[$i]}"
        done
    } | cmp -s - "$txn/dirs.list"
}

begin_provision_root_transaction() {
    local txn i path old_umask base_created=0
    if [ "$DRY_RUN" = 1 ]; then
        log "would snapshot the installed OS/Pleb files before provisioning"
        return 0
    fi
    [ "$(id -u)" = 0 ] || [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
        || die "the provisioning root transaction requires root"
    prepare_provision_root_transaction_paths

    old_umask="$(umask)"
    umask 077
    validate_provision_root_transaction_layout
    if [ ! -e "$PROVISION_ROOT_TRANSACTION_BASE" ] \
            && [ ! -L "$PROVISION_ROOT_TRANSACTION_BASE" ]; then
        mkdir -p -- "$PROVISION_ROOT_TRANSACTION_BASE" \
            || die "could not create provisioning transaction base"
        chmod 0755 -- "$PROVISION_ROOT_TRANSACTION_BASE" \
            || die "could not secure provisioning transaction base"
        base_created=1
    fi
    validate_provision_transaction_directory "$PROVISION_ROOT_TRANSACTION_BASE" 1 \
        || die "unsafe provisioning transaction base: $PROVISION_ROOT_TRANSACTION_BASE"

    txn="$(mktemp -d "$PROVISION_ROOT_TRANSACTION_BASE/provision-rollback.XXXXXX")" \
        || die "could not create provisioning rollback state"
    PROVISION_ROOT_TRANSACTION_DIR="$txn"
    PROVISION_ROOT_TRANSACTION_BUILDING=1
    arm_provision_cleanup_traps
    chmod 0700 -- "$txn" || die "could not secure provisioning rollback state"
    mkdir -- "$txn/items" || die "could not initialize provisioning rollback state"
    chmod 0700 -- "$txn/items"
    write_provision_root_transaction_inventory "$txn" \
        || die "could not record provisioning rollback inventory"

    for i in "${!PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[@]}"; do
        path="${PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[$i]}"
        if [ -e "$path" ] || [ -L "$path" ]; then
            : >"$txn/dir.$i.present"
        fi
    done
    for i in "${!PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        path="${PROVISION_ROOT_TRANSACTION_PATHS[$i]}"
        if [ -e "$path" ] || [ -L "$path" ]; then
            cp -a -- "$path" "$txn/items/$i" \
                || die "could not snapshot provisioning-managed path: $path"
            : >"$txn/$i.present"
        fi
    done

    PROVISION_ROOT_TRANSACTION_BUILDING=0
    PROVISION_ROOT_TRANSACTION_ACTIVE=1
    umask "$old_umask"
    log "root filesystem transaction ready -> $txn"
    [ "$base_created" = 0 ] \
        || log "created provisioning state directory -> $PROVISION_ROOT_TRANSACTION_BASE"
}

cleanup_provision_restore_stages() {
    local -n stage_objects_ref="$1"
    local -n stage_dirs_ref="$2"
    local i failed=0
    for i in "${!stage_dirs_ref[@]}"; do
        [ -z "${stage_objects_ref[$i]:-}" ] \
            || rm -f -- "${stage_objects_ref[$i]}" || failed=1
        [ -z "${stage_dirs_ref[$i]:-}" ] \
            || rmdir -- "${stage_dirs_ref[$i]}" 2>/dev/null || failed=1
    done
    return "$failed"
}

restore_provision_root_transaction() {
    local txn="$PROVISION_ROOT_TRANSACTION_DIR" i path parent stage failed=0
    local -a stage_objects=() stage_dirs=()
    validate_provision_root_transaction_dir "$txn" || return 1
    provision_root_transaction_inventory_matches "$txn" || return 1

    # Reject a path-type or parent substitution before replacing any live file.
    for i in "${!PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        path="${PROVISION_ROOT_TRANSACTION_PATHS[$i]}"
        if [ -d "$path" ] && [ ! -L "$path" ]; then
            return 1
        fi
        parent="$(dirname -- "$path")"
        if [ -e "$parent" ] || [ -L "$parent" ]; then
            validate_provision_transaction_directory "$parent" 1 || return 1
        elif [ -f "$txn/$i.present" ]; then
            # An object that existed at snapshot time cannot be restored
            # safely if its trusted parent vanished during provisioning.
            return 1
        fi
    done

    # Prepare every old object beside its destination before changing one.
    for i in "${!PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        [ -f "$txn/$i.present" ] || continue
        path="${PROVISION_ROOT_TRANSACTION_PATHS[$i]}"
        parent="$(dirname -- "$path")"
        stage="$(mktemp -d "$parent/.plebian-os-restore.XXXXXX")" \
            || { failed=1; break; }
        stage_dirs[i]="$stage"
        chmod 0700 -- "$stage" || { failed=1; break; }
        stage_objects[i]="$stage/object"
        cp -a -- "$txn/items/$i" "${stage_objects[$i]}" \
            || { failed=1; break; }
    done
    if [ "$failed" != 0 ]; then
        cleanup_provision_restore_stages stage_objects stage_dirs || true
        return 1
    fi

    for i in "${!PROVISION_ROOT_TRANSACTION_PATHS[@]}"; do
        path="${PROVISION_ROOT_TRANSACTION_PATHS[$i]}"
        if [ -f "$txn/$i.present" ]; then
            if mv -fT -- "${stage_objects[$i]}" "$path"; then
                stage_objects[i]=""
                rmdir -- "${stage_dirs[$i]}" || failed=1
                stage_dirs[i]=""
            else
                failed=1
            fi
        elif ! rm -f -- "$path"; then
            failed=1
        fi
    done
    cleanup_provision_restore_stages stage_objects stage_dirs || failed=1

    for ((i=${#PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[@]}-1; i>=0; i--)); do
        [ -f "$txn/dir.$i.present" ] && continue
        path="${PROVISION_ROOT_TRANSACTION_MANAGED_DIRS[$i]}"
        if [ -d "$path" ] && [ ! -L "$path" ]; then
            if ! rmdir -- "$path" 2>/dev/null; then
                warn "rollback retained nonempty provisioning directory: $path"
                failed=1
            fi
        elif [ -e "$path" ] || [ -L "$path" ]; then
            failed=1
        fi
    done
    if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" != 1 ] \
            && command -v systemctl >/dev/null 2>&1 \
            && command -v timeout >/dev/null 2>&1; then
        timeout 15s systemctl daemon-reload >/dev/null 2>&1 || true
    fi
    if [ "$failed" = 0 ] && [ "$KILIX_SECRETS_INSTALL_STARTED" = 1 ]; then
        /sbin/ldconfig || return 1
    fi
    [ "$failed" = 0 ]
}

remove_provision_root_transaction() {
    local txn="${1:-$PROVISION_ROOT_TRANSACTION_DIR}"
    validate_provision_root_transaction_dir "$txn" || return 1
    rm -rf -- "$txn"
}

rollback_provision_root_transaction() {
    local txn="$PROVISION_ROOT_TRANSACTION_DIR"
    warn "provisioning failed; restoring the previous root-managed OS/Pleb files"
    restore_provision_voicebox_selection || {
        warn "Voicebox selection restoration failed; retaining recovery data at $txn"
        return 1
    }
    rollback_mpv_runtime_transaction || return 1
    rollback_qt_runtime_transaction || return 1
    rollback_native_runtime_transaction || {
        warn "retaining the current OS helper and root recovery data at $txn"
        return 1
    }
    if restore_provision_root_transaction \
            && remove_provision_root_transaction "$txn"; then
        PROVISION_ROOT_TRANSACTION_ACTIVE=0
        PROVISION_ROOT_TRANSACTION_DIR=""
        log "restored the pre-provision root-managed OS/Pleb files"
        return 0
    fi
    warn "automatic provisioning rollback was incomplete; recovery data retained at $txn"
    return 1
}

commit_provision_root_transaction() {
    local txn="$PROVISION_ROOT_TRANSACTION_DIR"
    [ "$DRY_RUN" != 1 ] || return 0
    [ "$PROVISION_ROOT_TRANSACTION_ACTIVE" = 1 ] \
        || die "no active provisioning root transaction to commit"
    commit_native_runtime_transaction || die "could not commit the selected native runtime"
    PROVISION_ROOT_TRANSACTION_COMMITTED=1
    PROVISION_ROOT_TRANSACTION_ACTIVE=0
    finish_native_runtime_transaction || {
        warn "native finalization failed after commit. Root recovery data remains at $txn"
        return 1
    }
    if remove_provision_root_transaction "$txn"; then
        PROVISION_ROOT_TRANSACTION_DIR=""
        log "committed the root filesystem transaction"
    else
        warn "provisioning is coherent, but recovery data could not be removed: $txn"
    fi
}

cleanup() {
    local cleanup_failed=0
    if [ "$DRY_RUN" != 1 ]; then
        # Drop a private Waydroid stage before rollback rmdir. Temps live in
        # the destination directory; a leftover makes that rmdir fail.
        waydroid_release_private_stage
        if ! rm -f "$SUDOERS"; then
            warn "could not remove temporary provisioning sudoers rule: $SUDOERS"
            cleanup_failed=1
        fi
        [ -z "${DESKTOP_WALLPAPER_TMP:-}" ] \
            || rm -f -- "$DESKTOP_WALLPAPER_TMP"
        [ -z "${VERSION_MARKER_TMP:-}" ] \
            || rm -f -- "$VERSION_MARKER_TMP"
        [ -z "${ARTWORK_NOTICE_TMP:-}" ] \
            || rm -f -- "$ARTWORK_NOTICE_TMP"
        local i
        for ((i=${#DESKTOP_WALLPAPER_CREATED_DIRS[@]}-1; i>=0; i--)); do
            rmdir -- "${DESKTOP_WALLPAPER_CREATED_DIRS[$i]}" 2>/dev/null || true
        done
        for ((i=${#ARTWORK_NOTICE_CREATED_DIRS[@]}-1; i>=0; i--)); do
            rmdir -- "${ARTWORK_NOTICE_CREATED_DIRS[$i]}" 2>/dev/null || true
        done
        if [ "$PROVISION_ROOT_TRANSACTION_BUILDING" = 1 ]; then
            remove_provision_root_transaction \
                || cleanup_failed=1
            PROVISION_ROOT_TRANSACTION_BUILDING=0
        elif [ "$PROVISION_ROOT_TRANSACTION_ACTIVE" = 1 ] \
                && [ "$PROVISION_ROOT_TRANSACTION_COMMITTED" != 1 ]; then
            rollback_provision_root_transaction || cleanup_failed=1
        fi
        # After rollback: Qt and mpv restore still need this directory.
        if [ -n "${PROVISION_RELEASE_APT_CONFIG:-}" ]; then
            rm -rf -- "$PROVISION_RELEASE_APT_CONFIG"
            PROVISION_RELEASE_APT_CONFIG=""
        fi
        if [ -n "${PROVISION_LOCK_FD:-}" ]; then
            flock -u "$PROVISION_LOCK_FD" 2>/dev/null || true
            exec {PROVISION_LOCK_FD}>&-
            PROVISION_LOCK_FD=""
        fi
        if [ -n "${KILIX_PROVISION_LOCK_FD:-}" ]; then
            flock -u "$KILIX_PROVISION_LOCK_FD" 2>/dev/null || true
            exec {KILIX_PROVISION_LOCK_FD}>&-
            KILIX_PROVISION_LOCK_FD=""
        fi
        if [ -n "${KILIX_VOICEBOX_TRANSACTION_FD:-}" ]; then
            flock -u "$KILIX_VOICEBOX_TRANSACTION_FD" 2>/dev/null || true
            exec {KILIX_VOICEBOX_TRANSACTION_FD}>&-
            unset KILIX_VOICEBOX_TRANSACTION_FD
        fi
    fi
    [ "$cleanup_failed" = 0 ] || return 70
}

provision_exit_cleanup() {
    local rc=$? cleanup_rc=0
    trap - EXIT
    # The service and the attempt timeout can both deliver a stop. Preserve
    # the first exit status and finish the owned rollback on later signals.
    # A caught no-op (rather than SIG_IGN) leaves child helpers interruptible;
    # the enclosing service/timeout still enforces its final SIGKILL bound.
    trap ':' INT TERM HUP
    set +e
    if { [ "$PROVISION_ROOT_TRANSACTION_ACTIVE" = 1 ] \
            && [ "$PROVISION_ROOT_TRANSACTION_COMMITTED" != 1 ]; } \
            || [ "$PROVISION_ROOT_TRANSACTION_BUILDING" = 1 ]; then
        [ "$rc" -ne 0 ] || rc=1
    fi
    cleanup
    cleanup_rc=$?
    [ "$cleanup_rc" = 0 ] || rc="$cleanup_rc"
    exit "$rc"
}

arm_provision_cleanup_traps() {
    trap provision_exit_cleanup EXIT
    restore_provision_signal_traps
}

restore_provision_signal_traps() {
    if [ -n "${PROVISION_LOCK_FD:-}" ] \
        || [ -n "${KILIX_PROVISION_LOCK_FD:-}" ] \
        || [ "$PROVISION_ROOT_TRANSACTION_ACTIVE" = 1 ] \
        || [ "$PROVISION_ROOT_TRANSACTION_BUILDING" = 1 ]; then
        trap 'exit 130' INT
        trap 'exit 143' TERM
        trap 'exit 129' HUP
    else
        trap - INT TERM HUP
    fi
}

acquire_provision_lock() {
    local lock owner
    lock="$PLEB_STATE_HOME/update.lock"
    log "serializing provisioning with Pleb updates -> $lock"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) create $lock (0600), then acquire a nonblocking flock"
        return 0
    fi
    command -v flock >/dev/null 2>&1 \
        || die "flock is required to serialize provisioning with Pleb updates"
    as_user mkdir -p "$PLEB_STATE_HOME" \
        || die "could not create Pleb state directory as $TARGET_USER: $PLEB_STATE_HOME"
    if [ ! -d "$PLEB_STATE_HOME" ] || [ -L "$PLEB_STATE_HOME" ]; then
        die "Pleb state path is not a safe directory: $PLEB_STATE_HOME"
    fi
    owner="$(stat -c '%u' "$PLEB_STATE_HOME" 2>/dev/null)" \
        || die "could not inspect Pleb state directory: $PLEB_STATE_HOME"
    [ "$owner" = "$TARGET_UID" ] \
        || die "Pleb state directory is not owned by $TARGET_USER: $PLEB_STATE_HOME"
    as_user touch "$lock" || die "could not create Pleb update lock as $TARGET_USER: $lock"
    if [ ! -f "$lock" ] || [ -L "$lock" ]; then
        die "Pleb update lock is not a safe regular file: $lock"
    fi
    owner="$(stat -c '%u' "$lock" 2>/dev/null)" \
        || die "could not inspect Pleb update lock: $lock"
    [ "$owner" = "$TARGET_UID" ] \
        || die "Pleb update lock is not owned by $TARGET_USER: $lock"
    as_user chmod 0600 "$lock" || die "could not secure Pleb update lock: $lock"
    exec {PROVISION_LOCK_FD}>>"$lock"
    flock -n "$PROVISION_LOCK_FD" \
        || die "another Pleb update or provisioning run is active (lock: $lock)"
    arm_provision_cleanup_traps
}

acquire_kilix_provision_lock() {
    local lock owner metadata path_identity fd_identity
    lock="$KILIX_STATE_DIRECTORY/build-update.lock"
    log "serializing provisioning with Kilix builds/updates -> $lock"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) create $lock (0600), then acquire a nonblocking flock"
        return 0
    fi
    command -v flock >/dev/null 2>&1 \
        || die "flock is required to serialize provisioning with Kilix builds/updates"
    [ -d "$KILIX_STATE_DIRECTORY" ] && [ ! -L "$KILIX_STATE_DIRECTORY" ] \
        || die "Kilix state path is not a safe directory: $KILIX_STATE_DIRECTORY"
    metadata="$(stat -c '%u:%a' -- "$KILIX_STATE_DIRECTORY" 2>/dev/null)" \
        || die "could not inspect Kilix state directory"
    [ "$metadata" = "$TARGET_UID:700" ] \
        || die "Kilix state directory is not private and owned by $TARGET_USER"
    if [ -e "$lock" ] || [ -L "$lock" ]; then
        [ -f "$lock" ] && [ ! -L "$lock" ] \
            || die "refusing unsafe Kilix transaction lock: $lock"
        owner="$(stat -c '%u' -- "$lock" 2>/dev/null)" \
            || die "could not inspect Kilix transaction lock owner"
        [ "$owner" = "$TARGET_UID" ] \
            || die "Kilix transaction lock is not owned by $TARGET_USER"
    else
        as_user touch "$lock" \
            || die "could not create Kilix transaction lock as $TARGET_USER: $lock"
    fi
    as_user chmod 0600 "$lock" \
        || die "could not secure Kilix transaction lock: $lock"
    [ -f "$lock" ] && [ ! -L "$lock" ] \
        || die "Kilix transaction lock is not a safe regular file: $lock"
    owner="$(stat -c '%u' -- "$lock" 2>/dev/null)" \
        || die "could not inspect Kilix transaction lock owner"
    [ "$owner" = "$TARGET_UID" ] \
        || die "Kilix transaction lock is not owned by $TARGET_USER"
    [ "$(stat -c '%a:%h' -- "$lock" 2>/dev/null)" = 600:1 ] \
        || die "Kilix transaction lock must be mode 0600 and singly linked"
    exec {KILIX_PROVISION_LOCK_FD}>>"$lock" \
        || die "could not open Kilix transaction lock"
    [ -f "$lock" ] && [ ! -L "$lock" ] \
        || die "Kilix transaction lock changed while it was opened"
    path_identity="$(stat -c '%d:%i' -- "$lock" 2>/dev/null)" \
        || die "could not inspect Kilix transaction lock identity"
    fd_identity="$(stat -Lc '%d:%i' -- "/proc/$$/fd/$KILIX_PROVISION_LOCK_FD" 2>/dev/null)" \
        || die "could not inspect Kilix transaction lock descriptor"
    [ "$fd_identity" = "$path_identity" ] \
        || die "Kilix transaction lock changed while it was opened"
    flock -n "$KILIX_PROVISION_LOCK_FD" \
        || die "another Kilix build/update is active (lock: $lock)"
    KILIX_PROVISION_LOCK_PATH="$(cd "$KILIX_STATE_DIRECTORY" && pwd -P)/build-update.lock"
    arm_provision_cleanup_traps
}

write_session_default() {
    local name="$1" value="$2"
    printf 'if [ -z "${%s+x}" ]; then %s=%q; fi\n' "$name" "$name" "$value"
}

# ── merging the rendered session config into the installed one ───────────────
# Step 5 renders every value this run resolved and then wrote the whole of
# /etc/pleb/session.env from that render. Anything the render did not contain
# was therefore dropped: a key this script has never emitted, the comment an
# operator wrote above it, the block they appended at the end. And every key the
# render defaulted — the three optional-desktop `*_AUTO_INSTALL` switches among
# them — was reset on top of the operator's answer. That is the defect eaca706
# fixed for the release closure, on the half a release does not control, and it
# cannot be fixed the same way: there is no list of operator keys to read back,
# because an operator may add keys nothing here has ever heard of.
#
# So the render is merged into the file the machine already has instead of
# replacing it. plebian-os-select-closure does exactly this to move a closure
# without disturbing anything else, and it classifies by the same rule: what a
# release controls is enumerated, and everything else in the file is somebody
# else's. The shape both tools rewrite in place is the one write_session_default
# emits; keep this regex in step with that tool's MANAGED_LINE_RE.
SESSION_MANAGED_LINE_RE='^if \[ -z "\$\{([A-Za-z_][A-Za-z0-9_]*)\+x\}" \]; then ([A-Za-z_][A-Za-z0-9_]*)=(.*); fi$'
# A line that opens like a managed one but is not one any more — the selector
# refuses to rewrite these; here they count as a hand edit of that same key, so
# nothing is appended underneath them to argue with.
SESSION_MANAGED_PREFIX_RE='^if \[ -z "\$\{([A-Za-z_][A-Za-z0-9_]*)\+x\}" \]; then '
# Any other assignment of a name at the start of a line: a hand edit.
SESSION_ASSIGNMENT_RE='^[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)='

# The key one session.env line assigns, and how. Prints "<key>\t<managed|bare>"
# for an assignment and nothing for anything else (comments, exports, blanks).
session_env_line_assignment() {
    local line="$1"
    if [[ $line =~ $SESSION_MANAGED_LINE_RE ]] \
            && [ "${BASH_REMATCH[1]}" = "${BASH_REMATCH[2]}" ]; then
        printf '%s\tmanaged\n' "${BASH_REMATCH[1]}"
    elif [[ $line =~ $SESSION_MANAGED_PREFIX_RE ]]; then
        printf '%s\tbare\n' "${BASH_REMATCH[1]}"
    elif [[ $line =~ $SESSION_ASSIGNMENT_RE ]]; then
        printf '%s\tbare\n' "${BASH_REMATCH[1]}"
    fi
}

# Whether this run — rather than the machine it is re-running on — is the
# authority for one key. Explicit environment or command line first, because
# that is how a value is deliberately changed; then the two sets this script
# owns by definition. Everything else answers "no", including every key nobody
# ever classified, which is the safe direction for a file operators are invited
# to edit by hand.
session_key_is_run_owned() {
    local key="$1" flag
    [ -z "${PERSISTED_KEY_EXPLICIT[$key]:-}" ] || return 0
    [ -z "${SESSION_ENV_EXPLICIT[$key]:-}" ] || return 0
    flag="${SESSION_KEY_EXPLICIT_FLAG[$key]:-}"
    if [ -n "$flag" ] && [ "${!flag:-0}" = 1 ]; then
        return 0
    fi
    case " ${SESSION_LAYOUT_KEYS[*]} ${PROVISION_OWNED_KEYS[*]} " in
        *" $key "*) return 0 ;;
    esac
    return 1
}

# Merge the rendered file into the installed one, writing the result to a third
# path. Line for line:
#
#   * a managed line for a key this run owns  -> the rendered line
#   * any other managed line                  -> kept exactly as it stands
#   * a hand-written `NAME=value`             -> kept exactly as it stands, and
#     the render adds no competing line for that key: the operator's assignment
#     is what a login shell already resolves, so a guarded default underneath it
#     would be dead text
#   * comments, exports, blanks, anything else -> kept exactly as it stands
#
# then keys the render has and the file does not (a release can introduce one,
# and `--kiosk` introduces PLEB_RESPAWN) are appended under a comment naming who
# added them, and the rendered lines that assign nothing — the export block — are
# appended only if the file does not already carry them. Comments the template
# carries are decoration and are never appended: the file keeps its own.
# Ordering follows the installed file, so a run that resolves what the machine
# already records rewrites every line to itself and the file comes out
# byte-identical.
merge_session_env() {
    local rendered="$1" installed="$2" out="$3"
    local line key form assignment
    local -A rendered_managed=() rendered_seen=() installed_lines=()
    local -a rendered_keys=() rendered_literals=() appended=() unmanaged=()

    if ! bash -n "$installed" 2>/dev/null; then
        warn "$installed does not parse as shell, so nothing here can tell what it means"
        return 1
    fi

    while IFS= read -r line || [ -n "$line" ]; do
        assignment="$(session_env_line_assignment "$line")"
        if [ -n "$assignment" ]; then
            key="${assignment%%$'\t'*}"
            rendered_managed["$key"]="$line"
            rendered_keys+=("$key")
        elif [ -n "$line" ] && [ "${line#\#}" = "$line" ]; then
            rendered_literals+=("$line")
        fi
    done <"$rendered"

    : >"$out"
    while IFS= read -r line || [ -n "$line" ]; do
        [ -z "$line" ] || installed_lines["$line"]=1
        assignment="$(session_env_line_assignment "$line")"
        if [ -n "$assignment" ]; then
            key="${assignment%%$'\t'*}"
            form="${assignment#*$'\t'}"
            if [ -n "${rendered_managed[$key]+x}" ] && [ -z "${rendered_seen[$key]:-}" ]; then
                rendered_seen["$key"]=1
                if session_key_is_run_owned "$key"; then
                    if [ "$form" = managed ]; then
                        printf '%s\n' "${rendered_managed[$key]}" >>"$out"
                        continue
                    fi
                    [ "$line" = "${rendered_managed[$key]}" ] || unmanaged+=("$key")
                fi
            fi
        fi
        printf '%s\n' "$line" >>"$out"
    done <"$installed"

    for key in "${rendered_keys[@]}"; do
        [ -z "${rendered_seen[$key]:-}" ] || continue
        rendered_seen["$key"]=1
        appended+=("$key")
    done
    if [ "${#appended[@]}" -gt 0 ]; then
        printf '%s\n' "# Added by plebian-os-provision $PLEBIAN_OS_VERSION." >>"$out"
        for key in "${appended[@]}"; do
            printf '%s\n' "${rendered_managed[$key]}" >>"$out"
        done
        log "session config gains ${#appended[@]} key(s) this release introduces: ${appended[*]}"
    fi
    for line in "${rendered_literals[@]}"; do
        [ -z "${installed_lines[$line]:-}" ] || continue
        printf '%s\n' "$line" >>"$out"
    done
    if [ "${#unmanaged[@]}" -gt 0 ]; then
        warn "$installed assigns ${#unmanaged[@]} key(s) this run resolves for itself outside the managed form: ${unmanaged[*]}"
        warn "those lines were left exactly as they are; they win over anything written here"
    fi
}

# Every key one session config assigns, in first-assignment order.
session_env_assigned_keys() {
    local line key assignment
    local -A seen=()
    while IFS= read -r line || [ -n "$line" ]; do
        assignment="$(session_env_line_assignment "$line")"
        [ -n "$assignment" ] || continue
        key="${assignment%%$'\t'*}"
        [ -z "${seen[$key]:-}" ] || continue
        seen["$key"]=1
        printf '%s\n' "$key"
    done <"$1"
}

# What a login shell would read out of one session config for a given set of
# names: "<key>\t<set|unset>\t<value>", resolved by sourcing in a subshell with
# all of them unset first, so guarded defaults, bare operator edits and later
# overrides all land where they really land. The caller passes the same names
# for every file it compares, so a key one file assigns in a shape nothing here
# recognizes is still read out of it rather than counted as absent.
session_env_resolved_values() {
    local file="$1"
    shift
    [ "$#" -gt 0 ] || return 0
    (
        for _name in "$@"; do unset "$_name"; done
        # shellcheck source=/dev/null
        . "$file" >/dev/null 2>&1 || exit 1
        for _name in "$@"; do
            printf '%s\t%s\t%s\n' "$_name" "${!_name+set}" "${!_name-}"
        done
    )
}

# Prove the merged candidate before anything is swapped in, the way the closure
# selector proves its own: read all three files back the way a login shell would
# and refuse unless every key resolves to the value the merge promised — this
# run's for the keys it owns, the machine's for every other key it already had,
# and no key lost on the way. A candidate that cannot be read at all is refused
# for the same reason.
verify_merged_session_env() {
    local rendered="$1" installed="$2" candidate="$3"
    local key state value expected line
    local -A rendered_set=() rendered_values=()
    local -A installed_set=() installed_values=()
    local -A candidate_set=() candidate_values=()
    local -A installed_forms=() union=()
    local -a names=()

    if ! bash -n "$candidate" 2>/dev/null; then
        warn "the merged session config does not parse as shell"
        return 1
    fi
    while IFS= read -r key; do union["$key"]=1; done < <(
        session_env_assigned_keys "$rendered"
        session_env_assigned_keys "$installed"
        session_env_assigned_keys "$candidate"
    )
    names=("${!union[@]}")
    [ "${#names[@]}" -gt 0 ] || return 0
    while IFS=$'\t' read -r key state value; do
        rendered_set["$key"]="$state"; rendered_values["$key"]="$value"
    done < <(session_env_resolved_values "$rendered" "${names[@]}")
    while IFS=$'\t' read -r key state value; do
        installed_set["$key"]="$state"; installed_values["$key"]="$value"
    done < <(session_env_resolved_values "$installed" "${names[@]}")
    while IFS=$'\t' read -r key state value; do
        candidate_set["$key"]="$state"; candidate_values["$key"]="$value"
    done < <(session_env_resolved_values "$candidate" "${names[@]}")
    if [ "${#candidate_set[@]}" -eq 0 ]; then
        warn "the merged session config could not be read back"
        return 1
    fi
    while IFS=$'\t' read -r key state; do
        [ -n "${installed_forms[$key]:-}" ] || installed_forms["$key"]="$state"
    done < <(
        while IFS= read -r line || [ -n "$line" ]; do
            session_env_line_assignment "$line"
        done <"$installed"
    )

    for key in "${names[@]}"; do
        if [ "${installed_set[$key]:-}" = set ] && [ "${candidate_set[$key]:-}" != set ]; then
            warn "the merged session config would drop $key"
            return 1
        fi
        # The machine answers for every key it already had, unless this run owns
        # it and answered in the shape this script writes.
        if [ "${installed_set[$key]:-}" = set ] \
                && { [ "${installed_forms[$key]:-}" != managed ] \
                     || ! session_key_is_run_owned "$key"; }; then
            expected="${installed_values[$key]}"
        elif [ "${rendered_set[$key]:-}" = set ]; then
            expected="${rendered_values[$key]}"
        elif [ "${installed_set[$key]:-}" = set ]; then
            expected="${installed_values[$key]}"
        else
            continue
        fi
        if [ "${candidate_set[$key]:-}" != set ] \
                || [ "${candidate_values[$key]}" != "$expected" ]; then
            warn "the merged session config would read $key='${candidate_values[$key]-}' instead of '$expected'"
            return 1
        fi
    done
}

# Read one knob back out of the session config the way a login shell would see
# it: sourcing in a SUBSHELL with that name unset resolves both the guarded
# defaults write_session_default emits and a bare `NAME=value` operator edit,
# and leaves this script's own variables untouched. Only a root-owned,
# non-symlink regular file that is not group/world-writable is trusted —
# anything else is treated as "no pin" and the caller keeps its default.
session_env_pin() {
    local name="$1" env="$2" owner mode
    [ -f "$env" ] && [ ! -L "$env" ] || return 1
    owner="$(stat -c '%u' "$env" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' "$env" 2>/dev/null)" || return 1
    [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) || return 1
    (
        unset "$name"
        # shellcheck source=/dev/null
        . "$env" >/dev/null 2>&1 || exit 1
        [ -n "${!name+x}" ] || exit 1
        printf '%s' "${!name}"
    )
}

# Step 5 rewrites /etc/pleb/session.env wholesale, so a window-manager choice an
# operator pinned there by hand would silently revert on a reprovision. Explicit
# environment wins, then that existing pin (an operator who set PLEB_WM=none
# keeps a no-WM session), then the distribution defaults: Openbox as a safety
# net, with GUI applications kept inside Kilix pages and panes.
resolve_session_wm_defaults() {
    local env=/etc/pleb/session.env pinned
    if [ -z "$PLEB_WM" ] && pinned="$(session_env_pin PLEB_WM "$env")"; then
        PLEB_WM="$pinned"
    fi
    if [ -z "$KILIX_RUN_ALIASES" ] \
            && pinned="$(session_env_pin KILIX_RUN_ALIASES "$env")"; then
        KILIX_RUN_ALIASES="$pinned"
    fi
    PLEB_WM="${PLEB_WM:-openbox}"
    KILIX_RUN_ALIASES="${KILIX_RUN_ALIASES:-1}"
}

install_no_beep_defaults() {
    local conf=/etc/modprobe.d/plebian-os-no-beep.conf
    log "disabling kernel speaker beeps -> $conf"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + write $conf (blacklist pcspkr snd_pcsp)"
        echo "    + modprobe -r snd_pcsp pcspkr"
        return
    fi
    mkdir -p "$(dirname "$conf")"
    cat > "$conf" <<'EOF'
# Managed by plebian-os-provision. Keep kernel console/system beeps silent.
blacklist pcspkr
blacklist snd_pcsp
install pcspkr /bin/false
install snd_pcsp /bin/false
EOF
    modprobe -r snd_pcsp pcspkr 2>/dev/null || true
}

# --- login-time audio hold-off -----------------------------------------------
#
# A Debian package may ship a systemd *user* unit, and dh_installsystemduser's
# postinst enables it for every account on the machine. A unit that opens the
# default sound card at login holds the same card dictation records from, so
# the image would ship degraded — or absent — voice capture out of the box for
# a daemon nobody asked to run.
#
# The live case is the FluidSynth player. Kilix Amp links libfluidsynth
# in-process and renders MIDI through a General MIDI SoundFont; it never runs
# the player and does not need its daemon. But `libfluidsynth-dev` — which Amp
# builds against, and which is this image's only route to libpipewire-0.3-dev
# — carries a versioned hard `Depends: fluidsynth`. The player therefore
# reaches the image no matter what the package lists say, and dropping the
# -dev package is not available. What can be removed is the *enablement*.
#
# WHY REMOVAL RATHER THAN A MASK — corrected, and on the evidence that holds.
# Removing the enablement link is durable because deb-systemd-helper's
# `was_enabled` returns false as soon as any link it recorded is missing
# (measured against a fixture root: `was-enabled` rc 0 with the link present,
# rc 1 once it is gone). The package's own postinst asks exactly that question
# and takes its `update-state` branch instead of `enable` on every later
# install or upgrade. That is the whole reason, and it is measurable.
#
# An earlier revision of this comment justified the choice the other way round
# — "a mask does not survive an upgrade, because the postinst runs
# `deb-systemd-helper --user unmask` first". That is wrong on the real
# semantics, in both directions, and is corrected here so the next reader
# inherits the true reason. `unmask_service` refuses to remove a mask whose
# own state file under /var/lib/systemd/deb-systemd-user-helper-masked does
# not exist, and the mask written below by hand (`ln -sf /dev/null`) has no
# such state file — so it SURVIVES the postinst's unmask. The mask branch is
# therefore the stronger half, not the weaker one. It is used only where the
# enablement link is not ours to remove, because dpkg would put such a link
# straight back.
#
# THE RULE IS A CAPABILITY, NOT A PACKAGE NAME. A unit counts as holding the
# card when either signal fires:
#   1. the unit declares it *wants* the sound stack — Wants=, Requires=,
#      Requisite=, BindsTo=, PartOf= or Upholds= naming sound.target, pipewire,
#      pulseaudio or jackd;
#   2. the program its ExecStart names is dynamically linked against
#      libasound, libpulse, libpipewire or libjack.
# `After=` is deliberately NOT in signal 1's verb list. After= is a pure
# ordering relation in systemd: it says when a unit may start, never that it
# wants to start or that it opens anything. A well-behaved desktop helper that
# merely wants to run once audio is up declares exactly that and nothing else,
# and condemning it would be a false positive. A unit that is ordered after
# the sound stack *and* actually opens the card is still caught, by signal 2.
#
# WHAT STARTS A USER UNIT AT LOGIN, AND WHICH OF IT THIS READS.
#
# An enablement is a symlink in a `<unit>.wants/`, `<unit>.requires/` or
# `<unit>.upholds/` directory — systemd.unit(5) lists exactly those three for
# [Install] WantedBy=, RequiredBy= and UpheldBy=. deb-systemd-helper writes two
# of them (`$wants_dir .= '.wants' if $1 eq 'WantedBy'; $wants_dir .=
# '.requires' if $1 eq 'RequiredBy';`), `systemctl --global enable` writes all
# three, and [Install] Also= produces more links of the same three kinds. But a
# link is not the only thing that starts a unit: a unit is started because
# something that is started pulls it in, through a fragment or a drop-in.
#
# Covered — each shape below has a test, and each was checked against
# `systemd-analyze --user verify default.target` on systemd 257:
#   * .wants/, .requires/ and .upholds/ links under each of
#     AUDIO_HOLDOFF_UNIT_DIRS below — the on-disk, root-owned members of the
#     user-unit search path that `systemd-analyze --user unit-paths` reports —
#     whatever unit they sit beside.
#   * a link is read by its NAME, as systemd reads it: the name is looked up on
#     the search path, so a link whose target has a different name, or no
#     target at all, still starts the unit its name resolves to. The link's own
#     target is read only when its name resolves nowhere on the path.
#   * everything default.target pulls in, transitively: default.target is
#     itself resolved by name (so an /etc override of it, or an alias of it to
#     another target, is the file read), and for it and every unit it reaches
#     the fragment AND every drop-in is read — `<name>.d/` for the unit's own
#     name, an alias's name, a template's name and each dash-truncated prefix,
#     and the type-level `target.d/` or `service.d/`. Wants=, Requires=,
#     Requisite=, BindsTo= and Upholds= are followed. So a drop-in on the login
#     target, a drop-in on basic.target (which default.target Requires=), and
#     a type-level target.d/ drop-in are all caught.
#   * the same walk starts from every link-enabled unit, so an innocent helper
#     that is enabled and itself Wants= the daemon is caught, and the daemon —
#     not the helper — is what gets masked.
#   * detection reads every source of a unit: signal 1 and signal 2 below are
#     applied to the fragment and all its drop-ins, blanks around `=` are
#     accepted as systemd accepts them, and every ExecStart= line's program is
#     checked (a drop-in may reset and replace the fragment's).
#   * a mask (`-> /dev/null`) as the first entry for a name is honoured as the
#     negative: a masked unit cannot start however many links point at it.
#
# NOT covered, and why — each of these can start a daemon at login while this
# check says the card is free:
#   * an ExecStart= that runs the daemon through a wrapper — `sh -c "exec …"`,
#     `env`, a script, any interpreter. Signal 2 asks what the wrapper links,
#     not what it runs. Signal 1 still fires if the unit declares the stack.
#   * ~/.config/systemd/user{,.control} and ~/.local/share/systemd/user —
#     where `systemctl --user enable` writes. Provisioning does not own a
#     person's own configuration, and their own account's choice is not the
#     defect this exists to fix. This boundary is what makes the "deliberate"
#     branch below narrow: it can only ever see a MACHINE-WIDE choice.
#   * /etc/skel/.config/systemd/user/, which is copied into every NEW account:
#     a machine-wide choice made through skel lands in the per-account
#     directories above, and is exempt with them.
#   * /run/user/<uid>/systemd/{user.control,transient,generator*} — per-boot,
#     per-user, created by a running user systemd. An image cannot carry them.
#   * generators, which synthesise units at every boot from state that cannot
#     be read from here — including systemd-xdg-autostart-generator, which
#     turns /etc/xdg/autostart/*.desktop into units started with the session.
#   * what the desktop session starts rather than default.target: a drop-in on,
#     or a fragment pull-in of, graphical-session.target and its kin is read
#     only if something the walk reaches pulls that target in. Links in their
#     .wants/ directories ARE read, by the link scan above.
#   * dependencies systemd adds by itself (DefaultDependencies=, slices,
#     socket-, path- and D-Bus-activation) are not followed, and neither is a
#     timer to the service it fires later.
#   * of two same-named drop-ins, systemd keeps only the higher-priority one;
#     this deduplicates only within one `.d/` name, so it may read a drop-in
#     systemd would ignore (a possible false positive, never a false negative).
#   * Requisite= is followed although it starts nothing by itself (the same
#     direction of error).
#   * non-Debian package relations. Everything here is Debian 13.
#
# The image's own sound server is supposed to own the card, and is the one
# thing named here: disabling it would take audio away rather than free it.
SOUND_SERVER_USER_UNITS="pulseaudio.service pulseaudio.socket pipewire.service \
pipewire.socket pipewire-pulse.service pipewire-pulse.socket wireplumber.service"

# The root-owned, on-disk members of the user-unit search path, highest
# priority first, as `systemd-analyze --user unit-paths` orders them. On a
# merged-usr Debian /lib/systemd/user IS /usr/lib/systemd/user, which is why
# only the canonical spelling appears.
AUDIO_HOLDOFF_UNIT_DIRS=(
    /etc/systemd/user
    /run/systemd/user
    /usr/local/share/systemd/user
    /usr/share/systemd/user
    /usr/local/lib/systemd/user
    /usr/lib/systemd/user
)

# The three directory suffixes systemd treats as enablement.
AUDIO_HOLDOFF_ENABLEMENT_SUFFIXES=(.wants .requires .upholds)

# Where a removal is recorded so it is never silent. Outside the provisioning
# root transaction on purpose: it is a log of what was done, and a rollback
# that erased the record would hide the very thing this exists to show.
AUDIO_HOLDOFF_RECORD=/var/lib/plebian-os/audio-holdoff.log

audio_holdoff_root() { printf '%s' "${PLEBIAN_OS_AUDIO_HOLDOFF_ROOT:-}"; }

unit_is_the_sound_server() {
    case " $SOUND_SERVER_USER_UNITS " in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

# Follow a symlink chain INSIDE the root. Debian writes unit links absolute, so
# an unprefixed readlink -f would leave the tree under test and read the build
# host's own files. Prints the final path, or /dev/null for a mask.
audio_holdoff_resolve() {
    local root="$1" path="$2" target hops=0
    while [ -L "$path" ]; do
        hops=$((hops + 1))
        [ "$hops" -le 16 ] || return 1
        target=$(readlink "$path" 2>/dev/null) || return 1
        case "$target" in
            /dev/null) printf '/dev/null'; return 0 ;;
            /*) path="$root$target" ;;
            *) path="${path%/*}/$target" ;;
        esac
    done
    printf '%s' "$path"
}

# The first entry for a unit NAME in search-path order — the one systemd uses.
# Only a symlink (followed or not, dangling or not) or a regular file counts:
# systemd passes over a directory, a FIFO or a socket of that name and loads
# the unit from further down the path. Stopping at one would blind every check
# below to a unit systemd 257 still starts (checked with a directory, a FIFO
# and a socket at /etc/systemd/user/<unit> plus a drop-in Wants=).
audio_holdoff_unit_entry() {
    local root="$1" unit="$2" dir
    for dir in "${AUDIO_HOLDOFF_UNIT_DIRS[@]}"; do
        if [ -L "$root$dir/$unit" ] || [ -f "$root$dir/$unit" ]; then
            printf '%s' "$root$dir/$unit"
            return 0
        fi
    done
    return 1
}

# A masked unit cannot start, however many links or drop-ins name it.
unit_is_masked() {
    local entry
    entry=$(audio_holdoff_unit_entry "$1" "$2") || return 1
    [ "$(audio_holdoff_resolve "$1" "$entry")" = /dev/null ]
}

# Resolve a unit NAME to its unit file the way systemd does: the first entry in
# search-path order wins, a link there (an alias) is followed inside the root,
# and a template instance falls back to its template. A mask is not a file.
audio_holdoff_unit_file() {
    local root="$1" unit="$2" entry file
    if ! entry=$(audio_holdoff_unit_entry "$root" "$unit"); then
        case "$unit" in
            *@?*.*)
                entry=$(audio_holdoff_unit_entry "$root" \
                    "${unit%%@*}@.${unit##*.}") || return 1
                ;;
            *) return 1 ;;
        esac
    fi
    file=$(audio_holdoff_resolve "$root" "$entry") || return 1
    [ "$file" != /dev/null ] && [ -f "$file" ] || return 1
    printf '%s' "$file"
}

# Every file systemd reads for a unit NAME, one per line: its fragment (when it
# has one), then the `*.conf` drop-ins of each name the unit answers to — its
# own, its alias's (the fragment's file name), its template's, each
# dash-truncated prefix (`foo-.service.d/` for foo-bar.service), and the
# type-level `service.d/` or `target.d/` — in every search directory. Of two
# drop-ins with the same file name in the same `.d` name, the higher-priority
# directory's wins, as in systemd.
audio_holdoff_unit_sources() {
    local root="$1" unit="$2" file type stem prefix name dir conf
    local -a names=()
    local -A taken=()
    type=${unit##*.}
    names=("$unit")
    if file=$(audio_holdoff_unit_file "$root" "$unit"); then
        printf '%s\n' "$file"
        [ "${file##*/}" = "$unit" ] || names+=("${file##*/}")
    fi
    case "$unit" in *@?*.*) names+=("${unit%%@*}@.$type") ;; esac
    stem=${unit%.*}
    prefix=
    while [[ "$stem" == *-* ]]; do
        prefix+="${stem%%-*}-"
        stem=${stem#*-}
        names+=("$prefix.$type")
    done
    names+=("$type")
    for dir in "${AUDIO_HOLDOFF_UNIT_DIRS[@]}"; do
        for name in "${names[@]}"; do
            for conf in "$root$dir/$name.d"/*.conf; do
                if [ ! -e "$conf" ] && [ ! -L "$conf" ]; then
                    continue
                fi
                if [ -n "${taken[$name/${conf##*/}]+x}" ]; then
                    continue
                fi
                taken[$name/${conf##*/}]=1
                conf=$(audio_holdoff_resolve "$root" "$conf") || continue
                if [ "$conf" != /dev/null ] && [ -f "$conf" ]; then
                    printf '%s\n' "$conf"
                fi
            done
        done
    done
}

# Who asked for this enablement. deb-systemd-helper records every user-instance
# link it creates under /var/lib/systemd/deb-systemd-user-helper-enabled,
# mirroring the path below /etc/systemd/user — so a link under /etc with no
# matching record was not written by any package. Someone enabled it on
# purpose, machine-wide, and that deserves to be said out loud rather than
# undone in silence. Under /usr/lib or /usr/share a link belongs to a package
# (`vendor`); under /run or /usr/local nothing dpkg installs puts one there
# (`local`), so that is announced too.
audio_holdoff_link_origin() {
    local root="$1" link="$2" rest
    case "$link" in
        "$root"/etc/systemd/user/*)
            rest=${link#"$root"/etc/systemd/user/}
            if [ -e "$root/var/lib/systemd/deb-systemd-user-helper-enabled/$rest" ]; then
                printf 'package'
            else
                printf 'deliberate'
            fi
            ;;
        "$root"/usr/lib/systemd/user/*|"$root"/usr/share/systemd/user/*)
            printf 'vendor' ;;
        *) printf 'local' ;;
    esac
}

# True when a site sits where only packages write. Everything else — /etc,
# /run, /usr/local — may be somebody's own choice.
audio_holdoff_site_is_packaged() {
    local root="$1" site="$2"
    case "$site" in
        "$root"/usr/lib/systemd/user/*|"$root"/usr/share/systemd/user/*) return 0 ;;
        *) return 1 ;;
    esac
}

# The unit names a unit file or drop-in pulls in at start. One awk, no
# pipeline: nothing here can die of SIGPIPE and be read as "nothing found".
audio_holdoff_pulled_units() {
    awk '/^[ \t]*(Wants|Requires|Requisite|BindsTo|Upholds)[ \t]*=/ {
            sub(/^[ \t]*[A-Za-z]+[ \t]*=[ \t]*/, "")
            for (i = 1; i <= NF; i++) print $i
         }' "$1" 2>/dev/null
}

# unit_holds_default_sound_card ROOT FILE... — FILE is every source of one unit
# (its fragment and its drop-ins), so a drop-in that sets the real ExecStart=
# or adds a Wants= is read as systemd reads it.
unit_holds_default_sound_card() {
    local root="$1" program linkage
    shift
    [ "$#" -gt 0 ] || return 1
    # Signal 1 — the unit's own declaration that it WANTS the sound stack at
    # login. Ordering (After=) is not use and is not in this list; see the
    # header. grep reads files here; there is no pipeline to mask its status.
    # systemd accepts blanks around `=`, so this does too.
    if grep -qsE '^[[:blank:]]*(Wants|Requires|Requisite|BindsTo|PartOf|Upholds)[[:blank:]]*=.*(sound\.target|pipewire|pulseaudio|jackd)' \
            "$@"; then
        return 0
    fi
    # Signal 2 — a program it starts is linked against an audio client
    # library, whatever the unit chose to declare. Every ExecStart= line of
    # every source is checked: a drop-in may reset and replace the fragment's.
    while IFS= read -r program; do
        case "$program" in /*) ;; *) continue ;; esac
        [ -x "$root$program" ] || continue
        # `ldd ... | grep -q` is the shape that silently fails: grep exits at
        # the first match, ldd dies of SIGPIPE once the 64 KiB pipe buffer
        # fills, and under `set -o pipefail` the pipeline reports 141 — so a
        # unit that DOES link the sound stack reads as clean. Measured on this
        # checker before it was fixed: a linkage report of 522 KB gave 141 ten
        # times out of ten, and a short one gave 0 twenty times out of twenty,
        # which is why the test that guards this feeds it a report larger than
        # the buffer. Materialise ldd's output, then match it without a pipe.
        linkage=$(ldd "$root$program" 2>/dev/null) || linkage=
        case "$linkage" in
            *libasound*|*libpulse*|*libpipewire*|*libjack*) return 0 ;;
        esac
    done < <(sed -n 's/^[[:blank:]]*ExecStart[[:blank:]]*=[[:blank:]]*[-@+!:]*\([^[:blank:]]*\).*/\1/p' \
        "$@" 2>/dev/null)
    return 1
}

# Report UNIT if it would start and hold the card. SITE is what starts it (an
# enablement link, a drop-in, or another unit's fragment) and ORIGIN says which.
audio_holdoff_consider() {
    local root="$1" unit="$2" site="$3" origin="$4" file
    local -a sources=()
    if unit_is_the_sound_server "$unit" || unit_is_masked "$root" "$unit"; then
        return 0
    fi
    if file=$(audio_holdoff_unit_file "$root" "$unit"); then
        # An alias of the sound server is still the sound server.
        if unit_is_the_sound_server "${file##*/}"; then
            return 0
        fi
        mapfile -t sources < <(audio_holdoff_unit_sources "$root" "$unit")
    else
        # systemd uses a link's NAME, not the file it points at. Only when that
        # name resolves nowhere on the search path is the link's own target
        # read, and only if it carries the same name (a unit linked in from
        # outside the path). A dangling or misnamed link whose name does
        # resolve was handled above, by the name.
        case "$origin" in dropin|pulled) return 0 ;; esac
        [ -L "$site" ] || return 0
        file=$(audio_holdoff_resolve "$root" "$site") || return 0
        if [ "$file" = /dev/null ] || [ ! -f "$file" ] \
                || [ "${file##*/}" != "$unit" ]; then
            return 0
        fi
        sources=("$file")
    fi
    if unit_holds_default_sound_card "$root" "${sources[@]}"; then
        printf '%s\t%s\t%s\n' "$unit" "$site" "$origin"
    fi
    return 0
}

# Prints "unit<TAB>site<TAB>origin" for every user unit that would start at
# login and hold the default sound card. Silence means the capability is
# intact. Origin is one of:
#   package    a link under /etc that deb-systemd-helper recorded
#   deliberate a link under /etc that no package created
#   vendor     a link under /usr/lib or /usr/share, which dpkg owns and restores
#   local      a link under /run or /usr/local, which no package writes
#   dropin     a `*.conf` drop-in of a unit started at login pulls it in
#   pulled     the fragment of a unit started at login pulls it in
# Each unit<TAB>site pair is printed once: a type-level target.d/ drop-in, for
# one, applies to every target the walk reaches.
enabled_audio_holding_user_units() {
    local found line
    local -A printed=()
    found=$(audio_holdoff_enumerate) || return 1
    while IFS= read -r line; do
        if [ -z "$line" ] || [ -n "${printed[${line%$'\t'*}]+x}" ]; then
            continue
        fi
        printed[${line%$'\t'*}]=1
        printf '%s\n' "$line"
    done <<< "$found"
}

audio_holdoff_enumerate() {
    local root link unit dir suffix file wanted origin i=0
    local -a queue=() sources=()
    local -A followed=()
    root=$(audio_holdoff_root)
    # Every enablement link, in every root-owned directory of the search path.
    for dir in "${AUDIO_HOLDOFF_UNIT_DIRS[@]}"; do
        for suffix in "${AUDIO_HOLDOFF_ENABLEMENT_SUFFIXES[@]}"; do
            for link in "$root$dir"/*"$suffix"/*; do
                [ -L "$link" ] || continue
                unit=${link##*/}
                audio_holdoff_consider "$root" "$unit" "$link" \
                    "$(audio_holdoff_link_origin "$root" "$link")"
                queue+=("$unit")
            done
        done
    done
    # Then everything the login target, and every unit enabled above, pulls
    # in — through its fragment and every drop-in, transitively. This is what
    # catches an innocent helper that Wants= the daemon, a drop-in on the
    # login target or on basic.target, a type-level target.d/ drop-in, and an
    # /etc override or alias of default.target.
    queue+=(default.target)
    while [ "$i" -lt "${#queue[@]}" ]; do
        unit=${queue[$i]}
        i=$((i + 1))
        if [ -n "${followed[$unit]+x}" ] || unit_is_masked "$root" "$unit"; then
            continue
        fi
        followed[$unit]=1
        mapfile -t sources < <(audio_holdoff_unit_sources "$root" "$unit")
        for file in "${sources[@]}"; do
            [ -n "$file" ] || continue
            case "$file" in
                *.conf) origin=dropin ;;
                *) origin=pulled ;;
            esac
            while IFS= read -r wanted; do
                [ -n "$wanted" ] || continue
                audio_holdoff_consider "$root" "$wanted" "$file" "$origin"
                queue+=("$wanted")
            done < <(audio_holdoff_pulled_units "$file")
        done
    done
}

# Something already at /etc/systemd/user/<unit> that is not our mask: a regular
# file is a unit an administrator wrote by hand, and a link is an alias or a
# `systemctl link`. `ln -sf /dev/null` over it would destroy either, with no
# backup. The mask is refused instead — never written over the top. A
# directory, FIFO or socket there blocks the mask too, although systemd passes
# over it when it looks the unit up: it is still somebody's, and `ln -s` would
# put the mask inside a directory rather than in its place.
audio_holdoff_mask_is_blocked() {
    local override="$1/etc/systemd/user/$2"
    if [ -L "$override" ] && [ "$(readlink "$override")" = /dev/null ]; then
        return 1
    fi
    [ -e "$override" ] || [ -L "$override" ]
}

configure_pulseaudio_ownership() {
    local root profile unit override
    root=$(audio_holdoff_root)
    profile="$root/etc/wireplumber/wireplumber.conf.d/50pleb-video-only.conf"
    # Only enforce the Pleb video-only policy once that profile is deployed.
    # The first dependency pass can precede `pleb install`.
    [ -f "$profile" ] || return 0
    grep -Eq '^[[:space:]]*wireplumber\.profile[[:space:]]*=[[:space:]]*video-only' \
        "$profile" || return 0
    audio_holdoff_unit_file "$root" pulseaudio.service >/dev/null \
        || { warn "video-only WirePlumber requires the PulseAudio service"; return 1; }
    # A package recommendation can enable both Pulse servers. A mask survives
    # later package upgrades; per-user overrides remain the user's choice.
    for unit in pipewire-pulse.service pipewire-pulse.socket; do
        if audio_holdoff_mask_is_blocked "$root" "$unit"; then
            warn "refusing to replace custom audio unit: /etc/systemd/user/$unit"
            return 1
        fi
    done
    for unit in pipewire-pulse.service pipewire-pulse.socket; do
        override="$root/etc/systemd/user/$unit"
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + mask $unit globally; PulseAudio owns audio, PipeWire owns video"
        elif [ ! -L "$override" ]; then
            mkdir -p -- "$root/etc/systemd/user" || return 1
            ln -s /dev/null "$override" || return 1
        fi
    done
}

disable_audio_holding_user_units() {
    local root found remaining link unit origin record stamp outcome
    root=$(audio_holdoff_root)
    configure_pulseaudio_ownership || return 1
    log "checking for login-time daemons that would hold the default sound card"
    found=$(enabled_audio_holding_user_units)
    if [ -z "$found" ]; then
        log "no enabled user unit holds the default sound card"
        return 0
    fi
    record="$root$AUDIO_HOLDOFF_RECORD"
    stamp=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null) || stamp=unknown
    while IFS=$'\t' read -r unit link origin; do
        [ -n "$unit" ] || continue
        if [ "$origin" = deliberate ]; then
            # Someone enabled this machine-wide on purpose: no package
            # recorded the link. It is still removed, because the image
            # promises that voice capture works out of the box and the
            # acceptance check fails the image while the card is held — but
            # it is never removed quietly. A person who wants this daemon can
            # have it for their own account, in a directory this provisioner
            # does not touch at all.
            warn "$unit was enabled machine-wide on purpose — no package created"
            warn "  $link — and it holds the default sound card that dictation"
            warn "  records from. Plebian-OS is disabling it and recording that in"
            warn "  $AUDIO_HOLDOFF_RECORD."
            warn "  To keep it for one account instead, where provisioning never"
            warn "  looks:  systemctl --user enable $unit"
        elif [ "$origin" != package ] && audio_holdoff_mask_is_blocked "$root" "$unit"; then
            warn "$unit is started at login by $link and holds the default sound"
            warn "  card that dictation records from, but /etc/systemd/user/$unit"
            warn "  already exists — a unit file, a link or something else someone put"
            warn "  there by hand."
            warn "  Plebian-OS will NOT mask it over the top of that: it is left exactly"
            warn "  as it is, and the refusal is recorded in $AUDIO_HOLDOFF_RECORD."
            warn "  To free the card, remove what pulls it in ($link),"
            warn "  or move /etc/systemd/user/$unit aside so the unit can be masked."
        elif [ "$origin" != package ] \
                && ! audio_holdoff_site_is_packaged "$root" "$link"; then
            # Not a link dpkg recorded and not in a directory only packages
            # write, so this too may be someone's choice. The remedy is a mask,
            # which a per-account copy of the unit outranks.
            warn "$unit is started at login by $link, which is not where a"
            warn "  package puts things — it may be someone's choice — and it holds"
            warn "  the default sound card that dictation records from. Plebian-OS"
            warn "  is masking it machine-wide and recording that in"
            warn "  $AUDIO_HOLDOFF_RECORD."
            warn "  To keep it for one account instead, copy its unit file into"
            warn "  ~/.config/systemd/user/ (which outranks the mask) and enable it there."
        fi
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + disable user unit $unit ($origin: holds the default sound card)"
            continue
        fi
        case "$origin" in
            package|deliberate)
                log "disabling user unit $unit -> $link"
                rm -f "$link"
                outcome=removed
                ;;
            *)
                # The enablement is not ours to remove: dpkg would restore a
                # link it owns, and a drop-in or another unit's fragment is
                # not a link at all. Override the unit itself instead. This
                # mask outlives the package's own postinst unmask (see the
                # header), which is what makes it the right tool here.
                if audio_holdoff_mask_is_blocked "$root" "$unit"; then
                    outcome=refused
                elif unit_is_masked "$root" "$unit"; then
                    outcome=masked
                else
                    log "masking user unit $unit (started by $link, which this image does not own)"
                    mkdir -p "$root/etc/systemd/user"
                    # -s without -f: never replace whatever may be there.
                    ln -s /dev/null "$root/etc/systemd/user/$unit"
                    outcome=masked
                fi
                ;;
        esac
        mkdir -p "${record%/*}" 2>/dev/null || true
        printf '%s\t%s\t%s\t%s\t%s\n' "$stamp" "$unit" "$origin" "$link" \
            "$outcome" >> "$record" 2>/dev/null || true
    done <<< "$found"
    if [ "$DRY_RUN" = 1 ]; then
        return 0
    fi
    # The verdict is re-measured, never assumed from the removals above.
    remaining=$(enabled_audio_holding_user_units)
    [ -z "$remaining" ] || die "user units still hold the default sound card: $(
        printf '%s\n' "$remaining" | cut -f1 | sort -u | tr '\n' ' ')(see the warnings above)"
    return 0
}

validate_desktop_wallpaper() {
    local path="$1" actual
    [ -f "$path" ] && [ ! -L "$path" ] \
        || die "desktop wallpaper is not a safe regular file: $path"
    command -v sha256sum >/dev/null 2>&1 \
        || die "sha256sum is required to validate the desktop wallpaper"
    actual="$(sha256sum "$path" | awk '{print $1}')" \
        || die "could not hash desktop wallpaper: $path"
    [ "$actual" = "$DESKTOP_WALLPAPER_SHA256" ] \
        || die "desktop wallpaper checksum mismatch: $path"
    python3 - "$path" <<'PY' \
        || die "desktop wallpaper does not satisfy the 1920x1080 RGB PNG contract: $path"
import pathlib
import struct
import sys

data = pathlib.Path(sys.argv[1]).read_bytes()
if data[:8] != b"\x89PNG\r\n\x1a\n" or data[12:16] != b"IHDR":
    raise SystemExit(1)
width, height, depth, color_type, compression, filtering, interlace = \
    struct.unpack(">IIBBBBB", data[16:29])
if (width, height, depth, color_type, compression, filtering, interlace) != \
        (1920, 1080, 8, 2, 0, 0, 0):
    raise SystemExit(1)
PY
}

as_target_readonly() {
    if [ "$(id -u)" = "$TARGET_UID" ] && [ "$(id -g)" = "$TARGET_GID" ]; then
        "$@"
        return
    fi
    if [ "$(id -u)" != 0 ]; then
        die "cannot validate $TARGET_USER's Plebian-OS checkout without root"
    fi
    command -v setpriv >/dev/null 2>&1 \
        || die "setpriv is required to validate the target user's Plebian-OS checkout"
    setpriv --reuid "$TARGET_UID" --regid "$TARGET_GID" --init-groups \
        --reset-env -- env \
        ${GIT_CONFIG_GLOBAL:+"GIT_CONFIG_GLOBAL=$GIT_CONFIG_GLOBAL"} \
        ${GIT_ALLOW_PROTOCOL:+"GIT_ALLOW_PROTOCOL=$GIT_ALLOW_PROTOCOL"} \
        ${GIT_CONFIG_NOSYSTEM:+"GIT_CONFIG_NOSYSTEM=$GIT_CONFIG_NOSYSTEM"} \
        ${GIT_TERMINAL_PROMPT:+"GIT_TERMINAL_PROMPT=$GIT_TERMINAL_PROMPT"} \
        ${KILIX_SOURCE_CARRIER_MANIFEST:+"KILIX_SOURCE_CARRIER_MANIFEST=$KILIX_SOURCE_CARRIER_MANIFEST"} \
        ${KILIX_SOURCE_CARRIER_SHA256:+"KILIX_SOURCE_CARRIER_SHA256=$KILIX_SOURCE_CARRIER_SHA256"} \
        "$@"
}

validated_checkout_wallpaper() {
    local checkout="$PLEBIAN_OS_DIR" asset remote dirty tracked_blob working_blob
    local owner checkout_real home_real actual resolved fetch_head fetch_mode fetch_lines
    local tag_marker branch_marker
    [ -n "$checkout" ] \
        || die "no PLEBIAN_OS checkout configured for the wallpaper migration"
    case "$checkout" in /*) ;; *) die "PLEBIAN_OS_DIR must be absolute: $checkout" ;; esac
    [ -d "$checkout" ] && [ ! -L "$checkout" ] \
        || die "target user's Plebian-OS checkout is missing or unsafe: $checkout"
    checkout_real="$(readlink -f -- "$checkout" 2>/dev/null)" \
        || die "could not resolve Plebian-OS checkout: $checkout"
    home_real="$(readlink -f -- "$USER_HOME" 2>/dev/null)" \
        || die "could not resolve target home: $USER_HOME"
    case "$checkout_real" in
        "$home_real"/*) ;;
        *) die "Plebian-OS checkout must remain inside $TARGET_USER's home: $checkout" ;;
    esac
    owner="$(stat -c '%u' "$checkout_real" 2>/dev/null)" \
        || die "could not inspect Plebian-OS checkout: $checkout"
    [ "$owner" = "$TARGET_UID" ] \
        || die "Plebian-OS checkout is not owned by $TARGET_USER: $checkout"
    if [ -L "$checkout/.git" ] \
        || { [ ! -d "$checkout/.git" ] && [ ! -f "$checkout/.git" ]; }; then
        die "Plebian-OS path is not a safe git checkout: $checkout"
    fi
    remote="$(as_target_readonly git -C "$checkout" config --get remote.origin.url 2>/dev/null)" \
        || die "could not validate Plebian-OS checkout origin"
    if [ "$remote" != "$PLEBIAN_OS_REPO" ] \
        && [ "${PLEBIAN_OS_TRUST_EXISTING_CHECKOUT:-0}" != 1 ]; then
        die "Plebian-OS checkout at $checkout has origin '$remote', expected '$PLEBIAN_OS_REPO'"
    fi
    dirty="$(as_target_readonly git -C "$checkout" status --porcelain --untracked-files=normal 2>/dev/null)" \
        || die "could not inspect Plebian-OS checkout state"
    [ -z "$dirty" ] \
        || die "Plebian-OS checkout has local changes; refusing wallpaper migration"

    asset="$checkout/assets/desktop/plebian-os.png"
    [ -f "$asset" ] && [ ! -L "$asset" ] \
        || die "validated Plebian-OS checkout lacks the tracked desktop wallpaper: $asset"
    tracked_blob="$(as_target_readonly git -C "$checkout" rev-parse \
        'HEAD:assets/desktop/plebian-os.png' 2>/dev/null)" \
        || die "desktop wallpaper is not tracked at Plebian-OS checkout HEAD"
    working_blob="$(as_target_readonly git -C "$checkout" hash-object -- "$asset" 2>/dev/null)" \
        || die "could not bind desktop wallpaper to Plebian-OS checkout HEAD"
    [ "$working_blob" = "$tracked_blob" ] \
        || die "desktop wallpaper differs from Plebian-OS checkout HEAD"
    if [ -n "$PLEBIAN_OS_REF" ]; then
        actual="$(as_target_readonly git -C "$checkout" rev-parse --verify HEAD 2>/dev/null)" \
            || die "could not resolve Plebian-OS checkout HEAD"
        resolved="$(as_target_readonly git -C "$checkout" rev-parse --verify \
            "${PLEBIAN_OS_REF}^{commit}" 2>/dev/null || true)"
        if [ -z "$resolved" ]; then
            # checkout_pinned_ref deliberately resolves the fetched object from
            # FETCH_HEAD and detaches without creating a local tag. Preserve
            # that trust shape for release-tag upgrades: accept only the one
            # safe FETCH_HEAD record naming the requested tag/branch and only
            # when its commit is exactly the current detached HEAD.
            fetch_head="$(as_target_readonly git -C "$checkout" rev-parse \
                --path-format=absolute --git-path FETCH_HEAD 2>/dev/null)" \
                || die "could not locate FETCH_HEAD for PLEBIAN_OS_REF=$PLEBIAN_OS_REF"
            [ -f "$fetch_head" ] && [ ! -L "$fetch_head" ] \
                || die "missing or unsafe FETCH_HEAD for PLEBIAN_OS_REF=$PLEBIAN_OS_REF"
            owner="$(stat -c '%u' "$fetch_head" 2>/dev/null)" \
                || die "could not inspect Plebian-OS FETCH_HEAD"
            fetch_mode="$(stat -c '%a' "$fetch_head" 2>/dev/null)" \
                || die "could not inspect Plebian-OS FETCH_HEAD mode"
            [ "$owner" = "$TARGET_UID" ] && (( (8#$fetch_mode & 8#22) == 0 )) \
                || die "Plebian-OS FETCH_HEAD has unsafe ownership or mode"
            fetch_lines="$(as_target_readonly awk 'END { print NR }' "$fetch_head")"
            [ "$fetch_lines" = 1 ] \
                || die "PLEBIAN_OS_REF fallback requires exactly one FETCH_HEAD record"
            tag_marker="$(printf "\t\ttag '%s' of " "$PLEBIAN_OS_REF")"
            branch_marker="$(printf "\t\tbranch '%s' of " "$PLEBIAN_OS_REF")"
            if ! as_target_readonly grep -Fq -- "$tag_marker" "$fetch_head" \
                && ! as_target_readonly grep -Fq -- "$branch_marker" "$fetch_head"; then
                die "FETCH_HEAD does not name PLEBIAN_OS_REF=$PLEBIAN_OS_REF"
            fi
            resolved="$(as_target_readonly git -C "$checkout" rev-parse --verify \
                'FETCH_HEAD^{commit}' 2>/dev/null)" \
                || die "FETCH_HEAD does not resolve to a commit"
        fi
        [ "$actual" = "$resolved" ] \
            || die "Plebian-OS checkout HEAD does not match PLEBIAN_OS_REF=$PLEBIAN_OS_REF"
    fi
    printf '%s\n' "$asset"
}

copy_wallpaper_as_target_bounded() {
    local source="$1" destination="$2"
    local limit="${3:-$DESKTOP_WALLPAPER_MAX_BYTES}" label="${4:-desktop wallpaper}"
    local output_fd rc=0
    command -v timeout >/dev/null 2>&1 \
        || die "timeout is required for the unprivileged wallpaper copy"
    exec {output_fd}>"$destination" \
        || die "could not open private wallpaper staging file"
    if as_target_readonly timeout 30s python3 - \
        "$source" "$limit" "$label" >&"$output_fd" <<'PY'
import sys

source, limit_text, label = sys.argv[1:]
limit = int(limit_text)
total = 0
with open(source, "rb", buffering=0) as stream:
    while True:
        chunk = stream.read(min(1024 * 1024, limit + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            raise SystemExit(f"{label} exceeds bounded copy limit")
        sys.stdout.buffer.write(chunk)
PY
    then
        rc=0
    else
        rc=$?
    fi
    exec {output_fd}>&-
    return "$rc"
}

install_desktop_wallpaper() {
    local repo_root="$SELF_DIR/.." repo_asset source="" dest_dir tmp owner mode size path
    repo_asset="$repo_root/assets/desktop/plebian-os.png"

    # Establish a trusted fixed path before probing or reading the installed
    # asset.  Only the two distribution-owned children may be absent; their
    # fixed ancestors must already be real, root-owned, non-writable dirs.
    for path in / /usr /usr/share; do
        [ -d "$path" ] && [ ! -L "$path" ] \
            || die "wallpaper destination ancestor is unsafe: $path"
        owner="$(stat -c '%u' "$path" 2>/dev/null)" \
            || die "could not inspect wallpaper destination ancestor: $path"
        mode="$(stat -c '%a' "$path" 2>/dev/null)" \
            || die "could not inspect wallpaper destination ancestor mode: $path"
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            || die "wallpaper destination ancestor is not safely root-owned: $path"
    done
    dest_dir="$(dirname "$DESKTOP_WALLPAPER_DST")"
    for path in "$PLEBIAN_OS_DATADIR" "$dest_dir"; do
        [ ! -L "$path" ] || die "refusing symlink in wallpaper destination: $path"
        if [ -e "$path" ] && [ ! -d "$path" ]; then
            die "wallpaper destination component is not a directory: $path"
        fi
        if [ ! -e "$path" ] && [ "$DRY_RUN" != 1 ]; then
            install -d -o root -g root -m 0755 "$path" \
                || die "could not create wallpaper destination: $path"
            DESKTOP_WALLPAPER_CREATED_DIRS+=("$path")
        fi
        if [ -e "$path" ]; then
            owner="$(stat -c '%u' "$path" 2>/dev/null)" \
                || die "could not inspect wallpaper destination: $path"
            mode="$(stat -c '%a' "$path" 2>/dev/null)" \
                || die "could not inspect wallpaper destination mode: $path"
            [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
                && (( (8#$mode & 8#1) != 0 )) \
                || die "wallpaper destination is not safely root-owned: $path"
        fi
    done

    # A repository checkout is authoritative.  Do not silently reuse an older
    # installed copy if the tracked asset disappeared from a bootstrap checkout.
    if [ -f "$repo_root/VERSION" ]; then
        [ -f "$repo_asset" ] && [ ! -L "$repo_asset" ] \
            || die "tracked desktop wallpaper missing or unsafe: $repo_asset"
        source="$repo_asset"
    elif [ -f "$DESKTOP_WALLPAPER_DST" ] && [ ! -L "$DESKTOP_WALLPAPER_DST" ]; then
        # The remastered ISO stages the asset before firstboot starts.
        source="$DESKTOP_WALLPAPER_DST"
    elif [ -e "$DESKTOP_WALLPAPER_DST" ] || [ -L "$DESKTOP_WALLPAPER_DST" ]; then
        die "installed desktop wallpaper is present but unsafe: $DESKTOP_WALLPAPER_DST"
    else
        # Upgrade bridge: the immutable v0.1.1 updater can deploy this new
        # provisioner but cannot know about the newly added OS-layer payloads.
        # A full reprovision may recover the wallpaper only from the target user's
        # clean, origin-checked checkout and exact tracked blob.
        source="$(validated_checkout_wallpaper)"
    fi

    log "installing Plebian-OS desktop wallpaper -> $DESKTOP_WALLPAPER_DST"
    if [ "$DRY_RUN" = 1 ]; then
        if [ "$source" = "$DESKTOP_WALLPAPER_DST" ]; then
            owner="$(stat -c '%u' "$source" 2>/dev/null)" \
                || die "could not inspect installed desktop wallpaper"
            mode="$(stat -c '%a' "$source" 2>/dev/null)" \
                || die "could not inspect installed desktop wallpaper mode"
            size="$(stat -c '%s' "$source" 2>/dev/null)" \
                || die "could not inspect installed desktop wallpaper size"
            [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -le "$DESKTOP_WALLPAPER_MAX_BYTES" ] \
                && [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
                || die "installed desktop wallpaper has unsafe ownership, mode, or size"
            validate_desktop_wallpaper "$source"
        else
            tmp="$(mktemp "${TMPDIR:-/tmp}/plebian-os-wallpaper-validate.XXXXXX")" \
                || die "could not create private wallpaper validation file"
            chmod 0600 "$tmp" || { rm -f -- "$tmp"; die "could not secure wallpaper validation file"; }
            if ! copy_wallpaper_as_target_bounded "$source" "$tmp"; then
                rm -f -- "$tmp"
                die "could not copy the desktop wallpaper as $TARGET_USER"
            fi
            if ! (validate_desktop_wallpaper "$tmp"); then
                rm -f -- "$tmp"
                return 1
            fi
            rm -f -- "$tmp"
        fi
        echo "    + install root:root 0644 $source $DESKTOP_WALLPAPER_DST (atomic replace)"
        return 0
    fi

    [ ! -L "$DESKTOP_WALLPAPER_DST" ] \
        || die "refusing symlink wallpaper destination: $DESKTOP_WALLPAPER_DST"

    if [ "$source" != "$DESKTOP_WALLPAPER_DST" ]; then
        tmp="$(mktemp "$dest_dir/.plebian-os.png.XXXXXX")" \
            || die "could not stage the desktop wallpaper"
        DESKTOP_WALLPAPER_TMP="$tmp"
        chown root:root "$tmp" && chmod 0600 "$tmp" \
            || die "could not secure private wallpaper staging file"
        if ! copy_wallpaper_as_target_bounded "$source" "$tmp"; then
            rm -f -- "$tmp"
            DESKTOP_WALLPAPER_TMP=""
            die "could not copy the desktop wallpaper as $TARGET_USER"
        fi
        if ! validate_desktop_wallpaper "$tmp"; then
            rm -f -- "$tmp"
            return 1
        fi
        chmod 0644 "$tmp" \
            || die "could not publish validated wallpaper staging permissions"
        if ! mv -fT -- "$tmp" "$DESKTOP_WALLPAPER_DST"; then
            rm -f -- "$tmp"
            DESKTOP_WALLPAPER_TMP=""
            die "could not atomically install the desktop wallpaper"
        fi
        DESKTOP_WALLPAPER_TMP=""
    else
        owner="$(stat -c '%u' "$source" 2>/dev/null)" \
            || die "could not inspect installed desktop wallpaper"
        mode="$(stat -c '%a' "$source" 2>/dev/null)" \
            || die "could not inspect installed desktop wallpaper mode"
        size="$(stat -c '%s' "$source" 2>/dev/null)" \
            || die "could not inspect installed desktop wallpaper size"
        [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -le "$DESKTOP_WALLPAPER_MAX_BYTES" ] \
            && [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            || die "installed desktop wallpaper has unsafe ownership, mode, or size"
        validate_desktop_wallpaper "$source"
        chown root:root "$DESKTOP_WALLPAPER_DST" \
            || die "could not enforce wallpaper ownership"
        chmod 0644 "$DESKTOP_WALLPAPER_DST" \
            || die "could not enforce wallpaper permissions"
    fi
    validate_desktop_wallpaper "$DESKTOP_WALLPAPER_DST"
}

install_version_marker() {
    local dest_dir tmp path owner mode

    if ! [[ "$PLEBIAN_OS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]]; then
        [ "$PLEBIAN_OS_RELEASE_MODE" != 1 ] \
            || die "release provisioning requires a semantic Plebian-OS version marker"
        warn "not installing a VERSION marker for non-semantic version '$PLEBIAN_OS_VERSION'"
        return 0
    fi

    dest_dir="$(dirname "$VERSION_MARKER_DST")"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + install root:root 0644 Plebian-OS $PLEBIAN_OS_VERSION marker -> $VERSION_MARKER_DST (atomic replace)"
        return 0
    fi

    # install_desktop_wallpaper establishes this distribution-owned directory
    # immediately before us. Revalidate its complete fixed ancestry before
    # writing a value later trusted by the public --version command.
    for path in / /usr /usr/share "$dest_dir"; do
        [ -d "$path" ] && [ ! -L "$path" ] \
            || die "VERSION marker destination ancestor is unsafe: $path"
        owner="$(stat -c '%u' "$path" 2>/dev/null)" \
            || die "could not inspect VERSION marker destination ancestor: $path"
        mode="$(stat -c '%a' "$path" 2>/dev/null)" \
            || die "could not inspect VERSION marker destination mode: $path"
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            || die "VERSION marker destination is not safely root-owned: $path"
    done
    [ ! -L "$VERSION_MARKER_DST" ] \
        || die "refusing symlink VERSION marker destination: $VERSION_MARKER_DST"
    if [ -e "$VERSION_MARKER_DST" ] && [ ! -f "$VERSION_MARKER_DST" ]; then
        die "VERSION marker destination is not a regular file: $VERSION_MARKER_DST"
    fi

    tmp="$(mktemp "$dest_dir/.VERSION.XXXXXX")" \
        || die "could not stage the Plebian-OS VERSION marker"
    VERSION_MARKER_TMP="$tmp"
    printf '%s\n' "$PLEBIAN_OS_VERSION" >"$tmp" \
        || die "could not write the Plebian-OS VERSION marker"
    chown root:root "$tmp" && chmod 0644 "$tmp" \
        || die "could not secure the Plebian-OS VERSION marker"
    if ! mv -fT -- "$tmp" "$VERSION_MARKER_DST"; then
        rm -f -- "$tmp"
        VERSION_MARKER_TMP=""
        die "could not atomically install the Plebian-OS VERSION marker"
    fi
    VERSION_MARKER_TMP=""
    [ -f "$VERSION_MARKER_DST" ] && [ ! -L "$VERSION_MARKER_DST" ] \
        && [ "$(cat "$VERSION_MARKER_DST")" = "$PLEBIAN_OS_VERSION" ] \
        && [ "$(stat -c '%u:%g:%a' "$VERSION_MARKER_DST")" = 0:0:644 ] \
        || die "installed Plebian-OS VERSION marker failed validation"
}

validate_artwork_notice() {
    local path="$1" expected="$2" label="$3" kind="$4" actual size
    [ -f "$path" ] && [ ! -L "$path" ] \
        || die "$label is not a safe regular file: $path"
    size="$(stat -c '%s' "$path" 2>/dev/null)" \
        || die "could not inspect $label size: $path"
    [[ "$size" =~ ^[0-9]+$ ]] && [ "$size" -le "$ARTWORK_NOTICE_MAX_BYTES" ] \
        || die "$label exceeds its bounded size contract: $path"
    actual="$(sha256sum "$path" | awk '{print $1}')" \
        || die "could not hash $label: $path"
    [ "$actual" = "$expected" ] || die "$label checksum mismatch: $path"
    python3 - "$path" "$kind" <<'PY' \
        || die "$label text contract failed: $path"
import pathlib
import sys

data = pathlib.Path(sys.argv[1]).read_bytes()
kind = sys.argv[2]
if not data or b"\x00" in data or not data.endswith(b"\n"):
    raise SystemExit(1)
text = data.decode("utf-8")
if kind == "attribution":
    if "../COPYING.GPL-2" not in text or "GPL-2.0-or-later" not in text:
        raise SystemExit(1)
elif kind == "license":
    if "GNU GENERAL PUBLIC LICENSE" not in text or "Version 2, June 1991" not in text:
        raise SystemExit(1)
elif kind == "greeter":
    required = {
        "[greeter]",
        "background=/usr/share/plebian-os/wallpapers/plebian-os.png",
        "user-background=false",
    }
    lines = {line.strip() for line in text.splitlines()
             if line.strip() and not line.lstrip().startswith("#")}
    if lines != required or "Debian" in text:
        raise SystemExit(1)
else:
    raise SystemExit(1)
PY
}

validate_artwork_notice_destination_dirs() {
    local path owner mode
    for path in / /usr /usr/share; do
        [ -d "$path" ] && [ ! -L "$path" ] \
            || die "artwork notice destination ancestor is unsafe: $path"
        owner="$(stat -c '%u' "$path" 2>/dev/null)" \
            || die "could not inspect artwork notice destination ancestor: $path"
        mode="$(stat -c '%a' "$path" 2>/dev/null)" \
            || die "could not inspect artwork notice destination ancestor mode: $path"
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            || die "artwork notice destination ancestor is not safely root-owned: $path"
    done
    for path in \
        "$PLEBIAN_OS_DATADIR" \
        "$PLEBIAN_OS_NOTICEDIR" \
        "$PLEBIAN_OS_NOTICEDIR/installer"; do
        [ ! -L "$path" ] || die "refusing symlink in artwork notice destination: $path"
        if [ -e "$path" ] && [ ! -d "$path" ]; then
            die "artwork notice destination component is not a directory: $path"
        fi
        if [ ! -e "$path" ] && [ "$DRY_RUN" != 1 ]; then
            install -d -o root -g root -m 0755 "$path" \
                || die "could not create artwork notice destination: $path"
            ARTWORK_NOTICE_CREATED_DIRS+=("$path")
        fi
        if [ -e "$path" ]; then
            owner="$(stat -c '%u' "$path" 2>/dev/null)" \
                || die "could not inspect artwork notice destination: $path"
            mode="$(stat -c '%a' "$path" 2>/dev/null)" \
                || die "could not inspect artwork notice destination mode: $path"
            [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
                && (( (8#$mode & 8#1) != 0 )) \
                || die "artwork notice destination is not safely root-owned: $path"
        fi
    done
}

install_artwork_notice() {
    local source="$1" destination="$2" expected="$3" label="$4" kind="$5"
    local tmp owner group mode size dest_dir
    dest_dir="$(dirname "$destination")"
    log "installing $label -> $destination"

    if [ "$source" = "$destination" ]; then
        owner="$(stat -c '%u' "$source" 2>/dev/null)" \
            || die "could not inspect installed $label owner"
        group="$(stat -c '%g' "$source" 2>/dev/null)" \
            || die "could not inspect installed $label group"
        mode="$(stat -c '%a' "$source" 2>/dev/null)" \
            || die "could not inspect installed $label mode"
        size="$(stat -c '%s' "$source" 2>/dev/null)" \
            || die "could not inspect installed $label size"
        [ "$owner" = 0 ] && [ "$group" = 0 ] \
            && [[ "$size" =~ ^[0-9]+$ ]] \
            && [ "$size" -le "$ARTWORK_NOTICE_MAX_BYTES" ] \
            && (( (8#$mode & 8#22) == 0 )) \
            || die "installed $label has unsafe ownership, mode, or size"
        validate_artwork_notice "$source" "$expected" "$label" "$kind"
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + enforce root:root 0644 $destination"
        else
            chown root:root "$destination" && chmod 0644 "$destination" \
                || die "could not enforce installed $label ownership and permissions"
        fi
        return 0
    fi

    if [ "$DRY_RUN" = 1 ]; then
        tmp="$(mktemp "${TMPDIR:-/tmp}/plebian-os-notice-validate.XXXXXX")" \
            || die "could not create private $label validation file"
    else
        tmp="$(mktemp "$dest_dir/.$(basename "$destination").XXXXXX")" \
            || die "could not create private $label staging file"
        ARTWORK_NOTICE_TMP="$tmp"
    fi
    chmod 0600 "$tmp" || { rm -f -- "$tmp"; die "could not secure $label staging file"; }
    if ! copy_wallpaper_as_target_bounded \
        "$source" "$tmp" "$ARTWORK_NOTICE_MAX_BYTES" "$label"; then
        rm -f -- "$tmp"
        ARTWORK_NOTICE_TMP=""
        die "could not copy $label as $TARGET_USER"
    fi
    if ! (validate_artwork_notice "$tmp" "$expected" "$label" "$kind"); then
        rm -f -- "$tmp"
        ARTWORK_NOTICE_TMP=""
        return 1
    fi
    if [ "$DRY_RUN" = 1 ]; then
        rm -f -- "$tmp"
        echo "    + install root:root 0644 $source $destination (atomic replace)"
        return 0
    fi
    chown root:root "$tmp" && chmod 0644 "$tmp" \
        || die "could not publish validated $label staging permissions"
    if ! mv -fT -- "$tmp" "$destination"; then
        rm -f -- "$tmp"
        ARTWORK_NOTICE_TMP=""
        die "could not atomically install $label"
    fi
    ARTWORK_NOTICE_TMP=""
    validate_artwork_notice "$destination" "$expected" "$label" "$kind"
    [ "$(stat -c '%u:%g:%a' "$destination")" = 0:0:644 ] \
        || die "installed $label does not have root:root 0644 metadata"
}

install_artwork_notices() {
    local repo_root="$SELF_DIR/.." attribution_source license_source
    validate_artwork_notice_destination_dirs
    if [ -f "$repo_root/VERSION" ]; then
        attribution_source="$repo_root/assets/installer/ATTRIBUTION.md"
        license_source="$repo_root/assets/COPYING.GPL-2"
        [ -f "$attribution_source" ] && [ ! -L "$attribution_source" ] \
            || die "tracked installer artwork attribution missing or unsafe: $attribution_source"
        [ -f "$license_source" ] && [ ! -L "$license_source" ] \
            || die "tracked GPL version 2 license missing or unsafe: $license_source"
    else
        attribution_source="$INSTALLER_ATTRIBUTION_DST"
        license_source="$GPL2_LICENSE_DST"
        [ -e "$attribution_source" ] || [ -L "$attribution_source" ] \
            || die "installed installer artwork attribution is missing: $attribution_source"
        [ -e "$license_source" ] || [ -L "$license_source" ] \
            || die "installed GPL version 2 license is missing: $license_source"
    fi

    # Publish the license first so the attribution's relative link is never
    # introduced before its target exists.
    install_artwork_notice "$license_source" "$GPL2_LICENSE_DST" \
        "$GPL2_LICENSE_SHA256" "GPL version 2 license" license
    install_artwork_notice "$attribution_source" "$INSTALLER_ATTRIBUTION_DST" \
        "$INSTALLER_ATTRIBUTION_SHA256" "installer artwork attribution" attribution
}

install_native_runtime_helpers() {
    # The media/updater paths already deploy this complete set. Bootstrap from
    # a checkout installs the same set inside the outer root-file transaction.
    # This only deploys source helpers; it does not run dpkg or native code.
    /usr/bin/python3 -I -B - "$SELF_DIR" "$DRY_RUN" <<'PY' \
        || die "native runtime helper deployment failed"
import os
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile

source_dir = Path(sys.argv[1])
dry_run = sys.argv[2] == '1'
required_uid = 0
entry_dir = Path('/usr/sbin')
module_dir = Path('/usr/libexec/plebian-os')
modules = ('native_package.py', 'native_state.py', 'native_process.py', 'native_runtime.py')
entries = ('plebian-os-native-runtime', 'plebian-os-qt-runtime', 'plebian-os-mpv-runtime')
names = (*entries, *modules)
deployed = source_dir == entry_dir
limit = 131072
if not dry_run and os.geteuid() != required_uid:
    raise RuntimeError('native helper deployment requires root')

def interrupted(signum, frame):
    raise RuntimeError('native helper deployment interrupted')

for signum in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP, signal.SIGPIPE):
    signal.signal(signum, interrupted)

def identity(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mode, info.st_nlink,
            info.st_uid, info.st_gid, info.st_mtime_ns, info.st_ctime_ns)

def source_bytes(path):
    held = os.open(path, os.O_PATH | os.O_NOFOLLOW | os.O_CLOEXEC)
    try:
        before = os.fstat(held)
        if (not stat.S_ISREG(before.st_mode) or before.st_nlink != 1
                or before.st_mode & 0o022 or not 0 < before.st_size <= limit):
            raise RuntimeError('unsafe or oversized native helper source: ' + str(path))
        if deployed and before.st_uid != required_uid:
            raise RuntimeError('installed native helper is not root-owned')
        reading = os.open('/proc/self/fd/' + str(held), os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK)
        try:
            data = bytearray()
            while len(data) <= limit:
                chunk = os.read(reading, min(65536, limit + 1 - len(data)))
                if not chunk:
                    break
                data.extend(chunk)
        finally:
            os.close(reading)
        if (len(data) != before.st_size or identity(os.fstat(held)) != identity(before)
                or identity(path.lstat()) != identity(before)):
            raise RuntimeError('native helper source changed while reading')
        return bytes(data)
    finally:
        os.close(held)

def trusted_directory(path, *, optional=False):
    try:
        info = path.lstat()
    except FileNotFoundError:
        if optional:
            return
        raise
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != required_uid
            or info.st_mode & 0o022 or not info.st_mode & 0o001):
        raise RuntimeError('unsafe native helper destination directory: ' + str(path))

for path in (Path('/'), Path('/usr'), entry_dir):
    trusted_directory(path)
for path in (module_dir.parent, module_dir):
    trusted_directory(path, optional=True)

payload = {}
destinations = {}
for name in names:
    destination = (entry_dir if name in entries else module_dir) / name
    source = destination if deployed else source_dir / name
    data = source_bytes(source)
    if name in modules or name in ("plebian-os-qt-runtime", "plebian-os-mpv-runtime"):
        compile(data, str(source), 'exec')
    else:
        subprocess.run(['/bin/sh', '-n'], input=data, check=True, timeout=5)
    if destination.exists() or destination.is_symlink():
        info = destination.lstat()
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != required_uid
                or info.st_nlink != 1 or info.st_mode & 0o022):
            raise RuntimeError('unsafe existing native helper: ' + str(destination))
    payload[name] = data
    destinations[name] = destination

if dry_run:
    print('native helper set validated; dry-run did not deploy files')
elif deployed:
    print('complete installed native helper set validated')
else:
    for path in (module_dir.parent, module_dir):
        if not path.exists():
            path.mkdir(mode=0o755)
            path.chmod(0o755)
        trusted_directory(path)
    with tempfile.TemporaryDirectory(prefix='.native-helpers-', dir=module_dir) as temporary:
        stage = Path(temporary)
        for name, data in payload.items():
            with (stage / name).open('xb') as output:
                os.chmod(stage / name, 0o600)
                output.write(data)
                output.flush()
                os.fsync(output.fileno())
        # All helper sources were bounded and validated before the first rename.
        # Any ordinary partial publication fails the enclosing root transaction.
        for name in names:
            os.chmod(stage / name, 0o755 if name in entries else 0o644)
            os.replace(stage / name, destinations[name])
        for path in (entry_dir, module_dir):
            fd = os.open(path, os.O_DIRECTORY | os.O_RDONLY | os.O_CLOEXEC | os.O_NOFOLLOW)
            try:
                os.fsync(fd)
            finally:
                os.close(fd)
    print('complete native helper set deployed; no package operation performed')
PY
}

install_lightdm_greeter_branding() {
    local repo_root="$SELF_DIR/.." source path owner mode config_dir
    config_dir="$(dirname "$LIGHTDM_GREETER_CONFIG_DST")"

    # LightDM owns /etc/lightdm. Plebian-OS owns only its drop-in directory and
    # file; reject link tricks or writable ancestors before creating either.
    for path in / /etc /etc/lightdm; do
        [ -d "$path" ] && [ ! -L "$path" ] \
            || die "LightDM greeter destination ancestor is unsafe: $path"
        owner="$(stat -c '%u' "$path" 2>/dev/null)" \
            || die "could not inspect LightDM greeter destination ancestor: $path"
        mode="$(stat -c '%a' "$path" 2>/dev/null)" \
            || die "could not inspect LightDM greeter destination ancestor mode: $path"
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            || die "LightDM greeter destination ancestor is not safely root-owned: $path"
    done
    [ ! -L "$config_dir" ] \
        || die "refusing symlink LightDM greeter configuration directory: $config_dir"
    if [ -e "$config_dir" ] && [ ! -d "$config_dir" ]; then
        die "LightDM greeter configuration path is not a directory: $config_dir"
    fi
    if [ ! -e "$config_dir" ] && [ "$DRY_RUN" != 1 ]; then
        install -d -o root -g root -m 0755 "$config_dir" \
            || die "could not create LightDM greeter configuration directory"
        ARTWORK_NOTICE_CREATED_DIRS+=("$config_dir")
    fi
    if [ -e "$config_dir" ]; then
        owner="$(stat -c '%u' "$config_dir" 2>/dev/null)"
        mode="$(stat -c '%a' "$config_dir" 2>/dev/null)"
        [ "$owner" = 0 ] && (( (8#$mode & 8#22) == 0 )) \
            && (( (8#$mode & 8#1) != 0 )) \
            || die "LightDM greeter configuration directory is not safely root-owned"
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + enforce root:root 0755 $config_dir"
        else
            chown root:root "$config_dir" && chmod 0755 "$config_dir" \
                || die "could not enforce LightDM greeter configuration directory metadata"
        fi
    fi
    [ ! -L "$LIGHTDM_GREETER_CONFIG_DST" ] \
        || die "refusing symlink LightDM greeter configuration"

    if [ -f "$repo_root/VERSION" ]; then
        source="$SELF_DIR/lightdm-gtk-greeter.conf"
        [ -f "$source" ] && [ ! -L "$source" ] \
            || die "tracked LightDM greeter configuration missing or unsafe: $source"
    else
        source="$LIGHTDM_GREETER_CONFIG_DST"
        [ -e "$source" ] || [ -L "$source" ] \
            || die "installed LightDM greeter configuration is missing: $source"
    fi
    install_artwork_notice "$source" "$LIGHTDM_GREETER_CONFIG_DST" \
        "$LIGHTDM_GREETER_CONFIG_SHA256" "LightDM greeter branding" greeter
}

selected_desktop_wallpaper_state_dir() {
    case "$KILIX_DESKTOP_PROVIDER" in
        external|builtin|auto) printf '%s\n' "$KILIX_DESKTOP_DIR" ;;
        *) return 1 ;;
    esac
}

record_default_desktop() {
    # The provisioner runs without the user's interactive terminal. Ask in the
    # first desktop pane instead, and preserve any choice already completed.
    local launcher="${KILIX_LAUNCHER:-$KILIX_DIR/kilix}"
    [ -x "$launcher" ] || return 0
    if as_user env "${install_env[@]}" "$launcher" \
            default-desktop request >/dev/null 2>&1; then
        log "desktop    : first-login choice requested (saved choices preserved)"
    else
        log "desktop    : could not request the first-login choice"
    fi
}

# SSH server opt-in (0.2.3). A fresh installation has no SSH server. The owner
# is asked once, at the first desktop login, whether to turn one on: Kilix's
# first-login chooser asks when this root-owned record names the account, and
# the answer defaults to No. Only a fresh interactive installation gets the
# record. An automated (preseeded) installation, a re-provision of a machine
# that finished first boot, a shell-only session, and a machine that already
# has openssh-server are never asked; the updater never runs this.
# "Yes" runs `sudo plebian-os-ssh-server enable` in that terminal.
SSH_SERVER_HELPER=$PLEBIAN_OS_SBINDIR/plebian-os-ssh-server
SSH_SERVER_OFFER=/var/lib/plebian-os/ssh-server-offer
IDENTITY_PROFILE_NAME=""

install_ssh_server_helper() {
    local src="$PLEBIAN_OS_DIR/provision/plebian-os-ssh-server"
    if packages_provide_pleb_and_kilix; then
        [ -f "$SSH_SERVER_HELPER" ] && [ ! -L "$SSH_SERVER_HELPER" ] \
            && [ "$(stat -c '%u:%g:%a' -- "$SSH_SERVER_HELPER")" = 0:0:755 ] \
            || die "packaged SSH server helper is missing or unsafe: $SSH_SERVER_HELPER"
        /usr/bin/python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$SSH_SERVER_HELPER" \
            || die "SSH server helper does not parse: $SSH_SERVER_HELPER"
        log "verified the packaged SSH server helper (SSH stays off)"
        return 0
    fi
    log "installing SSH server helper -> $SSH_SERVER_HELPER (SSH stays off)"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + install -o root -g root -m 0755 $src $SSH_SERVER_HELPER"
        return 0
    fi
    [ -f "$src" ] && [ ! -L "$src" ] \
        || die "pinned Plebian-OS checkout has no SSH server helper"
    /usr/bin/python3 -I -c 'import ast, sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$src" \
        || die "SSH server helper does not parse: $src"
    install -o root -g root -m 0755 "$src" "$SSH_SERVER_HELPER" \
        || die "could not install $SSH_SERVER_HELPER"
}

ssh_server_offer_skip_reason() {
    if machine_already_provisioned; then
        echo "this machine already finished first boot"
    elif [ "$IDENTITY_PROFILE_NAME" != interactive-v1 ]; then
        echo "not an interactive installation"
    elif [ "$DESKTOP" != 1 ]; then
        echo "no desktop session to ask in"
    elif dpkg-query -W -f='${db:Status-Abbrev}' openssh-server 2>/dev/null | grep -q '^ii'; then
        echo "openssh-server is already installed"
    elif [ "$DRY_RUN" != 1 ] && [ ! -x "$SSH_SERVER_HELPER" ]; then
        echo "the SSH server helper is missing"
    fi
}

record_ssh_server_offer() {
    local reason tmp
    # Not in a command substitution: has_fresh_identity_profile sets the
    # profile name and must be able to stop the run on a damaged record. A
    # legacy machine has no record and so no profile name.
    IDENTITY_PROFILE_NAME=""
    has_fresh_identity_profile || true
    reason="$(ssh_server_offer_skip_reason)"
    if [ -n "$reason" ]; then
        log "ssh server : no first-login question ($reason)"
        return 0
    fi
    [[ "$TARGET_USER" =~ ^[a-z][-a-z0-9_]{0,31}$ ]] \
        || die "unsafe target user for the SSH server question: $TARGET_USER"
    log "ssh server : first-login question requested for $TARGET_USER (default: no)"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + write $SSH_SERVER_OFFER (ssh-server-offer/v1 $TARGET_USER, root 0644)"
        return 0
    fi
    [ -d "${SSH_SERVER_OFFER%/*}" ] || install -d -m 0755 "${SSH_SERVER_OFFER%/*}" \
        || die "could not create ${SSH_SERVER_OFFER%/*}"
    tmp="$(mktemp "${SSH_SERVER_OFFER%/*}/.ssh-server-offer.XXXXXX")" \
        || die "could not stage the SSH server question"
    printf 'ssh-server-offer/v1 %s\n' "$TARGET_USER" >"$tmp" \
        && chmod 0644 "$tmp" \
        && mv -fT "$tmp" "$SSH_SERVER_OFFER" \
        || { rm -f "$tmp"; die "could not record the SSH server question"; }
}

seed_selected_desktop_wallpaper_state() {
    local state_dir
    state_dir="$(selected_desktop_wallpaper_state_dir)" || {
        log "desktop provider $KILIX_DESKTOP_PROVIDER does not use managed Pleb wallpaper state"
        return 0
    }
    seed_desktop_wallpaper_state "$state_dir" "$DESKTOP_WALLPAPER_DST"
}

seed_desktop_wallpaper_state() {
    local state_dir="${1:?desktop state directory is required}"
    local wallpaper="${2:-$DESKTOP_WALLPAPER_DST}"
    local state_path="$state_dir/.state.json" owner rc

    [ "$DESKTOP" = 1 ] || return 0
    secure_managed_pleb_desktop_dir "$state_dir"
    if [ -e "$state_path" ] || [ -L "$state_path" ]; then
        log "preserving existing Pleb desktop state (including wallpaper): $state_path"
        return 0
    fi
    log "seeding the Plebian-OS wallpaper for a new Pleb desktop -> $state_path"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) create $state_path (0600) only if it still does not exist"
        return 0
    fi

    as_user mkdir -p -- "$state_dir" \
        || die "could not create Pleb desktop state directory as $TARGET_USER: $state_dir"
    [ -d "$state_dir" ] && [ ! -L "$state_dir" ] \
        || die "Pleb desktop state path is not a safe directory: $state_dir"
    owner="$(stat -c '%u' "$state_dir" 2>/dev/null)" \
        || die "could not inspect Pleb desktop state directory: $state_dir"
    [ "$owner" = "$TARGET_UID" ] \
        || die "Pleb desktop state directory is not owned by $TARGET_USER: $state_dir"

    # Write to a user-owned temporary inode, fsync it, then link it into place.
    # link(2) is an atomic create-if-absent: a concurrent first desktop launch or
    # user choice wins, and this provisioner never overwrites it.
    if as_user python3 - "$state_dir" "$state_path" "$wallpaper" <<'PY'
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
        [ "$rc" = 17 ] \
            || die "could not seed Pleb desktop wallpaper state"
        log "Pleb desktop state appeared concurrently; preserving it"
    fi
}

install_quiet_console_defaults() {
    local conf=/etc/systemd/system.conf.d/50-plebian-os-quiet-console.conf
    log "disabling systemd console status spam -> $conf"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + write $conf (ShowStatus=no)"
        return
    fi
    mkdir -p "$(dirname "$conf")"
    cat > "$conf" <<'EOF'
# Managed by plebian-os-provision. Keep boot/login scope status lines off tty1.
[Manager]
ShowStatus=no
EOF
}

# Shared by the provisioner and `plebian-os-update` (which sources this file in
# library mode, like the audio hold-off), so a fresh install and an update write
# the same file. The drop-in is staged as a regular file beside its destination
# and rename(2)d over it: a symlink already at the path is replaced, never
# followed, so another drop-in it pointed at is not truncated. Ownership and mode
# are explicit. logind is not restarted or signalled: the drop-in applies at the
# next boot. A session running xfce4-power-manager decides the lid itself (its
# inhibitor). The caller's transaction snapshots the destination and its
# directory, so a later failure restores the original object.
install_lid_defaults() {
    local conf=/etc/systemd/logind.conf.d/50-plebian-lid.conf dir stage
    log "closing the lid does nothing unless a session says otherwise -> $conf"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + write $conf (HandleLidSwitch*=ignore)"
        return 0
    fi
    dir="$(dirname "$conf")"
    # Public configuration must stay traversable even under a private umask.
    if [ ! -e "$dir" ]; then
        install -d -m 0755 "$dir" || return 1
    fi
    # A fixed name, so the transaction (provisioner and updater alike) lists
    # exactly this path: an interruption, even an uncatchable one, leaves nothing
    # the rollback does not remove, and nothing is swept by wildcard.
    stage="$dir/.$(basename "$conf").stage"
    rm -f -- "$stage" || return 1
    if ! cat > "$stage" <<'EOF'
# Managed by plebian-os-provision. Lid close does nothing without a session
# policy (greeter, console). The Pleb session's xfce4-power-manager setting
# (xfce4-power-manager-settings) decides while a session runs.
[Login]
HandleLidSwitch=ignore
HandleLidSwitchExternalPower=ignore
HandleLidSwitchDocked=ignore
EOF
    then
        rm -f -- "$stage"
        return 1
    fi
    # Production runs as root; a suite running as a user cannot chown.
    if ! chmod 0644 "$stage"; then rm -f -- "$stage"; return 1; fi
    if [ "$(id -u)" = 0 ] && ! chown root:root "$stage"; then rm -f -- "$stage"; return 1; fi
    if ! mv -fT -- "$stage" "$conf"; then rm -f -- "$stage"; return 1; fi
}

_apt_source_path_allowed() {
    case "$1" in
        "$APT_ETC_ROOT/apt/sources.list"|\
        "$APT_ETC_ROOT/apt/sources.list.d/"*.list|\
        "$APT_ETC_ROOT/apt/sources.list.d/"*.sources) return 0 ;;
        *) return 1 ;;
    esac
}

_load_apt_snapshot_inventory() {
    local inventory="$1" out_name="$2" path
    local -A seen=()
    # shellcheck disable=SC2178  # nameref intentionally targets an array
    local -n out="$out_name"
    out=()
    [ -f "$inventory" ] || return 0
    while IFS= read -r path || [ -n "$path" ]; do
        [ -n "$path" ] || die "corrupt empty path in apt snapshot inventory: $inventory"
        _apt_source_path_allowed "$path" \
            || die "unsafe path in apt snapshot inventory: $path"
        case "$path" in *$'\n'*|*$'\r'*) die "invalid newline in apt snapshot inventory path" ;; esac
        if [ -n "${seen[$path]+x}" ]; then
            die "duplicate path in apt snapshot inventory: $path"
        fi
        seen["$path"]=1
        out+=("$path")
    done < "$inventory"
}

_discover_legacy_apt_snapshot_inventory() {
    local out_name="$1" backup live
    # shellcheck disable=SC2178  # nameref intentionally targets an array
    local -n out="$out_name"
    local -a backups
    shopt -s nullglob
    backups=(
        "$APT_ETC_ROOT/apt/sources.list.plebian-os-disabled"
        "$APT_ETC_ROOT/apt/sources.list.d/"*.plebian-os-disabled
    )
    shopt -u nullglob
    for backup in "${backups[@]}"; do
        [ -e "$backup" ] || [ -L "$backup" ] || continue
        live="${backup%.plebian-os-disabled}"
        case "$live" in *$'\n'*|*$'\r'*) die "invalid newline in legacy apt source path" ;; esac
        _apt_source_path_allowed "$live" \
            || die "unsafe legacy apt snapshot backup path: $backup"
        out+=("$live")
    done
}

_active_apt_source_paths() {
    local out_name="$1" path
    local snapshot="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-snapshot.sources"
    local managed_live="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-debian.sources"
    local managed_backports="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-debian-backports.sources"
    # shellcheck disable=SC2178  # nameref intentionally targets an array
    local -n out="$out_name"
    local -a candidates
    out=()
    shopt -s nullglob
    candidates=(
        "$APT_ETC_ROOT/apt/sources.list"
        "$APT_ETC_ROOT/apt/sources.list.d/"*.list
        "$APT_ETC_ROOT/apt/sources.list.d/"*.sources
    )
    shopt -u nullglob
    for path in "${candidates[@]}"; do
        # Managed Debian source files belong to this provisioner and are
        # never inventoried as operator sources. The backports file is one
        # of them: snapshot mode must remove it, not disable it as an
        # operator source, and it must not count as live Debian coverage.
        [ "$path" = "$snapshot" ] && continue
        [ "$path" = "$managed_live" ] && continue
        [ "$path" = "$managed_backports" ] && continue
        [ -f "$path" ] || [ -L "$path" ] || continue
        case "$path" in *$'\n'*|*$'\r'*) die "invalid newline in apt source path" ;; esac
        out+=("$path")
    done
}

_restore_managed_apt_file() {
    local path="$1" backup="$2" existed="$3"
    rm -f "$path" 2>/dev/null || true
    if [ "$existed" = 1 ]; then
        cp -a "$backup" "$path" 2>/dev/null || return 1
    fi
}

# A failure while an apt transaction is still being staged, before anything in
# apt has moved: remove the staged files and the transaction directory, then die.
_abort_apt_staging() {
    local txn="$1" message="$2"
    shift 2
    rm -f -- "$@" 2>/dev/null || true
    rm -rf -- "$txn"
    die "$message"
}

# The Debian codename of the apt root being configured (trixie when unknown).
_apt_codename() {
    local codename
    # shellcheck source=/dev/null
    codename="$(. "$APT_ETC_ROOT/os-release" 2>/dev/null; printf '%s' "${VERSION_CODENAME:-}")"
    printf '%s\n' "${codename:-trixie}"
}

# First boot, a manual re-run, and the updater's post-commit reconcile may each
# change apt sources; serialize their transactions on one root-owned lock.
_with_apt_sources_lock() {
    local lock_fd lock_path
    if [ "$DRY_RUN" = 1 ]; then
        "$@"
        return
    fi
    case "$APT_ETC_ROOT" in /*) ;; *) die "PLEBIAN_OS_APT_ETC_ROOT must be absolute" ;; esac
    # Keep using an existing lock during upgrades so older callers still serialize.
    lock_path="$APT_ETC_ROOT/plebian-os/.apt-sources.lock"
    if [ "${APT_ETC_ROOT%/}" = /etc ] && [ ! -e "$lock_path" ]; then
        lock_path=/run/lock/plebian-os/apt-sources.lock
        install -d -o root -g root -m 0700 -- "${lock_path%/*}"
    else
        mkdir -p -- "${lock_path%/*}"
    fi
    exec {lock_fd}>"$lock_path"
    flock -w "$APT_SOURCES_LOCK_TIMEOUT" "$lock_fd" \
        || die "another Plebian-OS apt source change is in progress"
    "$@"
    exec {lock_fd}>&-
}

# Remove the global overrides Plebian-OS's own snapshot setup left: exact
# `Acquire::Check-Valid-Until "false";` lines in apt.conf, which the Debian
# Installer generator appends, and the 99plebian-os-snapshot file that earlier
# provisioners wrote. Any other global override stays for
# _assert_no_global_validity_override to refuse. Snapshot stanzas disable the
# check per source instead, so live sources keep apt's replay protection.
# Callers back up both files and restore them on rollback; no other apt.conf.d
# file is touched.
_remove_global_validity_overrides() {
    local conf="$APT_ETC_ROOT/apt/apt.conf" tmp rc=0
    local cfg="$APT_ETC_ROOT/apt/apt.conf.d/99plebian-os-snapshot"
    local pattern='^[[:space:]]*Acquire::Check-Valid-Until[[:space:]]+"false";[[:space:]]*$'
    rm -f "$cfg" || return 1
    [ -f "$conf" ] || return 0
    grep -Eq "$pattern" "$conf" || return 0
    tmp="$(mktemp "$APT_ETC_ROOT/apt/.plebian-os-apt.conf.XXXXXX")" || return 1
    grep -Ev "$pattern" "$conf" > "$tmp" || rc=$?
    if [ "$rc" -gt 1 ]; then
        rm -f "$tmp"
        return 1
    fi
    if grep -q '[^[:space:]]' "$tmp"; then
        if ! chmod --reference="$conf" "$tmp" || ! mv -fT "$tmp" "$conf"; then
            rm -f "$tmp"
            return 1
        fi
    else
        rm -f "$tmp" "$conf" || return 1
    fi
}

# apt's boolean spellings for source options (StringToBool). False is every
# spelling apt reads as false: the words, and a zero that strtol parses whole,
# with optional leading space, sign, octal or hex. True is only the plain words
# and 1, so each caller asks in the direction where a miss refuses.
_apt_value_is_false() {
    case "${1,,}" in
        false|no|off|without|disable) return 0 ;;
    esac
    [[ "$1" =~ ^[[:space:]]*[+-]?(0+|0[xX]0+)$ ]]
}

_apt_value_is_true() {
    case "${1,,}" in
        true|yes|on|with|enable) return 0 ;;
    esac
    [[ "$1" =~ ^(0*1|0[xX]0*1)$ ]]
}

# Live Debian sources must never be activated while any global setting turns
# apt's replay protection off: Check-Valid-Until, or Check-Date, which skips the
# Valid-Until check as well. apt-config reads the real configuration and gives
# apt's own boolean reading of each key (nothing when it is unset), so every
# spelling of the override apt accepts is caught; a value apt cannot read as a
# boolean also reads as false and is refused.
_assert_no_global_validity_override() {
    local key value
    if ! command -v apt-config >/dev/null 2>&1; then
        warn "apt-config is unavailable; cannot prove that apt replay protection is enabled"
        return 1
    fi
    for key in Acquire::Check-Valid-Until Acquire::Check-Date; do
        if ! value="$(apt-config shell V "$key/b" 2>/dev/null)"; then
            warn "apt-config could not read $key; cannot prove that apt replay protection is enabled"
            return 1
        fi
        [ "$value" = "V='false'" ] || continue
        warn "a global $key disables replay protection for live Debian sources; remove it (see: grep -r ${key#Acquire::} $APT_ETC_ROOT/apt) and re-run"
        return 1
    done
}

# Prints the options of one apt source entry as lowercase key=value lines. The
# entry is apt's own SOURCESENTRY: file:line for the one-line format, and
# file:stanza for deb822 files, whose comment-only paragraphs apt skips.
_apt_source_entry_options() {
    local file="${1%:*}" index="${1##*:}" line rest options word key
    local -a words=()
    [[ "$index" =~ ^[1-9][0-9]*$ ]] && [ -r "$file" ] || return 1
    if [[ "$file" == *.sources ]]; then
        awk -v want="$index" '
            /^[ \t]*$/ { open = 0; next }
            /^#/ { next }
            { if (!open) { stanza++; open = 1 } }
            stanza == want && /^[^ \t]/ {
                key = $0; sub(/:.*/, "", key)
                value = $0; sub(/^[^:]*:[ \t]*/, "", value); sub(/[ \t]+$/, "", value)
                print tolower(key) "=" value
            }' "$file"
        return
    fi
    line="$(sed -n "${index}p" "$file")" || return 1
    read -r _ rest <<<"$line"
    [ "${rest:0:1}" = "[" ] || return 0
    options="${rest#\[}"
    options="${options%%]*}"
    read -ra words <<<"$options"
    for word in "${words[@]}"; do
        [[ "$word" == *=* ]] || continue
        key="${word%%=*}"
        printf '%s=%s\n' "${key,,}" "${word#*=}"
    done
}

# True when an apt source entry turns off signature checking or replay
# protection for itself. Each option counts as disabling unless apt reads it as
# leaving the check on, so an unreadable entry or an unusual spelling refuses.
_apt_source_entry_disables_trust() {
    local options option key value
    options="$(_apt_source_entry_options "$1")" || return 0
    while IFS= read -r option; do
        [ -n "$option" ] || continue
        key="${option%%=*}"
        key="${key%[+-]}"
        value="${option#*=}"
        case "$key" in
            trusted|allow-insecure|allow-weak|allow-downgrade-to-insecure)
                _apt_value_is_false "$value" || return 0 ;;
            check-valid-until|check-date)
                _apt_value_is_true "$value" || return 0 ;;
        esac
    done <<<"$options"
    return 1
}

# The Debian Installer's snapshot sources.list is inventoried like any source,
# but it is not the operator's: its apt-setup generator marks it, and it names
# the install timestamp. Leaving the snapshot retires it outside every path apt
# or this provisioner scans instead of restoring it. Returns 0 to retire it by
# rename, 2 when an identical retired copy already exists, and 1 for any other
# source. A conflicting retired copy dies before anything moves.
# Install provenance, never the mutable state: Debian Installer copies the
# ISO's build-info here (preseed late_command) and nothing rewrites it. The
# first-boot carrier is not used: snapshot activation rewrites it with the
# current pin, which after a development snapshot change no longer names the
# snapshot the installer wrote. Exactly one plain timestamp value is accepted.
_installer_snapshot_stamp() {
    local info="$APT_ETC_ROOT/plebian-os/build-info.env" stamp
    [ -f "$info" ] && [ ! -L "$info" ] || return 1
    [ "$(grep -c '^PLEBIAN_OS_APT_SNAPSHOT=' "$info")" = 1 ] || return 1
    stamp="$(sed -n 's/^PLEBIAN_OS_APT_SNAPSHOT=//p' "$info")" || return 1
    [[ "$stamp" =~ ^[0-9]{8}(T[0-9]{6}Z)?$ ]] || return 1
    printf '%s\n' "$stamp"
}

# True when FILE is the sources.list Debian Installer wrote. New images prove
# it; older ones can only be recognised by layout, which an operator can
# override:
#   - an operator line '# plebian-os: keep' always keeps the file theirs;
#   - images that recorded the installer file's digest at install time
#     (installer-sources.list.sha256, written by the 93plebian-installer-sources
#     finish-install hook after the last installer writer) retire exactly those
#     bytes and nothing else;
#   - images from before that record (since 34061b7, whose generator stopped
#     writing the marker) are recognised - a layout match, not proof of
#     authorship - only by their complete generated layout: both literal lines the apt-snapshot generator writes for the
#     install timestamp, and otherwise only the plain deb/deb-src entries
#     apt-setup writes for the base suite from the same snapshot mirror.
# The legacy marker is honoured only for inventoried backups, by the caller.
_installer_snapshot_layout() {
    local file="$1" record="$APT_ETC_ROOT/plebian-os/installer-sources.list.sha256"
    local stamp codename line kind uri suite rest digest want updates=0 security=0 base=0
    grep -qxF '# plebian-os: keep' "$file" && return 1
    if [ -e "$record" ] || [ -L "$record" ]; then
        [ -f "$record" ] && [ ! -L "$record" ] || return 1
        # Exactly the one line `sha256sum sources.list` printed at install,
        # checked on the raw bytes: 79 bytes, of which the first 78 match the
        # line (the pattern fixes their length; a NUL dropped by command
        # substitution cannot satisfy it) and the last is the newline.
        [ "$(wc -c < "$record")" = 79 ] || return 1
        want="$(head -c 78 "$record")" || return 1
        [[ "$want" =~ ^[0-9a-f]{64}\ \ sources\.list$ ]] || return 1
        [ "$(tail -c 1 "$record" | od -An -tx1 | tr -d ' \n')" = 0a ] || return 1
        digest="$(sha256sum < "$file")" || return 1
        [ "${digest%% *}" = "${want%% *}" ]
        return
    fi
    stamp="$(_installer_snapshot_stamp)" || return 1
    codename="$(_apt_codename)" || return 1
    [ -n "$codename" ] || return 1
    local generated_updates="deb http://snapshot.debian.org/archive/debian/$stamp trixie-updates main contrib non-free non-free-firmware"
    local generated_security="deb http://snapshot.debian.org/archive/debian-security/$stamp trixie-security main contrib non-free non-free-firmware"
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$line" = "$generated_updates" ]; then updates=1; continue; fi
        if [ "$line" = "$generated_security" ]; then security=1; continue; fi
        case "$line" in ''|'#'*) continue ;; esac
        read -r kind uri suite rest <<<"$line" || true
        case "$kind" in deb|deb-src) ;; *) return 1 ;; esac
        [ -n "$rest" ] && [[ "$rest" != *'#'* ]] || return 1
        [[ "$uri" =~ ^https?://snapshot\.debian\.org/archive/debian/${stamp}/?$ ]] || return 1
        [ "$suite" = "$codename" ] || return 1
        [ "$kind" = deb ] && base=1
    done < "$file"
    [ "$updates" = 1 ] && [ "$security" = 1 ] && [ "$base" = 1 ]
}

_retire_installer_snapshot_source() {
    local live="$1" backup="$1.plebian-os-disabled"
    local retired="$APT_ETC_ROOT/apt/sources.list.plebian-os-installer-snapshot"
    [ "$live" = "$APT_ETC_ROOT/apt/sources.list" ] || return 1
    [ -f "$backup" ] && [ ! -L "$backup" ] || return 1
    # The operator's keep line outranks every ownership rule, the legacy
    # marker included.
    ! grep -qxF '# plebian-os: keep' "$backup" || return 1
    grep -qxF '# Plebian-OS snapshot validity policy' "$backup" \
        || _installer_snapshot_layout "$backup" || return 1
    if [ -e "$retired" ] || [ -L "$retired" ]; then
        if [ -f "$retired" ] && [ ! -L "$retired" ] && cmp -s "$backup" "$retired"; then
            return 2
        fi
        die "cannot retire the installer snapshot source: both $backup and $retired exist"
    fi
    return 0
}

# Returns 0 when active operator sources already give apt live Debian main for
# this codename, its point-release updates, and its security suite. apt parses
# the sources itself, so both source formats and disabled stanzas count exactly
# as apt counts them. Any failure reads as not covered (1). Returns 2 when an
# operator entry for those suites turns off signature checking or replay
# protection: it can never be the coverage, and a managed source beside it
# would either conflict with it in apt or leave it in use.
_live_debian_coverage_complete() {
    local codename="$1" state_dir="$APT_ETC_ROOT/plebian-os" parts path list=/dev/null
    local targets site release component entry origin base=0 updates=0 security=0 unsafe=0
    local -a active=()
    local -A inspected=()
    _active_apt_source_paths active
    parts="$(mktemp -d "$state_dir/.apt-coverage.XXXXXX")" || return 1
    for path in "${active[@]}"; do
        if [ "$path" = "$APT_ETC_ROOT/apt/sources.list" ]; then
            list="$path"
        elif ! ln -s "$path" "$parts/${path##*/}"; then
            rm -rf "$parts"
            return 1
        fi
    done
    # apt-get expands these index-target fields; the shell must not.
    # shellcheck disable=SC2016
    if ! targets="$(apt-get indextargets --no-release-info \
            -o "Dir::Etc::SourceParts=$parts" -o "Dir::Etc::SourceList=$list" \
            --format '$(SITE) $(RELEASE) $(COMPONENT) $(SOURCESENTRY)' 2>/dev/null)"; then
        rm -rf "$parts"
        warn "apt could not list the active sources' indexes; writing the managed live Debian source"
        return 1
    fi
    # Entries name the links under $parts, so read them before it is removed.
    while read -r site release component entry; do
        case "$release" in
            "$codename"|"$codename-updates")
                [[ "$site" =~ ^https?://deb\.debian\.org/debian/?$ ]] || continue ;;
            "$codename-security")
                [[ "$site" =~ ^https?://(security|deb)\.debian\.org/debian-security/?$ ]] || continue ;;
            *) continue ;;
        esac
        if [ -z "${inspected[$entry]+x}" ]; then
            inspected[$entry]=1
            if _apt_source_entry_disables_trust "$entry"; then
                origin="${entry%:*}"
                [ "$origin" = "$list" ] \
                    || origin="$APT_ETC_ROOT/apt/sources.list.d/${origin##*/}"
                warn "apt source $origin (entry ${entry##*:}) disables signature or replay checks for live Debian $release; remove trusted, check-valid-until, check-date, and allow-* options from it and re-run"
                unsafe=1
            fi
        fi
        [ "$component" = main ] || continue
        case "$release" in
            "$codename") base=1 ;;
            "$codename-updates") updates=1 ;;
            "$codename-security") security=1 ;;
        esac
    done <<<"$targets"
    rm -rf "$parts"
    [ "$unsafe" = 0 ] || return 2
    [ "$base$updates$security" = 111 ]
}

# Leave the Debian snapshot for live sources. Every source Plebian-OS disabled is
# restored except the Debian Installer's snapshot sources.list, which is
# retired; global validity overrides are removed; and the managed live Debian
# source is written only when operator sources do not already provide it. The
# managed backports source is written whenever live sources are in use. Apt's
# default priority for that suite is 100, so nothing is selected from it
# unless an install asks for the suite. The move is one transaction and never
# finishes while replay protection is off.
restore_live_apt_sources() {
    local apt_dir="$APT_ETC_ROOT/apt" state_dir="$APT_ETC_ROOT/plebian-os"
    local src="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-snapshot.sources"
    local cfg="$APT_ETC_ROOT/apt/apt.conf.d/99plebian-os-snapshot"
    local live_src="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-debian.sources"
    local backports_src="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-debian-backports.sources"
    local backports_template="${APT_ETC_ROOT%/*}$PLEBIAN_OS_DATADIR/apt/trixie-backports.sources"
    local aptconf="$APT_ETC_ROOT/apt/apt.conf"
    local retired="$APT_ETC_ROOT/apt/sources.list.plebian-os-installer-snapshot"
    local marker="$state_dir/apt-snapshot" inventory="$state_dir/apt-snapshot-sources"
    local live backup target txn codename live_tmp backports_tmp failed=0 rollback_ok=1 signal_rc=0
    local retire_mode=1 changed=0 staged=1 coverage
    local src_old=0 cfg_old=0 marker_old=0 inventory_old=0 live_src_old=0 backports_src_old=0 aptconf_old=0
    local -a managed=() moved_from=() moved_to=()
    log "leaving the apt snapshot; restoring disabled sources and ensuring live Debian sources"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + preflight $inventory and every managed backup before changing apt"
        echo "    + restore exactly the inventoried *.plebian-os-disabled sources, then remove only Plebian-OS snapshot files"
        echo "    + retire the Debian Installer snapshot sources.list -> $retired"
        echo "    + also retire an active installer snapshot sources.list an earlier live switch restored"
        echo "    + ensure live Debian and security sources ($live_src unless operator sources already provide them)"
        echo "    + ensure the Debian backports suite ($backports_src); apt's default priority leaves it unselected"
        echo "    + remove Plebian-OS's global Check-Valid-Until overrides; refuse live sources while a global Check-Valid-Until or Check-Date override remains, or an operator source disables apt checks"
        echo "    + apt-get update (a failure warns; apt retries on its daily timer)"
        return 0
    fi
    case "$APT_ETC_ROOT" in /*) ;; *) die "PLEBIAN_OS_APT_ETC_ROOT must be absolute" ;; esac
    mkdir -p "$apt_dir/sources.list.d" "$apt_dir/apt.conf.d" "$state_dir"
    _load_apt_snapshot_inventory "$inventory" managed
    if [ "${#managed[@]}" -eq 0 ] && [ ! -f "$inventory" ]; then
        # Migrate machines configured by the pre-inventory implementation. The
        # suffix was private to this provisioner, so these are its backups.
        _discover_legacy_apt_snapshot_inventory managed
    fi

    # Complete conflict validation happens before the first rename. Never guess
    # whether a newly recreated live file or a backup should win.
    for live in "${managed[@]}"; do
        backup="$live.plebian-os-disabled"
        { [ -e "$backup" ] || [ -L "$backup" ]; } \
            || die "apt snapshot inventory names a missing backup: $backup"
        if [ "$live" = "$apt_dir/sources.list" ]; then
            retire_mode=0
            _retire_installer_snapshot_source "$live" || retire_mode=$?
            # A retired installer source is never restored, so a sources.list
            # recreated since then is not a conflict.
            [ "$retire_mode" = 1 ] || continue
        fi
        if [ -e "$live" ] || [ -L "$live" ]; then
            die "cannot restore apt sources safely: both $live and $backup exist"
        fi
    done

    # Repair: before the installer file was recognised by content, a live
    # switch restored it as an active source, removing the carrier and the
    # inventory with it. Its snapshot -updates/-security entries then fail
    # apt-get update once their Release files expire. Retire it the same way.
    local active_list="$apt_dir/sources.list" active_retire="" listed=0
    for live in "${managed[@]}"; do [ "$live" = "$active_list" ] && listed=1; done
    if [ "$listed" = 0 ] && [ -f "$active_list" ] && [ ! -L "$active_list" ] \
            && _installer_snapshot_layout "$active_list"; then
        if [ -e "$retired" ] || [ -L "$retired" ]; then
            if [ -f "$retired" ] && [ ! -L "$retired" ] && cmp -s "$active_list" "$retired"; then
                active_retire=duplicate
            else
                die "cannot retire the active installer snapshot source: both $active_list and $retired exist"
            fi
        else
            active_retire=retire
        fi
        log "retiring the installer snapshot sources.list that an earlier live switch left active"
    fi

    codename="$(_apt_codename)"
    txn="$(mktemp -d "$state_dir/.apt-restore.XXXXXX")" \
        || die "could not create apt restore transaction directory"
    live_tmp="$(mktemp "$apt_dir/sources.list.d/.plebian-os-live.XXXXXX")" \
        || _abort_apt_staging "$txn" "could not stage the live Debian source; apt was not changed"
    backports_tmp="$(mktemp "$apt_dir/sources.list.d/.plebian-os-backports.XXXXXX")" \
        || _abort_apt_staging "$txn" "could not stage the Debian backports source; apt was not changed" "$live_tmp"
    cat > "$live_tmp" <<EOF || staged=0
# Managed by plebian-os-provision. Live Debian, including security updates, with
# apt's replay protection. Removed when operator sources already provide it.
Types: deb
URIs: https://deb.debian.org/debian
Suites: $codename ${codename}-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://security.debian.org/debian-security
Suites: ${codename}-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
    cat > "$backports_tmp" <<EOF || staged=0
# Managed by plebian-os-provision. Debian backports for this codename.
# Apt's default priority for this suite is 100, so nothing here is selected
# unless an install asks for it. Removed while apt is pinned to a snapshot.
Types: deb
URIs: https://deb.debian.org/debian
Suites: ${codename}-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
    chmod 0644 "$live_tmp" "$backports_tmp" || staged=0
    if [ "$codename" = trixie ] && { [ -e "$backports_template" ] || [ -L "$backports_template" ]; }; then
        # Keep the active path conditional while dpkg owns the stable source.
        if [ -f "$backports_template" ] && [ ! -L "$backports_template" ] \
            && cmp -s "$backports_template" "$backports_tmp"; then
            ln -sfT -- "$backports_template" "$backports_tmp" || staged=0
        else
            staged=0
        fi
    fi
    if [ -e "$src" ] || [ -L "$src" ]; then src_old=1; cp -a "$src" "$txn/src" || staged=0; fi
    if [ -e "$cfg" ] || [ -L "$cfg" ]; then cfg_old=1; cp -a "$cfg" "$txn/cfg" || staged=0; fi
    if [ -e "$marker" ] || [ -L "$marker" ]; then marker_old=1; cp -a "$marker" "$txn/marker" || staged=0; fi
    if [ -e "$inventory" ] || [ -L "$inventory" ]; then inventory_old=1; cp -a "$inventory" "$txn/inventory" || staged=0; fi
    if [ -e "$live_src" ] || [ -L "$live_src" ]; then live_src_old=1; cp -a "$live_src" "$txn/live_src" || staged=0; fi
    if [ -e "$backports_src" ] || [ -L "$backports_src" ]; then backports_src_old=1; cp -a "$backports_src" "$txn/backports_src" || staged=0; fi
    if [ -e "$aptconf" ] || [ -L "$aptconf" ]; then aptconf_old=1; cp -a "$aptconf" "$txn/aptconf" || staged=0; fi
    [ "$staged" = 1 ] \
        || _abort_apt_staging "$txn" "could not stage the move to live Debian sources; apt was not changed" \
            "$live_tmp" "$backports_tmp"

    # Defer termination only across the mutation window so every signal takes
    # the same rollback path as an ordinary command failure.
    trap 'signal_rc=143' INT TERM HUP
    for live in "${managed[@]}"; do
        if [ "$failed" != 0 ] || [ "$signal_rc" != 0 ]; then failed=1; break; fi
        backup="$live.plebian-os-disabled"
        target="$live"
        if [ "$live" = "$apt_dir/sources.list" ]; then
            case "$retire_mode" in
                0) target="$retired" ;;
                2) target="$txn/installer-snapshot-duplicate" ;;
            esac
        fi
        if mv -T "$backup" "$target"; then
            moved_from+=("$backup")
            moved_to+=("$target")
        else
            failed=1
            break
        fi
    done
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ] && [ -n "$active_retire" ]; then
        target="$retired"
        [ "$active_retire" = retire ] || target="$txn/installer-snapshot-duplicate"
        if mv -T "$active_list" "$target"; then
            moved_from+=("$active_list")
            moved_to+=("$target")
        else
            failed=1
        fi
    fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then
        rm -f "$src" "$marker" "$inventory" || failed=1
    fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then
        _remove_global_validity_overrides || failed=1
    fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then
        coverage=0
        _live_debian_coverage_complete "$codename" || coverage=$?
        case "$coverage" in
            0) rm -f "$live_src" || failed=1 ;;
            1) mv -fT "$live_tmp" "$live_src" || failed=1 ;;
            *) failed=1 ;;
        esac
    fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then
        mv -fT "$backports_tmp" "$backports_src" || failed=1
    fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then
        _assert_no_global_validity_override || failed=1
    fi
    [ "$signal_rc" = 0 ] || failed=1
    rm -f "$live_tmp" "$backports_tmp"
    if [ "$failed" != 0 ]; then
        for ((i=${#moved_to[@]}-1; i>=0; i--)); do
            mv -T "${moved_to[$i]}" "${moved_from[$i]}" 2>/dev/null || rollback_ok=0
        done
        _restore_managed_apt_file "$src" "$txn/src" "$src_old" || rollback_ok=0
        _restore_managed_apt_file "$cfg" "$txn/cfg" "$cfg_old" || rollback_ok=0
        _restore_managed_apt_file "$marker" "$txn/marker" "$marker_old" || rollback_ok=0
        _restore_managed_apt_file "$inventory" "$txn/inventory" "$inventory_old" || rollback_ok=0
        _restore_managed_apt_file "$live_src" "$txn/live_src" "$live_src_old" || rollback_ok=0
        _restore_managed_apt_file "$backports_src" "$txn/backports_src" "$backports_src_old" || rollback_ok=0
        _restore_managed_apt_file "$aptconf" "$txn/aptconf" "$aptconf_old" || rollback_ok=0
        if [ "$rollback_ok" = 1 ]; then
            rm -rf "$txn"
            restore_provision_signal_traps
            [ "$signal_rc" = 0 ] || exit "$signal_rc"
            die "apt source restoration failed; the previous snapshot configuration was restored"
        fi
        restore_provision_signal_traps
        die "apt source restoration and rollback were incomplete; recovery files remain at $txn"
    fi
    if [ "${#moved_to[@]}" -gt 0 ] \
        || [ "$src_old$cfg_old$marker_old$inventory_old" != 0000 ]; then
        changed=1
    fi
    if [ "$live_src_old" = 1 ]; then
        { [ -e "$live_src" ] && cmp -s "$txn/live_src" "$live_src"; } || changed=1
    elif [ -e "$live_src" ]; then
        changed=1
    fi
    if [ "$backports_src_old" = 1 ]; then
        if [ -L "$backports_src" ] || [ -L "$txn/backports_src" ]; then
            { [ -L "$backports_src" ] && [ -L "$txn/backports_src" ] \
                && [ "$(readlink -- "$txn/backports_src")" = "$(readlink -- "$backports_src")" ]; } || changed=1
        else
            { [ -e "$backports_src" ] && cmp -s "$txn/backports_src" "$backports_src"; } || changed=1
        fi
    elif [ -e "$backports_src" ]; then
        changed=1
    fi
    if [ "$aptconf_old" = 1 ]; then
        { [ -e "$aptconf" ] && cmp -s "$txn/aptconf" "$aptconf"; } || changed=1
    fi
    rm -rf "$txn"
    restore_provision_signal_traps
    [ "$signal_rc" = 0 ] || exit "$signal_rc"
    # A network failure must not roll back: that would freeze the machine on the
    # snapshot again. apt's daily timer retries against the live sources.
    if [ "$changed" = 1 ] && ! apt-get -o DPkg::Lock::Timeout=600 update -y; then
        warn "apt-get update against live Debian failed; apt will retry on its daily timer"
    fi
}

# Releases with an empty snapshot use signed live Debian sources from install.
# Historical releases resolve their first-boot package closure from a
# snapshot.debian.org timestamp so it is reproducible, then track live Debian
# once that closure is recorded (see finish_release_apt_install): the timestamp
# is install provenance, not a lifetime pin. A non-release timestamp stays a pin
# unless PLEBIAN_OS_LIVE_SECURITY_UPDATES=1 asks for the release lifecycle, and
# turning the knob back off restores live sources instead of leaving a machine
# stranded on the snapshot.
configure_apt_snapshot() {
    _with_apt_sources_lock _configure_apt_snapshot
}

_configure_apt_snapshot() {
    if [ -z "$PLEBIAN_OS_APT_SNAPSHOT" ]; then
        APT_PROVENANCE_PHASE=lifetime
        if release_apt_lifecycle; then
            install_security_upgrade_policy
        fi
        restore_live_apt_sources
        return 0
    fi
    local ts="$PLEBIAN_OS_APT_SNAPSHOT"
    local apt_dir="$APT_ETC_ROOT/apt" state_dir="$APT_ETC_ROOT/plebian-os"
    local src="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-snapshot.sources"
    local cfg="$APT_ETC_ROOT/apt/apt.conf.d/99plebian-os-snapshot"
    local live_src="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-debian.sources"
    local backports_src="$APT_ETC_ROOT/apt/sources.list.d/plebian-os-debian-backports.sources"
    local aptconf="$APT_ETC_ROOT/apt/apt.conf"
    local marker="$state_dir/apt-snapshot" inventory="$state_dir/apt-snapshot-sources"
    [[ "$ts" =~ ^[0-9]{8}(T[0-9]{6}Z)?$ ]] \
        || die "invalid PLEBIAN_OS_APT_SNAPSHOT=$ts (expected YYYYMMDD or YYYYMMDDTHHMMSSZ)"
    if release_apt_lifecycle && [ -e "$APT_INSTALL_RECORD" ]; then
        APT_PROVENANCE_PHASE=lifetime
        log "release install closure already recorded; keeping Debian sources live (install snapshot $ts is provenance, not a pin)"
        # The security-only policy must already be in place when live sources
        # (and the unattended-upgrades defaults install-deps may bring) appear.
        install_security_upgrade_policy
        restore_live_apt_sources
        return 0
    fi
    [ "$PLEBIAN_OS_RELEASE_MODE" != 1 ] || APT_PROVENANCE_PHASE=install
    log "pinning apt to snapshot.debian.org/$ts (reproducible package closure)"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + disable every active apt source (inventoried in $inventory)"
        echo "    + write $src (deb822 snapshot sources for $ts, per-source Check-Valid-Until: no)"
        echo "    + remove global Check-Valid-Until overrides, $live_src, and $backports_src"
        echo "    + apt-get update"
        return 0
    fi
    case "$APT_ETC_ROOT" in /*) ;; *) die "PLEBIAN_OS_APT_ETC_ROOT must be absolute" ;; esac
    mkdir -p "$apt_dir/sources.list.d" "$apt_dir/apt.conf.d" "$state_dir"
    # Inventory every source this provisioner disables. Existing inventories are
    # extended when an operator adds a source while snapshot mode is active.
    local d backup txn src_tmp marker_tmp inventory_tmp failed=0 rollback_ok=1 signal_rc=0 staged=1
    local src_old=0 cfg_old=0 marker_old=0 inventory_old=0 live_src_old=0 backports_src_old=0 aptconf_old=0
    local -a managed=() active=() moved=() combined=()
    _load_apt_snapshot_inventory "$inventory" managed
    if [ "${#managed[@]}" -eq 0 ] && [ ! -f "$inventory" ]; then
        _discover_legacy_apt_snapshot_inventory managed
    fi
    for d in "${managed[@]}"; do
        backup="$d.plebian-os-disabled"
        { [ -e "$backup" ] || [ -L "$backup" ]; } \
            || die "apt snapshot inventory names a missing backup: $backup"
        if [ -e "$d" ] || [ -L "$d" ]; then
            die "cannot snapshot apt safely: both $d and its Plebian-OS backup exist"
        fi
        combined+=("$d")
    done
    _active_apt_source_paths active
    for d in "${active[@]}"; do
        backup="$d.plebian-os-disabled"
        if [ -e "$backup" ] || [ -L "$backup" ]; then
            die "cannot snapshot apt safely: both $d and its Plebian-OS backup exist"
        fi
        combined+=("$d")
    done

    txn="$(mktemp -d "$state_dir/.apt-enable.XXXXXX")" \
        || die "could not create apt snapshot transaction directory"
    src_tmp="$(mktemp "$apt_dir/sources.list.d/.plebian-os-snapshot.XXXXXX")" \
        || _abort_apt_staging "$txn" "could not stage the apt snapshot source; apt was not changed"
    # Snapshot Release files carry a Valid-Until long past, which apt would
    # otherwise reject. Only these stanzas skip that check; nothing global does.
    cat > "$src_tmp" <<EOF || staged=0
# Managed by plebian-os-provision. Reproducible apt via snapshot.debian.org.
Types: deb
URIs: https://snapshot.debian.org/archive/debian/$ts
Suites: trixie trixie-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
Check-Valid-Until: no

Types: deb
URIs: https://snapshot.debian.org/archive/debian-security/$ts
Suites: trixie-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
Check-Valid-Until: no
EOF
    marker_tmp="$(mktemp "$state_dir/.apt-snapshot.XXXXXX")" \
        || _abort_apt_staging "$txn" "could not stage the apt snapshot marker; apt was not changed" "$src_tmp"
    inventory_tmp="$(mktemp "$state_dir/.apt-snapshot-sources.XXXXXX")" \
        || _abort_apt_staging "$txn" "could not stage the apt snapshot inventory; apt was not changed" \
            "$src_tmp" "$marker_tmp"
    printf '%s\n' "$ts" > "$marker_tmp" || staged=0
    : > "$inventory_tmp" || staged=0
    if [ "${#combined[@]}" -gt 0 ]; then
        printf '%s\n' "${combined[@]}" > "$inventory_tmp" || staged=0
    fi
    chmod 0644 "$src_tmp" "$marker_tmp" || staged=0
    chmod 0600 "$inventory_tmp" || staged=0
    if [ -e "$src" ] || [ -L "$src" ]; then src_old=1; cp -a "$src" "$txn/src" || staged=0; fi
    if [ -e "$cfg" ] || [ -L "$cfg" ]; then cfg_old=1; cp -a "$cfg" "$txn/cfg" || staged=0; fi
    if [ -e "$marker" ] || [ -L "$marker" ]; then marker_old=1; cp -a "$marker" "$txn/marker" || staged=0; fi
    if [ -e "$inventory" ] || [ -L "$inventory" ]; then inventory_old=1; cp -a "$inventory" "$txn/inventory" || staged=0; fi
    if [ -e "$live_src" ] || [ -L "$live_src" ]; then live_src_old=1; cp -a "$live_src" "$txn/live_src" || staged=0; fi
    if [ -e "$backports_src" ] || [ -L "$backports_src" ]; then backports_src_old=1; cp -a "$backports_src" "$txn/backports_src" || staged=0; fi
    if [ -e "$aptconf" ] || [ -L "$aptconf" ]; then aptconf_old=1; cp -a "$aptconf" "$txn/aptconf" || staged=0; fi
    [ "$staged" = 1 ] \
        || _abort_apt_staging "$txn" "could not stage the apt snapshot configuration; apt was not changed" \
            "$src_tmp" "$marker_tmp" "$inventory_tmp"

    # Once source renames begin, defer signals into the explicit rollback path.
    trap 'signal_rc=143' INT TERM HUP
    for d in "${active[@]}"; do
        if [ "$signal_rc" != 0 ]; then failed=1; break; fi
        if mv -T "$d" "$d.plebian-os-disabled"; then
            moved+=("$d")
        else
            failed=1
            break
        fi
    done
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then mv -fT "$src_tmp" "$src" || failed=1; fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then rm -f "$live_src" "$backports_src" || failed=1; fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then _remove_global_validity_overrides || failed=1; fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then mv -fT "$marker_tmp" "$marker" || failed=1; fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ]; then mv -fT "$inventory_tmp" "$inventory" || failed=1; fi
    if [ "$failed" = 0 ] && [ "$signal_rc" = 0 ] && ! apt-get -o DPkg::Lock::Timeout=600 update -y; then failed=1; fi
    [ "$signal_rc" = 0 ] || failed=1
    if [ "$failed" != 0 ]; then
        _restore_managed_apt_file "$src" "$txn/src" "$src_old" || rollback_ok=0
        _restore_managed_apt_file "$cfg" "$txn/cfg" "$cfg_old" || rollback_ok=0
        _restore_managed_apt_file "$marker" "$txn/marker" "$marker_old" || rollback_ok=0
        _restore_managed_apt_file "$inventory" "$txn/inventory" "$inventory_old" || rollback_ok=0
        _restore_managed_apt_file "$live_src" "$txn/live_src" "$live_src_old" || rollback_ok=0
        _restore_managed_apt_file "$backports_src" "$txn/backports_src" "$backports_src_old" || rollback_ok=0
        _restore_managed_apt_file "$aptconf" "$txn/aptconf" "$aptconf_old" || rollback_ok=0
        for ((i=${#moved[@]}-1; i>=0; i--)); do
            d="${moved[$i]}"
            mv -T "$d.plebian-os-disabled" "$d" 2>/dev/null || rollback_ok=0
        done
        rm -f "$src_tmp" "$marker_tmp" "$inventory_tmp"
        if [ "$rollback_ok" = 1 ]; then
            rm -rf "$txn"
            restore_provision_signal_traps
            [ "$signal_rc" = 0 ] || exit "$signal_rc"
            die "apt-get update against snapshot $ts failed; restored the previous apt configuration; refusing an unpinned/stale package closure"
        fi
        restore_provision_signal_traps
        die "apt snapshot activation and rollback were incomplete; recovery files remain at $txn"
    fi
    rm -rf "$txn"
    restore_provision_signal_traps
    [ "$signal_rc" = 0 ] || exit "$signal_rc"
}

# Release mode, or a non-release image that asked for the release apt lifecycle.
release_apt_lifecycle() {
    [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] || [ "$LIVE_SECURITY_UPDATES" = 1 ]
}

# Called once a release run has committed: the install closure it resolved from
# the snapshot is recorded, so apt moves to live Debian and security updates
# start arriving. A failure is fatal at first boot, whose retry converges in the
# lifetime phase, and the updater reports it after its own commit.
finish_release_apt_install() {
    release_apt_lifecycle || return 0
    log "install closure committed; moving apt to live Debian sources so security updates arrive"
    install_security_upgrade_policy
    _with_apt_sources_lock restore_live_apt_sources
}

# unattended-upgrades applies the Debian security suite only and never reboots:
# point releases stay a deliberate `apt upgrade`, and kiosk or desktop sessions
# are never interrupted. ${distro_codename} is expanded by unattended-upgrades.
# Release runs write this before any live source is activated. It is inert until
# the package is installed, and then it overrides the package's own defaults.
install_security_upgrade_policy() {
    local conf="$APT_ETC_ROOT/apt/apt.conf.d/52plebian-os-security-upgrades" tmp
    log "enabling daily Debian security updates without automatic reboots -> $conf"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + write $conf (unattended-upgrades: Debian-Security origin only, Automatic-Reboot false)"
        return 0
    fi
    mkdir -p "$APT_ETC_ROOT/apt/apt.conf.d"
    tmp="$(mktemp "$APT_ETC_ROOT/apt/apt.conf.d/.plebian-os-security-upgrades.XXXXXX")" \
        || die "could not stage $conf; apt sources were not changed"
    cat > "$tmp" <<'EOF' || { rm -f "$tmp"; die "could not write $conf; apt sources were not changed"; }
// Managed by plebian-os-provision. Apply Debian security updates daily without rebooting.
// To opt out, set APT::Periodic::Unattended-Upgrade "0"; in a later file such as 99local.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
#clear Unattended-Upgrade::Origins-Pattern;
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
};
Unattended-Upgrade::Automatic-Reboot "false";
EOF
    if ! chmod 0644 "$tmp" || ! mv -fT "$tmp" "$conf"; then
        rm -f "$tmp"
        die "could not write $conf; apt sources were not changed"
    fi
}

# Record the exact final installed package set for provenance. This is called
# only after pleb, Go, Kilix, and all system configuration steps have completed.
write_package_manifest() {
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + record installed packages -> /var/lib/plebian-os/packages.list"
        return 0
    fi
    command -v dpkg-query >/dev/null 2>&1 \
        || die "dpkg-query is unavailable; cannot record final package provenance"
    mkdir -p /var/lib/plebian-os
    local tmp
    tmp="$(mktemp /var/lib/plebian-os/.packages.list.XXXXXX)"
    dpkg-query -W -f='${Package}=${Version}\n' 2>/dev/null | sort > "$tmp" \
        || { rm -f "$tmp"; die "could not record final installed package set"; }
    chmod 0644 "$tmp"
    mv -fT "$tmp" /var/lib/plebian-os/packages.list
}

provenance_kv() {
    printf '%s=%q\n' "$1" "$2"
}

validate_component_versions() {
    local pleb_version="$1" kilix_version="$2"
    [ "$pleb_version" = "pleb $PLEBIAN_OS_VERSION" ] \
        || die "pleb reports '$pleb_version', expected exactly 'pleb $PLEBIAN_OS_VERSION'"
    [ "$kilix_version" = "$PLEBIAN_OS_VERSION" ] \
        || die "kilix reports '$kilix_version', expected exactly '$PLEBIAN_OS_VERSION'"
    if [ "$#" -ge 3 ]; then
        [ "$3" = "kilix-95 $PLEBIAN_OS_VERSION" ] \
            || die "kilix 95 reports '$3', expected exactly 'kilix-95 $PLEBIAN_OS_VERSION'"
    fi
}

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

# Prints why the recorded apt indexes in $1 break this run's provenance phase
# (install at first boot, lifetime afterwards), or nothing when they satisfy it.
release_apt_provenance_violation() {
    local rc=0
    validate_release_apt_provenance "$1" "$APT_PROVENANCE_PHASE" \
        "$PLEBIAN_OS_APT_SNAPSHOT" "$(_apt_codename)" || rc=$?
    case "$rc" in
        0) ;;
        2) printf '%s\n' "release apt index provenance is empty" ;;
        *)
            if [ "$APT_PROVENANCE_PHASE" = install ]; then
                printf '%s\n' "release install closure resolved from an index other than snapshot $PLEBIAN_OS_APT_SNAPSHOT"
            else
                printf '%s\n' "release apt provenance contains an index outside the Debian archive"
            fi
            ;;
    esac
}

# Dies, after removing both staged manifest files, when the recorded apt indexes
# in $1 break this run's provenance phase; $2 is the staged versions file.
require_release_apt_provenance() {
    local sources_tmp="$1" versions_tmp="$2" provenance_violation
    provenance_violation="$(release_apt_provenance_violation "$sources_tmp")"
    if [ -n "$provenance_violation" ]; then
        rm -f "$versions_tmp" "$sources_tmp"
        die "$provenance_violation"
    fi
}

begin_provision_voicebox_selection() {
    local root="$KILIX_DATA_HOME/voicebox" helper="$KILIX_DIR/config/kilix_sdk/voicebox.py"
    [ "$PROVISION_ROOT_TRANSACTION_ACTIVE" = 1 ] \
        || die "optional Voicebox promotion requires the active provision transaction"
    [ "$PROVISION_VOICEBOX_SNAPSHOT_READY" = 0 ] || return 0
    as_user env "${install_env[@]}" /usr/bin/python3 -I -B "$helper" lockcheck --root "$root" \
        || die "Voicebox delivery root refused"
    exec {KILIX_VOICEBOX_TRANSACTION_FD}<"$root"
    export KILIX_VOICEBOX_TRANSACTION_FD
    flock -n -x "$KILIX_VOICEBOX_TRANSACTION_FD" \
        || die "Voicebox is in use; close its private tab before provisioning"
    as_user env "${install_env[@]}" "KILIX_VOICEBOX_TRANSACTION_FD=$KILIX_VOICEBOX_TRANSACTION_FD" \
        /usr/bin/python3 -I -B "$helper" selection-snapshot --root "$root" \
        >"$PROVISION_ROOT_TRANSACTION_DIR/voicebox-selection.json" \
        || die "could not bind the previous Voicebox selection"
    chmod 0600 "$PROVISION_ROOT_TRANSACTION_DIR/voicebox-selection.json"
    PROVISION_VOICEBOX_ROOT="$root"
    PROVISION_VOICEBOX_SNAPSHOT_READY=1
}

restore_provision_voicebox_selection() {
    [ "$PROVISION_VOICEBOX_SNAPSHOT_READY" = 1 ] || return 0
    as_user env "${install_env[@]}" "KILIX_VOICEBOX_TRANSACTION_FD=$KILIX_VOICEBOX_TRANSACTION_FD" \
        /usr/bin/python3 -I -B "$KILIX_DIR/config/kilix_sdk/voicebox.py" selection-restore \
        --root "$PROVISION_VOICEBOX_ROOT" <"$PROVISION_ROOT_TRANSACTION_DIR/voicebox-selection.json" \
        || return 1
    PROVISION_VOICEBOX_SNAPSHOT_READY=0
}

install_optional_voicebox() {
    local package="${KILIX_VOICEBOX_PACKAGE:-}" digest="${KILIX_VOICEBOX_PACKAGE_SHA256:-}"
    [ -n "$package$digest" ] || return 0
    if [ "$PACKAGED_PLEB" = 1 ] && [ "$KILIX_CHECKOUT_STEPS" = 0 ]; then
        log "packaged install has no kilix checkout. Skipping the optional Voicebox checkout installer."
        return 0
    fi
    [[ "$package" == /* && "$digest" =~ ^[0-9a-f]{64}$ ]] \
        || die "Voicebox requires an explicit absolute offline package and SHA256"
    [ -f "$package" ] && [ ! -L "$package" ] \
        || die "Voicebox offline package is unavailable"
    if [ "$DRY_RUN" = 1 ]; then
        log "Voicebox optional offline package selected: $digest (no model acquisition)"
        return 0
    fi
    begin_provision_voicebox_selection
    as_user env "${install_env[@]}" "KILIX_VOICEBOX_TRANSACTION_FD=$KILIX_VOICEBOX_TRANSACTION_FD" "$KILIX_DIR/kilix" voicebox prepare \
        --root "$KILIX_DATA_HOME/voicebox" --package "$package" --sha256 "$digest" \
        || die "optional Voicebox installation refused"
}

write_source_tool_manifest() {
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + record resolved source commits, apt indexes, and tool versions -> /var/lib/plebian-os/{versions.env,apt-sources.list}"
        return 0
    fi
    local state=/var/lib/plebian-os versions_tmp sources_tmp
    local plebian_os_commit="" pleb_commit="" kilix_commit="" kilix_source_commit="" kilix95_commit neuronte_commit
    local pleb_version kilix_version kilix95_version go_version engine engine_version uv_version
    mkdir -p "$state"
    versions_tmp="$(mktemp "$state/.versions.env.XXXXXX")"
    sources_tmp="$(mktemp "$state/.apt-sources.list.XXXXXX")"

    # packages.list records installed Debian revisions. Only claim Git commits
    # for Plebian-OS, Pleb and Kilix when this run actually selects the checkouts.
    if [ "$PACKAGED_PLEB" = 0 ]; then
        plebian_os_commit="$(as_user git -C "$PLEBIAN_OS_DIR" rev-parse HEAD 2>/dev/null || true)"
        pleb_commit="$(as_user git -C "$PLEB_DIR" rev-parse HEAD 2>/dev/null || true)"
        kilix_commit="$(as_user git -C "$KILIX_DIR" rev-parse HEAD 2>/dev/null || true)"
        kilix_source_commit="$(as_user git -C "$KILIX_DIR/src" rev-parse HEAD 2>/dev/null || true)"
    fi
    kilix95_commit="$(as_user git -C "$KILIX95_DIR" rev-parse HEAD 2>/dev/null || true)"
    neuronte_commit="$(installed_neuronte_commit)"
    pleb_version="$(as_user env "${install_env[@]}" "$PLEB_LAUNCHER" --version 2>/dev/null || true)"
    kilix_version="$(as_user env "${install_env[@]}" "$KILIX_LAUNCHER" --kilix-version 2>/dev/null || true)"
    if [ -f "$KILIX95_DIR/main.py" ]; then
        kilix95_version="$(as_user env "${install_env[@]}" python3 "$KILIX95_DIR/main.py" --version 2>/dev/null || true)"
    else
        kilix95_version=""
    fi
    if [ -n "${KILIX_GO_DEBIAN_VERSION:-}" ]; then
        go_version="$(GOTOOLCHAIN=local /usr/lib/go-1.27/bin/go version 2>/dev/null || true)"
    else
        go_version="$(as_user bash -lc 'go version' 2>/dev/null || true)"
    fi
    if [ "$PACKAGED_PLEB" = 1 ]; then
        uv_version="$(/usr/bin/uv --version 2>/dev/null || true)"
    else
        uv_version="$(/usr/local/bin/uv --version 2>/dev/null || true)"
    fi
    engine="$(as_user env "${install_env[@]}" "$KILIX_LAUNCHER" --which 2>/dev/null | head -1 || true)"
    if [ -n "$engine" ] && [ -x "$engine" ]; then
        engine_version="$(as_user env "${install_env[@]}" "$engine" --version 2>/dev/null | head -1 || true)"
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
        provenance_kv PLEBIAN_OS_INSTALL_VOICE_MODEL "$INSTALL_VOICE_MODEL"
        provenance_kv PLEBIAN_OS_INSTALL_WAYDROID "$INSTALL_WAYDROID"
        provenance_kv PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 "$WAYDROID_CLOSURE_SHA256"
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
        # Waydroid is an optional catalog application. Its legacy system
        # archive exists only on machines that installed it before lazy delivery.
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
        provenance_kv PLEBIAN_OS_KILIX_GO_VERSION "$KILIX_GO_VERSION"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION "$KILIX_GO_DEBIAN_VERSION"
        provenance_kv PLEBIAN_OS_KILIX_GO_SHA256_AMD64 "$KILIX_GO_SHA256_AMD64"
        provenance_kv PLEBIAN_OS_KILIX_GO_SHA256_ARM64 "$KILIX_GO_SHA256_ARM64"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE "$PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES "$PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256 "$PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT "$PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT"
        provenance_kv PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL "$PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL"
        provenance_kv GO_VERSION "$go_version"
        provenance_kv PLEBIAN_OS_INSTALL_UV "$INSTALL_UV"
        provenance_kv PLEBIAN_OS_UV_VERSION "$UV_VERSION_PIN"
        provenance_kv PLEBIAN_OS_UV_INSTALLER_SHA256 "$UV_INSTALLER_SHA256"
        provenance_kv PLEBIAN_OS_UV_INSTALLER_MAX_BYTES "$UV_INSTALLER_MAX_BYTES"
        provenance_kv UV_VERSION "$uv_version"
        provenance_kv GIT_VERSION "$(git --version 2>/dev/null || true)"
        provenance_kv PYTHON3_VERSION "$(python3 --version 2>&1 || true)"
        provenance_kv KERNEL_VERSION "$(uname -srmo 2>/dev/null || true)"
    } > "$versions_tmp"

    if [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ]; then
        # The indexes this install actually used. Preparing again would
        # classify the apt directory as it is now, which can differ.
        if [ -z "${PROVISION_RELEASE_APT_CONFIG:-}" ] || [ -L "$PROVISION_RELEASE_APT_CONFIG" ] \
                || [ ! -f "$PROVISION_RELEASE_APT_CONFIG/indexes" ]; then
            rm -f "$versions_tmp" "$sources_tmp"
            die "release apt configuration is missing; refusing to record system apt indexes"
        fi
        cp -a -- "$PROVISION_RELEASE_APT_CONFIG/indexes" "$sources_tmp" || {
            rm -f "$versions_tmp" "$sources_tmp"
            die "could not record final apt source indexes"
        }
    else
        apt-get indextargets \
            --format '$(SITE) $(RELEASE) $(COMPONENT) $(ARCHITECTURE)' 2>/dev/null \
            | sed '/^[[:space:]]*$/d' | sort -u > "$sources_tmp" \
            || { rm -f "$versions_tmp" "$sources_tmp"; die "could not record final apt source indexes"; }
    fi
    if [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ]; then
        require_release_apt_provenance "$sources_tmp" "$versions_tmp"
        if [ "$PACKAGED_PLEB" = 1 ]; then
            validate_component_versions "$pleb_version" "$kilix_version"
        else
            [ "$plebian_os_commit" = "${PLEBIAN_OS_REF,,}" ] \
                || die "resolved plebian-os commit $plebian_os_commit does not match PLEBIAN_OS_REF=$PLEBIAN_OS_REF"
            [ "$pleb_commit" = "${PLEB_REF,,}" ] \
                || die "resolved pleb commit $pleb_commit does not match PLEB_REF=$PLEB_REF"
            [ "$kilix_commit" = "${KILIX_REF,,}" ] \
                || die "resolved kilix commit $kilix_commit does not match KILIX_REF=$KILIX_REF"
            [ "$kilix95_commit" = "${KILIX95_REF,,}" ] \
                || die "resolved kilix 95 commit $kilix95_commit does not match KILIX95_REF=$KILIX95_REF"
            validate_component_versions "$pleb_version" "$kilix_version" "$kilix95_version"
        fi
        if [ "$INSTALL_UV" = 1 ]; then
            uv_version_matches_pin "$uv_version" "$UV_VERSION_PIN" \
                || die "release uv provenance mismatch: expected 'uv $UV_VERSION_PIN', got '${uv_version:-<missing>}'"
        fi
    fi
    chmod 0644 "$versions_tmp" "$sources_tmp"
    mv -fT "$versions_tmp" "$state/versions.env"
    mv -fT "$sources_tmp" "$state/apt-sources.list"
}

# Kiosk appliance: pin the target user's remembered LightDM session to Pleb so a
# stale ~/.dmrc / AccountsService entry can't override the seat's user-session
# default. Only done in kiosk mode (a dedicated appliance); a bootstrap install
# alongside another desktop leaves the user's session choice alone.
pin_remembered_session() {
    local dmrc="$USER_HOME/.dmrc"
    local asvc="/var/lib/AccountsService/users/$TARGET_USER"
    log "pinning $TARGET_USER's remembered session to Pleb (kiosk)"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) atomically replace $dmrc ([Desktop] Session=pleb; do not follow symlinks)"
        echo "    + create $asvc with Session=pleb (if absent)"
        return 0
    fi
    # $USER_HOME is controlled by the target user. Never redirect or chown this
    # path as root: a pre-created ~/.dmrc symlink could otherwise truncate and
    # hand ownership of an arbitrary root file to the user. Create the file as
    # the user and atomically replace the directory entry with `mv -T`, which
    # replaces a symlink itself instead of following it (including dir symlinks).
    as_user bash -c '
set -euo pipefail
dmrc="$1"
tmp="$(mktemp "${dmrc}.tmp.XXXXXX")"
trap '\''rm -f "$tmp"'\'' EXIT
printf '\''%s\n'\'' '\''[Desktop]'\'' '\''Session=pleb'\'' > "$tmp"
chmod 0600 "$tmp"
mv -fT -- "$tmp" "$dmrc"
trap - EXIT
' plebian-os-dmrc-writer "$dmrc" \
        || die "could not safely write $dmrc as $TARGET_USER"
    # Best-effort AccountsService (LightDM prefers it when present). Only create
    # it when absent, so we never clobber an existing profile's other keys.
    if [ ! -e "$asvc" ] && mkdir -p /var/lib/AccountsService/users 2>/dev/null; then
        printf '%s\n' '[User]' 'Session=pleb' 'XSession=pleb' 'SystemAccount=false' > "$asvc"
    fi
}

# Return success only for a securely recorded fresh 0.2.1 identity profile.
# Absence identifies a legacy installation; malformed or unsafe state is never
# interpreted as legacy because doing so would install a privileged bridge.
has_fresh_identity_profile() {
    local metadata lines profile
    [ -e "$IDENTITY_PROFILE_RECORD" ] || [ -L "$IDENTITY_PROFILE_RECORD" ] || return 1
    [ -f "$IDENTITY_PROFILE_RECORD" ] && [ ! -L "$IDENTITY_PROFILE_RECORD" ] \
        || die "identity-profile record is not a safe regular file"
    metadata="$(stat -c '%u:%a:%h' -- "$IDENTITY_PROFILE_RECORD" 2>/dev/null)" \
        || die "could not inspect identity-profile record"
    [ "$metadata" = 0:644:1 ] \
        || die "identity-profile record must be root-owned mode 0644 with one link"
    lines="$(wc -l < "$IDENTITY_PROFILE_RECORD")" \
        || die "could not read identity-profile record"
    [ "$lines" = 1 ] || die "identity-profile record must contain exactly one line"
    IFS= read -r profile < "$IDENTITY_PROFILE_RECORD" \
        || die "identity-profile record is empty"
    case "$profile" in
        interactive-v1|automated-v1) IDENTITY_PROFILE_NAME="$profile"; return 0 ;;
        *) die "unknown identity-profile record: $profile" ;;
    esac
}

# Install the narrow password check/change helper (plebian-os-passwd) and a
# SCOPED NOPASSWD sudoers rule for the target user, so the Kilix 95 desktop —
# running unprivileged — can detect the default password ('plebian') and let
# the owner change it, WITHOUT granting general passwordless sudo. The helper
# only ever acts on the invoking user's own account.
install_passwd_nag() {
    local dst=$PLEBIAN_OS_SBINDIR/plebian-os-passwd
    local rule=/etc/sudoers.d/plebian-os-passwd
    local src=""
    if has_fresh_identity_profile; then
        log "fresh identity profile has no legacy password transition"
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + remove the legacy password grant and any unpackaged helper"
            return 0
        fi
        rm -f -- "$rule"
        local ownership_status=0
        /usr/bin/dpkg-query --search -- "$dst" >/dev/null 2>&1 || ownership_status=$?
        case "$ownership_status" in
            0) ;;
            1) rm -f -- "$dst" ;;
            *) warn "could not verify package ownership; leaving $dst in place" ;;
        esac
        return 0
    fi
    for cand in "$SELF_DIR/plebian-os-passwd" "$dst"; do
        [ -r "$cand" ] && src="$cand" && break
    done
    log "installing password-change helper + scoped sudoers for $TARGET_USER"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + install -m 0755 ${src:-<staged>} $dst"
        echo "    + if $TARGET_USER still uses the shipped password: write $rule (NOPASSWD: $dst)"
        echo "    + otherwise: remove $rule (the one-time transition is no longer needed)"
        return 0
    fi
    if [ -n "$src" ] && [ "$src" != "$dst" ]; then
        install -m 0755 "$src" "$dst" || die "could not install $dst"
    fi
    if [ ! -x "$dst" ]; then
        rm -f "$rule"
        die "plebian-os-passwd helper missing; refusing to leave the shipped password without its transition helper"
    fi
    # The NOPASSWD helper is only safe while it is a one-time transition away
    # from the shipped password. A reprovision after the owner changes the
    # password must remove, not recreate, the grant. Fail closed if the helper
    # cannot determine the shadow state.
    local password_state
    if SUDO_USER="$TARGET_USER" "$dst" check; then
        password_state=default
    else
        case "$?" in
            1) password_state=changed ;;
            *) password_state=unknown ;;
        esac
    fi
    if [ "$password_state" != default ]; then
        rm -f "$rule"
        if [ "$password_state" = changed ]; then
            log "$TARGET_USER no longer uses the shipped password; scoped password-change grant retired"
        else
            warn "could not verify $TARGET_USER's password state; refusing to install $rule"
        fi
        return 0
    fi
    printf '%s ALL=(root) NOPASSWD: %s\n' "$TARGET_USER" "$dst" > "$rule"
    chmod 0440 "$rule"
    visudo -cf "$rule" >/dev/null 2>&1 \
        || { warn "passwd-helper sudoers invalid — removing $rule"; rm -f "$rule"; }
}

# Seed the target user's ~/.bash_aliases with a `tb` alias for tmux-cli's
# tb.py. The alias points at $HOME/.local/bin/tb — the same per-user command
# directory this run verifies every other installed tool through — so it
# reaches the delivered entrypoint no matter where a machine keeps its source
# checkouts. Debian's stock ~/.bashrc sources ~/.bash_aliases into interactive
# shells, so the alias is live from the first login after provisioning.
#
# No-clobber: when `tb` already resolves to anything in the target user's
# interactive shell — a command on PATH, an alias, a function — note it and
# change nothing. A ~/.bash_aliases the user turned into a symlink (a dotfiles
# setup) is likewise left alone with a note rather than rewritten.
install_tb_shell_alias() {
    local aliases="$USER_HOME/.bash_aliases"
    local resolved status=0
    log "seeding the tb shell alias (tmux-cli tb.py) for $TARGET_USER"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) skip if tb already resolves, else append alias tb=\"\$HOME/.local/bin/tb\" -> $aliases"
        return 0
    fi
    if resolved="$(as_user bash -ic 'command -v tb' 2>/dev/null)" \
            && [ -n "$resolved" ]; then
        log "tb already resolves for $TARGET_USER ($resolved); leaving it in place"
        return 0
    fi
    # $USER_HOME is controlled by the target user: same rules as ~/.dmrc above.
    # Write as the user, carry any existing alias lines forward with their file
    # mode, and atomically replace the entry with `mv -T` so nothing here ever
    # follows a pre-created symlink.
    as_user bash -c '
set -euo pipefail
aliases="$1"
if [ -e "$aliases" ] || [ -L "$aliases" ]; then
    if [ ! -f "$aliases" ] || [ -L "$aliases" ]; then
        exit 3
    fi
fi
mode=644
tmp="$(mktemp "${aliases}.tmp.XXXXXX")"
trap '\''rm -f "$tmp"'\'' EXIT
if [ -f "$aliases" ]; then
    mode="$(stat -c %a -- "$aliases")"
    cat -- "$aliases" > "$tmp"
fi
printf '\''%s\n'\'' \
    '\''# tb: tmux-cli tb.py from ~/.local/bin (added by plebian-os-provision)'\'' \
    '\''alias tb="$HOME/.local/bin/tb"'\'' >> "$tmp"
chmod "$mode" -- "$tmp"
mv -fT -- "$tmp" "$aliases"
trap - EXIT
' plebian-os-tb-alias-writer "$aliases" || status=$?
    if [ "$status" = 3 ]; then
        warn "$aliases is not a plain file; leaving it alone — add the tb alias there yourself if you want it"
        return 0
    fi
    [ "$status" = 0 ] \
        || die "could not write the tb alias to $aliases as $TARGET_USER"
    log "tb alias installed -> $aliases (tb runs \$HOME/.local/bin/tb)"
}

# Seed the target user's ~/.bash_aliases with an `ask` alias for `kilix ask`.
# Debian's stock ~/.bashrc sources ~/.bash_aliases into interactive shells, so
# the alias is live from the first login after provisioning. This is the Ask
# entrypoint from 0.2.3 rc5 onward: the name is `kilix` on PATH, not a
# checkout path.
#
# No-clobber: when `ask` already resolves to anything in the target user's
# interactive shell — a command on PATH, an alias, a function — note it and
# change nothing. A ~/.bash_aliases the user turned into a symlink (a dotfiles
# setup) is likewise left alone with a note rather than rewritten.
install_ask_shell_alias() {
    local aliases="$USER_HOME/.bash_aliases"
    local resolved status=0
    log "seeding the ask shell alias (kilix ask) for $TARGET_USER"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) skip if ask already resolves, else append alias ask='kilix ask' -> $aliases"
        return 0
    fi
    if resolved="$(as_user bash -ic 'command -v ask' 2>/dev/null)" \
            && [ -n "$resolved" ]; then
        log "ask already resolves for $TARGET_USER ($resolved); leaving it in place"
        return 0
    fi
    # $USER_HOME is controlled by the target user: same rules as the tb writer.
    # Write as the user, carry any existing alias lines forward with their file
    # mode, and atomically replace the entry with `mv -T` so nothing here ever
    # follows a pre-created symlink.
    as_user bash -c '
set -euo pipefail
aliases="$1"
if [ -e "$aliases" ] || [ -L "$aliases" ]; then
    if [ ! -f "$aliases" ] || [ -L "$aliases" ]; then
        exit 3
    fi
fi
mode=644
tmp="$(mktemp "${aliases}.tmp.XXXXXX")"
trap '\''rm -f "$tmp"'\'' EXIT
if [ -f "$aliases" ]; then
    mode="$(stat -c %a -- "$aliases")"
    cat -- "$aliases" > "$tmp"
fi
printf '\''%s\n'\'' \
    '\''# ask: kilix ask (added by plebian-os-provision)'\'' \
    "alias ask='\''kilix ask'\''" >> "$tmp"
chmod "$mode" -- "$tmp"
mv -fT -- "$tmp" "$aliases"
trap - EXIT
' plebian-os-ask-alias-writer "$aliases" || status=$?
    if [ "$status" = 3 ]; then
        warn "$aliases is not a plain file; leaving it alone — add the ask alias there yourself if you want it"
        return 0
    fi
    [ "$status" = 0 ] \
        || die "could not write the ask alias to $aliases as $TARGET_USER"
    log "ask alias installed -> $aliases (ask runs kilix ask)"
}

desktop_provider_needs_kilix95() {
    case "$KILIX_DESKTOP_PROVIDER" in
        external|xp|kilix-xp) return 0 ;;
        auto) [ ! -f "$KILIX_DIR/desktop/main.py" ] ;;
        *) return 1 ;;
    esac
}

kilix95_install_required() {
    [ "$KILIX95_AUTO_INSTALL" = 1 ] && desktop_provider_needs_kilix95
}

validate_checkout() {
    local dir="$1" repo="$2" name="$3" remote
    [ -d "$dir" ] && [ ! -L "$dir" ] \
        || die "$name checkout is not a safe directory: $dir"
    if [ -L "$dir/.git" ] \
        || { [ ! -d "$dir/.git" ] && [ ! -f "$dir/.git" ]; }; then
        die "$name path is not a safe git checkout: $dir"
    fi
    remote="$(as_target_readonly git -C "$dir" config --get remote.origin.url 2>/dev/null)" \
        || die "could not validate $name checkout origin at $dir"
    if [ "$remote" != "$repo" ] \
        && [ "${PLEBIAN_OS_TRUST_EXISTING_CHECKOUT:-0}" != 1 ]; then
        die "$name checkout at $dir has origin '$remote', expected '$repo' (set PLEBIAN_OS_TRUST_EXISTING_CHECKOUT=1 to override)"
    fi
}

require_clean_pinned_checkout() {
    local dir="$1" name="$2" dirty
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + verify pinned $name checkout has no tracked/index changes: $dir"
        return 0
    fi
    dirty="$(as_user git -C "$dir" status --porcelain --untracked-files=normal 2>/dev/null)" \
        || die "could not inspect pinned $name checkout at $dir"
    [ -z "$dirty" ] \
        || die "pinned $name checkout at $dir has local changes; refusing to overwrite or execute it"
}

checkout_pinned_ref() {
    local dir="$1" ref="$2" name="$3" resolved actual
    require_clean_pinned_checkout "$dir" "$name"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + fetch and verify pinned $name ref $ref from origin"
        return 0
    fi
    # Resolve the ref from this fetch's FETCH_HEAD, not a potentially stale or
    # attacker-created local tag. Then verify checkout HEAD is exactly that commit.
    as_user git -C "$dir" fetch --force origin "$ref" \
        || die "$name fetch of pinned ref $ref failed"
    resolved="$(as_user git -C "$dir" rev-parse --verify 'FETCH_HEAD^{commit}' 2>/dev/null)" \
        || die "pinned $name ref $ref did not resolve to a commit"
    as_user git -C "$dir" checkout --detach "$resolved" \
        || die "could not check out pinned $name ref $ref ($resolved)"
    actual="$(as_user git -C "$dir" rev-parse --verify HEAD 2>/dev/null)" \
        || die "could not verify pinned $name checkout HEAD"
    [ "$actual" = "$resolved" ] \
        || die "pinned $name checkout resolved to $resolved but HEAD is $actual"
    require_clean_pinned_checkout "$dir" "$name"
    log "$name pinned ref $ref verified at $actual"
}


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

install_kilix_needle() {
    if [ "$DRY_RUN" = 1 ]; then
        log "would install the catalog-pinned Needle application as $TARGET_USER"
        return 0
    fi
    as_user env "${install_env[@]}" KILIX_APP_AUTO_INSTALL=1 \
        "$KILIX_DIR/kilix" app install kilix-needle \
        || die "required Needle application installation failed"
}

# Claudex is catalog-pinned and does not auto-install. The image installs that
# pin explicitly. Agent logins and account checks stay out of this step.
install_kilix_claudex() {
    if [ "$DRY_RUN" = 1 ]; then
        log "would install the catalog-pinned Claudex application as $TARGET_USER"
        return 0
    fi
    as_user env "${install_env[@]}" KILIX_APP_AUTO_INSTALL=1 \
        "$KILIX_DIR/kilix" app install kilix-claudex \
        || die "required Claudex application installation failed"
}

# kilix-llm runs the optional qwen-0.8b-no-loop-02 chat model (LLM Chat and
# Kilix Avatar rows). Kilix pins its revision; the installer places the
# launcher and a shallow copy of the pinned llama.cpp source, so the rows'
# first start can build the CPU runtime offline. Nothing is compiled here: a
# machine that never uses the model does not pay about 1.5 GB and ten
# minutes for it. The model itself arrives only through the model wizard.
install_kilix_llm() {
    if [ "$DRY_RUN" = 1 ]; then
        log "would install the Kilix-pinned kilix-llm (source only; it builds on first use) as $TARGET_USER"
        return 0
    fi
    local installer="$KILIX_DIR/scripts/install-kilix-llm.sh"
    [ -f "$installer" ] && [ -x "$installer" ] && [ ! -L "$installer" ] \
        || die "required kilix-llm installer is missing or unsafe: $installer"
    as_user env "${install_env[@]}" "$installer" \
        || die "required kilix-llm installation failed"
}

# The Neuronte faces Kilix 95 reads (releases/0.2.3.env NEURONTE_REF): the pinned
# files listed in provision/neuronte-payload.json, with build/libneuronte.so built
# from their C source, in the desktop user's $GPU_TERMINAL_SOURCE_HOME/neuronte.
# The image carries them as $PLEBIAN_OS_PAYLOADDIR/neuronte-<ref>.tar.xz, so
# an installation from it needs no network; without that archive (a bootstrap
# onto plain Debian) the pinned files are fetched. Either way each file is checked
# against its pinned git blob id before anything is built. A tree the installer
# did not write, or one changed since, is refused, and NEURONTE_HOME naming the
# destination leaves it alone. Every failure here fails the provision.
NEURONTE_IMAGE_ARCHIVE_DIR=$PLEBIAN_OS_PAYLOADDIR
install_neuronte() {
    [ -n "$NEURONTE_REF" ] || return 0
    [[ "$NEURONTE_REF" =~ ^[0-9a-f]{40}$ ]] \
        || die "Neuronte requires an exact NEURONTE_REF commit"
    [ "$NEURONTE_REPO" = https://github.com/itsmygithubacct/neuronte-v2.git ] \
        || die "Neuronte requires the canonical NEURONTE_REPO"
    local file root="$PLEBIAN_OS_DIR/provision"
    if [ "$PACKAGED_PLEB" = 1 ]; then
        root="$PLEBIAN_OS_LIBEXECDIR/neuronte"
    fi
    local installer="$root/install-neuronte.py" manifest="$root/neuronte-payload.json"
    local archive="$NEURONTE_IMAGE_ARCHIVE_DIR/neuronte-$NEURONTE_REF.tar.xz"
    if [ "$DRY_RUN" = 1 ]; then
        log "would install Neuronte ${NEURONTE_REF:0:12} into $GPU_TERMINAL_SOURCE_HOME/neuronte as $TARGET_USER"
        return 0
    fi
    for file in "$installer" "$manifest"; do
        [ -f "$file" ] && [ ! -L "$file" ] \
            || die "required Neuronte installer file is missing or unsafe: $file"
    done
    if [ -e "$archive" ] || [ -L "$archive" ]; then
        [ -f "$archive" ] && [ ! -L "$archive" ] \
            || die "the image's Neuronte archive is unsafe: $archive"
        log "installing Neuronte ${NEURONTE_REF:0:12} from the image"
    else
        log "installing Neuronte ${NEURONTE_REF:0:12} from $NEURONTE_REPO"
    fi
    as_user env "${install_env[@]}" /usr/bin/python3 "$installer" install \
        --manifest "$manifest" --ref "$NEURONTE_REF" --repo "$NEURONTE_REPO" \
        --destination "$GPU_TERMINAL_SOURCE_HOME/neuronte" --archive "$archive" \
        || die "required Neuronte installation failed"
    # Kilix 95's caches are prepared once, by prepare_kilix95_caches, after
    # the last step that installs desktop sources.
}

# Kilix 95's caches for the desktop user, written ahead of the first start:
# its own, the Kilix SDK's and the SDK's pinned packages' bytecode (Kilix 95
# keeps it in a private cache, so without this the first desktop start
# compiles it, and each application its own on first open) and the two
# start-up Neuronte letter caches. `main.py --prepare-cache` is Kilix 95's
# entry point for both. It runs main.py's own storage bootstrap, so the cache
# is the one the desktop reads, and it rewrites only stale files. KILIX_HOME
# is computed the way the kilix launcher computes it for the desktop (the
# directory of the resolved launcher), so the SDK paths in the cache are the
# paths the desktop imports. It runs after install_neuronte, so the letter
# caches are those of the installed Neuronte. It is a cache: every failure is
# a warning, and a desktop that finds a file missing builds it, as it always
# has. Release images run this on first boot, where provisioning holds the
# greeter until it is done, so no session can start before it. A packaged
# install has no checkouts, so there it prepares the packages' own trees, which
# are the ones the desktop runs.
KILIX95_PREPARE_CACHE_TIMEOUT=600s
prepare_kilix95_caches() {
    local main="$KILIX95_DIR/main.py" kilix="$KILIX_DIR/kilix" launcher
    [ "$PLEB_INSTALL_KILIX95" = 1 ] || return 0
    if [ "$DRY_RUN" = 1 ]; then
        log "would prepare Kilix 95 bytecode and font caches for $TARGET_USER"
        return 0
    fi
    if packages_provide_pleb_and_kilix && [ ! -e "$main" ] && [ ! -L "$main" ]; then
        main="$PACKAGED_KILIX95_HOME/main.py" kilix="$PACKAGED_KILIX_HOME/kilix"
    fi
    if [ ! -f "$main" ] || [ -L "$main" ]; then
        warn "Kilix 95 caches not prepared: $main is missing; the desktop will build them at launch"
        return 0
    fi
    launcher="$(readlink -f -- "$kilix" 2>/dev/null)" && [ -f "$launcher" ] || {
        warn "Kilix 95 caches not prepared: no kilix launcher in ${kilix%/*}"
        return 0
    }
    log "preparing Kilix 95 bytecode and font caches for $TARGET_USER"
    as_user env "${install_env[@]}" "KILIX_HOME=${launcher%/*}" \
        /usr/bin/timeout --signal=TERM --kill-after=10s "$KILIX95_PREPARE_CACHE_TIMEOUT" \
        /usr/bin/python3 "$main" --prepare-cache \
        || warn "Kilix 95 cache preparation did not complete; the desktop will retry at launch"
    return 0
}

# The commit the installed Neuronte tree records, or nothing.
installed_neuronte_commit() {
    local record="$GPU_TERMINAL_SOURCE_HOME/neuronte/.plebian-os-neuronte.json"
    [ -f "$record" ] && [ ! -L "$record" ] || return 0
    python3 -I -c 'import json, re, sys
commit = json.load(open(sys.argv[1])).get("commit", "")
print(commit if re.fullmatch("[0-9a-f]{40}", str(commit)) else "")' "$record" 2>/dev/null || true
}

install_kilix_secrets() {
    # The source pin also records provenance on the installer disc. Only
    # checkout installations build it. The desktop task owns the runtime.
    if packages_provide_pleb_and_kilix; then
        package_is_installed kilix-secrets && package_is_installed libkilix-secrets0 \
            || die "packaged Kilix Secrets is incomplete. Repair the pleb-desktop dependencies with apt."
        log "using packaged Kilix Secrets"
        return 0
    fi
    [ -n "$KILIX_SECRETS_REF" ] || return 0
    [[ "$KILIX_SECRETS_REF" =~ ^[0-9a-f]{40}$ ]] \
        || die "Kilix Secrets requires an exact KILIX_SECRETS_REF commit"
    [ -z "$KILIX_SECRETS_BRANCH" ] \
        || die "Kilix Secrets does not accept a mutable branch"
    [ "$KILIX_SECRETS_REPO" = https://github.com/itsmygithubacct/kilix-secrets.git ] \
        || die "Kilix Secrets requires the canonical KILIX_SECRETS_REPO"
    if [ "$DRY_RUN" = 1 ]; then
        log "would build exact Kilix Secrets $KILIX_SECRETS_REF into /usr/local"
        return 0
    fi
    validate_provision_root_transaction_dir "$PROVISION_ROOT_TRANSACTION_DIR" \
        || die "Kilix Secrets installation requires an active root transaction"
    local stage actual file mode source_sha link
    stage="$(mktemp -d "$PROVISION_ROOT_TRANSACTION_DIR/kilix-secrets.XXXXXX")" \
        || die "could not stage Kilix Secrets"
    git init -q "$stage/repo" || die "could not initialize Kilix Secrets source staging"
    git -C "$stage/repo" fetch --depth=1 "$KILIX_SECRETS_REPO" "$KILIX_SECRETS_REF" \
        || die "could not fetch exact Kilix Secrets"
    actual="$(git -C "$stage/repo" rev-parse 'FETCH_HEAD^{commit}')" \
        || die "could not resolve Kilix Secrets commit"
    [ "$actual" = "$KILIX_SECRETS_REF" ] || die "Kilix Secrets commit mismatch"
    git -C "$stage/repo" archive --format=tar "$actual" >"$stage/source.tar" \
        || die "could not archive exact Kilix Secrets source"
    mkdir "$stage/source" || die "could not create Kilix Secrets build directory"
    tar -xf "$stage/source.tar" -C "$stage/source" \
        || die "could not extract Kilix Secrets source"
    make -j2 -C "$stage/source" all PREFIX=/usr/local \
        || die "could not build Kilix Secrets"
    make -C "$stage/source" install DESTDIR="$stage/package" PREFIX=/usr/local \
        || die "could not package Kilix Secrets"
    printf '%s\n' "${KILIX_SECRETS_PACKAGE_FILES[@]}" | LC_ALL=C sort >"$stage/expected"
    (cd "$stage/package/usr/local" && find . -type f -printf '%P\n' | LC_ALL=C sort) >"$stage/actual"
    cmp -s "$stage/expected" "$stage/actual" || die "unexpected Kilix Secrets package layout"
    link="$stage/package/usr/local/lib/libkilix-secrets.so"
    [ -L "$link" ] && [ "$(readlink -- "$link")" = libkilix-secrets.so.0 ] \
        || die "Kilix Secrets shared library link is not libkilix-secrets.so.0"
    [ -z "$(find "$stage/package" ! -type f ! -type d ! -type l -print -quit)" ] \
        || die "Kilix Secrets package contains an unexpected object"
    for file in "${KILIX_SECRETS_PACKAGE_FILES[@]}" \
            share/kilix-secrets/source.tar \
            share/kilix-secrets/provenance.env; do
        [ ! -L "/usr/local/$file" ] \
            && { [ ! -e "/usr/local/$file" ] || [ -f "/usr/local/$file" ]; } \
            || die "unsafe Kilix Secrets installed path: $file"
    done
    [ ! -d /usr/local/lib/libkilix-secrets.so ] \
        || die "unsafe Kilix Secrets shared library path"
    KILIX_SECRETS_INSTALL_STARTED=1
    for file in "${KILIX_SECRETS_PACKAGE_FILES[@]}"; do
        case "$file" in
            bin/*|lib/libkilix-secrets.so.0) mode=0755 ;;
            *) mode=0644 ;;
        esac
        install -D -o root -g root -m "$mode" "$stage/package/usr/local/$file" \
            "/usr/local/$file" || die "could not install Kilix Secrets file $file"
    done
    ln -sfn libkilix-secrets.so.0 /usr/local/lib/libkilix-secrets.so \
        || die "could not link Kilix Secrets shared library"
    source_sha="$(sha256sum "$stage/source.tar" | awk '{print $1}')"
    printf 'KILIX_SECRETS_REF=%s\nKILIX_SECRETS_SOURCE_SHA256=%s\n' \
        "$actual" "$source_sha" >"$stage/provenance.env"
    install -D -o root -g root -m 0644 "$stage/source.tar" \
        /usr/local/share/kilix-secrets/source.tar \
        || die "could not install Kilix Secrets source"
    install -D -o root -g root -m 0644 "$stage/provenance.env" \
        /usr/local/share/kilix-secrets/provenance.env \
        || die "could not install Kilix Secrets provenance"
    /sbin/ldconfig || die "could not refresh the linker cache for Kilix Secrets"
    systemctl daemon-reload || die "could not reload systemd after installing Kilix Secrets"
    systemctl --global enable kilix-secrets.socket \
        || die "could not enable the Kilix Secrets user socket"
    rm -rf -- "$stage" || die "could not clean Kilix Secrets staging"
}

# True when root owns a real directory and neither group nor other can write
# it. When traversable is 1, other users must also be able to execute it.
# Returns 1 when the path is missing, a symlink, not owned by root, group- or
# other-writable, or (when traversable is 1) not executable by other users.
waydroid_directory_is_root_safe() {
    local dir="$1" traversable="${2:-0}" owner mode
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    owner="$(stat -c '%u' -- "$dir" 2>/dev/null)" || return 1
    mode="$(stat -c '%a' -- "$dir" 2>/dev/null)" || return 1
    [ "$owner" = 0 ] || return 1
    (( (8#$mode & 8#022) == 0 )) || return 1
    if [ "$traversable" = 1 ]; then
        (( (8#$mode & 8#001) != 0 )) || return 1
    fi
    return 0
}

# Copy one user-owned source into a root-private file.
#
# Open the source exactly once with O_NOFOLLOW and copy from that descriptor.
# A same-user replacement of the path cannot make this follow a symlink or
# FIFO, and cannot change the bytes already read. The size bounds match the
# updater's root deploy of these three files, except the pin bound is large
# enough that a slightly long pin still fails the trailing-data check by name.
waydroid_copy_owned_source() {
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import errno
import os
import stat
import sys

source, destination, owner_text, limit_text = sys.argv[1:]
owner = int(owner_text)
limit = int(limit_text)
read_flags = os.O_RDONLY | os.O_CLOEXEC | os.O_NONBLOCK | os.O_NOFOLLOW
write_flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_CLOEXEC | os.O_NOFOLLOW
source_fd = None
destination_fd = None
try:
    try:
        source_fd = os.open(source, read_flags)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            raise SystemExit("Waydroid source is a symlink: " + source)
        if exc.errno == errno.ENOENT:
            raise SystemExit("Waydroid source is missing: " + source)
        raise SystemExit("could not open Waydroid source: " + source)
    info = os.fstat(source_fd)
    if not stat.S_ISREG(info.st_mode):
        raise SystemExit("Waydroid source is not a regular file: " + source)
    if info.st_uid != owner:
        raise SystemExit("Waydroid source is not owned by the target user: " + source)
    if info.st_mode & 0o022:
        raise SystemExit("Waydroid source is group or world writable: " + source)
    if info.st_size > limit:
        raise SystemExit("Waydroid source exceeds its copy limit: " + source)
    try:
        destination_fd = os.open(destination, write_flags, 0o600)
    except OSError:
        raise SystemExit("could not create Waydroid private copy: " + destination)
    if os.geteuid() == 0:
        os.fchown(destination_fd, 0, 0)
    os.fchmod(destination_fd, 0o600)
    total = 0
    while True:
        chunk = os.read(source_fd, min(1024 * 1024, limit + 1 - total))
        if not chunk:
            break
        total += len(chunk)
        if total > limit:
            raise SystemExit("Waydroid source grew beyond its copy limit: " + source)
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
    if source_fd is not None:
        os.close(source_fd)
    if destination_fd is not None:
        os.close(destination_fd)
PY
}

verify_installed_waydroid_helper() {
    local install_dir="$1" name dest owner mode links pinned actual
    for name in plebian-os-waydroid-setup waydroid-closure.env waydroid-closure.sha256; do
        dest="$install_dir/$name"
        [ -f "$dest" ] && [ ! -L "$dest" ] \
            || die "staged Waydroid first-use file is unsafe: $dest"
        owner="$(stat -c '%u' -- "$dest")"
        mode="$(stat -c '%a' -- "$dest")"
        links="$(stat -c '%h' -- "$dest")"
        case "$name" in
            plebian-os-waydroid-setup) [ "$mode" = 755 ] || die "staged Waydroid helper mode is $mode" ;;
            *) [ "$mode" = 644 ] || die "staged Waydroid closure mode is $mode" ;;
        esac
        [ "$owner" = 0 ] && [ "$links" = 1 ] \
            || die "staged Waydroid first-use file is not a root-owned regular file: $dest"
        mode="$(stat -c '%g' -- "$dest")"
        [ "$mode" = 0 ] || die "staged Waydroid first-use file is not root-group: $dest"
    done
    IFS= read -r pinned <"$install_dir/waydroid-closure.sha256" \
        || die "could not read the staged Waydroid closure pin"
    printf '%s\n' "$pinned" | cmp -s - "$install_dir/waydroid-closure.sha256" \
        || die "Waydroid closure pin has trailing data"
    if [ -n "$WAYDROID_CLOSURE_SHA256" ]; then
        [ "$pinned" = "$WAYDROID_CLOSURE_SHA256" ] || die "release Waydroid closure differs from the installed pin"
    fi
    actual="$(sha256sum -- "$install_dir/waydroid-closure.env")" \
        || die "could not hash the staged Waydroid closure"
    [[ "$pinned" =~ ^[0-9a-f]{64}$ ]] \
        && [ "${actual%% *}" = "$pinned" ] \
        || die "Waydroid closure checksum mismatch"
    bash -n "$install_dir/plebian-os-waydroid-setup" \
        || die "invalid Waydroid first-use helper"
}

# Verify the packaged first-use helper or stage it from the Plebian-OS checkout.
#
# The updater always publishes these three files. A fresh install used to
# publish them only when INSTALL_WAYDROID=1, and 0.2.3 leaves that flag at 0,
# so kilix-waydroid had no helper until the first update. Staging is not the
# application install and does not download Android. The closure is amd64-only,
# so other architectures stay unstaged. The flag still means "do not install
# the application": this function never calls install_waydroid_application.
#
# The checkout is owned by the target user. Copy each source once into a
# root-private stage, verify that stage, then publish with mv -fT from a
# temporary name in the destination directory. A symlink or FIFO swapped in
# after verification is not what gets published, and the open does not block.
#
# Library fixtures may set PLEBIAN_OS_WAYDROID_HELPER_DEST,
# PLEBIAN_OS_WAYDROID_FIXED_ROOT, PLEBIAN_OS_WAYDROID_STAGE_PARENT, and
# PLEBIAN_OS_WAYDROID_TEST_AFTER_STAGE. The script returns before its main
# steps when PLEBIAN_OS_PROVISION_LIB_ONLY=1, so a real provision run never
# honors those variables.
stage_waydroid_first_use_helper() {
    local machine install_dir waydroid_root setup closure pin_source actual pinned
    local parent dest name stage_parent expected_owner
    local staged_setup staged_closure staged_pin pin
    local setup_new closure_new pin_new err stage_base
    machine="$(uname -m)"
    case "$machine" in
        x86_64|amd64) ;;
        *)
            # refuse_amd64_only_inputs already exited on this combination.
            # Repeat it so a direct call cannot stage the amd64 closure.
            [ "$INSTALL_WAYDROID" != 1 ] \
                || die "PLEBIAN_OS_INSTALL_WAYDROID=1 selects the amd64-only Waydroid closure, but this machine is $machine; set PLEBIAN_OS_INSTALL_WAYDROID=0 and an empty PLEBIAN_OS_WAYDROID_CLOSURE_SHA256"
            return 0
            ;;
    esac

    install_dir=/usr/lib/plebian-os/waydroid
    waydroid_root=/
    if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
            && [ -n "${PLEBIAN_OS_WAYDROID_FIXED_ROOT:-}" ]; then
        case "$PLEBIAN_OS_WAYDROID_FIXED_ROOT" in
            *$'\n'*|*$'\r'*) die "unsafe Waydroid fixed-root test seam" ;;
        esac
        waydroid_root="$(realpath -m -- "$PLEBIAN_OS_WAYDROID_FIXED_ROOT")" \
            || die "unsafe Waydroid fixed-root test seam"
        case "$waydroid_root" in
            /|/usr|/usr/lib|/usr/lib/plebian-os|/usr/lib/plebian-os/*)
                die "Waydroid fixed-root test seam cannot replace a system path"
                ;;
            /*) ;;
            *) die "Waydroid fixed-root test seam must be absolute" ;;
        esac
        install_dir="$waydroid_root/usr/lib/plebian-os/waydroid"
    fi
    if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
            && [ -n "${PLEBIAN_OS_WAYDROID_HELPER_DEST:-}" ]; then
        case "$PLEBIAN_OS_WAYDROID_HELPER_DEST" in
            *$'\n'*|*$'\r'*) die "unsafe Waydroid helper test destination" ;;
            /*) ;;
            *) die "Waydroid helper test destination must be absolute" ;;
        esac
        # realpath would turn a symlink destination into its target. Keep the
        # raw path so the directory symlink check below still sees it.
        if [ -L "$PLEBIAN_OS_WAYDROID_HELPER_DEST" ]; then
            install_dir="$PLEBIAN_OS_WAYDROID_HELPER_DEST"
        else
            install_dir="$(realpath -m -- "$PLEBIAN_OS_WAYDROID_HELPER_DEST")" \
                || die "unsafe Waydroid helper test destination"
            case "$install_dir" in
            /usr/lib/plebian-os/waydroid|/|/usr|/usr/lib|/usr/lib/plebian-os)
                    die "Waydroid helper test destination cannot replace a fixed system path"
                    ;;
                /usr/lib/plebian-os/*)
                    die "Waydroid helper test destination is under /usr/lib/plebian-os"
                    ;;
                /*) ;;
                *) die "unsafe Waydroid helper test destination" ;;
            esac
        fi
    fi

    if [ "$install_dir" = /usr/lib/plebian-os/waydroid ]; then
        for parent in / /usr /usr/lib; do
            waydroid_directory_is_root_safe "$parent" 1 \
                || die "unsafe Waydroid first-use ancestor: $parent"
        done
        if [ -e /usr/lib/plebian-os ] || [ -L /usr/lib/plebian-os ]; then
            waydroid_directory_is_root_safe /usr/lib/plebian-os 1 \
                || die "unsafe Waydroid first-use parent: /usr/lib/plebian-os"
        fi
    elif [ "$waydroid_root" != / ] \
            && [ "$install_dir" = "$waydroid_root/usr/lib/plebian-os/waydroid" ]; then
        for parent in "$waydroid_root" "$waydroid_root/usr" "$waydroid_root/usr/lib"; do
            waydroid_directory_is_root_safe "$parent" 1 \
                || die "unsafe Waydroid first-use ancestor: $parent"
        done
        if [ -e "$waydroid_root/usr/lib/plebian-os" ] \
                || [ -L "$waydroid_root/usr/lib/plebian-os" ]; then
            waydroid_directory_is_root_safe "$waydroid_root/usr/lib/plebian-os" 1 \
                || die "unsafe Waydroid first-use parent: $waydroid_root/usr/lib/plebian-os"
        fi
    else
        parent="$(dirname -- "$install_dir")"
        waydroid_directory_is_root_safe "$parent" 1 \
            || die "unsafe Waydroid first-use parent: $parent"
    fi

    if [ -L "$install_dir" ]; then
        die "Waydroid first-use directory is a symlink: $install_dir"
    elif [ -e "$install_dir" ] && [ ! -d "$install_dir" ]; then
        die "Waydroid first-use path is not a directory: $install_dir"
    elif [ -d "$install_dir" ]; then
        waydroid_directory_is_root_safe "$install_dir" 1 \
            || die "unsafe Waydroid first-use directory: $install_dir"
    fi
    if [ -d "$install_dir" ]; then
        for name in plebian-os-waydroid-setup waydroid-closure.env waydroid-closure.sha256; do
            dest="$install_dir/$name"
            if [ -L "$dest" ]; then
                die "Waydroid first-use file is a symlink: $dest"
            fi
            if [ -e "$dest" ] && [ ! -f "$dest" ]; then
                die "Waydroid first-use path is not a regular file: $dest"
            fi
        done
    fi

    if packages_provide_pleb_and_kilix; then
        verify_installed_waydroid_helper "$install_dir"
        log "verified the packaged Waydroid first-use closure"
        return 0
    fi

    setup="$PLEBIAN_OS_DIR/provision/plebian-os-waydroid-setup"
    closure="$PLEBIAN_OS_DIR/provision/waydroid-closure.env"
    pin_source="$PLEBIAN_OS_DIR/provision/waydroid-closure.sha256"
    if [ -L "$setup" ]; then
        die "Waydroid setup file is a symlink: $setup"
    fi
    if [ ! -e "$setup" ]; then
        die "Waydroid setup file is missing: $setup"
    fi
    if [ ! -f "$setup" ]; then
        die "Waydroid setup file is not a regular file: $setup"
    fi
    if [ ! -f "$setup" ] || [ -L "$setup" ] || [ ! -x "$setup" ]; then
        die "Waydroid setup file is not executable: $setup"
    fi
    if [ -L "$closure" ]; then
        die "Waydroid closure file is a symlink: $closure"
    fi
    if [ ! -e "$closure" ]; then
        die "Waydroid closure file is missing: $closure"
    fi
    if [ ! -f "$closure" ]; then
        die "Waydroid closure file is not a regular file: $closure"
    fi
    if [ -L "$pin_source" ]; then
        die "Waydroid closure pin is a symlink: $pin_source"
    fi
    if [ ! -e "$pin_source" ]; then
        die "Waydroid closure pin is missing: $pin_source"
    fi
    if [ ! -f "$pin_source" ]; then
        die "Waydroid closure pin is not a regular file: $pin_source"
    fi

    log "staging the Plebian-OS Waydroid first-use closure"
    case "${TARGET_UID:-}" in
        ''|*[!0-9]*) die "Waydroid first-use staging requires the target user id" ;;
    esac

    stage_parent="${TMPDIR:-/tmp}"
    if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
            && [ -n "${PLEBIAN_OS_WAYDROID_STAGE_PARENT:-}" ]; then
        stage_parent="$PLEBIAN_OS_WAYDROID_STAGE_PARENT"
        waydroid_directory_is_root_safe "$stage_parent" 0 \
            || die "unsafe Waydroid private-stage parent: $stage_parent"
        [ "$(stat -c '%a' -- "$stage_parent")" = 700 ] \
            || die "Waydroid private-stage parent is not mode 0700: $stage_parent"
    fi
    WAYDROID_PUBLISH_TEMPS=""
    WAYDROID_RECORDED_PUBLISH_TEMPS=""
    WAYDROID_RECORDED_PUBLISH_DIR=""
    WAYDROID_PRIVATE_STAGE="$(mktemp -d "$stage_parent/plebian-os-waydroid.XXXXXX")" \
        || die "could not create the Waydroid private stage"
    stage_base="${WAYDROID_PRIVATE_STAGE##*/}"
    if [[ ! "$stage_base" =~ ^plebian-os-waydroid\.[A-Za-z0-9]{6}$ ]] \
            || [ "$WAYDROID_PRIVATE_STAGE" != "$stage_parent/$stage_base" ] \
            || [ -L "$WAYDROID_PRIVATE_STAGE" ] \
            || [ ! -d "$WAYDROID_PRIVATE_STAGE" ]; then
        WAYDROID_PRIVATE_STAGE=""
        die "could not create the Waydroid private stage"
    fi
    WAYDROID_RECORDED_STAGE_PARENT="$stage_parent"
    WAYDROID_RECORDED_PRIVATE_STAGE="$WAYDROID_PRIVATE_STAGE"
    chmod 0700 -- "$WAYDROID_PRIVATE_STAGE" \
        || die "could not restrict the Waydroid private stage"
    expected_owner="$(id -u)"
    [ "$(stat -c '%u:%a' -- "$WAYDROID_PRIVATE_STAGE")" = "${expected_owner}:700" ] \
        || die "unsafe Waydroid private stage"
    staged_setup="$WAYDROID_PRIVATE_STAGE/plebian-os-waydroid-setup"
    staged_closure="$WAYDROID_PRIVATE_STAGE/waydroid-closure.env"
    staged_pin="$WAYDROID_PRIVATE_STAGE/waydroid-closure.sha256"
    if ! err="$(waydroid_copy_owned_source "$setup" "$staged_setup" "$TARGET_UID" 1048576 2>&1)"; then
        die "${err:-could not copy the Waydroid setup file}"
    fi
    if ! err="$(waydroid_copy_owned_source "$closure" "$staged_closure" "$TARGET_UID" 65536 2>&1)"; then
        die "${err:-could not copy the Waydroid closure}"
    fi
    if ! err="$(waydroid_copy_owned_source "$pin_source" "$staged_pin" "$TARGET_UID" 4096 2>&1)"; then
        die "${err:-could not copy the Waydroid closure pin}"
    fi

    actual="$(sha256sum -- "$staged_closure" | awk '{print $1}')" \
        || die "could not hash the Waydroid closure"
    IFS= read -r pinned <"$staged_pin" \
        || die "could not read the Waydroid closure pin"
    pin="$staged_pin"
    printf '%s\n' "$pinned" | cmp -s - "$pin" \
        || die "Waydroid closure pin has trailing data"
    if ! [[ "$pinned" =~ ^[0-9a-f]{64}$ ]] \
            || [ "$actual" != "$pinned" ]; then
        die "pinned Plebian-OS checkout has a mismatched Waydroid closure"
    fi
    if [ -n "$WAYDROID_CLOSURE_SHA256" ]; then
        [ "$actual" = "$WAYDROID_CLOSURE_SHA256" ] \
            || die "release Waydroid closure differs from the pinned checkout"
    fi
    # The private copy is created 0600. The flag-1 dry run executes it, so the
    # owner needs the execute bit while it still lives in the 0700 stage.
    chmod 0700 -- "$staged_setup" \
        || die "could not set the staged Waydroid helper mode"
    setup="$staged_setup"
    bash -n "$setup" || die "invalid Waydroid first-use helper"

    if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ] \
            && [ -n "${PLEBIAN_OS_WAYDROID_TEST_AFTER_STAGE:-}" ]; then
        [[ "${PLEBIAN_OS_WAYDROID_TEST_AFTER_STAGE}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] \
            || die "unsafe Waydroid test hook"
        "${PLEBIAN_OS_WAYDROID_TEST_AFTER_STAGE}" \
            || die "Waydroid test hook failed"
    fi

    if [ "$DRY_RUN" = 1 ]; then
        echo "    + install root-owned first-use helper + closure -> $install_dir"
        # Preview Android only when the application feature is selected. With
        # the flag at 0 the plan is the helper copy and nothing else.
        # set +e keeps a failing preview from skipping the stage release.
        preview_rc=0
        set +e
        if [ "$INSTALL_WAYDROID" = 1 ]; then
            env PLEBIAN_OS_WAYDROID_CLOSURE_SHA256="$actual" \
                "$setup" --dry-run
        fi
        preview_rc=$?
        set -e
        waydroid_release_private_stage
        [ "$preview_rc" = 0 ] || die "Waydroid first-use helper preview failed"
        return 0
    fi

    [ "$(id -u)" = 0 ] || die "Waydroid first-use staging requires root"
    if [ ! -d "$install_dir" ]; then
        install -d -o root -g root -m 0755 -- "$install_dir" \
            || die "could not create the Waydroid first-use directory"
    fi
    waydroid_directory_is_root_safe "$install_dir" 1 \
        || die "unsafe Waydroid first-use directory: $install_dir"

    setup_new="$install_dir/.plebian-os-waydroid-setup.plebian-os-new.$$"
    closure_new="$install_dir/.waydroid-closure.env.plebian-os-new.$$"
    pin_new="$install_dir/.waydroid-closure.sha256.plebian-os-new.$$"
    WAYDROID_PUBLISH_TEMPS="$setup_new"$'\n'"$closure_new"$'\n'"$pin_new"
    WAYDROID_RECORDED_PUBLISH_TEMPS="$WAYDROID_PUBLISH_TEMPS"
    WAYDROID_RECORDED_PUBLISH_DIR="$install_dir"
    if ! err="$(waydroid_copy_owned_source "$staged_setup" "$setup_new" 0 1048576 2>&1)"; then
        die "${err:-could not publish the Waydroid setup file}"
    fi
    if ! err="$(waydroid_copy_owned_source "$staged_closure" "$closure_new" 0 65536 2>&1)"; then
        die "${err:-could not publish the Waydroid closure}"
    fi
    if ! err="$(waydroid_copy_owned_source "$staged_pin" "$pin_new" 0 4096 2>&1)"; then
        die "${err:-could not publish the Waydroid closure pin}"
    fi
    # Root owns the private copies. chmod then rename so a reader never sees a
    # partial file under the published name. Match the updater's mv -fT.
    chmod 0755 -- "$setup_new" \
        || die "could not set the Waydroid helper mode"
    chmod 0644 -- "$closure_new" \
        || die "could not set the Waydroid closure mode"
    chmod 0644 -- "$pin_new" \
        || die "could not set the Waydroid closure pin mode"
    mv -fT -- "$setup_new" "$install_dir/plebian-os-waydroid-setup" \
        || die "could not publish the Waydroid first-use helper"
    mv -fT -- "$closure_new" "$install_dir/waydroid-closure.env" \
        || die "could not publish the Waydroid closure"
    mv -fT -- "$pin_new" "$install_dir/waydroid-closure.sha256" \
        || die "could not publish the Waydroid closure pin"
    WAYDROID_PUBLISH_TEMPS=""
    WAYDROID_RECORDED_PUBLISH_TEMPS=""
    WAYDROID_RECORDED_PUBLISH_DIR=""

    cmp -s -- "$staged_setup" "$install_dir/plebian-os-waydroid-setup" \
        || die "staged Waydroid helper bytes differ from the private stage"
    cmp -s -- "$staged_closure" "$install_dir/waydroid-closure.env" \
        || die "staged Waydroid closure bytes differ from the private stage"
    cmp -s -- "$staged_pin" "$install_dir/waydroid-closure.sha256" \
        || die "staged Waydroid closure pin differs from the private stage"
    verify_installed_waydroid_helper "$install_dir"
    waydroid_release_private_stage
}
install_waydroid_application() {
    [ "$INSTALL_WAYDROID" = 1 ] || return 0
    [[ "$KILIX_WAYDROID_REF" =~ ^[0-9a-f]{40}$ ]] \
        || die "Waydroid application requires an exact KILIX_WAYDROID_REF commit"
    [ -z "$KILIX_WAYDROID_BRANCH" ] \
        || die "Waydroid application does not accept a mutable branch"
    if [ "$DRY_RUN" = 1 ]; then
        log "would install exact Waydroid app $KILIX_WAYDROID_REF into /usr/local; no Android download"
        return 0
    fi
    validate_provision_root_transaction_dir "$PROVISION_ROOT_TRANSACTION_DIR" \
        || die "Waydroid application installation requires an active root transaction"
    local stage actual file mode source_sha
    stage="$(mktemp -d "$PROVISION_ROOT_TRANSACTION_DIR/waydroid.XXXXXX")" \
        || die "could not stage Waydroid application"
    git init -q "$stage/repo" || die "could not initialize Waydroid source staging"
    git -C "$stage/repo" fetch --depth=1 "$KILIX_WAYDROID_REPO" "$KILIX_WAYDROID_REF" \
        || die "could not fetch exact Waydroid application"
    actual="$(git -C "$stage/repo" rev-parse 'FETCH_HEAD^{commit}')" \
        || die "could not resolve Waydroid application commit"
    [ "$actual" = "$KILIX_WAYDROID_REF" ] || die "Waydroid application commit mismatch"
    git -C "$stage/repo" archive --format=tar "$actual" >"$stage/source.tar" \
        || die "could not archive exact Waydroid source"
    mkdir "$stage/source" || die "could not create Waydroid build directory"
    tar -xf "$stage/source.tar" -C "$stage/source" \
        || die "could not extract Waydroid source"
    make -j2 -C "$stage/source" install DESTDIR="$stage/package" PREFIX=/usr/local \
        || die "could not package Waydroid application"
    # Refuse a package layout that the transaction inventory cannot restore.
    local -a package_files=(bin/kilix-waydroid
        lib/kilix-waydroid/kilix_waydroid/__init__.py
        lib/kilix-waydroid/kilix_waydroid/__main__.py
        lib/kilix-waydroid/kilix_waydroid/cli.py
        lib/kilix-waydroid/kilix_waydroid/first_use.py
        lib/kilix-waydroid/kilix_waydroid/runtime.py
        lib/kilix-waydroid/kilix_waydroid/sdk.py
        lib/kilix-waydroid/kilix_waydroid/system.py
    )
    printf '%s\n' "${package_files[@]}" | LC_ALL=C sort >"$stage/expected"
    (cd "$stage/package/usr/local" && find . -type f -printf '%P\n' | LC_ALL=C sort) >"$stage/actual"
    cmp -s "$stage/expected" "$stage/actual" || die "unexpected Waydroid package layout"
    [ -z "$(find "$stage/package" ! -type f ! -type d -print -quit)" ] \
        || die "Waydroid package contains a non-regular object"
    for file in "${package_files[@]}" share/kilix-waydroid/source.tar share/kilix-waydroid/provenance.env; do
        [ ! -L "/usr/local/$file" ] \
            && { [ ! -e "/usr/local/$file" ] || [ -f "/usr/local/$file" ]; } \
            || die "unsafe Waydroid installed file: $file"
    done
    for file in "${package_files[@]}"; do
        mode=0644
        [ "$file" != bin/kilix-waydroid ] || mode=0755
        install -D -o root -g root -m "$mode" "$stage/package/usr/local/$file" \
            "/usr/local/$file" || die "could not install Waydroid package file $file"
    done
    source_sha="$(sha256sum "$stage/source.tar" | awk '{print $1}')"
    printf 'KILIX_WAYDROID_REF=%s\nKILIX_WAYDROID_SOURCE_SHA256=%s\n' \
        "$actual" "$source_sha" >"$stage/provenance.env"
    install -D -o root -g root -m 0644 "$stage/source.tar" \
        /usr/local/share/kilix-waydroid/source.tar || die "could not install Waydroid source"
    install -D -o root -g root -m 0644 "$stage/provenance.env" \
        /usr/local/share/kilix-waydroid/provenance.env || die "could not install Waydroid provenance"
    rm -rf -- "$stage" || die "could not clean Waydroid staging"
}

ensure_plebian_os_checkout() {
    local clone_args=()
    # Fresh packaged installs use the on-disc helpers. An existing Kilix checkout
    # also enables source-only model and Neuronte steps that need the OS checkout.
    if packages_provide_pleb_and_kilix && { [ ! -f "$KILIX_DIR/kilix" ] || [ ! -x "$KILIX_DIR/kilix" ]; }; then
        log "packaged install does not clone plebian-os source"
        return 0
    fi
    if [ -d "$PLEBIAN_OS_DIR/.git" ]; then
        log "plebian-os source present at $PLEBIAN_OS_DIR"
        validate_checkout "$PLEBIAN_OS_DIR" "$PLEBIAN_OS_REPO" "plebian-os"
        if [ -n "$PLEBIAN_OS_REF" ]; then
            checkout_pinned_ref "$PLEBIAN_OS_DIR" "$PLEBIAN_OS_REF" "plebian-os"
        fi
        return 0
    fi
    [ ! -e "$PLEBIAN_OS_DIR" ] && [ ! -L "$PLEBIAN_OS_DIR" ] \
        || die "plebian-os source path exists but is not a git checkout: $PLEBIAN_OS_DIR"

    log "cloning plebian-os source -> $PLEBIAN_OS_DIR"
    [ -n "$PLEBIAN_OS_BRANCH" ] && clone_args=(--branch "$PLEBIAN_OS_BRANCH")
    as_user git clone "${clone_args[@]}" "$PLEBIAN_OS_REPO" "$PLEBIAN_OS_DIR" \
        || die "git clone of plebian-os failed ($PLEBIAN_OS_REPO)"
    if [ -n "$PLEBIAN_OS_REF" ]; then
        checkout_pinned_ref "$PLEBIAN_OS_DIR" "$PLEBIAN_OS_REF" "plebian-os"
    fi
}

package_is_installed() {
    local status
    status="$(dpkg-query -W -f '${db:Status-Status}' "$1" 2>/dev/null)" && [ "$status" = installed ]
}

packages_provide_pleb_and_kilix() {
    # A source-tree preview describes a checkout install. The deployed command
    # must instead describe the same installed packages that apply will use.
    if [ "$DRY_RUN" = 1 ] && [ "$SELF_DIR" != "$PLEBIAN_OS_SBINDIR" ]; then
        return 1
    fi
    package_is_installed pleb && package_is_installed kilix
}

update_pleb_checkout() {
    validate_checkout "$PLEB_DIR" "$PLEB_REPO" "pleb"
    if [ -n "$PLEB_REF" ]; then
        checkout_pinned_ref "$PLEB_DIR" "$PLEB_REF" "pleb"
        return
    fi

    if [ -n "$PLEB_BRANCH" ]; then
        as_user git -C "$PLEB_DIR" fetch --prune origin "$PLEB_BRANCH" \
            || die "pleb fetch failed"
        current="$(as_target_readonly git -C "$PLEB_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo HEAD)"
        if [ "$current" != "$PLEB_BRANCH" ]; then
            if as_target_readonly git -C "$PLEB_DIR" show-ref --verify --quiet "refs/heads/$PLEB_BRANCH"; then
                as_user git -C "$PLEB_DIR" checkout "$PLEB_BRANCH" \
                    || die "could not check out PLEB_BRANCH=$PLEB_BRANCH"
            else
                as_user git -C "$PLEB_DIR" checkout --track -b "$PLEB_BRANCH" "origin/$PLEB_BRANCH" \
                    || die "could not track PLEB_BRANCH=$PLEB_BRANCH"
            fi
        fi
        as_user git -C "$PLEB_DIR" merge --ff-only "origin/$PLEB_BRANCH" \
            || die "pleb branch $PLEB_BRANCH cannot fast-forward"
        return
    fi

    # Nothing left to position the checkout by. A detached HEAD is what every
    # pinned install has, and `git pull --ff-only` can only report that in git's
    # own words; say which pin is missing instead.
    as_target_readonly git -C "$PLEB_DIR" symbolic-ref --quiet HEAD >/dev/null \
        || die "pleb checkout at $PLEB_DIR is not on a branch and no PLEB_REF/PLEB_BRANCH is set (expected a pin in $PLEBIAN_OS_SESSION_ENV)"
    as_user git -C "$PLEB_DIR" pull --ff-only || die "pleb pull failed"
}

kilix_go_ok_script() {
    cat <<'EOF'
command -v go >/dev/null 2>&1 || exit 1
min="${PLEBIAN_OS_KILIX_GO_MIN_VERSION:-1.26}"
exact="${PLEBIAN_OS_KILIX_GO_VERSION:-}"
ver="$(go version 2>/dev/null | awk '{print $3}' | sed 's/^go//')"
[ -n "$ver" ] || exit 1
if [ -n "$exact" ]; then
    exact="${exact#go}"
    [ "$ver" = "$exact" ] || exit 1
fi
awk -v have="$ver" -v min="$min" '
function splitver(v, out) {
    gsub(/[^0-9.].*$/, "", v)
    n = split(v, parts, ".")
    out[1] = (n >= 1 && parts[1] != "") ? parts[1] + 0 : 0
    out[2] = (n >= 2 && parts[2] != "") ? parts[2] + 0 : 0
    out[3] = (n >= 3 && parts[3] != "") ? parts[3] + 0 : 0
}
BEGIN {
    splitver(have, h)
    splitver(min, m)
    for (i = 1; i <= 3; i++) {
        if (h[i] > m[i]) exit 0
        if (h[i] < m[i]) exit 1
    }
    exit 0
}'
EOF
}

pinned_go_provenance_ok() {
    local arch="$1" sha="${2,,}" root=/usr/local/go stamp version path owner mode
    local -a provenance=()
    stamp="$root/.pleb-source"
    [ -d "$root" ] && [ ! -L "$root" ] \
        && [ -f "$stamp" ] && [ ! -L "$stamp" ] \
        && [ -x "$root/bin/go" ] && [ ! -L "$root/bin/go" ] \
        || return 1
    for path in "$root" "$stamp" "$root/bin/go"; do
        owner="$(stat -c '%u' "$path" 2>/dev/null)" || return 1
        mode="$(stat -c '%a' "$path" 2>/dev/null)" || return 1
        [ "$owner" = 0 ] || return 1
        (( (8#$mode & 8#22) == 0 )) || return 1
    done
    mapfile -t provenance < "$stamp" || return 1
    [ "${#provenance[@]}" -eq 3 ] \
        && [ "${provenance[0]}" = "go${KILIX_GO_VERSION#go}" ] \
        && [ "${provenance[1]}" = "$arch" ] \
        && [ "${provenance[2],,}" = "$sha" ] \
        || return 1
    version="$($root/bin/go version 2>/dev/null)" || return 1
    [ "$version" = "go version go${KILIX_GO_VERSION#go} linux/$arch" ] || return 1
    path="$(as_user bash -lc 'command -v go' 2>/dev/null)" || return 1
    [ "$(readlink -f "$path" 2>/dev/null)" = "$root/bin/go" ] || return 1
}

ensure_go_for_kilix_build() {
    if [ -n "${KILIX_GO_DEBIAN_VERSION:-}" ]; then
        local -a debian_go_file_env=()
        local debian_go_key
        for debian_go_key in "${RELEASE_CONTROLLED_KEYS[@]}"; do
            [[ "$debian_go_key" == PLEBIAN_OS_KILIX_GO_DEB_* ]] || continue
            debian_go_file_env+=("$debian_go_key=${!debian_go_key}")
        done
        # The pinned files let the installer fetch the exact bytes from
        # snapshot.debian.org or the release mirror once backports moves on.
        env "${debian_go_file_env[@]}" \
            "$PLEB_DIR/scripts/install-debian-go.sh" "$KILIX_GO_VERSION" "$KILIX_GO_DEBIAN_VERSION" \
            || die "Debian Go toolchain install failed"
        install_env+=("PATH=/usr/lib/go-1.27/bin:/usr/local/bin:/usr/bin:/bin" "GOROOT=/usr/lib/go-1.27" "GOENV=off" "GOTOOLCHAIN=local")
        return 0
    fi
    local arch sha="" version_ok=0
    case "$(uname -m)" in
        x86_64|amd64) arch=amd64; sha="$KILIX_GO_SHA256_AMD64" ;;
        aarch64|arm64) arch=arm64; sha="$KILIX_GO_SHA256_ARM64" ;;
        *) die "unsupported architecture for Go toolchain: $(uname -m)" ;;
    esac
    if [ -n "$KILIX_GO_VERSION" ]; then
        [ -n "$sha" ] \
            || die "PLEBIAN_OS_KILIX_GO_VERSION=$KILIX_GO_VERSION requires PLEBIAN_OS_KILIX_GO_SHA256_${arch^^}"
        [[ "$sha" =~ ^[0-9a-fA-F]{64}$ ]] \
            || die "invalid PLEBIAN_OS_KILIX_GO_SHA256_${arch^^} (expected 64 hex characters)"
    elif [ -n "$KILIX_GO_SHA256_AMD64$KILIX_GO_SHA256_ARM64" ]; then
        die "a pinned Go checksum requires PLEBIAN_OS_KILIX_GO_VERSION"
    fi

    log "checking Go toolchain for kilix fork build (>= $KILIX_GO_MIN_VERSION${KILIX_GO_VERSION:+, exactly $KILIX_GO_VERSION with verified archive provenance})"
    if as_user env \
        "PLEBIAN_OS_KILIX_GO_MIN_VERSION=$KILIX_GO_MIN_VERSION" \
        "PLEBIAN_OS_KILIX_GO_VERSION=$KILIX_GO_VERSION" \
        bash -lc "$(kilix_go_ok_script)"; then
        version_ok=1
    fi
    if [ "$version_ok" = 1 ] && [ -z "$KILIX_GO_VERSION" ]; then
        log "Go is ready: $(as_user bash -lc 'go version' 2>/dev/null || true)"
        return 0
    fi
    if [ "$version_ok" = 1 ] && pinned_go_provenance_ok "$arch" "$sha"; then
        log "Go is ready with matching root-owned archive provenance: $(as_user bash -lc 'go version' 2>/dev/null || true)"
        return 0
    fi
    if [ "$version_ok" = 1 ]; then
        warn "Go reports the requested version but its root-owned .pleb-source archive stamp is absent or mismatched; reinstalling"
    fi

    [ -x "$PLEB_DIR/scripts/install-go.sh" ] \
        || die "Go >= $KILIX_GO_MIN_VERSION is required, and $PLEB_DIR/scripts/install-go.sh is missing"
    log "installing/upgrading Go via pleb helper${KILIX_GO_VERSION:+ (pinned $KILIX_GO_VERSION/$arch)}"
    as_user env \
        "GO_VERSION=$KILIX_GO_VERSION" \
        "GO_SHA256=$sha" \
        "$PLEB_DIR/scripts/install-go.sh" all "$KILIX_GO_VERSION" \
        || die "Go toolchain install failed"
    as_user env \
        "PLEBIAN_OS_KILIX_GO_MIN_VERSION=$KILIX_GO_MIN_VERSION" \
        "PLEBIAN_OS_KILIX_GO_VERSION=$KILIX_GO_VERSION" \
        bash -lc "$(kilix_go_ok_script)" \
        || die "Go toolchain does not satisfy the requested min/exact version after install"
    if [ -n "$KILIX_GO_VERSION" ]; then
        pinned_go_provenance_ok "$arch" "$sha" \
            || die "Go toolchain has missing or mismatched root-owned archive provenance after install"
    fi
    log "Go is ready: $(as_user bash -lc 'go version' 2>/dev/null || true)"
}

probe_kilix_launcher() {
    if command -v timeout >/dev/null 2>&1; then
        as_user env "${install_env[@]}" timeout 15 "$1" --version >/dev/null 2>&1
    else
        as_user env "${install_env[@]}" "$1" --version >/dev/null 2>&1
    fi
}

run_voice_tool() {
    if command -v timeout >/dev/null 2>&1; then
        as_user env "${install_env[@]}" timeout 15 "$@"
    else
        as_user env "${install_env[@]}" "$@"
    fi
}

# Every dictation asset on this machine, one absolute path per line, sorted so
# two censuses are comparable. `small-en-us` is the promoted name, every
# immutable generation the installer publishes is `vosk-model-*`, and
# `voice/lib/current` is the Vosk shared object — code, not weights, but at the
# pinned KILIX_VOICE_REF it is fetched only on the same all-or-nothing leg that
# fetches the model, so its arrival means that leg ran. `lgraph-en-us` and
# `vibevoice-asr-bitnet`, `whisper-small-en`, `whisper-medium-en` and `whistle` are the other carrier models'
# directories, and `desktop-apps/assets/<id>` is where `kilix models install`
# puts each carrier model, so weights arriving by any install route are counted.
voice_dictation_asset_paths() {
    local models_root="$KILIX_DATA_HOME/voice/models" entry
    local library_root="$KILIX_DATA_HOME/voice/lib/current"
    local assets_root="$KILIX_DATA_HOME/desktop-apps/assets"
    {
        for entry in "$models_root/lgraph-en-us" "$models_root/vibevoice-asr-bitnet" \
                "$models_root/whisper-small-en" "$models_root/whisper-medium-en" \
                "$models_root/whistle" \
                "$assets_root/vosk-model-small-en-us-0.15" \
                "$assets_root/vosk-model-en-us-0.22-lgraph" \
                "$assets_root/vibevoice-asr-bitnet" \
                "$assets_root/faster-whisper-small-en" \
                "$assets_root/faster-whisper-medium-en" "$assets_root/whistle" \
                "$assets_root/kilix-diarization-cpu"; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            printf '%s\n' "$entry"
        done
        if [ -e "$models_root/small-en-us" ] || [ -L "$models_root/small-en-us" ]; then
            printf '%s\n' "$models_root/small-en-us"
        fi
        if [ -d "$models_root" ]; then
            for entry in "$models_root"/vosk-model-*; do
                [ -e "$entry" ] || [ -L "$entry" ] || continue
                printf '%s\n' "$entry"
            done
        fi
        for entry in "${library_root%/*}"/vosk-*; do
            [ -e "$entry" ] || [ -L "$entry" ] || continue
            printf '%s\n' "$entry"
        done
        if [ -e "$library_root" ] || [ -L "$library_root" ]; then
            printf '%s\n' "$library_root"
        fi
    } | LC_ALL=C sort
}

# Take this baseline before selecting the desktop install path. The verifier
# compares it to the later census to identify weights added during this run.
record_voice_dictation_census() {
    PROVISION_VOICE_ASSETS_BEFORE=()
    if [ -n "${KILIX_DATA_HOME:-}" ]; then
        mapfile -t PROVISION_VOICE_ASSETS_BEFORE < <(voice_dictation_asset_paths)
    fi
    PROVISION_VOICE_CENSUS_TAKEN=1
}

# Fail closed: with no census this cannot tell, so it never claims an asset is
# new, and first_use_dictation_is_the_users below never claims it is the user's.
# A caller that skipped the census therefore gets exactly the strict rule.
voice_asset_predates_this_run() {
    local candidate="$1" known
    [ "$PROVISION_VOICE_CENSUS_TAKEN" = 1 ] || return 0
    for known in ${PROVISION_VOICE_ASSETS_BEFORE+"${PROVISION_VOICE_ASSETS_BEFORE[@]}"}; do
        [ "$known" = "$candidate" ] && return 0
    done
    return 1
}

# The marker is the hinge of the whole discriminator, and it used to be the one
# piece of evidence here with no integrity check at all — `-f` and `! -L` and
# nothing else, while the install stamp three screens below is checked with
# stat(1). It is now checked the same way, and the same way
# plebian-os-update.sh already checks /var/lib/plebian-os itself (its root
# snapshot: owner 0, and no group or world write bit). A genuine marker is
# written by plebian-os-firstboot.service's ExecStartPost as
# `install -Dm644 /dev/null`, running as root: a regular file, owned by the
# identity this provisioner runs as, writable by nobody else.
#
# Forging one still requires root today, because /var/lib/plebian-os is created
# root-owned under the provisioner's umask, so this crosses no privilege
# boundary and closes no live hole. It is defence in depth: what it removes is
# the asymmetry of authenticating the stamp and trusting the marker.
# (OS-V-FIX-VERIFY V3.)
machine_already_provisioned() {
    local marker="$PROVISION_COMPLETED_MARKER" metadata mode
    [ -f "$marker" ] && [ ! -L "$marker" ] || return 1
    metadata="$(stat -c '%u:%a' -- "$marker" 2>/dev/null)" || return 1
    [ "${metadata%%:*}" = "$EUID" ] || return 1
    mode="${metadata##*:}"
    (( (8#$mode & 8#22) == 0 )) || return 1
    return 0
}

# The installer verifies a model-free account before offline login. The
# connected firstboot can be much later. Bind this narrower fact to the
# recorded account, data directory and verified image payload. Never use it
# to skip firstboot or as a record of licence acceptance.
offline_voice_baseline_contents() {
    local digest
    [ "$PACKAGED_PLEB" = 1 ] && [ -n "$PACKAGED_VOICE_BUNDLE" ] || return 1
    digest="$(sha256sum < "$PACKAGED_VOICE_BUNDLE")" || return 1
    printf '%s\n' "user=$TARGET_USER" "uid=$TARGET_UID" "data=$KILIX_DATA_HOME" \
        "kilix-voice=$KILIX_VOICE_REF" "bundle=${digest%% *}"
}

offline_voice_baseline_directory_safe() {
    local dir="${PROVISION_OFFLINE_VOICE_BASELINE%/*}" metadata mode
    [ -d "$dir" ] && [ ! -L "$dir" ] || return 1
    metadata="$(stat -c '%u:%a' -- "$dir")" || return 1
    [ "${metadata%%:*}" = "$EUID" ] || return 1
    mode="${metadata##*:}"
    (( (8#$mode & 8#22) == 0 ))
}

offline_voice_baseline_matches() {
    local record="$PROVISION_OFFLINE_VOICE_BASELINE"
    [ -f "$record" ] && [ ! -L "$record" ] || return 1
    offline_voice_baseline_directory_safe || return 1
    [ "$(stat -c '%u:%a:%h' -- "$record")" = "$EUID:600:1" ] || return 1
    offline_voice_baseline_contents | cmp -s - "$record"
}

record_offline_voice_baseline() {
    local record="$PROVISION_OFFLINE_VOICE_BASELINE" temp
    [ "$OFFLINE_VOICE_ONLY" = 1 ] && [ "$INSTALL_VOICE_MODEL" = 1 ] \
        && [ "$PROVISION_VOICE_CENSUS_TAKEN" = 1 ] \
        || die "offline voice preparation requires a verified model census"
    if [ -e "$record" ] || [ -L "$record" ]; then
        offline_voice_baseline_matches || die "inconsistent offline voice record"
        return 0
    fi
    [ "${#PROVISION_VOICE_ASSETS_BEFORE[@]}" -eq 0 ] \
        || die "offline voice preparation found existing dictation assets"
    offline_voice_baseline_directory_safe || die "unsafe offline voice record directory"
    temp="$(mktemp "$record.XXXXXX")" || die "cannot stage offline voice record"
    if ! offline_voice_baseline_contents > "$temp" || ! mv -T -- "$temp" "$record"; then
        rm -f -- "$temp"
        die "cannot save offline voice record"
    fi
    offline_voice_baseline_matches || die "cannot verify offline voice record"
}

first_use_dictation_is_the_users() {
    [ "$PROVISION_VOICE_CENSUS_TAKEN" = 1 ] || return 1
    machine_already_provisioned || offline_voice_baseline_matches
}

# The firstboot functional smoke is read-aloud only, and deliberately so.
# Recognition cannot be smoke-tested here without the acoustic model, and under
# OD-BB the image has no model: the weights arrive later, through the first-use
# licence-and-acceptance flow. Importing VoskStt or touching voice/models from
# this script would reintroduce the dependency the decision removed, so the
# smoke proves the thing that *is* provisioned — espeak synthesis through the
# pinned voicelib runtime.
run_voice_read_aloud_smoke() {
    local runtime_lib code
    runtime_lib="$KILIX_DATA_HOME/voice/runtime/current/lib/kilix-voice"
    code="$(cat <<'PY'
from voicelib.tts import EspeakTts

pcm, rate = EspeakTts(voice="en-us", rate=135).synth(
    "kilix voice is working"
)
if not pcm or rate <= 0:
    raise SystemExit("espeak produced no PCM")
PY
)"
    if command -v timeout >/dev/null 2>&1; then
        as_user env "${install_env[@]}" "PYTHONPATH=$runtime_lib" \
            timeout 180 python3 -c "$code"
    else
        as_user env "${install_env[@]}" "PYTHONPATH=$runtime_lib" \
            python3 -c "$code"
    fi
}

validate_voice_model_catalog() {
    python3 -c '
import json
import os
import sys

document = json.load(sys.stdin)
expected = [
    (
        "small-en-us", "vosk", True, 41205931, "39.3 MiB",
        ("conf/model.conf", "am/final.mdl"),
    ),
    (
        "lgraph-en-us", "vosk", True, 130557655, "124.5 MiB",
        ("conf/model.conf", "am/final.mdl"),
    ),
    (
        "vibevoice-asr-bitnet", "vibevoice", True, 1705771590, "1.6 GiB",
        (
            "vibeasr-lm-i2_s-embed-q6_k.gguf",
            "vibeasr-vae-encoder-i8_s.gguf",
        ),
    ),
    (
        "whisper-small-en", "whisper", True, 486100128, "463.6 MiB",
        ("model.bin", "config.json", "tokenizer.json", "vocabulary.txt"),
    ),
    (
        "whisper-medium-en", "whisper", True, 1530459085, "1.4 GiB",
        ("model.bin", "config.json", "tokenizer.json", "vocabulary.txt"),
    ),
    (
        "whistle", "whistle", True, 16937647, "16.2 MiB",
        ("whistle.cact",),
    ),
]
if type(document) is not dict:
    raise SystemExit("unknown speech-model catalog schema")
records = document.get("models")
if (document.get("schema") != "kilix.speech.models/v1"
        or type(records) is not list or len(records) != len(expected)):
    raise SystemExit("unknown speech-model catalog schema")
selected = []
for record, contract in zip(records, expected):
    if type(record) is not dict:
        raise SystemExit("speech-model catalog record is invalid")
    model, engine, supported, size, human_size, required_files = contract
    if record.get("id") != model or record.get("engine") != engine:
        raise SystemExit("speech-model catalog entries differ from the release contract")
    if (type(record.get("runtime_supported")) is not bool
            or record["runtime_supported"] is not supported):
        raise SystemExit("speech-model runtime support differs from the release contract")
    if type(record.get("download_bytes")) is not int or record["download_bytes"] != size:
        raise SystemExit("speech-model download size differs from the release contract")
    if record.get("download_size") != human_size:
        raise SystemExit("speech-model human download size differs from the release contract")
    if type(record.get("installed")) is not bool:
        raise SystemExit("speech-model installed state is invalid")
    if type(record.get("selected")) is not bool:
        raise SystemExit("speech-model selected state is invalid")
    if record["selected"]:
        selected.append(model)
    path = record.get("path")
    if type(path) is not str or not os.path.isabs(path):
        raise SystemExit("speech-model path is invalid")
    try:
        present = os.path.isdir(path) and all(
            os.path.isfile(os.path.join(path, relative))
            and os.path.getsize(os.path.join(path, relative)) > 0
            for relative in required_files
        )
    except OSError:
        present = False
    if record["installed"] is not present:
        raise SystemExit("speech-model installed state disagrees with its files")
    summary = record.get("summary")
    if type(summary) is not str or not summary.strip():
        raise SystemExit("speech-model summary is invalid")
    if record.get("install_and_default_argv") != [
        "kilix", "stt", "--install", model, "--default", model
    ]:
        raise SystemExit("speech-model install action differs from the shared contract")
default = document.get("default_model")
if default not in {item[0] for item in expected} or selected != [default]:
    raise SystemExit("speech-model default and selected record disagree")
'
}

# What this proves changed with OD-BB. It used to prove that firstboot had
# downloaded and installed the acoustic model. It now proves the opposite for
# the weights — that provisioning installed none of them and left no model path
# behind — while still proving that the read-aloud closure is real and that the
# advertised first-use pull is fully pinned.
report_voice_verification_problems() {
    if [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] || [ "$INSTALL_VOICE_MODEL" = 1 ]; then
        die "Kilix Voice verification failed: $1"
    fi
    warn "Kilix Voice is unavailable: $1 (run 'kilix voice doctor' after login)"
}

# Check the same first-use settings before touching packages and again with
# the final voice census. Neither check fetches dictation assets.
collect_voice_pin_problems() {
    local -n pin_problems="$1"
    local path
    if [ "$INSTALL_VOICE_MODEL" = 1 ]; then
        # The advertisement has to be complete and reachable, because it is
        # what the first-use install verifies the download against.
        for path in KILIX_VOICE_REF KILIX_VOICE_LIB_VERSION KILIX_VOICE_LIB_URL \
                KILIX_VOICE_LIB_SHA256 KILIX_VOICE_MODEL_URL \
                KILIX_VOICE_MODEL_SHA256; do
            [ -n "${!path}" ] \
                || pin_problems+=("advertised first-use dictation pull is missing $path")
        done
        [[ "$KILIX_VOICE_MODEL_URL" == https://* ]] \
            || pin_problems+=("the advertised first-use model source must be an HTTPS upstream URL")
        [[ "$KILIX_VOICE_MODEL_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] \
            || pin_problems+=("the advertised first-use model digest must be a full SHA-256")
    fi
}

# Inspect the record as data. The six pins describe first-use downloads.
# Only the image package supplies a digest for the read-aloud source.
check_packaged_voice_source() {
    local -n issues="$1"
    local info="$APT_ETC_ROOT/plebian-os/build-info.env"
    local bundle="$PLEBIAN_OS_DATADIR/kilix-voice.bundle" key digest
    [[ "$KILIX_VOICE_REF" =~ ^[0-9a-fA-F]{40}$ ]] \
        || issues+=("KILIX_VOICE_REF must be a full commit")
    [[ "$KILIX_VOICE_LIB_VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
        || issues+=("KILIX_VOICE_LIB_VERSION must be an exact version")
    [[ "$KILIX_VOICE_LIB_URL" =~ ^https://[^[:space:]]+$ ]] \
        || issues+=("KILIX_VOICE_LIB_URL must use HTTPS")
    [[ "$KILIX_VOICE_LIB_SHA256" =~ ^[0-9a-fA-F]{64}$ ]] \
        || issues+=("KILIX_VOICE_LIB_SHA256 must be a full SHA-256")
    if [ -f "$info" ] && [ ! -L "$info" ] && grep -Fqx 'PLEBIAN_OS_VERSION=0.2.4' "$info"; then
        for key in KILIX_VOICE_REF KILIX_VOICE_LIB_VERSION KILIX_VOICE_LIB_URL \
                KILIX_VOICE_LIB_SHA256 KILIX_VOICE_MODEL_URL KILIX_VOICE_MODEL_SHA256; do
            [ "$(grep "^$key=" "$info")" = "$key=${!key}" ] \
                || issues+=("$key differs from the installed image")
        done
    fi
    if [ ! -e "$bundle" ] && [ ! -L "$bundle" ] \
            && { [ ! -f "$info" ] || ! grep -q '^KILIX_VOICE_BUNDLE_SHA256' "$info"; }; then
        # Package updates do not replace the original per-image files.
        warn "This image has no offline Kilix Voice source. Read-aloud setup may need a connection."
        return 0
    fi
    if [ ! -f "$info" ] || [ -L "$info" ] || [ ! -f "$bundle" ] || [ -L "$bundle" ]; then
        issues+=("missing or unsafe Kilix Voice source bundle or image record")
        return 0
    fi
    digest="$(sed -n 's/^KILIX_VOICE_BUNDLE_SHA256=//p' "$info")"
    if ! [[ "$digest" =~ ^[a-f0-9]{64}$ && "$KILIX_VOICE_REF" =~ ^[a-f0-9]{40}$ ]] \
            || [ "$(sha256sum < "$bundle" | cut -d' ' -f1)" != "$digest" ] \
            || [ "$(git bundle list-heads "$bundle" 2>/dev/null)" != "$KILIX_VOICE_REF refs/heads/main" ]; then
        issues+=("Kilix Voice source does not match the image digest and pinned commit")
        return 0
    fi
    PACKAGED_VOICE_BUNDLE="$bundle"
}

preflight_packaged_voice() {
    local -a problems=()
    PACKAGED_VOICE_BUNDLE=""
    [ "$INSTALL_VOICE_MODEL" = 1 ] || return 0
    packages_provide_pleb_and_kilix || return 0
    collect_voice_pin_problems problems
    check_packaged_voice_source problems
    [ "${#problems[@]}" -gt 0 ] || return 0
    if [ "$DRY_RUN" = 1 ]; then
        warn "Install would stop before package changes. ${problems[*]}"
    else
        report_voice_verification_problems "Stopping before package changes. ${problems[*]}"
    fi
}

install_packaged_voice() {
    [ "$PACKAGED_PLEB" = 1 ] && [ -n "$PACKAGED_VOICE_BUNDLE" ] || return 0
    local url=https://github.com/itsmygithubacct/kilix-voice.git
    local checkout="$GPU_TERMINAL_SOURCE_HOME/.kilix-voice-sources/kilix-voice-$KILIX_VOICE_REF"
    local -a transport=(GIT_CONFIG_COUNT=0) options=(--without-dictation)
    # Rewrite just the initial clone. Keep the canonical origin on disk so
    # Kilix can check an existing checkout on repair and on later first use.
    if [ ! -e "$checkout" ] && [ ! -L "$checkout" ]; then
        transport=(GIT_CONFIG_COUNT=1 "GIT_CONFIG_KEY_0=url.$PACKAGED_VOICE_BUNDLE.insteadOf"
                   "GIT_CONFIG_VALUE_0=$url")
        # Kilix can reuse a working runtime without checking its sources.
        # Restore a lost checkout even when its install stamp still matches.
        options+=(--force)
    else
        # Enforce the same source checks on the runtime reuse path as on a
        # rebuild. Never replace a local edit or redirect an existing origin.
        local origin changes
        local -a inspect=(env GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
                          GIT_CONFIG_COUNT=0 GIT_ALLOW_PROTOCOL=file
                          git --no-optional-locks -C "$checkout")
        [ ! -L "$checkout" ] && [ -d "$checkout/.git" ] && [ ! -L "$checkout/.git" ] \
            || die "missing or unsafe pinned Kilix Voice checkout $checkout"
        origin="$(as_user "${inspect[@]}" config --local --get-all remote.origin.url)" \
            && [ "$origin" = "$url" ] \
            || die "unexpected origin for the pinned Kilix Voice checkout $checkout"
        changes="$(as_user "${inspect[@]}" status --porcelain --untracked-files=normal)" \
            && [ -z "$changes" ] \
            || die "cannot verify a clean pinned Kilix Voice checkout $checkout"
    fi
    log "Installing pinned Kilix Voice read-aloud tools from the image"
    as_user env "${install_env[@]}" "KILIX_HOME=$PACKAGED_KILIX_HOME" \
        "KILIX_VOICE_REPO=$url" "KILIX_VOICE_PREFIX=$USER_HOME/.local" \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
        GIT_ALLOW_PROTOCOL=file "${transport[@]}" "$KILIX_LAUNCHER" voice install "${options[@]}" \
        || die "could not install Kilix Voice read-aloud tools from the image"
}

verify_kilix_voice_install() {
    local tool path stamp stt_report="" model_catalog="" library_root
    local models_root asset stamp_value generation carried_is_the_users=0
    local -a stamp_lines=()
    local voice_source="" voice_head="" voice_version="" version_report=""
    local -a problems=() weight_paths=() carried_paths=() new_paths=()
    stamp="$KILIX_STATE_DIRECTORY/kilix-voice-install.refs"
    library_root="$KILIX_DATA_HOME/voice/lib/current"
    models_root="$KILIX_DATA_HOME/voice/models"

    if [ "$PACKAGED_PLEB" = 0 ] || [ -n "${PACKAGED_VOICE_BUNDLE:-}" ]; then
        # The pinned Kilix Voice checkout is source code, not weights, and
        # `kilix voice install` makes it on the read-aloud leg too, so it is
        # verified whenever a ref is pinned rather than only when dictation was
        # advertised.
        if [ -n "$KILIX_VOICE_REF" ]; then
            voice_source="$GPU_TERMINAL_SOURCE_HOME/.kilix-voice-sources/kilix-voice-$KILIX_VOICE_REF"
            if [ ! -d "$voice_source/.git" ] || [ -L "$voice_source" ]; then
                problems+=("missing or unsafe pinned Kilix Voice checkout $voice_source")
            else
                voice_head="$(as_user git -C "$voice_source" rev-parse --verify HEAD 2>/dev/null)" \
                    || problems+=("could not resolve the installed Kilix Voice checkout")
                [ "${voice_head,,}" = "${KILIX_VOICE_REF,,}" ] \
                    || problems+=("installed Kilix Voice checkout does not match the requested ref")
                voice_version="$(
                    as_user git -C "$voice_source" show "${KILIX_VOICE_REF}:VERSION" 2>/dev/null
                )" || problems+=("pinned Kilix Voice commit has no VERSION")
                [[ "$voice_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
                    || problems+=("pinned Kilix Voice VERSION is not semantic")
                [ "$(as_user cat "$voice_source/VERSION" 2>/dev/null)" = "$voice_version" ] \
                    || problems+=("Kilix Voice working VERSION differs from its pinned commit")
            fi
        fi

        for tool in kilix-tts kilix-stt kilix-voiced; do
            path="$USER_HOME/.local/bin/$tool"
            if [ ! -x "$path" ]; then
                problems+=("missing executable $path")
            elif ! version_report="$(run_voice_tool "$path" --version 2>/dev/null)"; then
                problems+=("$tool --version could not execute")
            elif ! [[ "$version_report" =~ ^${tool}\ [0-9]+\.[0-9]+\.[0-9]+$ ]]; then
                problems+=("$tool --version returned an invalid version")
            elif [ -n "$voice_version" ] \
                    && [ "$version_report" != "$tool $voice_version" ]; then
                problems+=("$tool --version does not match Kilix Voice $voice_version")
            fi
        done
        if [ -x "$USER_HOME/.local/bin/kilix-tts" ]; then
            run_voice_tool "$USER_HOME/.local/bin/kilix-tts" --print >/dev/null 2>&1 \
                || problems+=("kilix-tts --print could not execute")
        fi
        if [ -x "$USER_HOME/.local/bin/kilix-stt" ]; then
            stt_report="$(run_voice_tool "$USER_HOME/.local/bin/kilix-stt" --print 2>/dev/null)" \
                || problems+=("kilix-stt --print could not execute")
            # `dictation=ready` is no longer required, and must not be: the image
            # installs no weights, so a fresh system reports dictation as available
            # to install rather than ready. The report still has to be a report.
            [ -n "$stt_report" ] \
                || problems+=("kilix-stt --print produced no dictation report")
            model_catalog="$(
                run_voice_tool "$USER_HOME/.local/bin/kilix-stt" --models --json 2>/dev/null
            )" || problems+=("kilix-stt --models --json could not execute")
            if [ -n "$model_catalog" ]; then
                printf '%s\n' "$model_catalog" \
                    | validate_voice_model_catalog >/dev/null 2>&1 \
                    || problems+=("kilix-stt model catalog does not match kilix.speech.models/v1")
            else
                problems+=("kilix-stt returned an empty speech-model catalog")
            fi
        fi
    fi

    # Classify every optional dictation asset against the census taken
    # before the package or checkout installation began.
    while IFS= read -r asset; do
        [ -n "$asset" ] || continue
        # 0.2.2.1 supplies these two assets from the checksummed default
        # bundle. Admission requires successful Content verification below;
        # optional models and promoted voice generations retain their checks.
        if [ "$PROVISION_DEFAULT_MODELS_VERIFIED" = 1 ]; then
            case "$asset" in
                "$KILIX_DATA_HOME/desktop-apps/assets/vosk-model-small-en-us-0.15"|\
                "$KILIX_DATA_HOME/desktop-apps/assets/whistle") continue ;;
            esac
        fi
        if voice_asset_predates_this_run "$asset"; then
            carried_paths+=("$asset")
        else
            new_paths+=("$asset")
        fi
    done < <(voice_dictation_asset_paths)
    # Appeared during this run: provisioning fetched it. Always a refusal, on a
    # first boot and on a re-provision alike, and the check OD-BB's "no
    # unattended model download" actually needs.
    if [ "${#new_paths[@]}" -gt 0 ]; then
        problems+=("provisioning installed speech-model dictation assets during this run: ${new_paths[*]}; provisioning must fetch no model weights")
    fi
    if [ "${#carried_paths[@]}" -gt 0 ]; then
        if first_use_dictation_is_the_users; then
            # The earlier verification and the census permit these paths.
            carried_is_the_users=1
        else
            # Without a prior verification we cannot exclude shipped assets.
            for asset in "${carried_paths[@]}"; do
                if [ "$asset" = "$library_root" ]; then
                    problems+=("provisioning installed the Vosk dictation library at $library_root; the dictation leg must not run during provisioning")
                else
                    weight_paths+=("$asset")
                fi
            done
            if [ "${#weight_paths[@]}" -gt 0 ]; then
                problems+=("provisioning left speech-model weights on the image: ${weight_paths[*]}")
            fi
        fi
    fi

    collect_voice_pin_problems problems

    if [ "$PACKAGED_PLEB" = 1 ] && [ -z "${PACKAGED_VOICE_BUNDLE:-}" ]; then
        if [ "${#problems[@]}" -gt 0 ]; then
            report_voice_verification_problems "${problems[*]}"
        else
            log "verified the packaged install's dictation asset census and first-use policy"
        fi
        return 0
    fi

    # Bound the user-owned record before reading its lines.
    if [ ! -f "$stamp" ] || [ -L "$stamp" ] \
            || ! [ "$(stat -c %s -- "$stamp" 2>/dev/null)" -le 1024 ]; then
        problems+=("missing or unsafe install stamp $stamp")
    else
        if [ "$INSTALL_VOICE_MODEL" = 1 ]; then
            [ "$(stat -c '%u:%a:%h' -- "$stamp" 2>/dev/null)" \
                = "$TARGET_UID:600:1" ] \
                || problems+=("Kilix Voice install stamp has unsafe ownership, mode, or links")
            grep -Eq '^kilix-voice=[0-9a-fA-F]{40}$' "$stamp" \
                || problems+=("Kilix Voice install stamp has no immutable source ref")
            if [ -n "${PACKAGED_VOICE_BUNDLE:-}" ]; then
                [ "$(sed -n 's/^kilix-voice=//p' "$stamp")" = "$KILIX_VOICE_REF" ] \
                    || problems+=("Kilix Voice install stamp differs from the image ref")
            fi
        fi
        # Accept exactly the three lines the installer emits. A full stamp
        # can survive --without-dictation for either Vosk model. Check the
        # recorded generation, even when the promoted model has changed.
        mapfile -t stamp_lines < "$stamp"
        if [ "${#stamp_lines[@]}" -ne 3 ] \
                || [[ "${stamp_lines[0]}" != kilix-voice=* ]] \
                || ! printf '%s\n' "${stamp_lines[@]}" | cmp -s - "$stamp"; then
            problems+=("unexpected Kilix Voice install stamp format")
        elif [ "$carried_is_the_users" = 1 ] && [ "${stamp_lines[1]}" != libvosk=skipped ]; then
            stamp_value="${stamp_lines[2]#*=}"
            case "${stamp_lines[2]}" in
                model-small-en-us=*) generation="vosk-model-small-en-us-0.15-${stamp_value,,}" ;;
                model-lgraph-en-us=*) generation="vosk-model-en-us-0.22-lgraph-${stamp_value,,}" ;;
                *) generation="" ;;
            esac
            [ -n "$generation" ] && [[ "$stamp_value" =~ ^[0-9a-fA-F]{64}$ ]] \
                && voice_asset_predates_this_run "$models_root/$generation" \
                && [ -d "$models_root/$generation" ] && [ ! -L "$models_root/$generation" ] \
                || problems+=("the install stamp records a Vosk model no carried-over generation holds; provisioning must fetch no model weights")
            generation="vosk-$KILIX_VOICE_LIB_VERSION-${KILIX_VOICE_LIB_SHA256,,}"
            [ "${stamp_lines[1]}" = "libvosk=$KILIX_VOICE_LIB_VERSION+$KILIX_VOICE_LIB_SHA256" ] \
                && voice_asset_predates_this_run "$library_root" \
                && [ "$(readlink -- "$library_root" 2>/dev/null)" = "$generation" ] \
                && voice_asset_predates_this_run "${library_root%/*}/$generation" \
                && [ -d "${library_root%/*}/$generation" ] && [ ! -L "${library_root%/*}/$generation" ] \
                || problems+=("the install stamp records a Vosk library no carried-over generation holds; the dictation leg must not run during provisioning")
        else
            [ "${stamp_lines[1]}" = libvosk=skipped ] && grep -Fqx -- 'libvosk=skipped' "$stamp" \
                || problems+=("provisioning did not record the skipped Vosk library")
            [ "${stamp_lines[2]}" = model-small-en-us=skipped ] && grep -Fqx -- 'model-small-en-us=skipped' "$stamp" \
                || problems+=("provisioning did not record the skipped Vosk model; the image must fetch no model weights")
        fi
    fi

    run_voice_read_aloud_smoke >/dev/null 2>&1 \
        || problems+=("espeak read-aloud smoke test failed")

    if [ "${#problems[@]}" -gt 0 ]; then
        report_voice_verification_problems "${problems[*]}"
        return 0
    fi
    if [ "$carried_is_the_users" = 1 ]; then
        log "voice: read-aloud is ready; left existing dictation assets alone (${carried_paths[*]})"
    elif [ "$INSTALL_VOICE_MODEL" = 1 ] && [ "$PROVISION_DEFAULT_MODELS_VERIFIED" != 1 ]; then
        log "voice: read-aloud is ready. The default Content models await provisioning."
    elif [ "$INSTALL_VOICE_MODEL" = 1 ]; then
        # Deliberately no command to run here. Optional dictation models are
        # installed through the pinned Kilix closure's first-use flow, which
        # shows the licence screen when the user asks for the model; this
        # provisioning step never installs or names one.
        log "voice: read-aloud is ready; release default assets are installed in Content and optional dictation assets retain first-use setup"
    else
        log "voice: all read-aloud tools execute; dictation assets were explicitly skipped"
    fi
}

verify_kilix_fork_build() {
    local current target generation generation_owner build_root generation_root
    local fork kitten root head source_id_path stamp_path
    local stamp_owner stamp_mode stamp_links
    local which_output engine
    current="$KILIX_BUILD_DIRECTORY/current"
    [ -L "$current" ] \
        || die "kilix fork build did not publish a current generation symlink"
    target="$(readlink -- "$current" 2>/dev/null || true)"
    [[ "$target" =~ ^generations/build\.[A-Za-z0-9]+$ ]] \
        || die "kilix fork build published an unsafe current generation target"
    generation="$KILIX_BUILD_DIRECTORY/$target"
    [ -d "$generation" ] && [ ! -L "$generation" ] \
        || die "kilix fork build current generation is missing or unsafe"
    build_root="$(cd "$KILIX_BUILD_DIRECTORY" && pwd -P 2>/dev/null || true)"
    generation_root="$(cd "$generation" && pwd -P 2>/dev/null || true)"
    [ -n "$build_root" ] && [ "$generation_root" = "$build_root/$target" ] \
        || die "kilix fork build current generation escapes the build root"
    generation_owner="$(stat -c '%u' -- "$generation" 2>/dev/null || true)"
    [ "$generation_owner" = "$TARGET_UID" ] \
        || die "kilix fork build generation is not owned by $TARGET_USER"
    fork="$KILIX_BUILD_DIRECTORY/current/src/kitty/launcher/kitty"
    kitten="$KILIX_BUILD_DIRECTORY/current/src/kitty/launcher/kitten"
    [ -f "$fork" ] && [ ! -L "$fork" ] && [ -x "$fork" ] \
        || die "kilix fork build did not produce a regular executable $fork"
    [ -f "$kitten" ] && [ ! -L "$kitten" ] && [ -x "$kitten" ] \
        || die "kilix fork build did not produce a regular executable $kitten"
    probe_kilix_launcher "$kitten" \
        || die "kilix fork kitten failed its post-build version probe"

    root="$(cd "$KILIX_DIR" && pwd -P 2>/dev/null || true)"
    [ -n "$root" ] || die "kilix fork build has no physical checkout root to verify"
    head="$(as_user git -C "$KILIX_DIR/src" rev-parse --verify HEAD 2>/dev/null || true)"
    [ -n "$head" ] || die "kilix fork build has no source commit to verify"

    source_id_path="$KILIX_BUILD_DIRECTORY/current/source-id"
    [ -f "$source_id_path" ] && [ ! -L "$source_id_path" ] \
        || die "kilix fork build has no safe source-id: $source_id_path"
    printf '%s\n' "$head" | cmp -s - "$source_id_path" \
        || die "kilix fork build source-id does not match the source checkout"

    # `kilix --build` owns this canonical, atomically-published source-ref
    # stamp.  Pleb update reads and rolls back the same file; firstboot must not
    # create a second stamp that can diverge from the promoted generation.
    stamp_path="$KILIX_STATE_DIRECTORY/fork-built-ref"
    [ -f "$stamp_path" ] && [ ! -L "$stamp_path" ] \
        || die "kilix fork build has no safe source-ref stamp: $stamp_path"
    stamp_owner="$(stat -c '%u' -- "$stamp_path" 2>/dev/null || true)"
    [ "$stamp_owner" = "$TARGET_UID" ] \
        || die "kilix fork build stamp is not owned by $TARGET_USER: $stamp_path"
    stamp_mode="$(stat -c '%a' -- "$stamp_path" 2>/dev/null || true)"
    [ "$stamp_mode" = 600 ] \
        || die "kilix fork build stamp must have mode 0600: $stamp_path"
    stamp_links="$(stat -c '%h' -- "$stamp_path" 2>/dev/null || true)"
    [ "$stamp_links" = 1 ] \
        || die "kilix fork build stamp must have exactly one hard link: $stamp_path"
    printf '%s\t%s\n' "$root" "$head" | cmp -s - "$stamp_path" \
        || die "kilix fork build stamp does not match the source checkout"

    which_output="$(as_user env "${install_env[@]}" "$KILIX_DIR/kilix" --which 2>/dev/null)" \
        || die "kilix fork engine failed its post-build version probe"
    engine="${which_output%%$'\n'*}"
    [ "$engine" = "$fork" ] \
        || die "kilix is not using the fork engine after build (got: ${engine:-<empty>})"
    log "kilix engine verified: $engine (source ${head:0:12})"
}

build_kilix_fork() {
    case "$BUILD_KILIX_FORK" in
        1|yes|true|on) ;;
        0|no|false|off)
            warn "PLEBIAN_OS_BUILD_KILIX_FORK=$BUILD_KILIX_FORK; keeping kilix fallback engine if no fork is present"
            return 0 ;;
        *) die "invalid PLEBIAN_OS_BUILD_KILIX_FORK=$BUILD_KILIX_FORK (expected 0/1)" ;;
    esac

    if [ "$DRY_RUN" = 1 ]; then
        echo "    + (as $TARGET_USER) git -C $KILIX_DIR submodule update --init --recursive"
        if [ -n "$KILIX_GO_DEBIAN_VERSION" ]; then
            echo "    + ensure Debian Go $KILIX_GO_DEBIAN_VERSION from trixie-backports${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:+, else the pinned files from snapshot.debian.org or the release mirror}"
        else
            echo "    + ensure Go >= $KILIX_GO_MIN_VERSION${KILIX_GO_VERSION:+ (exactly $KILIX_GO_VERSION, sha256-pinned with root-owned .pleb-source stamp)} using $PLEB_DIR/scripts/install-go.sh if needed"
        fi
        echo "    + (as $TARGET_USER) $KILIX_DIR/kilix --build"
        echo "    + verify fork + kitten, source-id, $KILIX_STATE_DIRECTORY/fork-built-ref, and $KILIX_DIR/kilix --which"
        return 0
    fi

    [ -d "$KILIX_DIR/.git" ] || die "kilix checkout missing at $KILIX_DIR after pleb install"
    [ -x "$KILIX_DIR/kilix" ] || die "kilix launcher missing at $KILIX_DIR/kilix"

    log "initializing kilix source submodules"
    as_user git -C "$KILIX_DIR" submodule update --init --recursive \
        || die "kilix submodule initialization failed"

    ensure_go_for_kilix_build

    log "building kilix clickable-chrome fork"
    as_user env "${install_env[@]}" "$KILIX_DIR/kilix" --build \
        || die "kilix fork build failed"
    verify_kilix_fork_build
}

# --reconcile-apt-sources: plebian-os-update calls this after its stack
# transaction commits. It changes only apt and always exits, so it never falls
# through into provisioning. Release mode and the install record are this
# machine's, never the caller's: sudo resets the environment, and the closure
# was restored from session.env before this runs.
reconcile_apt_sources_and_exit() {
    if ! release_apt_lifecycle; then
        log "not a release closure; apt sources are left as configured"
        exit 0
    fi
    [ -e "$APT_INSTALL_RECORD" ] \
        || die "refusing to leave the install snapshot before an install closure is recorded"
    finish_release_apt_install
    exit 0
}

# ── Ollama runtime: shared by first boot and the updater ─────────────────────
# Defined before the library-only return so plebian-os-update can call them by
# sourcing this file as root (see install_ollama_runtime_update there). First
# boot calls install_ollama_runtime_from_carrier at its own place below.

# Exit status of install_ollama_runtime_for_update when it changed nothing
# because the carrier could not be obtained (EX_TEMPFAIL): the update warns
# and the next one tries again.
OLLAMA_CARRIER_UNAVAILABLE=75

# Fixed tools, no curlrc, HTTPS-only redirects, one bounded attempt. The kernel
# file-size limit holds the file to the pinned size even when the response
# announces no length, as for the Qt, mpv and native runtime downloads.
ollama_download_carrier() {
    local url="$1" bytes="$2" output="$3"
    /usr/bin/prlimit --fsize="$bytes:$bytes" -- \
        /usr/bin/timeout --signal=TERM --kill-after=5s 305s \
        /usr/bin/curl --disable --fail --silent --show-error --location \
        --proto '=https' --proto-redir '=https' --max-redirs 5 \
        --connect-timeout 20 --max-time 300 --max-filesize "$bytes" \
        --output "$output" --url "$url"
}

# The updater's Ollama step, as root: provisioning's own carrier install for a
# machine that has no runtime (one installed from an ISO built before Ollama
# shipped) or whose runtime no longer verifies.
#   1. installed runtime verifies and its receipt matches the manifest: the
#      service is enabled and started, nothing is read or downloaded;
#   2. otherwise a runtime that the image package supplies is prepared, and
#      nothing is downloaded;
#   3. otherwise a retained carrier that verifies is installed;
#   4. otherwise the manifest's pinned URL is downloaded into private root
#      storage, held to the pinned size, checked for size and SHA-256, retained
#      and installed.
# A carrier that cannot be downloaded (or a manifest that names no URL) changes
# nothing and returns OLLAMA_CARRIER_UNAVAILABLE. A downloaded carrier that
# fails verification, or any failure of the install itself, dies.
install_ollama_runtime_for_update() {
    ollama_carrier_applies "$PLEBIAN_OS_VERSION" || return 0
    # A root-owned marker says this machine's administrator runs their own,
    # newer Ollama (for example the upstream installer's server, which current
    # registry manifests need). Leave the runtime, its unit drop-ins and its
    # files alone rather than fail the carrier's closure check.
    local host_managed=/etc/plebian-os/ollama-runtime-host-managed
    if [ -f "$host_managed" ] && [ ! -L "$host_managed" ] \
        && [ -O "$host_managed" ]; then
        log "the Ollama runtime is managed by this machine's administrator ($host_managed); leaving it as it is"
        return 0
    fi
    local manifest=$PLEBIAN_OS_DATADIR/ollama-release.env
    local archive=$PLEBIAN_OS_PAYLOADDIR/ollama-runtime-carrier.tar.xz
    local installer=$PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    local receipt=/var/lib/plebian-os/ollama-runtime-carrier.receipt
    local staging_root=/var/lib/plebian-os/session
    local url bytes work retained_tmp

    [ -f "$manifest" ] && [ ! -L "$manifest" ] \
        || die "the selected $PLEBIAN_OS_VERSION Ollama release manifest is missing or unsafe"
    [ -f "$installer" ] && [ -x "$installer" ] && [ ! -L "$installer" ] \
        || die "the installed Ollama runtime installer is missing or unsafe"

    if python3 "$installer" --verify >/dev/null 2>&1 \
        && ollama_carrier_receipt_matches_manifest "$receipt" "$manifest"; then
        install_ollama_runtime_from_carrier
        return 0
    fi

    if ollama_packaged_runtime_ready "$installer" "$manifest"; then
        install_ollama_runtime_from_carrier
        return 0
    fi

    if [ -f "$archive" ] && [ ! -L "$archive" ] \
        && python3 "$installer" --manifest "$manifest" --expected-version "$PLEBIAN_OS_VERSION" \
            --verify-carrier "$archive" >/dev/null 2>&1; then
        log "installing the pinned Ollama runtime from the carrier retained at $archive"
        install_ollama_runtime_from_carrier
        return 0
    fi

    if ! url="$(ollama_carrier_url_from_manifest "$manifest")"; then
        warn "the $PLEBIAN_OS_VERSION release manifest names no Ollama carrier download; the Ollama runtime was not installed"
        return "$OLLAMA_CARRIER_UNAVAILABLE"
    fi
    bytes="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES" { n++; value=substr($0, index($0, "=") + 1) } END { if (n == 1) print value }' "$manifest")"
    [[ "$bytes" =~ ^[1-9][0-9]*$ ]] \
        || die "the $PLEBIAN_OS_VERSION release manifest has no valid Ollama carrier byte pin"

    install -d -o root -g root -m 0700 "$staging_root"
    [ -d "$staging_root" ] && [ ! -L "$staging_root" ] \
        && [ "$(stat -c '%u:%a' "$staging_root")" = 0:700 ] \
        || die "Ollama carrier staging directory is not private root storage"
    work="$(mktemp -d "$staging_root/ollama-download.XXXXXX")" \
        || die "could not create private Ollama carrier download directory"
    chmod 0700 "$work"
    log "downloading the pinned Ollama runtime carrier ($bytes bytes) from $url"
    if ! ollama_download_carrier "$url" "$bytes" "$work/carrier.tar.xz"; then
        rm -rf -- "$work"
        warn "could not download the Ollama runtime carrier; nothing was changed and the next update tries again"
        return "$OLLAMA_CARRIER_UNAVAILABLE"
    fi
    if ! python3 "$installer" --manifest "$manifest" --expected-version "$PLEBIAN_OS_VERSION" \
        --verify-carrier "$work/carrier.tar.xz"; then
        rm -rf -- "$work"
        die "the downloaded Ollama carrier does not match the $PLEBIAN_OS_VERSION release pins"
    fi
    if [ -e "$PLEBIAN_OS_PAYLOADDIR" ] || [ -L "$PLEBIAN_OS_PAYLOADDIR" ]; then
        [ -d "$PLEBIAN_OS_PAYLOADDIR" ] && [ ! -L "$PLEBIAN_OS_PAYLOADDIR" ] \
            && [ "$(stat -c '%u:%a' -- "$PLEBIAN_OS_PAYLOADDIR")" = 0:755 ] \
            || { rm -rf -- "$work"; die "Ollama carrier staging directory must be root-owned mode 0755: $PLEBIAN_OS_PAYLOADDIR"; }
    fi
    install -d -o root -g root -m 0755 "$PLEBIAN_OS_PAYLOADDIR" \
        || { rm -rf -- "$work"; die "could not create Ollama carrier staging directory"; }
    retained_tmp="$(mktemp "$PLEBIAN_OS_PAYLOADDIR/.ollama-runtime-carrier.XXXXXX")" \
        || { rm -rf -- "$work"; die "could not stage the Ollama carrier for retention"; }
    if ! install -o root -g root -m 0644 "$work/carrier.tar.xz" "$retained_tmp" \
        || ! mv -fT -- "$retained_tmp" "$archive"; then
        rm -f -- "$retained_tmp"
        rm -rf -- "$work"
        die "could not retain the verified Ollama carrier at $archive"
    fi
    rm -rf -- "$work"
    install_ollama_runtime_from_carrier
}

install_ollama_runtime_from_carrier() {
    ollama_carrier_applies "$PLEBIAN_OS_VERSION" || return 0
    local archive=$PLEBIAN_OS_PAYLOADDIR/ollama-runtime-carrier.tar.xz
    local installer=$PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    # The release manifest and helper arrive from the same remastered ISO.
    # PLEBIAN_OS_DIR is cloned later in firstboot, after this runtime is needed.
    local source_installer="$SELF_DIR/plebian-os-install-kilix-ollama-runtime"
    local manifest=$PLEBIAN_OS_DATADIR/ollama-release.env
    if [ "$PLEBIAN_OS_VERSION" = 0.2.2 ] && [ ! -e "$manifest" ] && [ ! -L "$manifest" ]; then
        manifest=$PLEBIAN_OS_DATADIR/0.2.2.env
    fi
    [ -f "$manifest" ] && [ ! -L "$manifest" ] \
        && awk -F= -v version="$PLEBIAN_OS_VERSION" '
            $1 == "PLEBIAN_OS_VERSION" { n++; actual=substr($0, index($0, "=") + 1) }
            END { exit !(n == 1 && actual == version) }
        ' "$manifest" || die "Ollama release manifest version does not match PLEBIAN_OS_VERSION=$PLEBIAN_OS_VERSION"
    local staging_root=/var/lib/plebian-os/session
    local receipt=/var/lib/plebian-os/ollama-runtime-carrier.receipt
    local work="" receipt_tmp bytes digest runtime

    log "installing the pinned $PLEBIAN_OS_VERSION Ollama runtime from its offline carrier"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + verify the installed runtime and receipt against $manifest; enable the service and return when they match"
        echo "    + prepare a verified package-owned runtime when selected"
        echo "    + otherwise verify the retained archive against $manifest"
        echo "    + safely extract into a private temporary directory"
        echo "    + $installer --closure <verified temporary closure>"
        echo "    + systemctl enable --now plebian-os-ollama.service"
        echo "    + retain $archive for offline repair and write $receipt"
        return 0
    fi

    [ -f "$manifest" ] && [ ! -L "$manifest" ] \
        || die "the selected $PLEBIAN_OS_VERSION release carrier manifest is missing or unsafe"
    if [ ! -e "$installer" ] && [ ! -L "$installer" ] \
        && [ -f "$source_installer" ] && [ ! -L "$source_installer" ]; then
        install -m 0755 "$source_installer" "$installer" \
            || die "could not stage the Ollama runtime installer"
    fi
    [ -x "$installer" ] && [ ! -L "$installer" ] \
        || die "the installed Ollama runtime installer is missing or unsafe"
    [ -f "$source_installer" ] && [ ! -L "$source_installer" ] \
        && cmp -s -- "$installer" "$source_installer" \
        || die "the installed Ollama installer does not match the release ISO payload"

    if python3 "$installer" --verify >/dev/null 2>&1 \
        && ollama_carrier_receipt_matches_manifest "$receipt" "$manifest"; then
        log "the installed Ollama runtime and carrier receipt match the $PLEBIAN_OS_VERSION release pins"
        if ! systemctl daemon-reload \
            || ! systemctl enable --now plebian-os-ollama.service \
            || ! systemctl is-active --quiet plebian-os-ollama.service; then
            die "Ollama system service could not be enabled and started"
        fi
        return 0
    fi

    runtime="$(ollama_carrier_generation_from_manifest "$manifest")"
    if [ "$runtime" = ollama-0.40.16-kilix-unix-vulkan-amd64-r1 ]; then
        local prepared
        prepared="$(python3 "$installer" --prepare-packaged)" \
            && [ "$prepared" = "$runtime" ] \
            || die "could not prepare the Ollama runtime from the image package"
        log "using the verified Ollama runtime installed by the image package"
        bytes="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES" { print $2 }' "$manifest")"
        digest="$(awk -F= '$1 == "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256" { print $2 }' "$manifest")"
    else
        [ -f "$archive" ] && [ ! -L "$archive" ] \
            || die "the offline Ollama carrier is missing or unsafe: $archive"

        install -d -o root -g root -m 0700 "$staging_root"
        [ -d "$staging_root" ] && [ ! -L "$staging_root" ] \
            && [ "$(stat -c '%u:%a' "$staging_root")" = 0:700 ] \
            || die "Ollama carrier staging directory is not private root storage"
        work="$(mktemp -d "$staging_root/ollama-carrier.XXXXXX")" \
            || die "could not create private Ollama carrier staging directory"
        chmod 0700 "$work"

        if ! python3 "$installer" --manifest "$manifest" --expected-version "$PLEBIAN_OS_VERSION" \
            --extract-carrier "$archive" --destination "$work/closure"; then
            rm -rf -- "$work"
            die "Ollama carrier verification or safe extraction failed"
        fi
        if ! python3 "$installer" --closure "$work/closure"; then
            rm -rf -- "$work"
            die "offline Ollama runtime installation failed"
        fi
        bytes="$(stat -c '%s' -- "$archive")" \
            || die "could not record the verified Ollama carrier size"
        digest="$(sha256sum -- "$archive" | cut -d' ' -f1)" \
            || die "could not record the verified Ollama carrier digest"
    fi
    local service_failed=0
    systemctl daemon-reload || service_failed=1
    if [ "$service_failed" = 0 ]; then
        if [ "$runtime" = ollama-0.40.16-kilix-unix-vulkan-amd64-r1 ]; then
            { systemctl enable plebian-os-ollama.service \
                && systemctl restart plebian-os-ollama.service; } || service_failed=1
        else
            systemctl enable --now plebian-os-ollama.service || service_failed=1
        fi
    fi
    if [ "$service_failed" != 0 ] || ! systemctl is-active --quiet plebian-os-ollama.service; then
        [ -z "$work" ] || rm -rf -- "$work"
        die "Ollama system service could not be enabled and started"
    fi

    install -d -o root -g root -m 0755 /var/lib/plebian-os
    [ -d /var/lib/plebian-os ] && [ ! -L /var/lib/plebian-os ] \
        && [ "$(stat -c '%u' /var/lib/plebian-os)" = 0 ] \
        || die "Ollama carrier receipt directory is not root-controlled"
    receipt_tmp="$(mktemp /var/lib/plebian-os/.ollama-carrier-receipt.XXXXXX)" \
        || die "could not stage the Ollama carrier receipt"
    {
        printf '%s\n' 'schema=plebian.ollama-runtime-carrier-install/v1'
        printf 'carrier_bytes=%s\n' "$bytes"
        printf 'carrier_sha256=%s\n' "$digest"
        printf 'runtime=%s\n' "$runtime"
        printf '%s\n' 'service=plebian-os-ollama.service'
        printf '%s\n' 'service_active=yes' 'model_weights_carried=false'
    } > "$receipt_tmp"
    chown root:root "$receipt_tmp"
    chmod 0644 "$receipt_tmp"
    mv -fT "$receipt_tmp" "$receipt"
    [ -z "$work" ] || rm -rf -- "$work"
    log "Ollama runtime ready; receipt: $receipt"
}

# A packaged machine updates with apt and has no closure selector. A checkout
# install still puts the selector on PATH from the source tree beside this
# script, which is how a development machine moves between releases.
install_closure_selector() {
    if package_is_installed pleb && package_is_installed kilix; then
        log "packaged install does not install the closure selector"
        return 0
    fi
    local SELECTOR_SRC="" cand
    for cand in \
        "$SELF_DIR/plebian-os-select-closure.sh" \
        "$SELF_DIR/plebian-os-select-closure"; do
        [ -r "$cand" ] && SELECTOR_SRC="$cand" && break
    done
    if [ -n "$SELECTOR_SRC" ]; then
        log "installing closure selector -> $PLEBIAN_OS_BINDIR/plebian-os-select-closure"
        if [ "$DRY_RUN" = 1 ]; then
            echo "    + install -m 0755 $SELECTOR_SRC $PLEBIAN_OS_BINDIR/plebian-os-select-closure"
        else
            install -m 0755 "$SELECTOR_SRC" "$PLEBIAN_OS_BINDIR/plebian-os-select-closure"
        fi
    elif [ -x "$PLEBIAN_OS_BINDIR/plebian-os-select-closure" ]; then
        log "closure selector already present at $PLEBIAN_OS_BINDIR/plebian-os-select-closure"
    else
        warn "closure selector not found; continuing without plebian-os-select-closure"
    fi
}

# Tests source the path-agnostic transaction/version helpers without running the
# root provisioning workflow. Normal execution never sets this internal flag.
if [ "${PLEBIAN_OS_PROVISION_LIB_ONLY:-0}" = 1 ]; then
    # shellcheck disable=SC2317  # exit is the direct-execution fallback
    return 0 2>/dev/null || exit 0
fi

# ── args ─────────────────────────────────────────────────────────────────────
# The installer can finish read-aloud before an offline login. This
# single-purpose invocation must never fall through to APT or session setup.
OFFLINE_VOICE_ONLY=0
if [ "$#" = 1 ] && [ "$1" = --prepare-offline-voice ]; then
    [ -f /etc/plebian-os/offline-install ] && [ -f "$INSTALLED_USER_RECORD" ] \
        && [ ! -e /var/lib/plebian-os/provisioned ] \
        || die "offline voice setup requires a new offline installation"
    OFFLINE_VOICE_ONLY=1
    shift
fi

# The *_EXPLICIT flags are consumed indirectly by restore_persisted_policy.
# shellcheck disable=SC2034
while [ $# -gt 0 ]; do
    case "$1" in
        --user)   TARGET_USER="${2:?}"; shift 2; TARGET_USER_EXPLICIT=1 ;;
        --kiosk)  KIOSK=1; shift; KIOSK_EXPLICIT=1 ;;
        --nopasswd-sudo) NOPASSWD_SUDO=1; shift; NOPASSWD_SUDO_EXPLICIT=1 ;;
        --desktop) DESKTOP=1; shift; DESKTOP_EXPLICIT=1 ;;
        --no-desktop) DESKTOP=0; shift; DESKTOP_EXPLICIT=1 ;;
        --branch)
            PLEB_BRANCH="${2:?}"; shift 2
            PLEB_BRANCH_EXPLICIT=1; PERSISTED_KEY_EXPLICIT[PLEB_BRANCH]=1 ;;
        --ollama-carrier) shift 2 ;;
        --dry-run) DRY_RUN=1; shift ;;
        --reconcile-apt-sources) RECONCILE_APT_ONLY=1; shift ;;
        --version) echo "plebian-os-provision $PLEBIAN_OS_VERSION"; exit 0 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown option: $1 (see --help)" ;;
    esac
done

# `--branch` asks to track a branch, so it must not be overruled by a persisted
# exact pleb ref; every other key still resolves from the installed closure.
if [ "$PLEB_BRANCH_EXPLICIT" = 1 ]; then
    restore_installed_closure PLEB_REF
else
    restore_installed_closure
fi
restore_persisted_policy

case "$INSTALL_WAYDROID" in
    0|1) ;;
    *) die "invalid PLEBIAN_OS_INSTALL_WAYDROID=$INSTALL_WAYDROID (expected 0/1)" ;;
esac
case "$LIVE_SECURITY_UPDATES" in
    0|1) ;;
    *) die "invalid PLEBIAN_OS_LIVE_SECURITY_UPDATES=$LIVE_SECURITY_UPDATES (expected 0/1)" ;;
esac
if [ -n "$WAYDROID_CLOSURE_SHA256" ] \
        && ! [[ "$WAYDROID_CLOSURE_SHA256" =~ ^[0-9a-fA-F]{64}$ ]]; then
    die "invalid PLEBIAN_OS_WAYDROID_CLOSURE_SHA256"
fi
validate_release_inputs
refuse_amd64_only_inputs

[ "$(id -u)" = 0 ] || [ "$DRY_RUN" = 1 ] || die "must run as root (try: sudo $0)"

if [ "$RECONCILE_APT_ONLY" = 1 ]; then
    reconcile_apt_sources_and_exit
fi

# ── resolve the target user ──────────────────────────────────────────────────
read_recorded_user() {
    local metadata value lines
    [ -e "$INSTALLED_USER_RECORD" ] || [ -L "$INSTALLED_USER_RECORD" ] || return 1
    [ -f "$INSTALLED_USER_RECORD" ] && [ ! -L "$INSTALLED_USER_RECORD" ] \
        || die "installed-user record is not a safe regular file: $INSTALLED_USER_RECORD"
    metadata="$(stat -c '%u:%a:%h' -- "$INSTALLED_USER_RECORD" 2>/dev/null)" \
        || die "could not inspect installed-user record: $INSTALLED_USER_RECORD"
    [ "$metadata" = 0:644:1 ] \
        || die "installed-user record must be root-owned mode 0644 with one link: $INSTALLED_USER_RECORD"
    lines="$(wc -l < "$INSTALLED_USER_RECORD")" \
        || die "could not read installed-user record: $INSTALLED_USER_RECORD"
    [ "$lines" = 1 ] \
        || die "installed-user record must contain exactly one line"
    IFS= read -r value < "$INSTALLED_USER_RECORD" \
        || die "installed-user record is empty"
    [[ "$value" =~ ^[a-z][-a-z0-9_]{0,31}$ ]] \
        || die "installed-user record violates Debian adduser policy"
    printf '%s\n' "$value"
}

pick_unique_user() {
    local -a candidates=()
    local uid name
    mapfile -t candidates < <(
        getent passwd \
            | awk -F: '$3>=1000 && $3<65534 && $6 ~ /^\// && $6!="/" && $6!="/root" && $7!~/(nologin|false)$/ {print $3 ":" $1}' \
            | LC_ALL=C sort -n -u
    )
    case "${#candidates[@]}" in
        0) die "no eligible regular user found — create one, or pass --user" ;;
        1)
            IFS=: read -r uid name <<<"${candidates[0]}"
            [ "$uid" = 1000 ] \
                || die "installed-user record absent and sole eligible user is uid $uid, not fallback uid 1000"
            printf '%s\n' "$name"
            ;;
        *) die "multiple eligible regular users found; refusing to guess (pass --user)" ;;
    esac
}

if [ -z "$TARGET_USER" ]; then
    if [ -e "$INSTALLED_USER_RECORD" ] || [ -L "$INSTALLED_USER_RECORD" ]; then
        TARGET_USER="$(read_recorded_user)"
    else
        TARGET_USER="$(pick_unique_user)"
        warn "installed-user record absent; using the only eligible regular-user fallback"
    fi
fi
validate_target_user
preflight_packaged_voice
if [ "$OFFLINE_VOICE_ONLY" = 1 ]; then
    [ "$TARGET_USER" = "$(read_recorded_user)" ] && [ -n "$PACKAGED_VOICE_BUNDLE" ] \
        || die "offline voice setup needs the recorded account and verified image source"
fi
GPU_TERMINAL_SOURCE_HOME="${GPU_TERMINAL_SOURCE_HOME:-$USER_HOME/.local/gpu_terminal/sources}"
PLEB_DIR="${PLEB_DIR:-$GPU_TERMINAL_SOURCE_HOME/pleb}"
KILIX_DIR="${KILIX_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix}"
KILIX95_DIR="${KILIX95_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95}"
KILIX_CAP_DIR="${KILIX_CAP_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-cap}"
KILIX_TUI_UTILS_DIR="${KILIX_TUI_UTILS_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-tui-utils}"
KILIX_LAND_DESKTOP_DIR="${KILIX_LAND_DESKTOP_DIR:-$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-land-desktop}"
if [ "$KILIX95_DIR" = "$GPU_TERMINAL_SOURCE_HOME/kilix-95" ] \
   && [ ! -e "$KILIX95_DIR" ] && [ ! -L "$KILIX95_DIR" ]; then
    KILIX95_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95"
fi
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
PLEBIAN_OS_DIR="${PLEBIAN_OS_DIR:-$GPU_TERMINAL_SOURCE_HOME/plebian-os}"
GPU_TERMINAL_HOME="${GPU_TERMINAL_HOME:-$USER_HOME/.local/gpu_terminal}"
GPU_TERMINAL_SETTINGS_FILE="${GPU_TERMINAL_SETTINGS_FILE:-$GPU_TERMINAL_HOME/settings.conf}"
PLEB_STORAGE_HOME="${PLEB_STORAGE_HOME:-$GPU_TERMINAL_HOME/pleb}"
PLEB_CONFIG_HOME="${PLEB_CONFIG_HOME:-$PLEB_STORAGE_HOME/config}"
PLEB_STATE_HOME="${PLEB_STATE_HOME:-$PLEB_STORAGE_HOME/state}"
PLEB_CACHE_HOME="${PLEB_CACHE_HOME:-$PLEB_STORAGE_HOME/cache}"
PLEB_SESSION_HOME="${PLEB_SESSION_HOME:-$PLEB_STORAGE_HOME/session}"
PLEB_DATA_HOME="${PLEB_DATA_HOME:-$PLEB_STORAGE_HOME/data}"
KILIX_STORAGE_HOME="${KILIX_STORAGE_HOME:-$GPU_TERMINAL_HOME/kilix}"
KILIX_CONFIG_HOME="${KILIX_CONFIG_HOME:-$KILIX_STORAGE_HOME/config}"
KILIX_STATE_DIRECTORY="${KILIX_STATE_DIRECTORY:-$KILIX_STORAGE_HOME/state}"
KILIX_CACHE_HOME="${KILIX_CACHE_HOME:-$KILIX_STORAGE_HOME/cache}"
KILIX_SESSION_HOME="${KILIX_SESSION_HOME:-$KILIX_STORAGE_HOME/session}"
KILIX_BUILD_DIRECTORY="${KILIX_BUILD_DIRECTORY:-$KILIX_STORAGE_HOME/build}"
KILIX_DATA_HOME="${KILIX_DATA_HOME:-$KILIX_STORAGE_HOME/data}"
KILIX_DESKTOP_DIR="${KILIX_DESKTOP_DIR:-$PLEB_DATA_HOME/desktop}"
KILIX_PREBUILT_HOME="${KILIX_PREBUILT_HOME:-$KILIX_STORAGE_HOME/prebuilt/kitty.app}"
KILIX95_STORAGE_HOME="${KILIX95_STORAGE_HOME:-$GPU_TERMINAL_HOME/kilix-95}"
KILIX95_CONFIG_HOME="${KILIX95_CONFIG_HOME:-$KILIX95_STORAGE_HOME/config}"
KILIX95_STATE_HOME="${KILIX95_STATE_HOME:-$KILIX95_STORAGE_HOME/state}"
KILIX95_CACHE_HOME="${KILIX95_CACHE_HOME:-$KILIX95_STORAGE_HOME/cache}"
KILIX95_SESSION_HOME="${KILIX95_SESSION_HOME:-$KILIX95_STORAGE_HOME/session}"
KILIX95_DATA_HOME="${KILIX95_DATA_HOME:-$KILIX95_STORAGE_HOME/data}"
PLEBIAN_OS_STORAGE_HOME="${PLEBIAN_OS_STORAGE_HOME:-$GPU_TERMINAL_HOME/plebian-os}"
PLEBIAN_OS_SESSION_HOME="${PLEBIAN_OS_SESSION_HOME:-$PLEBIAN_OS_STORAGE_HOME/session}"
export GPU_TERMINAL_SOURCE_HOME GPU_TERMINAL_HOME GPU_TERMINAL_SETTINGS_FILE
export PLEBIAN_OS_STORAGE_HOME PLEBIAN_OS_SESSION_HOME
resolve_session_wm_defaults

# The login-session choice and the installed desktop closure are independent.
# A main-Kilix login must still make the selected external desktop available to
# an explicit `kilix desktop` invocation.  Pleb intentionally exposes
# PLEB_INSTALL_KILIX95 for this distribution-policy case; honor the provider's
# auto-install switch while keeping unrelated providers free of a K95 clone.
PLEB_INSTALL_KILIX95=0
if kilix95_install_required; then
    PLEB_INSTALL_KILIX95=1
fi

# Allocate the shared private data tree before even the provision/update lock
# is created.  This prevents the first target-user write from inheriting the
# firstboot service's permissive umask and makes reruns repair older 0755 roots.
allocate_coordinated_private_storage

log "plebian-os  : version $PLEBIAN_OS_VERSION"
log "target user : $TARGET_USER ($USER_HOME)"
log "source root : $GPU_TERMINAL_SOURCE_HOME"
log "data root   : $GPU_TERMINAL_HOME"
log "pleb repo   : $PLEB_REPO ${PLEB_BRANCH:+(branch $PLEB_BRANCH)}"
log "kilix repo  : $KILIX_REPO -> $KILIX_DIR (checkout installs)"
if [ "$DESKTOP" = 1 ]; then
    log "desktop    : provider=$KILIX_DESKTOP_PROVIDER name=$KILIX_DESKTOP_NAME"
    if [ "$KILIX_DESKTOP_PROVIDER" = cap ]; then
        log "kilix cap  : $KILIX_CAP_REPO -> $KILIX_CAP_DIR (first launch)"
    elif [ "$KILIX_DESKTOP_PROVIDER" = tui ]; then
        log "kilix tui  : $KILIX_TUI_UTILS_REPO -> $KILIX_TUI_UTILS_DIR (first launch)"
    elif [ "$KILIX_DESKTOP_PROVIDER" = land ]; then
        log "kilix land : $KILIX_LAND_DESKTOP_REPO -> $KILIX_LAND_DESKTOP_DIR (first launch)"
    fi
fi
if [ "$PLEB_INSTALL_KILIX95" = 1 ]; then
    log "kilix 95   : $KILIX95_REPO -> $KILIX95_DIR (checkout installs)"
fi
log "kiosk       : $([ "$KIOSK" = 1 ] && echo 'yes (autologin)' || echo 'no (greeter)')"
log "session     : $([ "$DESKTOP" = 1 ] && echo "kilix desktop ($KILIX_DESKTOP_PROVIDER)" || echo 'plain kilix shell')"
log "window mgr  : $PLEB_WM (KILIX_RUN_ALIASES=$KILIX_RUN_ALIASES)"

# Hold the same target-user lock used by direct `pleb update` before the first
# provisioning mutation and through final provenance/session reconciliation.
acquire_provision_lock
acquire_kilix_provision_lock

if [ "$OFFLINE_VOICE_ONLY" = 1 ]; then
    PACKAGED_PLEB=1
    KILIX_LAUNCHER="$PLEBIAN_OS_BINDIR/kilix"
    install_env=(
        "GPU_TERMINAL_SOURCE_HOME=$GPU_TERMINAL_SOURCE_HOME"
        "GPU_TERMINAL_HOME=$GPU_TERMINAL_HOME"
        "KILIX_STORAGE_HOME=$KILIX_STORAGE_HOME"
        "KILIX_STATE_DIRECTORY=$KILIX_STATE_DIRECTORY"
        "KILIX_DATA_HOME=$KILIX_DATA_HOME"
        "KILIX_VOICE_REF=$KILIX_VOICE_REF"
        "KILIX_VOICE_LIB_VERSION=$KILIX_VOICE_LIB_VERSION"
        "KILIX_VOICE_LIB_URL=$KILIX_VOICE_LIB_URL"
        "KILIX_VOICE_LIB_SHA256=$KILIX_VOICE_LIB_SHA256"
        "KILIX_VOICE_MODEL_URL=$KILIX_VOICE_MODEL_URL"
        "KILIX_VOICE_MODEL_SHA256=$KILIX_VOICE_MODEL_SHA256"
    )
    record_voice_dictation_census
    install_packaged_voice
    verify_kilix_voice_install
    record_offline_voice_baseline
    exit 0
fi

# ── 1. dependencies ──────────────────────────────────────────────────────────
# Delegated to the standalone installer (install-deps.sh, deployed alongside us
# as plebian-os-install-deps) — the single source of truth for the dep set, and
# runnable on its own to debug a bad dependency. Look for it next to this script
# under either its deployed name or its in-repo name.
DEPS_SCRIPT=""
for cand in \
    "$SELF_DIR/plebian-os-install-deps" \
    "$SELF_DIR/install-deps.sh" \
    $PLEBIAN_OS_SBINDIR/plebian-os-install-deps; do
    [ -r "$cand" ] && DEPS_SCRIPT="$cand" && break
done
[ -n "$DEPS_SCRIPT" ] || die "dependency installer not found (plebian-os-install-deps / install-deps.sh)"
configure_apt_snapshot
# One private configuration for this release install, prepared after the
# snapshot or live sources are in place. install-deps reuses the directory
# instead of building a second one, and Qt and mpv inherit it.
if [ "$PLEBIAN_OS_RELEASE_MODE" = 1 ] && [ "$DRY_RUN" != 1 ]; then
    PROVISION_RELEASE_APT_CONFIG="$(mktemp -d)" || die "could not prepare the release apt configuration"
    if ! prepare_release_apt_config "$PROVISION_RELEASE_APT_CONFIG" "$APT_PROVENANCE_PHASE" \
            "$PLEBIAN_OS_APT_SNAPSHOT" "$(_apt_codename)" "${APT_ETC_ROOT:-/etc}/apt"; then
        release_apt_reason="$(cat -- "$PROVISION_RELEASE_APT_CONFIG/failure" 2>/dev/null || true)"
        rm -rf -- "$PROVISION_RELEASE_APT_CONFIG"
        PROVISION_RELEASE_APT_CONFIG=""
        die "${release_apt_reason:-could not prepare the release apt configuration}"
    fi
fi
# install-deps is a child process, so the release apt phase has to be exported
# before it starts. APT_ETC_ROOT is set at startup; the default matches that.
export PLEBIAN_OS_RELEASE_MODE APT_PROVENANCE_PHASE PLEBIAN_OS_APT_SNAPSHOT
export PLEBIAN_OS_APT_SOURCES_ROOT="${APT_ETC_ROOT:-/etc}/apt"
if [ -n "$PROVISION_RELEASE_APT_CONFIG" ]; then
    export PLEBIAN_OS_RELEASE_APT_CONFIG="$PROVISION_RELEASE_APT_CONFIG"
fi
log "installing runtime dependencies via $DEPS_SCRIPT"
export PLEBIAN_OS_UV_VERSION="$UV_VERSION_PIN"
export PLEBIAN_OS_UV_INSTALLER_SHA256="$UV_INSTALLER_SHA256"
export PLEBIAN_OS_UV_INSTALLER_MAX_BYTES="$UV_INSTALLER_MAX_BYTES"
if [ "$DRY_RUN" = 1 ]; then
    preview_deps=(--dry-run --model-converters)
    if packages_provide_pleb_and_kilix; then
        preview_deps+=(--packaged-runtime)
    fi
    bash "$DEPS_SCRIPT" "${preview_deps[@]}"
elif packages_provide_pleb_and_kilix; then
    log "packaged Pleb and Kilix are installed. Skipping the build toolchain."
    bash "$DEPS_SCRIPT" --model-converters --packaged-runtime || die "dependency install failed (see the group summary above)"
else
    bash "$DEPS_SCRIPT" --model-converters || die "dependency install failed (see the group summary above)"
fi
normalize_accounts_service_package_directory

install_ollama_runtime_from_carrier

# Model Setup invokes this helper after the user chooses an EnCodec model.
ENCODEC_CONVERTER_INSTALLER_SRC=""
for cand in "$SELF_DIR/plebian-os-install-encodec-converter" \
    $PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter; do
    [ -r "$cand" ] && ENCODEC_CONVERTER_INSTALLER_SRC="$cand" && break
done
[ -n "$ENCODEC_CONVERTER_INSTALLER_SRC" ] || die "required EnCodec converter installer is missing"
if [ "$DRY_RUN" != 1 ] && [ "$ENCODEC_CONVERTER_INSTALLER_SRC" != "$PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter" ]; then
    install -m 0755 "$ENCODEC_CONVERTER_INSTALLER_SRC" "$PLEBIAN_OS_SBINDIR/plebian-os-install-encodec-converter"
fi
log "EnCodec model conversion is available on demand in Model Setup"

begin_provision_root_transaction
install_kilix_secrets
install_no_beep_defaults
# Runs after the dependency install above, because that is what brings the
# packages whose user units this has to look at.
disable_audio_holding_user_units
install_quiet_console_defaults
install_lid_defaults
install_desktop_wallpaper
install_version_marker
install_lightdm_greeter_branding
install_artwork_notices
install_native_runtime_helpers
apply_selected_qt_runtime "$PROVISION_ROOT_TRANSACTION_DIR" "$DRY_RUN" \
    || die "selected Qt runtime could not be installed/verified"
apply_selected_mpv_runtime "$PROVISION_ROOT_TRANSACTION_DIR" "$DRY_RUN" \
    || die "selected mpv runtime could not be installed/verified"
apply_selected_native_runtime "$PROVISION_ROOT_TRANSACTION_DIR" "$DRY_RUN" \
    || die "selected native runtime could not be prepared/applied"

# Ship only the small source-closure installer. It is never invoked during
# provisioning: the large Python converter dependencies and all model bytes
# remain an explicit, later opt-in.
OLLAMA_CONVERTER_INSTALLER_SRC=""
for cand in \
    "$SELF_DIR/plebian-os-install-ollama-converter" \
    $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter; do
    [ -r "$cand" ] && OLLAMA_CONVERTER_INSTALLER_SRC="$cand" && break
done
if [ -n "$OLLAMA_CONVERTER_INSTALLER_SRC" ]; then
    if [ "$OLLAMA_CONVERTER_INSTALLER_SRC" = \
        $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter ]; then
        log "optional Ollama converter installer already present at $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter"
    elif [ "$DRY_RUN" = 1 ]; then
        log "installing optional Ollama converter installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter"
        echo "    + install -m 0755 $OLLAMA_CONVERTER_INSTALLER_SRC $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter"
    else
        log "installing optional Ollama converter installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter"
        install -m 0755 "$OLLAMA_CONVERTER_INSTALLER_SRC" \
            $PLEBIAN_OS_SBINDIR/plebian-os-install-ollama-converter
    fi
else
    warn "optional Ollama converter installer not found; continuing without it"
fi

# Software only; downloaded solely on explicit invocation.
DIARIZATION_CONVERTER_INSTALLER_SRC=""
for cand in \
    "$SELF_DIR/plebian-os-install-diarization-converter" \
    $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter; do
    [ -r "$cand" ] && DIARIZATION_CONVERTER_INSTALLER_SRC="$cand" && break
done
if [ -n "$DIARIZATION_CONVERTER_INSTALLER_SRC" ]; then
    if [ "$DIARIZATION_CONVERTER_INSTALLER_SRC" = \
        $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter ]; then
        log "optional diarization converter installer already present at $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter"
    elif [ "$DRY_RUN" = 1 ]; then
        log "installing optional diarization converter installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter"
        echo "    + install -m 0755 $DIARIZATION_CONVERTER_INSTALLER_SRC $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter"
    else
        log "installing optional diarization converter installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter"
        install -m 0755 "$DIARIZATION_CONVERTER_INSTALLER_SRC" \
            $PLEBIAN_OS_SBINDIR/plebian-os-install-diarization-converter
    fi
else
    warn "optional diarization converter installer not found; continuing without it"
fi

install_model_setup_software

# Likewise, ship the exact source-build helper without invoking it. The native
# runtime and every model remain a deliberate, later opt-in.
VULKAN_TTS_INSTALLER_SRC=""
for cand in \
    "$SELF_DIR/plebian-os-install-kilix-vulkan-tts" \
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts; do
    [ -r "$cand" ] && VULKAN_TTS_INSTALLER_SRC="$cand" && break
done
if [ -n "$VULKAN_TTS_INSTALLER_SRC" ]; then
    if [ "$VULKAN_TTS_INSTALLER_SRC" = \
        $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts ]; then
        log "optional Kilix Vulkan TTS installer already present at $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts"
    elif [ "$DRY_RUN" = 1 ]; then
        log "installing optional Kilix Vulkan TTS installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts"
        echo "    + install -m 0755 $VULKAN_TTS_INSTALLER_SRC $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts"
    else
        log "installing optional Kilix Vulkan TTS installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts"
        install -m 0755 "$VULKAN_TTS_INSTALLER_SRC" \
            $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-vulkan-tts
    fi
else
    warn "optional Kilix Vulkan TTS installer not found; continuing without it"
fi

# Keep the carrier verifier available for later administration. In 0.2.2 the
# offline runtime was already verified, installed and enabled above.
OLLAMA_RUNTIME_INSTALLER_SRC=""
for cand in \
    "$SELF_DIR/plebian-os-install-kilix-ollama-runtime" \
    $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime; do
    [ -r "$cand" ] && OLLAMA_RUNTIME_INSTALLER_SRC="$cand" && break
done
if [ -n "$OLLAMA_RUNTIME_INSTALLER_SRC" ]; then
    if [ "$OLLAMA_RUNTIME_INSTALLER_SRC" = \
        $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime ]; then
        log "Ollama runtime installer already present at $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime"
    elif [ "$DRY_RUN" = 1 ]; then
        log "installing Ollama runtime installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime"
        echo "    + install -m 0755 $OLLAMA_RUNTIME_INSTALLER_SRC $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime"
    else
        log "installing Ollama runtime installer -> $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime"
        install -m 0755 "$OLLAMA_RUNTIME_INSTALLER_SRC" \
            $PLEBIAN_OS_SBINDIR/plebian-os-install-kilix-ollama-runtime
    fi
else
    if [[ "$PLEBIAN_OS_VERSION" =~ ^0\.2\.2(\.[1-9][0-9]*)?$ ]]; then
        die "required 0.2.2 Ollama runtime installer is missing"
    fi
    warn "Ollama runtime installer not found; continuing without it"
fi

# The ISO late_command already installs this helper beside the provisioner.
# install(1) refuses to copy a path onto itself, and that refusal aborts first
# boot after the selected Qt and native runtimes are in place. A checkout run
# still copies the helper into place.
if [ -f "$SELF_DIR/plebian-os-source-carrier" ]; then
    if [ "$SELF_DIR/plebian-os-source-carrier" = $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier ]; then
        log "source carrier helper already present at $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier"
    elif [ "$DRY_RUN" = 1 ]; then
        echo "    + install -m 0755 $SELF_DIR/plebian-os-source-carrier $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier"
    else
        install -m 0755 "$SELF_DIR/plebian-os-source-carrier" $PLEBIAN_OS_SBINDIR/plebian-os-source-carrier
    fi
fi

# Zell is not a default carrier. The Kilix package installs scripts/zell as
# the zell command, and that command offers the pinned install on first use.
# A supported upgrade still installs the 0.1.1 runtime from the release
# source. PLEBIAN_OS_ZELL_CARRIER=1 is the explicit offline carrier: a payload
# left in place does not install /usr/local/bin/zell over the package command.
# This step never writes /usr/libexec/kilix-zell. That path belongs to the
# optional kilix-zell package.
if [ "${PLEBIAN_OS_ZELL_CARRIER:-}" != 1 ]; then
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + Zell is a first-use command from the Kilix package; no default carrier"
    else
        log "Zell is not installed by default; the Kilix package provides the zell command"
    fi
else
# RC9 and later: keep the user-facing command independent of the legacy raster
# executable. A missing desktop payload produces an actionable error.
if [ "$DRY_RUN" = 1 ]; then
    echo "    + install Zell Neuronte launcher -> /usr/local/bin/zell"
else
    cat > /usr/local/bin/zell <<'ZELL_NEURONTE_LAUNCHER'
#!/bin/sh
# Stable command name for Zell Neuronte (Plebian-OS RC9 and later).
set -eu
runtime_root=${GPU_TERMINAL_HOME:-"$HOME/.local/gpu_terminal"}
source_root=${GPU_TERMINAL_SOURCE_HOME:-"$HOME/gpu_terminal"}
for app in "${ZELL_NEURONTE_HOME:-}" \
    "$runtime_root/kilix/data/desktop-apps/kilix-zell" \
    "$source_root/kilix-apps/kilix-zell" \
    /usr/local/share/kilix-zell
do
    [ -n "$app" ] || continue
    if [ -x "$app/zell-neuronte" ]; then
        if [ -z "${ZELL_NEURONTE_WEIGHTS:-}" ]; then
            for weights in "$app/weights/neuronte-split-v9.nrt" "$app/weights/neuronte-split-v4.nrt"; do
                [ -f "$weights" ] || continue
                export ZELL_NEURONTE_WEIGHTS="$weights"
                break
            done
        fi
        exec "$app/zell-neuronte" "$@"
    fi
done
printf '%s\n' 'Zell Neuronte is not installed. Build kilix-apps/kilix-zell and run make install, or set ZELL_NEURONTE_HOME to its installed directory.' >&2
exit 127
ZELL_NEURONTE_LAUNCHER
    chmod 0755 /usr/local/bin/zell
fi

# The RC9 carrier is pinned and fully verified before replacing the runtime.
# A checkout keeps the pin and the archive beside this script (the archive
# may live in bundles/). An installed system keeps the pin with the other
# small files and the archive with the other payload bytes.
ZELL_PIN_DIR="$SELF_DIR"
[ -f "$ZELL_PIN_DIR/zell-runtime.json" ] || ZELL_PIN_DIR="$PLEBIAN_OS_DATADIR"
ZELL_ARCHIVE="$SELF_DIR/bundles/zell-0.1.1-x86_64.tar.xz"
[ -f "$ZELL_ARCHIVE" ] || ZELL_ARCHIVE="$SELF_DIR/zell-0.1.1-x86_64.tar.xz"
if [ ! -f "$ZELL_ARCHIVE" ]; then
    ZELL_ARCHIVE="$PLEBIAN_OS_PAYLOADDIR/bundles/zell-0.1.1-x86_64.tar.xz"
    [ -f "$ZELL_ARCHIVE" ] || ZELL_ARCHIVE="$PLEBIAN_OS_PAYLOADDIR/zell-0.1.1-x86_64.tar.xz"
fi
if [ -f "$ZELL_PIN_DIR/zell-runtime.json" ]; then
    ZELL_INSTALLER="$SELF_DIR/install-zell-runtime.py"
    [ -f "$ZELL_INSTALLER" ] || ZELL_INSTALLER=$PLEBIAN_OS_SBINDIR/install-zell-runtime.py
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + verify and install pinned Zell 0.1.1 runtime from $ZELL_ARCHIVE"
    else
        python3 "$ZELL_INSTALLER" --archive "$ZELL_ARCHIVE" --pin "$ZELL_PIN_DIR/zell-runtime.json" \
            --bin-dir /usr/local/bin --unit-dir /usr/local/lib/systemd/user \
            || die "Zell runtime installation failed"
    fi
else
    die "RC9 Zell runtime pin is missing"
fi
fi

# The ISO path stages plebian-os-update via preseed late_command. The bootstrap
# path runs this provisioner directly from the checkout, so install the same
# helper here when the source file is available.
UPDATE_SRC=""

for cand in \
    "$SELF_DIR/plebian-os-update.sh" \
    "$SELF_DIR/plebian-os-update"; do
    [ -r "$cand" ] && UPDATE_SRC="$cand" && break
done
if [ -n "$UPDATE_SRC" ]; then
    log "installing update helper -> $PLEBIAN_OS_BINDIR/plebian-os-update"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + install -m 0755 $UPDATE_SRC $PLEBIAN_OS_BINDIR/plebian-os-update"
    else
        install -m 0755 "$UPDATE_SRC" $PLEBIAN_OS_BINDIR/plebian-os-update
    fi
elif [ -x $PLEBIAN_OS_BINDIR/plebian-os-update ]; then
    log "update helper already present at $PLEBIAN_OS_BINDIR/plebian-os-update"
else
    warn "update helper not found; continuing without plebian-os-update"
fi

# Checkout installs the selector from the source tree. Both packages installed
# means apt owns the stack, so this call leaves the selector absent.
install_closure_selector

# Optional NVIDIA driver helper. Installed onto PATH so it is discoverable, and
# never run: the image ships nouveau, which drives a display on any supported
# card. Only a machine that needs CUDA, NVENC/NVDEC or full clocks has a reason
# to run this, and that is the owner's call, not the provisioner's.
NVIDIA_SRC=""
for cand in \
    "$SELF_DIR/plebian-os-nvidia-driver" \
    "$SELF_DIR/plebian-os-nvidia-driver.sh"; do
    [ -r "$cand" ] && NVIDIA_SRC="$cand" && break
done
if [ -n "$NVIDIA_SRC" ]; then
    log "installing optional NVIDIA driver helper -> $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + install -m 0755 $NVIDIA_SRC $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver"
    else
        install -m 0755 "$NVIDIA_SRC" $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver
    fi
elif [ -x $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver ]; then
    log "NVIDIA driver helper already present at $PLEBIAN_OS_BINDIR/plebian-os-nvidia-driver"
else
    warn "NVIDIA driver helper not found; continuing without plebian-os-nvidia-driver"
fi

# Password-change helper + scoped sudoers (the default-password desktop nag).
install_passwd_nag

# Interactive-shell convenience: a `tb` alias in the owner's ~/.bash_aliases,
# resolved through the per-user command directory Pleb publishes tmux-cli's
# tb.py into. Skipped with a note when `tb` already resolves to anything.
install_tb_shell_alias

# Interactive-shell convenience: an `ask` alias for `kilix ask` in the owner's
# ~/.bash_aliases, from 0.2.3 rc5 onward. Skipped with a note when `ask`
# already resolves to anything.
install_ask_shell_alias

# ── 2. allocate all coordinated source checkouts under the shared root ───────
case "$GPU_TERMINAL_SOURCE_HOME" in
    /*) ;;
    *) die "GPU_TERMINAL_SOURCE_HOME must be absolute: $GPU_TERMINAL_SOURCE_HOME" ;;
esac
if [ "$DRY_RUN" = 1 ]; then
    echo "    + (as $TARGET_USER) mkdir -p $GPU_TERMINAL_SOURCE_HOME"
else
    as_user mkdir -p -- "$GPU_TERMINAL_SOURCE_HOME" \
        || die "could not create source root as $TARGET_USER: $GPU_TERMINAL_SOURCE_HOME"
    [ -d "$GPU_TERMINAL_SOURCE_HOME" ] && [ ! -L "$GPU_TERMINAL_SOURCE_HOME" ] \
        || die "source root is not a safe directory: $GPU_TERMINAL_SOURCE_HOME"
    [ "$(stat -c '%u' "$GPU_TERMINAL_SOURCE_HOME" 2>/dev/null)" = "$TARGET_UID" ] \
        || die "source root is not owned by $TARGET_USER: $GPU_TERMINAL_SOURCE_HOME"
fi
ensure_plebian_os_checkout
install_ssh_server_helper

# Use the packaged first-use helper or stage it from the Plebian-OS checkout.
# This runs on a fresh amd64 install even when INSTALL_WAYDROID=0.
# The application stays opt-in; Android setup still requires first-use consent.
# The call sits inside the root transaction opened above, so a later first-boot
# failure removes a helper this run created and restores one that was already
# there.
stage_waydroid_first_use_helper

# ── 3. select the Pleb installation and configure the desktop ────────────────
install_env=(
    "GPU_TERMINAL_SOURCE_HOME=$GPU_TERMINAL_SOURCE_HOME"
    "GPU_TERMINAL_HOME=$GPU_TERMINAL_HOME"
    "GPU_TERMINAL_SETTINGS_FILE=$GPU_TERMINAL_SETTINGS_FILE"
    "PLEBIAN_OS_MANAGED_INSTALL=1"
    "PLEBIAN_OS_RELEASE_MODE=$PLEBIAN_OS_RELEASE_MODE"
    # Same pin as the updater: pleb install must not be redirected onto system apt.
    "PLEBIAN_OS_MACHINE_MARKER=/etc/plebian-os/build-info.env"
    "PLEBIAN_OS_DIR=$PLEBIAN_OS_DIR"
    "PLEBIAN_OS_STORAGE_HOME=$PLEBIAN_OS_STORAGE_HOME"
    "PLEBIAN_OS_SESSION_HOME=$PLEBIAN_OS_SESSION_HOME"
    "PLEB_DIR=$PLEB_DIR"
    "PLEB_STORAGE_HOME=$PLEB_STORAGE_HOME"
    "PLEB_CONFIG_HOME=$PLEB_CONFIG_HOME"
    "PLEB_STATE_HOME=$PLEB_STATE_HOME"
    "PLEB_CACHE_HOME=$PLEB_CACHE_HOME"
    "PLEB_SESSION_HOME=$PLEB_SESSION_HOME"
    "PLEB_DATA_HOME=$PLEB_DATA_HOME"
    "KILIX_STORAGE_HOME=$KILIX_STORAGE_HOME"
    "KILIX_CONFIG_HOME=$KILIX_CONFIG_HOME"
    "KILIX_STATE_DIRECTORY=$KILIX_STATE_DIRECTORY"
    "KILIX_CACHE_HOME=$KILIX_CACHE_HOME"
    "KILIX_SESSION_HOME=$KILIX_SESSION_HOME"
    "KILIX_BUILD_DIRECTORY=$KILIX_BUILD_DIRECTORY"
    "KILIX_DATA_HOME=$KILIX_DATA_HOME"
    "KILIX_DESKTOP_DIR=$KILIX_DESKTOP_DIR"
    "KILIX_PREBUILT_HOME=$KILIX_PREBUILT_HOME"
    "KILIX95_STORAGE_HOME=$KILIX95_STORAGE_HOME"
    "KILIX95_CONFIG_HOME=$KILIX95_CONFIG_HOME"
    "KILIX95_STATE_HOME=$KILIX95_STATE_HOME"
    "KILIX95_CACHE_HOME=$KILIX95_CACHE_HOME"
    "KILIX95_SESSION_HOME=$KILIX95_SESSION_HOME"
    "KILIX95_DATA_HOME=$KILIX95_DATA_HOME"
    "KILIX_DIR=$KILIX_DIR"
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
    # Never $INSTALL_VOICE_MODEL: that flag advertises a first-use pull, and
    # `pleb` reads this one as "download and install the dictation closure now".
    "PLEB_INSTALL_VOICE_MODEL=$PROVISION_VOICE_WEIGHTS"
    "PLEBIAN_OS_BUILD_KILIX_FORK=$BUILD_KILIX_FORK"
    "PLEBIAN_OS_KILIX_GO_MIN_VERSION=$KILIX_GO_MIN_VERSION"
    "PLEBIAN_OS_KILIX_GO_VERSION=$KILIX_GO_VERSION"
    "PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION=$KILIX_GO_DEBIAN_VERSION"
    "PLEBIAN_OS_KILIX_GO_SHA256_AMD64=$KILIX_GO_SHA256_AMD64"
    "PLEBIAN_OS_KILIX_GO_SHA256_ARM64=$KILIX_GO_SHA256_ARM64"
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
    "PLEB_INSTALL_KILIX95=$PLEB_INSTALL_KILIX95"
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
    "PLEB_DESKTOP=$DESKTOP"
    "PLEB_WM=$PLEB_WM"
    "KILIX_RUN_ALIASES=$KILIX_RUN_ALIASES"
    "KILIX95_AUTO_INSTALL=$KILIX95_AUTO_INSTALL"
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
[ -n "${PROVISION_LOCK_FD:-}" ] \
    && install_env+=("PLEB_UPDATE_LOCK_FD=$PROVISION_LOCK_FD")
[ -n "${KILIX_PROVISION_LOCK_FD:-}" ] \
    && install_env+=(
        "KILIX_TRANSACTION_LOCK_FD=$KILIX_PROVISION_LOCK_FD"
        "KILIX_TRANSACTION_LOCK_PATH=$KILIX_PROVISION_LOCK_PATH"
    )
PLEB_LAUNCHER="$PLEB_DIR/bin/pleb"
KILIX_LAUNCHER="$KILIX_DIR/kilix"
# Take the baseline on both paths before any checkout installer can run.
record_voice_dictation_census
if packages_provide_pleb_and_kilix; then
    PACKAGED_PLEB=1
    log "packaged pleb and kilix are installed. Skipping the pleb clone and pleb install."
    PLEB_LAUNCHER="$PLEBIAN_OS_BINDIR/pleb"
    KILIX_LAUNCHER="$PLEBIAN_OS_BINDIR/kilix"
    for launcher in "$PLEB_LAUNCHER" "$KILIX_LAUNCHER"; do
        [ -f "$launcher" ] && [ -x "$launcher" ] || die "installed command is missing or not executable: $launcher"
    done
else
    if [ -d "$PLEB_DIR/.git" ]; then
        log "pleb present at $PLEB_DIR — updating"
        update_pleb_checkout
    else
        log "cloning pleb -> $PLEB_DIR"
        clone_args=()
        [ -n "$PLEB_BRANCH" ] && clone_args=(--branch "$PLEB_BRANCH")
        as_user git clone "${clone_args[@]}" "$PLEB_REPO" "$PLEB_DIR" \
            || die "git clone of pleb failed ($PLEB_REPO)"
        if [ -n "$PLEB_REF" ]; then
            checkout_pinned_ref "$PLEB_DIR" "$PLEB_REF" "pleb"
        fi
    fi

    # pleb does its system writes through sudo; grant the user passwordless sudo for
    # the duration of provisioning, then revoke it (leaves the system as it found it).
    # Remove the temporary grant on normal exit AND on signals: a SIGTERM window
    # (e.g. the firstboot TimeoutStartSec) must never leave passwordless sudo behind.
    # SIGKILL can't be trapped, so the firstboot unit's ExecStartPre also clears any
    # stale file before each attempt.
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + echo '$TARGET_USER ALL=(ALL) NOPASSWD:ALL' > $SUDOERS  (temporary)"
    else
        printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$TARGET_USER" > "$SUDOERS"
        chmod 0440 "$SUDOERS"
        visudo -cf "$SUDOERS" >/dev/null 2>&1 \
            || { rm -f "$SUDOERS"; die "temporary sudoers validation failed"; }
    fi

    log "running 'pleb install' (clones kilix + optional desktop provider, adds the Pleb session)"
    as_user env "${install_env[@]}" "$PLEB_DIR/bin/pleb" install \
        || die "pleb install failed (see above)"
fi

KILIX_CHECKOUT_STEPS=1
if [ "$PACKAGED_PLEB" = 1 ] && { [ ! -f "$KILIX_DIR/kilix" ] || [ ! -x "$KILIX_DIR/kilix" ]; }; then
    KILIX_CHECKOUT_STEPS=0
fi
if [ "$PACKAGED_PLEB" = 1 ] && package_is_installed kilix-needle; then
    log "using the packaged Needle runtime for Kilix Ask"
elif [ "$KILIX_CHECKOUT_STEPS" = 1 ]; then
    install_kilix_needle
else
    warn "Kilix Ask needs Needle. Install the kilix-needle package to enable Ask."
fi

if [ "$KILIX_CHECKOUT_STEPS" = 0 ]; then
    log "packaged install has no kilix checkout. Skipping kilix-llm, which installs on first use, and Claudex, which kilix install kilix-claudex adds."
    # The kilix package carries the same model installer as a checkout, and the
    # disc carries the models, so a packaged install takes them offline too.
    MODEL_KILIX="$PACKAGED_KILIX_HOME"
    MODEL_INSTALLERS="$PLEBIAN_OS_LIBEXECDIR/image-models"
    for model_file in "$MODEL_KILIX/config/default_models.py" \
        "$MODEL_INSTALLERS/install-default-models.py" "$MODEL_INSTALLERS/install-image-models.py"; do
        [ -f "$model_file" ] && [ ! -L "$model_file" ] \
            || die "installed model installer is missing: $model_file"
    done
else
    MODEL_KILIX="$KILIX_DIR"
    MODEL_INSTALLERS="$PLEBIAN_OS_DIR/provision"
    install_kilix_claudex
    install_kilix_llm
    # The Kilix Ask command model (LFM2) is not on the installation media and a
    # fresh install does not stage or install it: Kilix Ask uses its grammar and
    # offers the download on first use and in the model wizard.
fi
as_user env "${install_env[@]}" /usr/bin/python3 \
    "$MODEL_INSTALLERS/install-default-models.py" --kilix "$MODEL_KILIX" --offline \
    || die "required offline default model installation failed"
if [ "$DRY_RUN" != 1 ]; then
    if [ "$PACKAGED_PLEB" = 1 ]; then
        [ -f "$PLEBIAN_OS_LIBEXECDIR/image-models/install-image-models.py" ] \
            && [ ! -L "$PLEBIAN_OS_LIBEXECDIR/image-models/install-image-models.py" ] \
            || die "installed image-model installer is missing: $PLEBIAN_OS_LIBEXECDIR/image-models/install-image-models.py"
        /usr/bin/python3 "$PLEBIAN_OS_LIBEXECDIR/image-models/install-image-models.py" \
            --install-paradee-runtime --offline \
            || die "required offline Paradee runtime staging failed"
    else
        /usr/bin/python3 "$PLEBIAN_OS_DIR/provision/install-image-models.py" \
            --install-paradee-runtime --offline \
            || die "required offline Paradee runtime staging failed"
    fi
fi
as_user env "${install_env[@]}" /usr/bin/python3 \
    "$MODEL_INSTALLERS/install-image-models.py" --kilix "$MODEL_KILIX" --offline \
    || die "required offline image model installation failed"
as_user env "${install_env[@]}" /usr/bin/python3 "$MODEL_KILIX/config/default_models.py" verify \
    || die "default model verification failed"
PROVISION_DEFAULT_MODELS_VERIFIED=1
install_neuronte
# `pleb install` is the last step that installs packages, and it installs some
# this repository does not name: its own runtime set, and whatever the pinned
# Kilix's scripts/install-build-deps.sh pulls in. Either can re-enable a user
# unit the earlier pass disabled, so the hold-off is re-run here — after
# everything that can add one. This late call is the one that decides the
# image; the earlier one only keeps a partial provision honest.
disable_audio_holding_user_units
if [ "$DRY_RUN" != 1 ] && [ "$PACKAGED_PLEB" = 0 ]; then
    if [ ! -f "$GPU_TERMINAL_SETTINGS_FILE" ] \
            || [ -L "$GPU_TERMINAL_SETTINGS_FILE" ] \
            || [ "$(stat -c '%u:%a' -- "$GPU_TERMINAL_SETTINGS_FILE" 2>/dev/null)" \
                 != "$TARGET_UID:600" ]; then
        die "shared Kilix settings were not safely initialized: $GPU_TERMINAL_SETTINGS_FILE"
    fi
    # Session logging ships on. `kilix-settings --ensure` seeds it through the
    # shared SDK, so this asserts the delivered default rather than setting it
    # here — a second source of truth for the same value would drift.
    settings_logging="$(
        as_user env "GPU_TERMINAL_SETTINGS_FILE=$GPU_TERMINAL_SETTINGS_FILE" \
            python3 -c "
import sys
sys.path.insert(0, '$KILIX_DIR/config')
from kilix_sdk import settings
print('on' if settings.transcript_enabled() else 'off')
" 2>/dev/null
    )" || settings_logging=""
    [ "$settings_logging" = on ] \
        || die "session logging was not enabled by default in $GPU_TERMINAL_SETTINGS_FILE"
    log "session logs: on by default (kilix settings --set transcript=off to disable)"
    if [ ! -x "$USER_HOME/.local/bin/kilix-temps" ] \
            || [ ! -x "$USER_HOME/.local/bin/kilix-memory" ] \
            || [ ! -L /usr/local/bin/kilix-temps ] \
            || [ "$(readlink /usr/local/bin/kilix-temps 2>/dev/null)" \
                 != "$USER_HOME/.local/bin/kilix-temps" ]; then
        die "Pleb did not install the unified Temps/Memory utilities and publish Temps"
    fi
    if [ ! -x "$USER_HOME/.local/bin/tmux-tui" ] \
            || [ ! -x "$USER_HOME/.local/bin/tb" ] \
            || [ ! -L /usr/local/bin/tmux-tui ] \
            || [ "$(readlink /usr/local/bin/tmux-tui 2>/dev/null)" \
                 != "$USER_HOME/.local/bin/tmux-tui" ] \
            || [ ! -L /usr/local/bin/tb ] \
            || [ "$(readlink /usr/local/bin/tb 2>/dev/null)" \
                 != "$USER_HOME/.local/bin/tb" ]; then
        die "Pleb did not install Tmux Manager and publish tmux-cli's tb alias"
    fi
    _pty_broker="$KILIX_BUILD_DIRECTORY/libraries/kitty-pty-broker/kitty-pty-broker"
    if [ ! -x "$_pty_broker" ] || [ -L "$_pty_broker" ] \
            || ! as_user "$_pty_broker" version >/dev/null 2>&1; then
        die "Pleb did not build Kilix's pinned persistent PTY manager"
    fi
fi
if [ "$DRY_RUN" != 1 ]; then
    install_packaged_voice
    verify_kilix_voice_install
fi
if [ "$PACKAGED_PLEB" = 1 ]; then
    log "using the packaged kilix-engine. Skipping the checkout fork build."
else
    build_kilix_fork
fi
seed_selected_desktop_wallpaper_state
record_default_desktop
prepare_kilix95_caches
record_ssh_server_offer

# ── 4. make Pleb the session ────────────────────────────────────────────────
# With no other desktop task installed, Pleb is the only /usr/share/xsessions
# entry, so LightDM already defaults to it. Pin it explicitly anyway, and enable
# autologin for a hard kiosk if asked.
LIGHTDM_CONF=/etc/lightdm/lightdm.conf.d/50-plebian-os.conf
log "pinning Pleb as the default LightDM session"
if [ "$DRY_RUN" = 1 ]; then
    echo "    + write $LIGHTDM_CONF ([Seat:*] user-session=pleb)"
else
    mkdir -p "$(dirname "$LIGHTDM_CONF")"
    cat > "$LIGHTDM_CONF" <<EOF
# Managed by plebian-os-provision. Plebian-OS default session: Pleb.
[Seat:*]
user-session=pleb
EOF
fi

# pleb-session exports XDG_CURRENT_DESKTOP=Pleb, and xdg-desktop-portal picks
# its backends from <desktop>-portals.conf. With no such file every interface
# fell to a "last-resort fallback" the portal logs as such, and the Settings
# interface timed out on the way. Name the backend explicitly: gtk, for every
# interface it implements, and Pleb for its user-selected X11 captures.
# WirePlumber's video-only profile keeps PulseAudio in charge of audio.
PORTALS_CONF=/etc/xdg-desktop-portal/pleb-portals.conf
if [ "$PACKAGED_PLEB" = 1 ]; then
    log "plebian-desktop-base already owns $PORTALS_CONF"
else
    log "declaring the portal backends for the Pleb desktop"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + write $PORTALS_CONF ([preferred] default=gtk, captures=pleb)"
    else
        mkdir -p "$(dirname "$PORTALS_CONF")"
        cat > "$PORTALS_CONF" <<EOF
# Managed by plebian-os-provision. Portal backends for XDG_CURRENT_DESKTOP=Pleb.
# gtk implements FileChooser, AppChooser, Print, Notification, Inhibit, Access,
# Account, Email, DynamicLauncher, Lockdown and Settings. Pleb provides capture.
[preferred]
default=gtk
org.freedesktop.impl.portal.ScreenCast=pleb
org.freedesktop.impl.portal.Screenshot=pleb
EOF
    fi
fi

# System defaults leave explicit per-user associations in charge.
log "setting Evince as the default PDF viewer for applications"
if [ "$DRY_RUN" = 1 ]; then
    echo "    + write /etc/xdg/mimeapps.list (PDF: Evince)"
else
    install -d -m 0755 /etc/xdg
    python3 - <<'PYMIME'
import configparser
import os
from pathlib import Path
import tempfile

path = Path('/etc/xdg/mimeapps.list')
config = configparser.ConfigParser(interpolation=None)
config.optionxform = str
if path.exists():
    with path.open() as source:
        config.read_file(source)
if not config.has_section('Default Applications'):
    config.add_section('Default Applications')
config.set('Default Applications', 'application/pdf', 'org.gnome.Evince.desktop;')
fd, temporary = tempfile.mkstemp(prefix='.mimeapps-', dir=path.parent)
try:
    with os.fdopen(fd, 'w') as target:
        os.fchmod(target.fileno(), 0o644)
        config.write(target, space_around_delimiters=False)
    os.replace(temporary, path)
finally:
    if os.path.exists(temporary):
        os.unlink(temporary)
PYMIME
fi

# ── 5. session mode: desktop provider or shell in the first Kilix page ────
# pleb-session reads /etc/pleb/session.env on every login. PLEB_DESKTOP=1
# starts the main Kilix window with `kilix desktop` as page 1's program;
# PLEB_DESKTOP=0 starts that window with a shell instead.
# PLEB_WM
# selects the window manager it starts (openbox, or none for the historic
# fixed-geometry session). This is a plain root-managed config file: edit it with
# sudo to flip either knob — no reprovision needed, and a reprovision keeps the
# window-manager choice it finds here.
#
# A machine that already has this file gets the render merged into it rather
# than written over it (merge_session_env above): a re-provision rewrites the
# keys it owns and leaves every other line — the operator's values, their
# unknown keys, their comments, whatever they appended — exactly where it found
# them. A first-ever provision has nothing to merge and gets the whole template.
PLEB_ENV=/etc/pleb/session.env
log "writing session config -> $PLEB_ENV (PLEB_DESKTOP=$DESKTOP, PLEB_WM=$PLEB_WM, KILIX_RUN_ALIASES=$KILIX_RUN_ALIASES)"
if [ "$DRY_RUN" = 1 ]; then
    echo "    + write $PLEB_ENV (PLEB_DESKTOP=$DESKTOP, PLEB_WM=$PLEB_WM, KILIX_RUN_ALIASES=$KILIX_RUN_ALIASES)"
else
    mkdir -p "$(dirname "$PLEB_ENV")"
    PLEB_ENV_TMP="$(mktemp /etc/pleb/.session.env.XXXXXX)"
    {
    cat <<'EOF'
# Managed by plebian-os-provision — Plebian-OS Pleb session config.
# PLEB_DESKTOP=1 starts `kilix desktop` in the first screen-filling Kilix page;
# set it to 0 for a shell there instead. KILIX_DESKTOP_PROVIDER selects
# auto, builtin, external, xp, cap,
# tui, land, command, or none. PLEB_WM selects the window manager (openbox,
# none, or a command line); an explicit choice here is kept by a reprovision.
# pleb-session documents the other knobs.
EOF
    write_session_default GPU_TERMINAL_SOURCE_HOME "$GPU_TERMINAL_SOURCE_HOME"
    write_session_default GPU_TERMINAL_HOME "$GPU_TERMINAL_HOME"
    write_session_default GPU_TERMINAL_SETTINGS_FILE "$GPU_TERMINAL_SETTINGS_FILE"
    write_session_default PLEBIAN_OS_MANAGED_INSTALL 1
    if [ "$KIOSK" = 1 ]; then
        write_session_default PLEB_SESSION_SERVICES off
    else
        write_session_default PLEB_SESSION_SERVICES on
    fi
    write_session_default PLEB_IDLE_LOCK_SECONDS 0
    write_session_default PLEB_INPUT_METHOD auto
    write_session_default PLEB_DIR "$PLEB_DIR"
    write_session_default PLEB_STORAGE_HOME "$PLEB_STORAGE_HOME"
    write_session_default PLEB_CONFIG_HOME "$PLEB_CONFIG_HOME"
    write_session_default PLEB_STATE_HOME "$PLEB_STATE_HOME"
    write_session_default PLEB_CACHE_HOME "$PLEB_CACHE_HOME"
    write_session_default PLEB_SESSION_HOME "$PLEB_SESSION_HOME"
    write_session_default PLEB_DATA_HOME "$PLEB_DATA_HOME"
    write_session_default PLEB_REPO "$PLEB_REPO"
    write_session_default PLEB_BRANCH "$PLEB_BRANCH"
    write_session_default PLEB_REF "$PLEB_REF"
    write_session_default KILIX_DIR "$KILIX_DIR"
    write_session_default KILIX_STORAGE_HOME "$KILIX_STORAGE_HOME"
    write_session_default KILIX_CONFIG_HOME "$KILIX_CONFIG_HOME"
    write_session_default KILIX_STATE_DIRECTORY "$KILIX_STATE_DIRECTORY"
    write_session_default KILIX_CACHE_HOME "$KILIX_CACHE_HOME"
    write_session_default KILIX_SESSION_HOME "$KILIX_SESSION_HOME"
    write_session_default KILIX_BUILD_DIRECTORY "$KILIX_BUILD_DIRECTORY"
    write_session_default KILIX_DATA_HOME "$KILIX_DATA_HOME"
    write_session_default KILIX_DESKTOP_DIR "$KILIX_DESKTOP_DIR"
    write_session_default KILIX_PREBUILT_HOME "$KILIX_PREBUILT_HOME"
    write_session_default KILIX "$KILIX_LAUNCHER"
    write_session_default KILIX_REPO "$KILIX_REPO"
    write_session_default KILIX_BRANCH "$KILIX_BRANCH"
    write_session_default KILIX_REF "$KILIX_REF"
    write_session_default KILIX_PREBUILT_VERSION "$KILIX_PREBUILT_VERSION"
    write_session_default KILIX_PREBUILT_SHA256 "$KILIX_PREBUILT_SHA256"
    write_session_default KILIX_VOICE_REF "$KILIX_VOICE_REF"
    write_session_default KILIX_VOICE_LIB_VERSION "$KILIX_VOICE_LIB_VERSION"
    write_session_default KILIX_VOICE_LIB_URL "$KILIX_VOICE_LIB_URL"
    write_session_default KILIX_VOICE_LIB_SHA256 "$KILIX_VOICE_LIB_SHA256"
    write_session_default KILIX_VOICE_MODEL_URL "$KILIX_VOICE_MODEL_URL"
    write_session_default KILIX_VOICE_MODEL_SHA256 "$KILIX_VOICE_MODEL_SHA256"
    write_session_default PLEBIAN_OS_INSTALL_VOICE_MODEL "$INSTALL_VOICE_MODEL"
    write_session_default PLEBIAN_OS_INSTALL_WAYDROID "$INSTALL_WAYDROID"
    write_session_default PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 "$WAYDROID_CLOSURE_SHA256"
    write_session_default PLEBIAN_OS_BUILD_KILIX_FORK "$BUILD_KILIX_FORK"
    write_session_default PLEBIAN_OS_KILIX_GO_MIN_VERSION "$KILIX_GO_MIN_VERSION"
    write_session_default PLEBIAN_OS_KILIX_GO_VERSION "$KILIX_GO_VERSION"
    write_session_default PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION "$KILIX_GO_DEBIAN_VERSION"
    write_session_default PLEBIAN_OS_KILIX_GO_SHA256_AMD64 "$KILIX_GO_SHA256_AMD64"
    write_session_default PLEBIAN_OS_KILIX_GO_SHA256_ARM64 "$KILIX_GO_SHA256_ARM64"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 "$PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE "$PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES "$PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256 "$PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT "$PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT"
    write_session_default PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL "$PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL"
    write_session_default PLEB_DESKTOP "$DESKTOP"
    write_session_default PLEB_WM "$PLEB_WM"
    write_session_default KILIX_RUN_ALIASES "$KILIX_RUN_ALIASES"
    write_session_default KILIX_DESKTOP_PROVIDER "$KILIX_DESKTOP_PROVIDER"
    write_session_default KILIX_DESKTOP_COMMAND "$KILIX_DESKTOP_COMMAND"
    write_session_default KILIX_DESKTOP_NAME "$KILIX_DESKTOP_NAME"
    write_session_default KILIX_DESKTOP_FLAVOR "$KILIX_DESKTOP_FLAVOR"
    write_session_default KILIX_CAP_AUTO_INSTALL "$KILIX_CAP_AUTO_INSTALL"
    write_session_default KILIX_CAP_DIR "$KILIX_CAP_DIR"
    write_session_default KILIX_CAP_REPO "$KILIX_CAP_REPO"
    write_session_default KILIX_CAP_REF "$KILIX_CAP_REF"
    write_session_default KILIX_CAP_TRUST_EXISTING_CHECKOUT "$KILIX_CAP_TRUST_EXISTING_CHECKOUT"
    write_session_default KILIX_CAP_ALLOW_MUTABLE_REF "$KILIX_CAP_ALLOW_MUTABLE_REF"
    write_session_default KILIX_TUI_UTILS_AUTO_INSTALL "$KILIX_TUI_UTILS_AUTO_INSTALL"
    write_session_default KILIX_TUI_UTILS_DIR "$KILIX_TUI_UTILS_DIR"
    write_session_default KILIX_TUI_UTILS_REPO "$KILIX_TUI_UTILS_REPO"
    write_session_default KILIX_TUI_UTILS_REF "$KILIX_TUI_UTILS_REF"
    write_session_default KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT "$KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT"
    write_session_default KILIX_TUI_UTILS_ALLOW_MUTABLE_REF "$KILIX_TUI_UTILS_ALLOW_MUTABLE_REF"
    write_session_default KILIX_LAND_DESKTOP_AUTO_INSTALL "$KILIX_LAND_DESKTOP_AUTO_INSTALL"
    write_session_default KILIX_LAND_DESKTOP_DIR "$KILIX_LAND_DESKTOP_DIR"
    write_session_default KILIX_LAND_DESKTOP_REPO "$KILIX_LAND_DESKTOP_REPO"
    write_session_default KILIX_LAND_DESKTOP_REF "$KILIX_LAND_DESKTOP_REF"
    write_session_default KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT "$KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT"
    write_session_default KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF "$KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF"
    write_session_default KILIX_LAND_DESKTOP_ASSETS "$KILIX_LAND_DESKTOP_ASSETS"
    write_session_default KILIX_LAND_DESKTOP_CONFIG_HOME "$KILIX_LAND_DESKTOP_CONFIG_HOME"
    write_session_default KILIX_LAND_DESKTOP_EXTERNAL_APPS "$KILIX_LAND_DESKTOP_EXTERNAL_APPS"
    write_session_default KILIX_LAND_DESKTOP_AUDIO "$KILIX_LAND_DESKTOP_AUDIO"
    write_session_default KILIX95_AUTO_INSTALL "$KILIX95_AUTO_INSTALL"
    write_session_default KILIX95_STORAGE_HOME "$KILIX95_STORAGE_HOME"
    write_session_default KILIX95_CONFIG_HOME "$KILIX95_CONFIG_HOME"
    write_session_default KILIX95_STATE_HOME "$KILIX95_STATE_HOME"
    write_session_default KILIX95_CACHE_HOME "$KILIX95_CACHE_HOME"
    write_session_default KILIX95_SESSION_HOME "$KILIX95_SESSION_HOME"
    write_session_default KILIX95_DATA_HOME "$KILIX95_DATA_HOME"
    write_session_default KILIX95_DIR "$KILIX95_DIR"
    write_session_default KILIX95_REPO "$KILIX95_REPO"
    write_session_default KILIX95_BRANCH "$KILIX95_BRANCH"
    write_session_default KILIX95_REF "$KILIX95_REF"
    write_session_default KILIX_SYSTEM_MONITOR_REPO "$KILIX_SYSTEM_MONITOR_REPO"
    write_session_default KILIX_SYSTEM_MONITOR_BRANCH "$KILIX_SYSTEM_MONITOR_BRANCH"
    write_session_default KILIX_SYSTEM_MONITOR_REF "$KILIX_SYSTEM_MONITOR_REF"
    write_session_default KILIX_DESKTOP_SDK_REPO "$KILIX_DESKTOP_SDK_REPO"
    write_session_default KILIX_DESKTOP_SDK_BRANCH "$KILIX_DESKTOP_SDK_BRANCH"
    write_session_default KILIX_DESKTOP_SDK_REF "$KILIX_DESKTOP_SDK_REF"
    write_session_default KILIX_ICEWM_REPO "$KILIX_ICEWM_REPO"
    write_session_default KILIX_ICEWM_BRANCH "$KILIX_ICEWM_BRANCH"
    write_session_default KILIX_ICEWM_REF "$KILIX_ICEWM_REF"
    write_session_default KILIX_MEDIA_SDK_REPO "$KILIX_MEDIA_SDK_REPO"
    write_session_default KILIX_MEDIA_SDK_BRANCH "$KILIX_MEDIA_SDK_BRANCH"
    write_session_default KILIX_MEDIA_SDK_REF "$KILIX_MEDIA_SDK_REF"
    write_session_default KILIX_WAYDROID_REPO "$KILIX_WAYDROID_REPO"
    write_session_default KILIX_WAYDROID_BRANCH "$KILIX_WAYDROID_BRANCH"
    write_session_default KILIX_WAYDROID_REF "$KILIX_WAYDROID_REF"
    write_session_default KILIX_SECRETS_REPO "$KILIX_SECRETS_REPO"
    write_session_default KILIX_SECRETS_BRANCH "$KILIX_SECRETS_BRANCH"
    write_session_default KILIX_SECRETS_REF "$KILIX_SECRETS_REF"
    write_session_default NEURONTE_REPO "$NEURONTE_REPO"
    write_session_default NEURONTE_REF "$NEURONTE_REF"
    write_session_default PLEBIAN_OS_VERSION "$PLEBIAN_OS_VERSION"
    write_session_default PLEBIAN_OS_RELEASE "$PLEBIAN_OS_RELEASE"
    write_session_default PLEBIAN_OS_RELEASE_MODE "$PLEBIAN_OS_RELEASE_MODE"
    write_session_default PLEBIAN_OS_NATIVE_DEB_URL "$PLEBIAN_OS_NATIVE_DEB_URL"
    write_session_default PLEBIAN_OS_NATIVE_DEB_SHA256 "$PLEBIAN_OS_NATIVE_DEB_SHA256"
    write_session_default PLEBIAN_OS_NATIVE_DEB_BYTES "$PLEBIAN_OS_NATIVE_DEB_BYTES"
    write_session_default PLEBIAN_OS_NATIVE_SOURCE_REF "$PLEBIAN_OS_NATIVE_SOURCE_REF"
    write_session_default PLEBIAN_OS_NATIVE_CONTENT_REF "$PLEBIAN_OS_NATIVE_CONTENT_REF"
    write_session_default PLEBIAN_OS_QT_RUNTIME_URL "$PLEBIAN_OS_QT_RUNTIME_URL"
    write_session_default PLEBIAN_OS_QT_RUNTIME_SHA256 "$PLEBIAN_OS_QT_RUNTIME_SHA256"
    write_session_default PLEBIAN_OS_QT_RUNTIME_BYTES "$PLEBIAN_OS_QT_RUNTIME_BYTES"
    write_session_default PLEBIAN_OS_MPV_URL "$PLEBIAN_OS_MPV_URL"
    write_session_default PLEBIAN_OS_MPV_SHA256 "$PLEBIAN_OS_MPV_SHA256"
    write_session_default PLEBIAN_OS_MPV_BYTES "$PLEBIAN_OS_MPV_BYTES"
    write_session_default PLEBIAN_OS_MPV_VERSION "$PLEBIAN_OS_MPV_VERSION"
    write_session_default PLEBIAN_OS_MPV_SOURCE_REF "$PLEBIAN_OS_MPV_SOURCE_REF"
    write_session_default PLEBIAN_OS_MPV_LAUNCHER_REF "$PLEBIAN_OS_MPV_LAUNCHER_REF"
    write_session_default PLEBIAN_OS_REPO "$PLEBIAN_OS_REPO"
    write_session_default PLEBIAN_OS_BRANCH "$PLEBIAN_OS_BRANCH"
    write_session_default PLEBIAN_OS_REF "$PLEBIAN_OS_REF"
    write_session_default PLEBIAN_OS_RELEASE_TAG "$PLEBIAN_OS_RELEASE_TAG"
    write_session_default PLEBIAN_OS_RELEASE_TAG_OBJECT "$PLEBIAN_OS_RELEASE_TAG_OBJECT"
    write_session_default PLEBIAN_OS_DIR "$PLEBIAN_OS_DIR"
    write_session_default PLEBIAN_OS_STORAGE_HOME "$PLEBIAN_OS_STORAGE_HOME"
    write_session_default PLEBIAN_OS_SESSION_HOME "$PLEBIAN_OS_SESSION_HOME"
    write_session_default PLEBIAN_OS_APT_SNAPSHOT "$PLEBIAN_OS_APT_SNAPSHOT"
    write_session_default PLEBIAN_OS_INSTALL_UV "$INSTALL_UV"
    write_session_default PLEBIAN_OS_UV_VERSION "$UV_VERSION_PIN"
    write_session_default PLEBIAN_OS_UV_INSTALLER_SHA256 "$UV_INSTALLER_SHA256"
    write_session_default PLEBIAN_OS_UV_INSTALLER_MAX_BYTES "$UV_INSTALLER_MAX_BYTES"
    # Pleb versions predating these category-level names do not explicitly
    # re-export them after sourcing session.env. Export both storage and desktop
    # selection provenance here so a main-Kilix login passes the same pinned
    # provider contract to a later interactive `kilix desktop` invocation.
    printf '%s\n' 'export GPU_TERMINAL_SETTINGS_FILE'
    printf '%s\n' 'export KILIX_CONFIG_HOME KILIX_STATE_DIRECTORY KILIX_CACHE_HOME KILIX_SESSION_HOME KILIX_PREBUILT_HOME'
    printf '%s\n' 'export KILIX_DESKTOP_PROVIDER KILIX_DESKTOP_COMMAND KILIX_DESKTOP_NAME KILIX_DESKTOP_FLAVOR KILIX_RUN_ALIASES'
    printf '%s\n' 'export KILIX95_AUTO_INSTALL KILIX95_DIR KILIX95_REPO KILIX95_BRANCH KILIX95_REF'
    printf '%s\n' 'export KILIX95_CONFIG_HOME KILIX95_STATE_HOME KILIX95_CACHE_HOME KILIX95_SESSION_HOME KILIX95_DATA_HOME'
    [ "$KIOSK" = 1 ] && printf '%s\n' 'PLEB_RESPAWN=1   # hard kiosk: respawn kilix if it exits (set by --kiosk)'
    } > "$PLEB_ENV_TMP"
    # Only a root-owned regular file is merged from: content carried out of a
    # file a non-root account could have written would be content this script
    # signs off on as root. restore_installed_closure has already refused to run
    # at all in that case, so this is the second lock on the same door.
    if [ -f "$PLEB_ENV" ] && [ ! -L "$PLEB_ENV" ] && root_config_safe_to_source "$PLEB_ENV"; then
        PLEB_ENV_MERGED="$(mktemp /etc/pleb/.session.env.XXXXXX)"
        if ! merge_session_env "$PLEB_ENV_TMP" "$PLEB_ENV" "$PLEB_ENV_MERGED" \
                || ! verify_merged_session_env "$PLEB_ENV_TMP" "$PLEB_ENV" "$PLEB_ENV_MERGED"; then
            rm -f "$PLEB_ENV_MERGED" "$PLEB_ENV_TMP"
            die "refusing to rewrite $PLEB_ENV over configuration this run cannot account for; nothing was written. Resolve the reported line by hand, or move the file aside to have this run write a fresh one."
        fi
        mv -fT "$PLEB_ENV_MERGED" "$PLEB_ENV_TMP"
    elif [ -e "$PLEB_ENV" ] || [ -L "$PLEB_ENV" ]; then
        warn "$PLEB_ENV is not a plain root-owned file; writing a fresh session config over it"
    fi
    chmod 0644 "$PLEB_ENV_TMP"
    mv -fT "$PLEB_ENV_TMP" "$PLEB_ENV"
fi

if [ "$PACKAGED_PLEB" = 1 ]; then
    # This command edits a system LightDM drop-in. Use the packaged executable
    # as root without importing the desktop user's paths or granting sudo.
    autologin_args=(off)
    if [ "$KIOSK" = 1 ]; then
        autologin_args=(on "$TARGET_USER")
    fi
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + $PLEB_LAUNCHER autologin ${autologin_args[*]}"
    else
        log "applying packaged Pleb autologin ${autologin_args[0]}"
        /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root \
            "$PLEB_LAUNCHER" autologin "${autologin_args[@]}" || die "packaged pleb autologin failed"
    fi
elif [ "$KIOSK" = 1 ]; then
    log "enabling autologin into Pleb (kiosk)"
    as_user env "${install_env[@]}" "$PLEB_DIR/bin/pleb" autologin on "$TARGET_USER" \
        || die "pleb autologin failed; requested kiosk state was not applied"
else
    log "ensuring Pleb autologin is disabled (non-kiosk mode)"
    as_user env "${install_env[@]}" "$PLEB_DIR/bin/pleb" autologin off \
        || die "could not disable Pleb autologin; refusing to report reconciled state"
fi
if [ "$KIOSK" = 1 ]; then
    pin_remembered_session
fi

# Passwordless sudo for the owner. Plebian-OS is a single-user appliance and the
# VM builder turns this on by default, so `pleb install`, the Start-menu update
# actions and Shut Down (systemctl poweroff) never stop for a password. This is
# a PERMANENT file — the grant used during provisioning above is temporary and
# removed by cleanup.
NOPASSWD_FILE=/etc/sudoers.d/plebian-os-nopasswd
if [ "$NOPASSWD_SUDO" = 1 ]; then
    log "granting $TARGET_USER passwordless sudo"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + echo '$TARGET_USER ALL=(ALL) NOPASSWD:ALL' > $NOPASSWD_FILE (0440, visudo-checked)"
    else
        printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$TARGET_USER" > "$NOPASSWD_FILE"
        chmod 0440 "$NOPASSWD_FILE"
        visudo -cf "$NOPASSWD_FILE" >/dev/null 2>&1 \
            || { rm -f "$NOPASSWD_FILE"; die "sudoers validation failed; requested passwordless-sudo state was not applied"; }
    fi
else
    log "ensuring sudo for $TARGET_USER requires a password"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + rm -f $NOPASSWD_FILE"
    else
        rm -f "$NOPASSWD_FILE"
    fi
fi

# Capture package and tool versions after the selected desktop path completes.
write_package_manifest
install_optional_voicebox
write_source_tool_manifest

commit_provision_root_transaction
finish_release_apt_install
cleanup
trap - EXIT INT TERM HUP

# An install made without a network package source defers NetworkManager to
# this run, so the installer left wired interfaces to
# plebian-os-offline-network.service and kept NetworkManager off them
# (provision/plebian-os-offline-install). Once NetworkManager is installed,
# hand the interfaces over: remove the hold, stop and disable the offline
# service, then restart NetworkManager so it manages them as on a network
# install. dhcpcd stops first so it cannot remove an address NetworkManager has
# just configured, and the service's stop releases its leases and removes its
# addresses: a NetworkManager that finds an address already configured adopts
# it as an external connection and never renews it, until the next boot. This
# runs only after provisioning has committed; a failure
# warns and never changes the provisioning result.
OFFLINE_INSTALL_MARKER=/etc/plebian-os/offline-install
OFFLINE_NETWORK_UNIT=plebian-os-offline-network.service
OFFLINE_NETWORK_HOLD=/etc/NetworkManager/conf.d/90-plebian-os-offline.conf
OFFLINE_NETWORK_STAMP=/etc/plebian-os/offline-network-handed-off
hand_offline_network_to_networkmanager() {
    [ -f "$OFFLINE_INSTALL_MARKER" ] || return 0
    [ ! -e "$OFFLINE_NETWORK_STAMP" ] || return 0
    if ! systemctl is-enabled --quiet NetworkManager.service 2>/dev/null; then
        warn "offline install: NetworkManager is not enabled; $OFFLINE_NETWORK_UNIT keeps managing wired interfaces"
        return 0
    fi
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + rm -f $OFFLINE_NETWORK_HOLD"
        echo "    + systemctl disable --now $OFFLINE_NETWORK_UNIT"
        echo "    + systemctl restart NetworkManager.service"
        return 0
    fi
    rm -f "$OFFLINE_NETWORK_HOLD" \
        || { warn "offline install: could not remove $OFFLINE_NETWORK_HOLD; $OFFLINE_NETWORK_UNIT keeps managing wired interfaces"; return 0; }
    # The stamp also fails the unit's start condition, so a later start of the
    # offline service is a no-op even if disabling it below fails.
    date -u +%Y-%m-%dT%H:%M:%SZ > "$OFFLINE_NETWORK_STAMP" \
        || warn "offline install: could not write $OFFLINE_NETWORK_STAMP"
    systemctl disable --quiet "$OFFLINE_NETWORK_UNIT" \
        || warn "offline install: could not disable $OFFLINE_NETWORK_UNIT"
    systemctl stop "$OFFLINE_NETWORK_UNIT" \
        || warn "offline install: could not stop $OFFLINE_NETWORK_UNIT"
    if systemctl restart NetworkManager.service; then
        log "offline install: NetworkManager now manages wired interfaces"
    else
        warn "offline install: NetworkManager did not restart; it manages wired interfaces from the next boot"
    fi
}
hand_offline_network_to_networkmanager

if [ "$DRY_RUN" = 1 ]; then
    log "Preview complete. No installation was performed."
    exit 0
fi
log "done. Plebian-OS is provisioned."
log "  reboot → LightDM → Pleb → $([ "$DESKTOP" = 1 ] && echo "kilix desktop ($KILIX_DESKTOP_PROVIDER)" || echo 'screen-filling Kilix with visible chrome')."
[ "$KIOSK" = 1 ] && log "  (kiosk: autologin + kilix respawn on exit; rescue console on Ctrl+Alt+F2)"
[ "$NOPASSWD_SUDO" = 1 ] && log "  ($TARGET_USER has passwordless sudo)"
exit 0
