#!/usr/bin/env bash
# remaster-iso.sh — build a Plebian-OS netinst ISO from a stock Debian trixie
# netinst by injecting the preseed and a signed repository of the core packages. Phase-1
# "preseeded remaster" approach (same as the plebian sibling project): stock
# installer and repos, with unsigned artwork/config/initrd payloads branded for
# Plebian-OS. Secure Boot's signed shim/GRUB/kernel binaries stay untouched.
#
#   build/remaster-iso.sh [debian-13.x-amd64-netinst.iso] [out.iso] [ollama-carrier.tar.xz]
#
# The source netinst is optional: with no argument it is downloaded (and
# signature/hash-verified) from the Debian mirror automatically and cached.
# Refuses to run without xorriso. The result installs like a regular Debian
# system. The disc carries a signed repository of the core packages, and the
# installer installs task-pleb-desktop from it. First boot uses the installed
# pleb and kilix packages and comes up as the Pleb session. It does not clone
# them (see preseed.cfg). Plebian-OS 0.2.2 also requires its explicitly
# supplied offline Ollama carrier.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$HERE/build/lib.sh"
INSTALLER_ASSETS="$HERE/assets/installer"
INSTALLER_BRANDER="$HERE/build/brand-installer.py"
DESKTOP_WALLPAPER="$HERE/assets/desktop/plebian-os.png"
DESKTOP_WALLPAPER_SHA256=8291496ec91ba107537a2649458bc167e2a6c8700504a1e019ae4563ae5625da
LIGHTDM_GREETER_CONFIG="$HERE/provision/lightdm-gtk-greeter.conf"
LIGHTDM_GREETER_CONFIG_SHA256=4c888bb55fbd2e0d8ae60f8cca06bb606879fb3168168174156d0952a931564b
INSTALLER_ATTRIBUTION="$HERE/assets/installer/ATTRIBUTION.md"
INSTALLER_ATTRIBUTION_SHA256=3503192cf57c91e7f6ebc9fe9e0b3109e84ff5ce850abab4991cdd0c2e39ad35
GPL2_LICENSE="$HERE/assets/COPYING.GPL-2"
GPL2_LICENSE_SHA256=8177f97513213526df2cf6184d8ff986c675afb514d4e68a404010521b880643

require_xorriso                          # refuse to run without the ISO packer
for tool in python3 gzip cpio; do
    command -v "$tool" >/dev/null 2>&1 || {
        echo "$tool is required to brand and preserve the source ISO" >&2
        exit 1
    }
done
# Drain the help text. An early grep exit can give cpio SIGPIPE, which
# pipefail would report as a missing option even after a match.
LC_ALL=C cpio --help 2>&1 | grep -- '--reproducible' >/dev/null || {
    echo "GNU cpio with --reproducible support is required" >&2
    exit 1
}

# Two remasters of the same commit must produce the same ISO bytes. Wall-clock
# stamps in build-info.env and the ISO filesystem were enough to make consecutive
# runs diverge. Prefer SOURCE_DATE_EPOCH; otherwise the HEAD committer time.
iso_source_date_epoch() {
    if [[ "${SOURCE_DATE_EPOCH:-}" =~ ^[1-9][0-9]{8,11}$ ]]; then
        printf '%s\n' "$SOURCE_DATE_EPOCH"
        return 0
    fi
    git -C "$HERE" log -1 --format=%ct 2>/dev/null
}
ISO_SOURCE_DATE_EPOCH="$(iso_source_date_epoch)"
[ -n "$ISO_SOURCE_DATE_EPOCH" ] \
    || { echo "could not resolve ISO source date epoch" >&2; exit 1; }
ISO_SOURCE_DATE_UTC="$(date -u -d "@$ISO_SOURCE_DATE_EPOCH" +%Y-%m-%dT%H:%M:%SZ)"
ISO_SOURCE_DATE_XORRISO="$(date -u -d "@$ISO_SOURCE_DATE_EPOCH" +%Y%m%d%H%M%S00)"
# xorriso derives GPT/MBR unique IDs from SOURCE_DATE_EPOCH. Two remasters of
# the same commit differed in 112 GPT header bytes without this export.
export SOURCE_DATE_EPOCH="$ISO_SOURCE_DATE_EPOCH"
[ -f "$INSTALLER_BRANDER" ] || {
    echo "installer branding helper not found: $INSTALLER_BRANDER" >&2
    exit 1
}
python3 "$INSTALLER_BRANDER" validate-assets "$INSTALLER_ASSETS"
[ -f "$DESKTOP_WALLPAPER" ] && [ ! -L "$DESKTOP_WALLPAPER" ] || {
    echo "tracked desktop wallpaper missing or unsafe: $DESKTOP_WALLPAPER" >&2
    exit 1
}
[ "$(sha256sum "$DESKTOP_WALLPAPER" | awk '{print $1}')" = "$DESKTOP_WALLPAPER_SHA256" ] || {
    echo "tracked desktop wallpaper checksum mismatch: $DESKTOP_WALLPAPER" >&2
    exit 1
}
if [ ! -f "$LIGHTDM_GREETER_CONFIG" ] || [ -L "$LIGHTDM_GREETER_CONFIG" ]; then
    echo "tracked LightDM greeter configuration missing or unsafe: $LIGHTDM_GREETER_CONFIG" >&2
    exit 1
fi
[ "$(sha256sum "$LIGHTDM_GREETER_CONFIG" | awk '{print $1}')" = "$LIGHTDM_GREETER_CONFIG_SHA256" ] || {
    echo "tracked LightDM greeter configuration checksum mismatch: $LIGHTDM_GREETER_CONFIG" >&2
    exit 1
}
if ! grep -Fxq 'background=/usr/share/plebian-os/wallpapers/plebian-os.png' \
        "$LIGHTDM_GREETER_CONFIG" \
        || ! grep -Fxq 'user-background=false' "$LIGHTDM_GREETER_CONFIG"; then
    echo "tracked LightDM greeter configuration does not select fixed Plebian branding" >&2
    exit 1
fi
for notice_contract in \
    "$INSTALLER_ATTRIBUTION|$INSTALLER_ATTRIBUTION_SHA256|installer artwork attribution" \
    "$GPL2_LICENSE|$GPL2_LICENSE_SHA256|GPL version 2 license"; do
    IFS='|' read -r notice_path notice_sha notice_label <<<"$notice_contract"
    [ -f "$notice_path" ] && [ ! -L "$notice_path" ] || {
        echo "tracked $notice_label missing or unsafe: $notice_path" >&2
        exit 1
    }
    [ "$(sha256sum "$notice_path" | awk '{print $1}')" = "$notice_sha" ] || {
        echo "tracked $notice_label checksum mismatch: $notice_path" >&2
        exit 1
    }
done
python3 - "$INSTALLER_ATTRIBUTION" "$GPL2_LICENSE" <<'PY' || {
import pathlib
import sys

attribution = pathlib.Path(sys.argv[1]).read_bytes()
license_text = pathlib.Path(sys.argv[2]).read_bytes()
for data in (attribution, license_text):
    if not data or b"\x00" in data or not data.endswith(b"\n"):
        raise SystemExit(1)
    data.decode("utf-8")
if b"../COPYING.GPL-2" not in attribution:
    raise SystemExit(1)
if b"GNU GENERAL PUBLIC LICENSE" not in license_text or b"Version 2, June 1991" not in license_text:
    raise SystemExit(1)
PY
    echo "tracked artwork attribution/license text contract failed" >&2
    exit 1
}

# ── release manifest + version ───────────────────────────────────────────────
# PLEBIAN_OS_RELEASE=<x.y.z> loads releases/<x.y.z>.env — the coordinated pin
# manifest. A named release is an immutable contract: manifest values replace
# ambient values so `PLEBIAN_OS_RELEASE_MODE=0` or a substituted ref cannot keep
# a release label while bypassing its gates. Loaded before the version fallback.
load_release_manifest() {
    local rel="$1"
    local manifest="$HERE/releases/$rel.env"
    local requirements="$HERE/releases/$rel.requirements"
    [[ "$rel" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        || { echo "invalid release identifier: $rel" >&2; exit 1; }
    [ -f "$manifest" ] || { echo "no release manifest: releases/$rel.env" >&2; exit 1; }
    echo "==> release $rel: applying pins from releases/$rel.env"
    local line key val
    # A named older closure must clear this new selection as well; ambient
    # values cannot supply fields omitted by the authoritative manifest.
    PLEBIAN_OS_NATIVE_DEB_URL=
    PLEBIAN_OS_NATIVE_DEB_SHA256=
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE=
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES=
    PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256=
    PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE=
    PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES=
    PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256=
    PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT=
    PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL=
    PLEBIAN_OS_NATIVE_DEB_BYTES=
    PLEBIAN_OS_NATIVE_SOURCE_REF=
    PLEBIAN_OS_NATIVE_CONTENT_REF=
    PLEBIAN_OS_QT_RUNTIME_URL=
    PLEBIAN_OS_QT_RUNTIME_SHA256=
    PLEBIAN_OS_QT_RUNTIME_BYTES=
    PLEBIAN_OS_MPV_URL=
    PLEBIAN_OS_MPV_SHA256=
    PLEBIAN_OS_MPV_BYTES=
    PLEBIAN_OS_MPV_VERSION=
    PLEBIAN_OS_MPV_SOURCE_REF=
    PLEBIAN_OS_MPV_LAUNCHER_REF=
    PLEBIAN_OS_VOICE_CARRIER_CONTENT_REF=
    PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL=
    declare -A seen=()
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in ''|\#*) continue ;; esac
        case "$line" in *=*) ;; *) echo "invalid release manifest line: $line" >&2; exit 1 ;; esac
        key="${line%%=*}"; val="${line#*=}"
        val="${val%\"}"; val="${val#\"}"          # tolerate optional quotes
        case "$key" in
            ''|[0-9]*|*[!A-Za-z0-9_]*) echo "invalid release manifest key: $key" >&2; exit 1 ;;
        esac
        [ -z "${seen[$key]:-}" ] \
            || { echo "duplicate release manifest key: $key" >&2; exit 1; }
        seen[$key]=1
        # Reject the placeholder CLASS, not one spelling of it.  A manifest
        # that still carries TBD or FIXME is exactly as unfinished as one
        # carrying REPLACE_ME, and matching only the latter let the others
        # through into a build labelled as a release.
        case "${val^^}" in
            REPLACE_ME|REPLACE-ME|TBD|TODO|FIXME|XXX|CHANGEME|CHANGE_ME|PLACEHOLDER|UNSET|NONE|*\<*|*\>*)
                echo "release $rel: $key is still a placeholder (\"$val\") in releases/$rel.env — fill it before building (see RELEASING.md)" >&2
                exit 1
                ;;
        esac
        export "$key=$val"
    done < "$manifest"
    # Requiring the file by an explicit version list means every new release
    # silently opts out of this check until someone remembers to extend the
    # list -- 0.2.2 was opened with no requirements file and this test skipped
    # entirely, enforcing none of the uv, installer-checksum, byte-limit or
    # Waydroid-closure pins. 0.1.9 was the first release to carry one, so the
    # rule is "0.1.9 and everything after it", expressed as a comparison rather
    # than a list that has to be maintained.
    if [ "$(printf '%s\n0.1.9\n' "$rel" | sort -V | head -n 1)" = 0.1.9 ]; then
        [ -f "$requirements" ] || {
            echo "release $rel is missing releases/$rel.requirements" >&2
            exit 1
        }
    fi
    if [ -f "$requirements" ]; then
        local -A required_seen=()
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in ''|\#*) continue ;; esac
            case "$line" in
                *=*) ;;
                *) echo "invalid release requirements line: $line" >&2; exit 1 ;;
            esac
            key="${line%%=*}"; val="${line#*=}"
            val="${val%\"}"; val="${val#\"}"
            case "$key" in
                ''|[0-9]*|*[!A-Za-z0-9_]*) echo "invalid release requirements key: $key" >&2; exit 1 ;;
            esac
            [ -z "${required_seen[$key]:-}" ] \
                || { echo "duplicate release requirements key: $key" >&2; exit 1; }
            required_seen[$key]=1
            case "${val^^}" in
                REPLACE_ME|REPLACE-ME|TBD|TODO|FIXME|XXX|CHANGEME|CHANGE_ME|PLACEHOLDER|UNSET|NONE|*\<*|*\>*)
                    echo "release $rel requirement $key is still a placeholder" >&2
                    exit 1
                    ;;
            esac
            [ -n "${seen[$key]:-}" ] || {
                echo "release $rel manifest must declare required key $key" >&2
                exit 1
            }
            [ "${!key}" = "$val" ] || {
                echo "release $rel requires $key=$val (manifest has ${!key})" >&2
                exit 1
            }
        done < "$requirements"
        echo "==> release $rel: validated releases/$rel.requirements"
    fi
    [ "${PLEBIAN_OS_RELEASE_MODE:-}" = 1 ] \
        || { echo "release $rel manifest must set PLEBIAN_OS_RELEASE_MODE=1" >&2; exit 1; }
    [ "${PLEBIAN_OS_VERSION:-}" = "$rel" ] \
        || { echo "release $rel manifest version mismatch: ${PLEBIAN_OS_VERSION:-unset}" >&2; exit 1; }
    [ "$(cat "$HERE/VERSION" 2>/dev/null)" = "$rel" ] \
        || { echo "release $rel does not match the checkout VERSION" >&2; exit 1; }
}
[ -n "${PLEBIAN_OS_RELEASE:-}" ] && load_release_manifest "$PLEBIAN_OS_RELEASE"

# The version baked into the image (recorded in build-info + firstboot env).
# A named release manifest is authoritative; without one, an explicit value
# takes precedence over the repo VERSION file.
PLEBIAN_OS_VERSION="${PLEBIAN_OS_VERSION:-$(cat "$HERE/VERSION" 2>/dev/null || echo 0.0.0-dev)}"
development_manifest="$HERE/releases/$PLEBIAN_OS_VERSION.env"
if [ -z "${PLEBIAN_OS_RELEASE:-}" ] && [ -f "$development_manifest" ] \
        && grep -qx 'PLEBIAN_OS_RELEASE_MODE=0' "$development_manifest" \
        && [ -z "${PLEBIAN_OS_MPV_URL:-}${PLEBIAN_OS_MPV_VERSION:-}${PLEBIAN_OS_MPV_BYTES:-}" ] \
        && [ -z "${PLEBIAN_OS_MPV_SHA256:-}${PLEBIAN_OS_MPV_SOURCE_REF:-}${PLEBIAN_OS_MPV_LAUNCHER_REF:-}" ]; then
    while IFS='=' read -r key value; do
        case "$key" in
            PLEBIAN_OS_MPV_URL|PLEBIAN_OS_MPV_VERSION|PLEBIAN_OS_MPV_BYTES|\
            PLEBIAN_OS_MPV_SHA256|PLEBIAN_OS_MPV_SOURCE_REF|PLEBIAN_OS_MPV_LAUNCHER_REF)
                export "$key=$value" ;;
        esac
    done < "$development_manifest"
fi
# The release manifest names its model compliance carrier relative to this
# checkout; the validator (inside the tested slice) only accepts an absolute path.
PLEBIAN_OS_VOICE_CARRIER_DIR="${PLEBIAN_OS_VOICE_CARRIER_DIR:-}"
VOICE_CARRIER_MANIFEST_DIR="$PLEBIAN_OS_VOICE_CARRIER_DIR"
case "$PLEBIAN_OS_VOICE_CARRIER_DIR" in
    ''|/*) ;;
    *) PLEBIAN_OS_VOICE_CARRIER_DIR="$HERE/$PLEBIAN_OS_VOICE_CARRIER_DIR" ;;
esac
export PLEBIAN_OS_VOICE_CARRIER_DIR
if [ "${PLEBIAN_OS_UNATTENDED_DISK:-0}" = 1 ]; then
    PLEBIAN_OS_ISO_VOLUME_ID="PLEBIAN-TEST-ERASES-DISK"
    PLEBIAN_OS_MEDIA_INFO="Plebian-OS $PLEBIAN_OS_VERSION unattended test installer - ERASES TARGET DISK"
else
    PLEBIAN_OS_ISO_VOLUME_ID="PLEBIAN-OS $PLEBIAN_OS_VERSION AMD64"
    PLEBIAN_OS_MEDIA_INFO="Plebian-OS $PLEBIAN_OS_VERSION amd64 installer (Debian 13 trixie base)"
fi
# Plebian-OS builds amd64 images, so even non-release installs use a known-good
# verified fallback engine instead of silently consenting to an unpinned asset.
: "${KILIX_PREBUILT_VERSION:=0.47.4}"
: "${KILIX_PREBUILT_SHA256:=bc230142b2bd27f2a4bf1b1b67575f3d397a4ea2cc83f4ac2b912c306a939693}"

is_hex_len() {
    # Lowercase only.  Git writes object names in lowercase and sha256sum
    # writes digests in lowercase, so an uppercase value is not a value this
    # project ever produces.  Accepting it let a ref pass validation here and
    # then fail to resolve later, which is the worst place to learn about it.
    local value="$1" length="$2"
    [[ "$value" =~ ^[0-9a-f]+$ ]] && [ "${#value}" -eq "$length" ]
}

validate_model_delivery_inventory() {
    python3 - "$1" "$2" "${3:-}" "${4:-}" <<'PY'
import json
import sys
from pathlib import Path

root, expected = map(Path, sys.argv[1:3])
try:
    command = None
    if sys.argv[3]:
        command = json.loads(Path(sys.argv[3]).read_bytes())
        if json.loads((root / 'COMMAND-MODEL.json').read_bytes()) != command:
            raise ValueError('command archive differs from the release inventory')
        # The Kilix Ask command model is a first-use download (0.2.3): no
        # carrier may describe it as being on the media.
        if (command.get('delivery') or {}).get('mode') != 'first-use-download':
            raise ValueError('the command model must be a first-use download')
    # Kilix Playalong's defaults that upgrades download (not in the image).
    online = {}
    if sys.argv[4]:
        playalong = json.loads(Path(sys.argv[4]).read_bytes())
        if json.loads((root / 'PLAYALONG-MODELS.json').read_bytes()) != playalong:
            raise ValueError('Playalong defaults differ from the release inventory')
        online = {asset: item['manifest_digest'] for asset, item in playalong['assets'].items()
                  if item['delivery'] == 'online'}
    image = {}
    for filename in ('paradee-model.json', 'en-core-web-sm-model.json'):
        path = expected.parent / filename
        if path.is_file():
            pin = json.loads(path.read_bytes())
            image[pin['asset_id']] = pin['manifest_digest']
    bundle = json.loads((root / 'DEFAULT-MODELS.json').read_bytes())
    if bundle != json.loads(expected.read_bytes()):
        raise ValueError('default bundle differs from the release inventory')
    carrier = json.loads((root / 'CARRIER.json').read_bytes())
    env = dict(line.split('=', 1) for line in (root / 'CARRIER.env').read_text().splitlines())
    for model, entry in carrier['models'].items():
        asset = entry['artifact_id']
        bundled = asset in bundle['assets']
        is_command = command is not None and asset == command['asset_id']
        mode = ('first-use-upstream-download' if is_command else
                'bundled-default-model' if bundled else
                'playalong-default-upstream-download' if asset in online else
                'image-offline-model' if asset in image else
                'first-use-upstream-download')
        prefix = 'm_' + ''.join(c if c.isascii() and c.isalnum() else '_' for c in model)
        if entry['delivery'] != mode or env[prefix + '_delivery'] != mode:
            raise ValueError(model + ': delivery differs from the default inventory')
        if bundled and entry['manifest_digest'] != bundle['assets'][asset]:
            raise ValueError(model + ': bundled manifest digest differs')
        if asset in online and entry['manifest_digest'] != online[asset]:
            raise ValueError(model + ': Playalong default manifest digest differs')
        if asset in image and entry['manifest_digest'] != image[asset]:
            raise ValueError(model + ': image model manifest digest differs')
        if is_command and any(entry[k] != command[v] for k, v in (
                ('manifest_digest', 'manifest_digest'), ('archive_sha256', 'sha256'),
                ('archive_bytes', 'bytes'), ('version', 'version'), ('source_url', 'url'))):
            raise ValueError(model + ': command archive binding differs')
    if command is not None and not any(e['artifact_id'] == command['asset_id']
                                       for e in carrier['models'].values()):
        raise ValueError('command model is missing from the carrier')
    for asset in image:
        if not any(e['artifact_id'] == asset for e in carrier['models'].values()):
            raise ValueError(asset + ' is missing from the carrier')
except (OSError, ValueError, KeyError, TypeError) as error:
    sys.exit('carrier: ' + str(error))
PY
}

# The accepted F100 compliance carrier (OD-BA, OD-BB, OD-BC): the release's
# digest-bound model licence record, generated by
# build/generate-model-compliance.py and graded by two independent seats. The
# release guard below opens only when every check here passes; it prints
# nothing when no carrier is named, so the unchanged refusal stays exact.
validate_voice_compliance_carrier() {
    local dir="${PLEBIAN_OS_VOICE_CARRIER_DIR:-}"
    [ -n "$dir" ] || return 1
    carrier_refuse() { echo "carrier: $*" >&2; return 1; }
    case "$dir" in /*) ;; *) carrier_refuse "PLEBIAN_OS_VOICE_CARRIER_DIR is not absolute"; return 1 ;; esac
    { [ -d "$dir" ] && [ ! -L "$dir" ]; } \
        || { carrier_refuse "$dir is not a real directory"; return 1; }
    is_hex_len "${PLEBIAN_OS_VOICE_CARRIER_SHA256:-}" 64 \
        || { carrier_refuse "PLEBIAN_OS_VOICE_CARRIER_SHA256 is not a sha256"; return 1; }
    is_hex_len "${PLEBIAN_OS_VOICE_CARRIER_RECEIPT_SHA256:-}" 64 \
        || { carrier_refuse "PLEBIAN_OS_VOICE_CARRIER_RECEIPT_SHA256 is not a sha256"; return 1; }
    local name
    for name in CARRIER.json BINDINGS.sha256 CARRIER.env ACCEPTANCE.json SHA256SUMS; do
        { [ -f "$dir/$name" ] && [ ! -L "$dir/$name" ] && [ -s "$dir/$name" ]; } \
            || { carrier_refuse "$name is missing or not a regular file"; return 1; }
    done
    [ "$(stat -c %s -- "$dir/CARRIER.json")" -le 65536 ] \
        || { carrier_refuse "CARRIER.json is too large"; return 1; }
    [ "$(sha256sum -- "$dir/CARRIER.json" | cut -d' ' -f1)" = "$PLEBIAN_OS_VOICE_CARRIER_SHA256" ] \
        || { carrier_refuse "CARRIER.json does not match PLEBIAN_OS_VOICE_CARRIER_SHA256"; return 1; }
    [ "$(sha256sum -- "$dir/ACCEPTANCE.json" | cut -d' ' -f1)" = "$PLEBIAN_OS_VOICE_CARRIER_RECEIPT_SHA256" ] \
        || { carrier_refuse "ACCEPTANCE.json does not match PLEBIAN_OS_VOICE_CARRIER_RECEIPT_SHA256"; return 1; }
    grep -Fq -- "\"carrier_sha256\":\"$PLEBIAN_OS_VOICE_CARRIER_SHA256\"" "$dir/ACCEPTANCE.json" \
        || { carrier_refuse "ACCEPTANCE.json is not the receipt for this carrier"; return 1; }
    # Trust reaches every other file only from the two pins: the pinned
    # CARRIER.json names the digest of BINDINGS.sha256, which lists every
    # generated file; the pinned ACCEPTANCE.json lists every seat record.
    local bindings
    bindings="$(grep -o '"bindings_sha256":"[0-9a-f]\{64\}"' "$dir/CARRIER.json")"
    [ "$(printf '%s\n' "$bindings" | grep -c .)" = 1 ] \
        || { carrier_refuse "CARRIER.json does not name exactly one bindings digest"; return 1; }
    bindings="${bindings#\"bindings_sha256\":\"}"; bindings="${bindings%\"}"
    [ "$(sha256sum -- "$dir/BINDINGS.sha256" | cut -d' ' -f1)" = "$bindings" ] \
        || { carrier_refuse "BINDINGS.sha256 is not the one CARRIER.json binds"; return 1; }
    local line listed file
    listed="$(mktemp)" || return 1
    printf '%s\n' CARRIER.json BINDINGS.sha256 ACCEPTANCE.json SHA256SUMS >"$listed"
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^[0-9a-f]{64}\ \ ([A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*)$ ]] \
            && [[ "/${BASH_REMATCH[1]}/" != */../* ]] && [[ "/${BASH_REMATCH[1]}/" != */./* ]] \
            && [[ "${BASH_REMATCH[1]}" != seats/* ]] \
            || { rm -f -- "$listed"; carrier_refuse "BINDINGS.sha256 has an invalid line"; return 1; }
        printf '%s\n' "${BASH_REMATCH[1]}" >>"$listed"
    done <"$dir/BINDINGS.sha256"
    (cd -- "$dir" && sha256sum --quiet --strict -c BINDINGS.sha256 >/dev/null 2>&1) \
        || { rm -f -- "$listed"; carrier_refuse "a bound file does not match BINDINGS.sha256"; return 1; }
    # The seats are exactly the records the pinned receipt names: each must
    # exist with its digest, there must be at least two, and any other file
    # under seats/ is refused below as bound by neither pin.
    local seat seats=0
    while IFS= read -r seat; do
        [[ "$seat" =~ ^\"path\":\"seats/([A-Za-z0-9._-]+)\",\"sha256\":\"([0-9a-f]{64})\"$ ]] \
            || { rm -f -- "$listed"; carrier_refuse "ACCEPTANCE.json names an invalid seat"; return 1; }
        file="$dir/seats/${BASH_REMATCH[1]}"
        { [ -f "$file" ] && [ ! -L "$file" ] \
            && [ "$(sha256sum -- "$file" | cut -d' ' -f1)" = "${BASH_REMATCH[2]}" ]; } \
            || { rm -f -- "$listed"; carrier_refuse "seats/${BASH_REMATCH[1]} is missing or is not the record ACCEPTANCE.json names"; return 1; }
        printf 'seats/%s\n' "${BASH_REMATCH[1]}" >>"$listed"
        seats=$((seats + 1))
    done < <(grep -o '"path":"seats/[^"]*","sha256":"[^"]*"' "$dir/ACCEPTANCE.json")
    [ "$seats" -ge 2 ] \
        || { rm -f -- "$listed"; carrier_refuse "ACCEPTANCE.json names fewer than two seats"; return 1; }
    if [ -n "$(cd -- "$dir" && find . -mindepth 1 ! -type f ! -type d -print -quit)" ] \
            || [ -n "$(cd -- "$dir" && find . -type f -printf '%P\n' \
                | LC_ALL=C sort | LC_ALL=C comm -23 - <(LC_ALL=C sort -u -- "$listed"))" ]; then
        rm -f -- "$listed"; carrier_refuse "a file below the carrier is bound by neither pin"; return 1
    fi
    rm -f -- "$listed"
    (cd -- "$dir" && sha256sum --quiet --strict -c SHA256SUMS >/dev/null 2>&1) \
        || { carrier_refuse "SHA256SUMS does not verify"; return 1; }
    # CARRIER.env: strict KEY=VALUE, allow-listed keys, no duplicates, no placeholders.
    local -A cv=()
    local key value models model prefix field digest host
    local fixed=" schema release_id models dictation_model library_wheel_url library_wheel_sha256 interface_content_ref interface_content_schema_sha256 interface_licence_ref voice_ref "
    local fields=" artifact_id source_url upstream_host manifest_digest artifact_record_sha256 licence_record_digest licence_text_sha256s licensors decision delivery runnable archive_sha256 archive_bytes "
    while IFS= read -r line || [ -n "$line" ]; do
        [[ "$line" =~ ^([a-z][a-z0-9_]*)=(.*)$ ]] \
            || { carrier_refuse "CARRIER.env has an invalid line"; return 1; }
        key="${BASH_REMATCH[1]}"; value="${BASH_REMATCH[2]}"
        [ -z "${cv[$key]+x}" ] || { carrier_refuse "CARRIER.env repeats $key"; return 1; }
        case "${value^^}" in
            ''|REPLACE_ME|REPLACE-ME|TBD|TODO|FIXME|XXX|CHANGEME|CHANGE_ME|PLACEHOLDER|UNSET|NONE|*\<*|*\>*)
                carrier_refuse "CARRIER.env $key is empty or a placeholder"; return 1 ;;
        esac
        cv[$key]="$value"
    done <"$dir/CARRIER.env"
    models="${cv[models]:-}"
    [ -n "$models" ] || { carrier_refuse "CARRIER.env names no models"; return 1; }
    for key in "${!cv[@]}"; do
        [[ "$fixed" == *" $key "* ]] && continue
        for model in $models; do
            prefix="m_${model//[^a-z0-9]/_}_"
            if [[ "$key" == "$prefix"* ]] && [[ "$fields" == *" ${key#"$prefix"} "* ]]; then
                continue 2
            fi
        done
        carrier_refuse "CARRIER.env has an unknown key $key"; return 1
    done
    [ "${cv[schema]:-}" = plebian-os.release-model-compliance/v1 ] \
        || { carrier_refuse "unknown carrier schema"; return 1; }
    [ "${cv[release_id]:-}" = "${PLEBIAN_OS_VERSION:-}" ] \
        || { carrier_refuse "carrier is for release ${cv[release_id]:-unknown}, not ${PLEBIAN_OS_VERSION:-unknown}"; return 1; }
    validate_model_delivery_inventory "$dir" "${HERE:-}/provision/default-models.json" \
        "${HERE:-}/provision/command-model.json" "${HERE:-}/provision/playalong-models.json" || return 1
    for model in $models; do
        prefix="m_${model//[^a-z0-9]/_}_"
        for field in artifact_id source_url upstream_host manifest_digest artifact_record_sha256 licence_record_digest licence_text_sha256s licensors decision delivery runnable; do
            [ -n "${cv[$prefix$field]:-}" ] || { carrier_refuse "$model has no $field"; return 1; }
        done
        for name in ARTIFACT.json LICENCE-RECORD.json NOTICE DELIVERY; do
            { [ -f "$dir/$model/$name" ] && [ ! -L "$dir/$model/$name" ] && [ -s "$dir/$model/$name" ]; } \
                || { carrier_refuse "$model/$name is missing"; return 1; }
        done
        [ "$(sha256sum -- "$dir/$model/ARTIFACT.json" | cut -d' ' -f1)" = "${cv[${prefix}artifact_record_sha256]}" ] \
            || { carrier_refuse "$model/ARTIFACT.json does not match its record digest"; return 1; }
        is_hex_len "${cv[${prefix}licence_record_digest]}" 64 \
            || { carrier_refuse "$model licence record digest is not a sha256"; return 1; }
        # kilix-license decides every record as affirmative or informational;
        # LFM2 is informational by the owner's 2026-11-07 determination.
        case "${cv[${prefix}decision]}" in
            affirmative|informational) ;;
            *) carrier_refuse "$model licence decision is not affirmative or informational"; return 1 ;;
        esac
        for digest in ${cv[${prefix}licence_text_sha256s]}; do
            is_hex_len "$digest" 64 && [ -f "$dir/licence-texts/$digest.txt" ] \
                && [ "$(sha256sum -- "$dir/licence-texts/$digest.txt" | cut -d' ' -f1)" = "$digest" ] \
                || { carrier_refuse "$model licence text $digest is missing or altered"; return 1; }
        done
        case "${cv[${prefix}delivery]}" in
            first-use-upstream-download|playalong-default-upstream-download|bundled-default-model|image-offline-model) ;;
            *) carrier_refuse "$model delivery mode is unsupported"; return 1 ;;
        esac
        host="${cv[${prefix}source_url]#https://}"; host="${host%%/*}"
        [[ "${cv[${prefix}source_url]}" == https://* ]] && [ "$host" = "${cv[${prefix}upstream_host]}" ] \
            || { carrier_refuse "$model upstream host does not match its source"; return 1; }
    done
    # The dictation model the release pins, and the library it runs on.
    model="${cv[dictation_model]:-}"; prefix="m_${model//[^a-z0-9]/_}_"
    [[ " $models " == *" $model "* ]] \
        || { carrier_refuse "the dictation model is not carried"; return 1; }
    [ "${cv[${prefix}archive_sha256]:-}" = "${KILIX_VOICE_MODEL_SHA256:-}" ] \
        && [ "${cv[${prefix}source_url]}" = "${KILIX_VOICE_MODEL_URL:-}" ] \
        || { carrier_refuse "the carried dictation model is not KILIX_VOICE_MODEL_URL/SHA256"; return 1; }
    [ "${cv[library_wheel_sha256]:-}" = "${KILIX_VOICE_LIB_SHA256:-}" ] \
        && [ "${cv[library_wheel_url]:-}" = "${KILIX_VOICE_LIB_URL:-}" ] \
        && [ "${cv[voice_ref]:-}" = "${KILIX_VOICE_REF:-}" ] \
        || { carrier_refuse "the carrier binds a different speech library or kilix-voice ref"; return 1; }
    # The interfaces that produced the records are the release's own pins.
    is_hex_len "${cv[interface_content_ref]:-}" 40 && is_hex_len "${cv[interface_licence_ref]:-}" 40 \
        && [ "${cv[interface_content_ref]}" = "${PLEBIAN_OS_VOICE_CARRIER_CONTENT_REF:-}" ] \
        && [ "${cv[interface_licence_ref]}" = "${KILIX_LICENSE_REF:-}" ] \
        || { carrier_refuse "the carrier's producing interfaces are not the release's pins"; return 1; }
    # The records the carrier binds must be the ones the image serves: its
    # content interface is exactly KILIX_REF's kilix-content gitlink. Read from
    # the pinned Kilix tree itself, so no release pin can vouch for it, and
    # refused when that tree cannot be read (KILIX_REPO may be a local clone).
    local probe gitlink
    probe="$(mktemp -d)" || { carrier_refuse "no scratch directory to read KILIX_REF"; return 1; }
    if ! { is_hex_len "${KILIX_REF:-}" 40 && [ -n "${KILIX_REPO:-}" ] \
            && git init -q "$probe" \
            && GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true timeout 300 \
                git -C "$probe" fetch -q --depth 1 "$KILIX_REPO" "$KILIX_REF"; } >/dev/null 2>&1; then
        rm -rf -- "$probe"
        carrier_refuse "KILIX_REF cannot be read to find the content it serves"
        return 1
    fi
    gitlink="$(git -C "$probe" rev-parse 'FETCH_HEAD:third_party/kilix-content' 2>/dev/null || true)"
    rm -rf -- "$probe"
    [ "$gitlink" = "${cv[interface_content_ref]}" ] \
        || { carrier_refuse "the carrier's content is not KILIX_REF's kilix-content gitlink"; return 1; }
    return 0
}

release_requires_voice_carrier() {
    local version="${PLEBIAN_OS_VERSION:-}" major minor patch
    # Unknown release identities fail closed. Historical releases through
    # 0.2.0 predate the carrier contract; every release from 0.2.1 onward must
    # retain the refusal until this guard is replaced by accepted validation.
    [[ "$version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || return 0
    major=$((10#${BASH_REMATCH[1]}))
    minor=$((10#${BASH_REMATCH[2]}))
    patch=$((10#${BASH_REMATCH[3]}))
    ((major > 0 || minor > 2 || (minor == 2 && patch >= 1)))
}

# The voice flag controls the advertised voice interface and its pinned
# runtime/download metadata. Mixed delivery also includes the mandatory
# default-model archive; its release acceptance is checked independently
# below, even when this optional advertisement is disabled. Deferred models
# retain their first-use licence and acquisition flow.
validate_voice_release_closure() {
    case "${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}" in
        0) return 0 ;;
        1) ;;
        *)
            echo "invalid PLEBIAN_OS_INSTALL_VOICE_MODEL=${PLEBIAN_OS_INSTALL_VOICE_MODEL:-} (expected 0/1)" >&2
            exit 1
            ;;
    esac

    # Legacy voice pins alone do not carry the content-policy artifact
    # required for release admission. Keep this voice-interface validation;
    # mandatory default-model delivery is also checked independently below.
    if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] \
            && release_requires_voice_carrier \
            && ! validate_voice_compliance_carrier; then
        echo "Plebian-OS ${PLEBIAN_OS_VERSION:-unknown} release mode refuses PLEBIAN_OS_INSTALL_VOICE_MODEL=1 until an accepted F100 compliance-carrier interface and receipt are present" >&2
        exit 1
    fi

    local key missing=()
    for key in \
        KILIX_VOICE_REF KILIX_VOICE_LIB_VERSION KILIX_VOICE_LIB_URL \
        KILIX_VOICE_LIB_SHA256 KILIX_VOICE_MODEL_URL \
        KILIX_VOICE_MODEL_SHA256; do
        [ -n "${!key:-}" ] || missing+=("$key")
    done
    [ "${#missing[@]}" -eq 0 ] || {
        printf 'PLEBIAN_OS_INSTALL_VOICE_MODEL=1 requires pinned values for: %s\n' \
            "${missing[*]}" >&2
        exit 1
    }
    is_hex_len "$KILIX_VOICE_REF" 40 \
        || { echo "release mode requires KILIX_VOICE_REF to be a full 40-character commit SHA" >&2; exit 1; }
    [[ "$KILIX_VOICE_LIB_VERSION" =~ ^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$ ]] \
        || { echo "invalid KILIX_VOICE_LIB_VERSION=$KILIX_VOICE_LIB_VERSION" >&2; exit 1; }
    case "$KILIX_VOICE_LIB_URL" in
        https://*) ;;
        *) echo "release mode requires an HTTPS KILIX_VOICE_LIB_URL" >&2; exit 1 ;;
    esac
    case "$KILIX_VOICE_MODEL_URL" in
        https://*) ;;
        *) echo "release mode requires an HTTPS KILIX_VOICE_MODEL_URL" >&2; exit 1 ;;
    esac
    for key in KILIX_VOICE_LIB_SHA256 KILIX_VOICE_MODEL_SHA256; do
        is_hex_len "${!key}" 64 \
            || { echo "release mode requires a 64-character $key" >&2; exit 1; }
    done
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

# Every image built here carries the default-model archive. Optional voice
# advertisement must not provide a way around its release acceptance.
validate_default_model_release_closure() {
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] || return 0
    validate_voice_compliance_carrier || {
        echo "release mode refuses the mandatory default-model bundle without an accepted compliance carrier and receipt" >&2
        return 1
    }
}

validate_waydroid_release_closure() {
    local enabled="${PLEBIAN_OS_INSTALL_WAYDROID:-0}"
    case "$enabled" in
        0)
            [ -z "${PLEBIAN_OS_WAYDROID_CLOSURE_SHA256:-}" ] \
                || { echo "Waydroid closure hash is set while installation is disabled" >&2; exit 1; }
            ;;
        1)
            [[ "${PLEBIAN_OS_WAYDROID_CLOSURE_SHA256:-}" =~ ^[0-9a-f]{64}$ ]] \
                || { echo "PLEBIAN_OS_INSTALL_WAYDROID=1 requires a lowercase PLEBIAN_OS_WAYDROID_CLOSURE_SHA256" >&2; exit 1; }
            local closure="$HERE/provision/waydroid-closure.env" actual
            [ -f "$closure" ] && [ ! -L "$closure" ] \
                || { echo "Waydroid runtime closure is missing or unsafe" >&2; exit 1; }
            actual="$(sha256sum "$closure" | awk '{print $1}')"
            [ "$actual" = "$PLEBIAN_OS_WAYDROID_CLOSURE_SHA256" ] \
                || { echo "Waydroid runtime closure checksum mismatch" >&2; exit 1; }
            ;;
        *) echo "invalid PLEBIAN_OS_INSTALL_WAYDROID=$enabled (expected 0/1)" >&2; exit 1 ;;
    esac
}

validate_uv_release_closure() {
    case "${PLEBIAN_OS_INSTALL_UV:-0}" in
        0) return 0 ;;
        1) ;;
        *)
            echo "invalid PLEBIAN_OS_INSTALL_UV=${PLEBIAN_OS_INSTALL_UV:-} (expected 0/1)" >&2
            exit 1
            ;;
    esac
    [[ "${PLEBIAN_OS_UV_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || { echo "release mode requires an exact PLEBIAN_OS_UV_VERSION when uv is enabled" >&2; exit 1; }
    is_hex_len "${PLEBIAN_OS_UV_INSTALLER_SHA256:-}" 64 \
        || { echo "release mode requires a 64-character PLEBIAN_OS_UV_INSTALLER_SHA256 when uv is enabled" >&2; exit 1; }
    if release_requires_f120_roots; then
        [[ "${PLEBIAN_OS_UV_INSTALLER_MAX_BYTES:-}" =~ ^[1-9][0-9]*$ ]] \
            || { echo "release mode requires a positive PLEBIAN_OS_UV_INSTALLER_MAX_BYTES when uv is enabled" >&2; exit 1; }
    fi
}

release_requires_f120_roots() {
    [ "${PLEBIAN_OS_VERSION:-}" = 0.2.1 ]
}

release_requires_secrets_root() {
    [ "${PLEBIAN_OS_VERSION:-}" = 0.2.3 ]
}

validate_kilix_secrets_release_root() {
    release_requires_secrets_root || return 0
    local key
    for key in KILIX_SECRETS_REPO KILIX_SECRETS_REF; do
        [ -n "${!key:-}" ] || {
            echo "PLEBIAN_OS_RELEASE_MODE=1 requires a pinned $key" >&2
            exit 1
        }
    done
    is_hex_len "${KILIX_SECRETS_REF}" 40 || {
        echo "release mode requires KILIX_SECRETS_REF to be a full 40-character lowercase commit SHA" >&2
        exit 1
    }
    [ "$KILIX_SECRETS_REPO" = https://github.com/itsmygithubacct/kilix-secrets.git ] \
        || { echo "release mode requires the canonical KILIX_SECRETS_REPO" >&2; exit 1; }
    [ -n "${KILIX_SECRETS_BRANCH+x}" ] && [ -z "${KILIX_SECRETS_BRANCH}" ] || {
        echo "release mode requires KILIX_SECRETS_BRANCH to be declared and empty" >&2
        exit 1
    }
}

# The 0.2.3 and 0.2.4 images carry the pinned Neuronte faces.
release_requires_neuronte() {
    case "${PLEBIAN_OS_VERSION:-}" in
        0.2.3|0.2.4) return 0 ;;
        *) return 1 ;;
    esac
}

validate_neuronte_release_root() {
    release_requires_neuronte || return 0
    local key
    for key in NEURONTE_REPO NEURONTE_REF; do
        [ -n "${!key:-}" ] || {
            echo "PLEBIAN_OS_RELEASE_MODE=1 requires a pinned $key" >&2
            exit 1
        }
    done
    is_hex_len "${NEURONTE_REF}" 40 || {
        echo "release mode requires NEURONTE_REF to be a full 40-character lowercase commit SHA" >&2
        exit 1
    }
    [ "$NEURONTE_REPO" = https://github.com/itsmygithubacct/neuronte-v2.git ] \
        || { echo "release mode requires the canonical NEURONTE_REPO" >&2; exit 1; }
}

validate_f120_release_roots() {
    release_requires_f120_roots || return 0
    local key missing=()
    for key in KILIX_SYSTEM_MONITOR_REPO KILIX_SYSTEM_MONITOR_REF \
        KILIX_DESKTOP_SDK_REPO KILIX_DESKTOP_SDK_REF \
        KILIX_ICEWM_REPO KILIX_ICEWM_REF \
        KILIX_MEDIA_SDK_REPO KILIX_MEDIA_SDK_REF \
        KILIX_WAYDROID_REPO KILIX_WAYDROID_REF; do
        [ -n "${!key:-}" ] || missing+=("$key")
    done
    [ "${#missing[@]}" -eq 0 ] || {
        printf 'PLEBIAN_OS_RELEASE_MODE=1 requires pinned values for: %s\n' "${missing[*]}" >&2
        exit 1
    }
    for key in KILIX_SYSTEM_MONITOR_REF KILIX_DESKTOP_SDK_REF \
        KILIX_ICEWM_REF KILIX_MEDIA_SDK_REF KILIX_WAYDROID_REF; do
        is_hex_len "${!key}" 40 || {
            echo "release mode requires $key to be a full 40-character lowercase commit SHA" >&2
            exit 1
        }
    done
    [ "$KILIX_SYSTEM_MONITOR_REPO" = https://github.com/itsmygithubacct/kilix-system-monitor.git ] \
        || { echo "release mode requires the canonical KILIX_SYSTEM_MONITOR_REPO" >&2; exit 1; }
    [ "$KILIX_DESKTOP_SDK_REPO" = https://github.com/itsmygithubacct/kilix-desktop-sdk.git ] \
        || { echo "release mode requires the canonical KILIX_DESKTOP_SDK_REPO" >&2; exit 1; }
    [ "$KILIX_ICEWM_REPO" = https://github.com/itsmygithubacct/kilix-icewm.git ] \
        || { echo "release mode requires the canonical KILIX_ICEWM_REPO" >&2; exit 1; }
    [ "$KILIX_MEDIA_SDK_REPO" = https://github.com/itsmygithubacct/kilix-media-sdk.git ] \
        || { echo "release mode requires the canonical KILIX_MEDIA_SDK_REPO" >&2; exit 1; }
    [ "$KILIX_WAYDROID_REPO" = https://github.com/itsmygithubacct/kilix-waydroid.git ] \
        || { echo "release mode requires the canonical KILIX_WAYDROID_REPO" >&2; exit 1; }
    for key in KILIX_SYSTEM_MONITOR_BRANCH KILIX_DESKTOP_SDK_BRANCH \
        KILIX_ICEWM_BRANCH KILIX_MEDIA_SDK_BRANCH KILIX_WAYDROID_BRANCH; do
        [ -n "${!key+x}" ] && [ -z "${!key}" ] || {
            echo "release mode requires $key to be declared and empty" >&2
            exit 1
        }
    done
}

# Resolve the same source identity that the installed machine will fetch.
# Release metadata retains the local tag, whose HEAD binding is checked by
# release_preflight; firstboot uses the exact commit, publishable before tags.
firstboot_source_ref() {
    local key="$1"
    if [ "$key" = PLEBIAN_OS_REF ] && [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        git -C "$HERE" rev-parse HEAD 2>/dev/null \
            || { echo "could not resolve release checkout commit" >&2; return 1; }
    else
        printf '%s\n' "${!key:-}"
    fi
}

# The release tag this image is built from and its tag object, as
# "<tag> <object>", for the installed closure to record. Only a release build
# whose PLEBIAN_OS_REF is a stable or numbered candidate tag of its own VERSION
# has one; release_preflight has already bound that tag to HEAD. Any other build
# prints nothing and the installed machine records no tag.
firstboot_release_identity() {
    local tag="${PLEBIAN_OS_REF:-}" version="${PLEBIAN_OS_VERSION:-}" suffix object
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] || return 0
    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] || return 0
    if [ "$tag" != "v$version" ]; then
        suffix="${tag#"v$version-rc"}"
        [ "$suffix" != "$tag" ] && [[ "$suffix" =~ ^[1-9][0-9]*$ ]] || return 0
    fi
    object="$(git -C "$HERE" rev-parse --verify --quiet "refs/tags/$tag" 2>/dev/null)" \
        && [[ "$object" =~ ^[0-9a-f]{40}$ ]] \
        || { echo "release tag $tag does not resolve to a local tag object" >&2; return 1; }
    [ "$(git -C "$HERE" rev-parse --verify "$object^{commit}" 2>/dev/null)" \
        = "$(git -C "$HERE" rev-parse HEAD 2>/dev/null)" ] \
        || { echo "release tag $tag does not name the checked-out commit" >&2; return 1; }
    printf '%s %s\n' "$tag" "$object"
}

# Run before fetch_netinst or mkdir: a release build must verify its immutable
# closure and checkout before it causes any cache/output filesystem changes.
# Every ref in the closure is fetched from its remote by the *installed*
# machine at first boot, never from this build host.  A ref that resolves here
# and not there produces media that installs, boots, and then fails
# provisioning on every machine it touches -- the worst possible place to learn
# a ref was wrong, and invisible to anyone who only watches the build.
#
# This is not hypothetical.  PLEBIAN_OS_REF was written as `v0.2.1` before that
# tag existed.  The resolution check in release_preflight is real but runs only
# under PLEBIAN_OS_RELEASE_MODE=1 and only against the local checkout, so a
# prerelease image shipped carrying it.  First boot retried the clone three
# times, gave up, and the installed machine came up as a stock Debian desktop
# with none of the product on it.
#
# Refuse the build instead.  PLEBIAN_OS_SKIP_REMOTE_REF_CHECK=1 exists for a
# deliberately offline build and disables the only check that looks at what the
# target will actually see; it says so out loud when used.
# A pinned ref can resolve perfectly while a submodule commit recorded UNDER it
# has been orphaned by a rewrite in that submodule's own repository. The upgrade
# then fails at `git submodule update`, on a release whose refs all checked out
# clean. Observed 2026-09-01: kitty-frame-presenter had dropped a gitlink that
# three Kilix ancestors still named, and the 0.1.9 -> 0.2.0 upgrade failed and
# rolled back. Check the gitlinks the release will actually initialize.
validate_release_submodule_gitlinks_resolve() {
    if [ "${PLEBIAN_OS_SKIP_REMOTE_REF_CHECK:-0}" = 1 ]; then
        echo "WARNING: PLEBIAN_OS_SKIP_REMOTE_REF_CHECK=1 - not verifying submodule gitlinks" >&2
        return 0
    fi
    local ref_key repo_key ref repo probe mods sub_path sub_url gl inner
    local -a unresolved=()
    for ref_key in $(compgen -v | grep -E '_REF$' | sort); do
        repo_key="${ref_key%_REF}_REPO"
        ref="$(firstboot_source_ref "$ref_key")" || exit 1
        repo="${!repo_key:-}"
        [ -n "$ref" ] && [ -n "$repo" ] || continue
        probe="$(mktemp -d)"
        if ! { git init -q "$probe" >/dev/null 2>&1             && GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true timeout 120 git -C "$probe" fetch -q --depth 1 "$repo" "$ref" >/dev/null 2>&1; }; then
            # Unfetchable refs are already reported by the ref check above; this
            # function must not double-report them as gitlink failures.
            rm -rf "$probe"
            continue
        fi
        mods="$probe/.gitmodules.probe"
        git -C "$probe" show 'FETCH_HEAD:.gitmodules' >"$mods" 2>/dev/null || { rm -rf "$probe"; continue; }
        while read -r _mode _type gl sub_path; do
            [ "$_type" = commit ] || continue
            sub_url="$(git config -f "$mods" --get "submodule.$sub_path.url" 2>/dev/null || true)"
            [ -n "$sub_url" ] || continue
            case "$sub_url" in https://*) ;; *) continue ;; esac
            inner="$(mktemp -d)"
            # Fast path: fetch-by-SHA, which our own repositories allow.
            if { git init -q "$inner" >/dev/null 2>&1 \
                && GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true timeout 60 git -C "$inner" fetch -q --depth 1 "$sub_url" "$gl" >/dev/null 2>&1; }; then
                rm -rf "$inner"
                continue
            fi
            rm -rf "$inner"
            # A refusal above says NOTHING about whether the commit exists:
            # GitHub rejects fetch-by-SHA unless a repository enables
            # uploadpack.allowReachableSHA1InWant, which most third-party
            # repositories do not. Treating that as "missing" reports healthy
            # submodules as broken -- it failed the 0.2.1 build on icewm, whose
            # gitlink was present all along. Fall back to a blobless mirror:
            # credential-free, carries every commit, and answers the question
            # actually being asked.
            inner="$(mktemp -d)"
            if ! { GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true timeout 300 \
                    git clone -q --filter=blob:none --bare "$sub_url" "$inner/m.git" >/dev/null 2>&1 \
                && git -C "$inner/m.git" cat-file -e "$gl^{commit}" >/dev/null 2>&1; }; then
                unresolved+=("$ref_key -> $sub_path gitlink ${gl:0:12} is not present in $sub_url")
            fi
            rm -rf "$inner"
        done < <(git -C "$probe" ls-tree -r FETCH_HEAD)
        rm -rf "$probe"
    done
    [ "${#unresolved[@]}" -eq 0 ] || {
        echo "closure submodule gitlinks do not resolve on their remotes:" >&2
        printf '  %s\n' "${unresolved[@]}" >&2
        exit 1
    }
    echo "    submodule gitlinks: every pinned closure gitlink is fetchable"
}

validate_release_refs_resolve_on_their_remotes() {
    if [ "${PLEBIAN_OS_SKIP_REMOTE_REF_CHECK:-0}" = 1 ]; then
        echo "WARNING: PLEBIAN_OS_SKIP_REMOTE_REF_CHECK=1 - not verifying that closure refs resolve on their remotes" >&2
        return 0
    fi
    local ref_key repo_key ref repo probe
    local -a unresolved=()
    for ref_key in $(compgen -v | grep -E '_REF$' | sort); do
        repo_key="${ref_key%_REF}_REPO"
        ref="$(firstboot_source_ref "$ref_key")" || exit 1
        repo="${!repo_key:-}"
        # A ref with no repository beside it is resolved by something other
        # than a clone; this check has nothing to say about it.
        [ -n "$ref" ] && [ -n "$repo" ] || continue
        if git ls-remote --exit-code "$repo" "$ref" >/dev/null 2>&1; then
            continue
        fi
        if is_hex_len "$ref" 40; then
            # ls-remote lists tips only, so a SHA that is merely an ancestor
            # looks missing.  Ask the remote to hand it over before believing
            # that; --depth 1 keeps it cheap.
            probe="$(mktemp -d)"
            if git init -q "$probe" >/dev/null 2>&1 \
                && git -C "$probe" fetch -q --depth 1 "$repo" "$ref" >/dev/null 2>&1; then
                rm -rf "$probe"
                continue
            fi
            rm -rf "$probe"
            unresolved+=("$ref_key=$ref is not fetchable from $repo")
        else
            unresolved+=("$ref_key=$ref does not exist on $repo")
        fi
    done
    [ "${#unresolved[@]}" -eq 0 ] || {
        echo "closure refs do not resolve on their remotes:" >&2
        printf '  %s\n' "${unresolved[@]}" >&2
        echo "the installed machine fetches these at first boot; media built now would fail provisioning" >&2
        exit 1
    }
}

validate_debian_go_selection() {
    local debian="${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}" files=""
    files="${PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE:-}${PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES:-}${PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256:-}"
    files+="${PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE:-}${PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES:-}${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:-}"
    files+="${PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT:-}${PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL:-}"
    if [ -z "$debian" ]; then
        [ -z "$files" ] || {
            echo "Debian Go package file pins require PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION" >&2
            return 1
        }
        return 0
    fi
    [[ "$debian" =~ ^1\.27\.[0-9]+-[0-9]+~bpo13\+[0-9]+$ ]] \
        && [[ "$debian" == "${PLEBIAN_OS_KILIX_GO_VERSION#go}-"* ]] \
        && [ -z "${PLEBIAN_OS_APT_SNAPSHOT:-}" ] || {
            echo "Debian Go requires matching compiler/package pins and live trixie-backports" >&2
            return 1
        }
    # The backports suite keeps only its current upload. A release pins the
    # exact files and where the same bytes stay available once it moves on.
    [ -n "$files" ] || [ "${PLEBIAN_OS_RELEASE_MODE:-0}" != 1 ] || {
        echo "release mode requires Debian Go package file pins (PLEBIAN_OS_KILIX_GO_DEB_*)" >&2
        return 1
    }
    [ -n "$files" ] || return 0
    [ "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE:-}" = "golang-1.27-go_${debian}_amd64.deb" ] \
        && [ "${PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE:-}" = "golang-1.27-src_${debian}_all.deb" ] \
        && [[ "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES:-}" =~ ^[1-9][0-9]{0,9}$ ]] \
        && [[ "${PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES:-}" =~ ^[1-9][0-9]{0,9}$ ]] \
        && [[ "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256:-}" =~ ^[0-9a-f]{64}$ ]] \
        && [[ "${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:-}" =~ ^[0-9a-f]{64}$ ]] \
        && [[ "${PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT:-}" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] \
        && [[ "${PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL:-}" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~%+-]+)*$ ]] || {
            echo "Debian Go package file pins are incomplete or malformed (PLEBIAN_OS_KILIX_GO_DEB_*)" >&2
            return 1
        }
}

release_preflight() {
    validate_debian_go_selection || exit 1
    validate_qt_release_closure "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" "${PLEBIAN_OS_RELEASE_MODE:-0}" || return 1
    validate_mpv_release_closure || return 1
    validate_native_release_closure "${PLEBIAN_OS_RELEASE:-${PLEBIAN_OS_VERSION:-}}" \
        "${PLEBIAN_OS_RELEASE_MODE:-0}" || exit 1
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] || return 0
    local key missing=() actual_commit expected_commit
    for key in \
        PLEBIAN_OS_REF PLEBIAN_OS_NETINST_URL PLEBIAN_OS_NETINST_SHA256 \
        PLEB_REF KILIX_REF KILIX95_REF \
        KILIX_PREBUILT_VERSION KILIX_PREBUILT_SHA256 \
        PLEBIAN_OS_KILIX_GO_VERSION PLEBIAN_OS_KILIX_GO_SHA256_AMD64 \
        PLEBIAN_OS_KILIX_GO_SHA256_ARM64; do
        if [[ "$key" == PLEBIAN_OS_KILIX_GO_SHA256_* ]] && [ -n "${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}" ]; then continue; fi
        [ -n "${!key:-}" ] || missing+=("$key")
    done
    if [ "${PLEBIAN_OS_INSTALL_UV:-0}" = 1 ]; then
        for key in PLEBIAN_OS_UV_VERSION PLEBIAN_OS_UV_INSTALLER_SHA256; do
            [ -n "${!key:-}" ] || missing+=("$key")
        done
    fi
    [ "${#missing[@]}" -eq 0 ] || {
        printf 'PLEBIAN_OS_RELEASE_MODE=1 requires pinned values for: %s\n' "${missing[*]}" >&2
        exit 1
    }
    validate_uv_release_closure
    validate_f120_release_roots
    validate_kilix_secrets_release_root
    validate_neuronte_release_root
    validate_voice_release_closure
    validate_waydroid_release_closure
    # A publishable image always uses the interactive identity profile. Secrets
    # and identity selectors belong only to the separately labelled VM/CI
    # derivative and must not be smuggled into a release through ambient state.
    for key in IMAGE_PASSWORD RANDOM_PASSWORD PLEBIAN_OS_USER \
        PLEBIAN_OS_TARGET_SOURCE_HOME PLEBIAN_OS_TARGET_GPU_TERMINAL_HOME; do
        [ -z "${!key:-}" ] || {
            echo "release artifacts refuse $key (identity/credential input)" >&2
            exit 1
        }
    done
    for key in PLEBIAN_OS_SSH_ENABLED PLEBIAN_OS_AUTOBOOT PLEBIAN_OS_UNATTENDED_DISK; do
        [ "${!key:-0}" != 1 ] || {
            echo "release artifacts refuse $key=1 (network/default-credential or unattended-erase risk)" >&2
            exit 1
        }
    done
    for key in PLEB_REF KILIX_REF KILIX95_REF; do
        is_hex_len "${!key}" 40 || {
            echo "release mode requires $key to be a full 40-character commit SHA" >&2
            exit 1
        }
    done
    for key in PLEBIAN_OS_NETINST_SHA256 KILIX_PREBUILT_SHA256 \
        PLEBIAN_OS_KILIX_GO_SHA256_AMD64 PLEBIAN_OS_KILIX_GO_SHA256_ARM64; do
        if [[ "$key" == PLEBIAN_OS_KILIX_GO_SHA256_* ]] && [ -n "${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}" ]; then continue; fi
        is_hex_len "${!key}" 64 || { echo "release mode requires a 64-character $key" >&2; exit 1; }
    done
    case "${PLEBIAN_OS_APT_SNAPSHOT-unset}" in
        '') ;; # Explicit live Debian sources, including security updates.
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z|\
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
        *) echo "invalid PLEBIAN_OS_APT_SNAPSHOT=${PLEBIAN_OS_APT_SNAPSHOT-unset}" >&2; exit 1 ;;
    esac
    actual_commit="$(git -C "$HERE" rev-parse HEAD 2>/dev/null || true)"
    expected_commit="$(git -C "$HERE" rev-parse "${PLEBIAN_OS_REF}^{commit}" 2>/dev/null || true)"
    [ -n "$expected_commit" ] && [ "$actual_commit" = "$expected_commit" ] || {
        echo "release checkout mismatch: HEAD=$actual_commit; PLEBIAN_OS_REF=$PLEBIAN_OS_REF must resolve to it" >&2
        exit 1
    }
    [ -z "$(git -C "$HERE" status --porcelain --untracked-files=normal 2>/dev/null)" ] \
        || { echo "release mode refuses a dirty Plebian-OS checkout" >&2; exit 1; }
}
release_preflight
validate_release_refs_resolve_on_their_remotes
validate_release_submodule_gitlinks_resolve

SRC_ISO="${1:-}"
resolve_ollama_carrier() {
    local argument="${1:-}" configured="${PLEBIAN_OS_OLLAMA_CARRIER:-}"
    local argument_real="" configured_real=""
    # NUL-delimited readlink keeps a name that ends in a newline. Command
    # substitution would strip those bytes before the file test.
    if [ -n "$argument" ]; then
        argument_real=""
        IFS= read -r -d '' argument_real < <(readlink -f -z -- "$argument" 2>/dev/null) || true
        [ -n "$argument_real" ] && [ -f "$argument_real" ] \
            || { echo "Ollama carrier argument 3 is missing or is not a regular file" >&2; exit 1; }
    fi
    if [ -n "$configured" ]; then
        configured_real=""
        IFS= read -r -d '' configured_real < <(readlink -f -z -- "$configured" 2>/dev/null) || true
        [ -n "$configured_real" ] && [ -f "$configured_real" ] \
            || { echo "PLEBIAN_OS_OLLAMA_CARRIER is missing or is not a regular file" >&2; exit 1; }
    fi
    if [ -n "$argument_real" ] && [ -n "$configured_real" ] \
            && [ "$argument_real" != "$configured_real" ]; then
        echo "Ollama carrier argument 3 and PLEBIAN_OS_OLLAMA_CARRIER resolve to different files" >&2
        exit 1
    fi
    OLLAMA_CARRIER="${argument_real:-$configured_real}"
}
resolve_ollama_carrier "${3:-}"
DEFAULT_MODELS_BUNDLE="${PLEBIAN_OS_DEFAULT_MODELS_BUNDLE:-}"
[ -n "$DEFAULT_MODELS_BUNDLE" ] || {
    echo "PLEBIAN_OS_DEFAULT_MODELS_BUNDLE must name the release's default model archive" >&2
    exit 1
}
validate_default_model_release_closure
python3 "$HERE/provision/install-default-models.py" --verify-only --archive "$DEFAULT_MODELS_BUNDLE"
# The Kilix Ask command model (LFM2) is a first-use download from 0.2.3: the
# image does not carry its archive, so the build neither needs nor copies one.
[ -z "${PLEBIAN_OS_COMMAND_MODEL_BUNDLE:-}" ] || {
    echo "PLEBIAN_OS_COMMAND_MODEL_BUNDLE is retired: the command model is a first-use download and is not put on the image" >&2
    exit 1
}
python3 "$HERE/provision/install-image-models.py" --verify-only \
    --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz"
# Demucs htdemucs_6s ships in the image with Meta's MIT text beside it (owner
# decision 2026-11-08). A supplied archive is checked here; without one the
# build writes it from Meta's pinned weights file once the work tree exists.
DEMUCS_MODEL_BUNDLE="${PLEBIAN_OS_DEMUCS_MODEL_BUNDLE:-}"
if [ -n "$DEMUCS_MODEL_BUNDLE" ]; then
    python3 "$HERE/provision/install-image-models.py" --verify-only \
        --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
        --demucs "$DEMUCS_MODEL_BUNDLE"
fi
# Paradee 8M is the fresh-install system voice (owner decision 2026-11-10).
# The image carries the ONNX, config.json, the spaCy wheel and their licence
# texts. A supplied pair is checked here; without one the build fetches the
# pinned files once the work tree exists. Provision does not download them.
PARADEE_MODEL_BUNDLE="${PLEBIAN_OS_PARADEE_MODEL_BUNDLE:-}"
SPACY_MODEL_BUNDLE="${PLEBIAN_OS_SPACY_MODEL_BUNDLE:-}"
if [ -n "$PARADEE_MODEL_BUNDLE" ] || [ -n "$SPACY_MODEL_BUNDLE" ]; then
    [ -n "$PARADEE_MODEL_BUNDLE" ] && [ -n "$SPACY_MODEL_BUNDLE" ] || {
        echo "Paradee and en_core_web_sm image archives must be supplied together" >&2
        exit 1
    }
    python3 "$HERE/provision/install-image-models.py" --verify-only \
        --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
        --paradee "$PARADEE_MODEL_BUNDLE" \
        --en-core-web-sm "$SPACY_MODEL_BUNDLE"
fi
# PDF Conversion's page OCR models, PaddlePaddle's PP-OCRv6 small detector and
# recogniser, ship in the image with the Apache-2.0 text (owner determination
# 2026-11-10). A supplied archive is checked here; without one the build fetches
# the pinned Hugging Face files once the work tree exists.
PP_OCR_DET_MODEL_BUNDLE="${PLEBIAN_OS_PP_OCR_DET_MODEL_BUNDLE:-}"
PP_OCR_REC_MODEL_BUNDLE="${PLEBIAN_OS_PP_OCR_REC_MODEL_BUNDLE:-}"
if [ -n "$PP_OCR_DET_MODEL_BUNDLE" ]; then
    python3 "$HERE/provision/install-image-models.py" --verify-only \
        --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
        --pp-ocrv6-small-det "$PP_OCR_DET_MODEL_BUNDLE"
fi
if [ -n "$PP_OCR_REC_MODEL_BUNDLE" ]; then
    python3 "$HERE/provision/install-image-models.py" --verify-only \
        --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
        --pp-ocrv6-small-rec "$PP_OCR_REC_MODEL_BUNDLE"
fi
default_iso_name=plebian-os-netinst-amd64.iso
if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
    [[ "$PLEBIAN_OS_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(\.[1-9][0-9]*)?$ ]] \
        || { echo "release ISO filename requires a semantic PLEBIAN_OS_VERSION" >&2; exit 1; }
    default_iso_name="plebian-os-$PLEBIAN_OS_VERSION-amd64.iso"
fi
OUT_ISO="${2:-$PLEBIAN_OS_ARTIFACTS/$default_iso_name}"
OUT_REAL="$(readlink -m "$OUT_ISO")"
[ ! -b "$OUT_REAL" ] || { echo "refusing to use a block device as ISO output: $OUT_REAL" >&2; exit 1; }
[ ! -d "$OUT_REAL" ] || { echo "ISO output is a directory: $OUT_REAL" >&2; exit 1; }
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

OLLAMA_MANIFEST="$HERE/releases/$PLEBIAN_OS_VERSION.env"
if ollama_carrier_required "$PLEBIAN_OS_VERSION"; then
    [ -n "$OLLAMA_CARRIER" ] \
        || { echo "Plebian-OS $PLEBIAN_OS_VERSION requires argument 3 or PLEBIAN_OS_OLLAMA_CARRIER" >&2; exit 1; }
    [ -f "$OLLAMA_CARRIER" ] && [ ! -L "$OLLAMA_CARRIER" ] \
        || { echo "Ollama carrier is missing or is not a regular file" >&2; exit 1; }
    python3 "$HERE/provision/plebian-os-install-kilix-ollama-runtime" \
        --manifest "$OLLAMA_MANIFEST" --expected-version "$PLEBIAN_OS_VERSION" \
        --verify-carrier "$OLLAMA_CARRIER"
    # Optional (0.2.2 names none). When present it is the one release asset an
    # upgraded machine without the runtime downloads; keep it the canonical one.
    if [ -n "${PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL:-}" ] \
        && ! [[ "$PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL" =~ ^https://github\.com/itsmygithubacct/plebian-os/releases/download/[A-Za-z0-9._-]+/ollama-(0\.32\.14-kilix-unix-vulkan-r1|0\.40\.16-kilix-unix-vulkan-amd64-r1)\.tar\.xz$ ]]; then
        echo "PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL must name the canonical Plebian-OS release asset" >&2
        exit 1
    fi
fi
if [ -z "$SRC_ISO" ]; then
    SRC_ISO="$(fetch_netinst)"           # auto-pull the Debian netinst
else
    [ -f "$SRC_ISO" ] || { echo "no such ISO: $SRC_ISO" >&2; exit 1; }
fi

SRC_REAL="$(readlink -f "$SRC_ISO")"
[ "$SRC_REAL" != "$OUT_REAL" ] || {
    echo "refusing to overwrite the source ISO: $SRC_REAL" >&2
    exit 1
}
OUT_ISO="$OUT_REAL"

verify_source_iso_pin() {
    local actual
    if [ -n "${PLEBIAN_OS_NETINST_SHA256:-}" ]; then
        actual="$(sha256sum "$SRC_ISO" | awk '{print $1}')"
        [ "$actual" = "$PLEBIAN_OS_NETINST_SHA256" ] || {
            echo "source ISO checksum mismatch:" >&2
            echo "  expected: $PLEBIAN_OS_NETINST_SHA256" >&2
            echo "  actual  : $actual" >&2
            exit 1
        }
    elif [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
        echo "PLEBIAN_OS_RELEASE_MODE=1 requires PLEBIAN_OS_NETINST_SHA256 for the source ISO" >&2
        exit 1
    fi
}
verify_source_iso_pin
mkdir -p "$(dirname "$OUT_REAL")"

# The preseed to bake in. Defaults to the repo's; a builder (e.g.
# build_vm_image.py) can point PLEBIAN_OS_PRESEED at a customized one to set the
# username/password/hostname and first-boot options per image.
if [ -n "${PLEBIAN_OS_PRESEED:-}" ]; then
    PRESEED_IS_CUSTOM=1
    PRESEED="$PLEBIAN_OS_PRESEED"
else
    PRESEED_IS_CUSTOM=0
    PRESEED="$HERE/preseed/preseed.cfg"
fi
[ -f "$PRESEED" ] || { echo "no such preseed: $PRESEED" >&2; exit 1; }
for deprecated_credential_key in IMAGE_PASSWORD RANDOM_PASSWORD; do
    [ -z "${!deprecated_credential_key+x}" ] || {
        echo "$deprecated_credential_key is no longer accepted; use a protected automated-preseed credential input" >&2
        exit 1
    }
done
[ "${PLEBIAN_OS_RELEASE_MODE:-0}" != 1 ] || [ "$PRESEED_IS_CUSTOM" = 0 ] || {
    echo "release artifacts refuse PLEBIAN_OS_PRESEED (automated identity profile)" >&2
    exit 1
}
# Release installs always move to live Debian security sources once their
# snapshot closure is recorded. This asks a non-release image, such as the
# instrumented acceptance derivative, to install that same apt policy.
case "${PLEBIAN_OS_LIVE_SECURITY_UPDATES:-0}" in 0|1) ;; *)
    echo "invalid PLEBIAN_OS_LIVE_SECURITY_UPDATES=${PLEBIAN_OS_LIVE_SECURITY_UPDATES} (expected 0/1)" >&2
    exit 1 ;;
esac

# Resolve the future guest's source/data layout independently from this build
# host's cache and scratch paths. Normal media has no identity yet, so it emits
# empty path fields for the provisioner to derive after Debian Installer records
# the selected user. Only a deliberately custom automated preseed may carry an
# identity and precomputed per-user paths.
resolve_target_layout() {
    local configured_user="${PLEBIAN_OS_USER:-}" preseed_user target_home key
    local fullname hostname crypted_count

    if [ "$PRESEED_IS_CUSTOM" = 0 ]; then
        PLEBIAN_OS_IDENTITY_PROFILE=interactive-v1
        for key in netcfg/get_hostname netcfg/hostname passwd/user-fullname passwd/username \
            passwd/user-password passwd/user-password-again \
            passwd/user-password-crypted user-setup/allow-password-weak; do
            ! grep -Eq "^[[:space:]]*d-i[[:space:]]+${key}[[:space:]]" "$PRESEED" || {
                echo "normal preseed must leave $key unanswered" >&2
                exit 1
            }
        done
        [ -z "$configured_user" ] || {
            echo "interactive identity profile refuses PLEBIAN_OS_USER" >&2
            exit 1
        }
        # Never inherit a live host session's per-user paths into normal media.
        for key in PLEBIAN_OS_USER PLEBIAN_OS_TARGET_SOURCE_HOME \
            PLEBIAN_OS_TARGET_GPU_TERMINAL_HOME GPU_TERMINAL_SOURCE_HOME \
            GPU_TERMINAL_HOME GPU_TERMINAL_SETTINGS_FILE PLEBIAN_OS_DIR \
            PLEB_DIR KILIX_DIR KILIX95_DIR KILIX_CAP_DIR \
            KILIX_TUI_UTILS_DIR KILIX_LAND_DESKTOP_DIR PLEB_STORAGE_HOME \
            PLEB_CONFIG_HOME PLEB_STATE_HOME PLEB_CACHE_HOME PLEB_SESSION_HOME \
            PLEB_DATA_HOME KILIX_STORAGE_HOME KILIX_CONFIG_HOME \
            KILIX_STATE_DIRECTORY KILIX_CACHE_HOME KILIX_SESSION_HOME \
            KILIX_BUILD_DIRECTORY KILIX_DATA_HOME KILIX_DESKTOP_DIR \
            KILIX_PREBUILT_HOME KILIX95_STORAGE_HOME KILIX95_CONFIG_HOME \
            KILIX95_STATE_HOME KILIX95_CACHE_HOME KILIX95_SESSION_HOME \
            KILIX95_DATA_HOME PLEBIAN_OS_STORAGE_HOME PLEBIAN_OS_SESSION_HOME; do
            printf -v "$key" '%s' ''
        done
        return 0
    fi

    PLEBIAN_OS_IDENTITY_PROFILE=automated-v1
    preseed_user="$(sed -n \
        's/^d-i[[:space:]]\+passwd\/username[[:space:]]\+string[[:space:]]\+\([^[:space:]]\+\)[[:space:]]*$/\1/p' \
        "$PRESEED" | tail -1)"
    fullname="$(sed -n \
        's/^d-i[[:space:]]\+passwd\/user-fullname[[:space:]]\+string[[:space:]]\+\(.*[^[:space:]]\)[[:space:]]*$/\1/p' \
        "$PRESEED" | tail -1)"
    hostname="$(sed -n \
        's/^d-i[[:space:]]\+netcfg\/get_hostname[[:space:]]\+string[[:space:]]\+\([^[:space:]]\+\)[[:space:]]*$/\1/p' \
        "$PRESEED" | tail -1)"
    crypted_count="$(grep -Ec \
        '^d-i[[:space:]]+passwd/user-password-crypted[[:space:]]+password[[:space:]]+[^[:space:]]+[[:space:]]*$' \
        "$PRESEED" || true)"
    [[ "$preseed_user" =~ ^[a-z][-a-z0-9_]{0,31}$ ]] \
        && [ "$preseed_user" != root ] || {
        echo "automated preseed requires one safe Debian regular username" >&2
        exit 1
    }
    [ -n "$fullname" ] || {
        echo "automated preseed requires passwd/user-fullname" >&2
        exit 1
    }
    [[ "$hostname" =~ ^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$ ]] || {
        echo "automated preseed requires one safe hostname label" >&2
        exit 1
    }
    [ "$crypted_count" = 1 ] || {
        echo "automated preseed requires exactly one crypted password answer" >&2
        exit 1
    }
    ! grep -Eq '^[[:space:]]*d-i[[:space:]]+passwd/user-password(-again)?[[:space:]]+password[[:space:]]' \
        "$PRESEED" || {
        echo "automated preseed refuses plaintext password answers" >&2
        exit 1
    }
    if [ -n "$configured_user" ] && [ "$configured_user" != "$preseed_user" ]; then
        echo "PLEBIAN_OS_USER=$configured_user disagrees with preseed target user $preseed_user" >&2
        exit 1
    fi
    PLEBIAN_OS_USER="$preseed_user"
    target_home="/home/$preseed_user"

    # Only target-prefixed variables may transport guest roots across the
    # host/guest boundary. The unprefixed names are commonly exported by a
    # developer's live Pleb session and must never leak into installed media.
    : "${PLEBIAN_OS_TARGET_SOURCE_HOME:=$target_home/.local/gpu_terminal/sources}"
    : "${PLEBIAN_OS_TARGET_GPU_TERMINAL_HOME:=$target_home/.local/gpu_terminal}"
    GPU_TERMINAL_SOURCE_HOME="$PLEBIAN_OS_TARGET_SOURCE_HOME"
    GPU_TERMINAL_HOME="$PLEBIAN_OS_TARGET_GPU_TERMINAL_HOME"
    GPU_TERMINAL_SETTINGS_FILE="$GPU_TERMINAL_HOME/settings.conf"
    PLEBIAN_OS_DIR="$GPU_TERMINAL_SOURCE_HOME/plebian-os"
    PLEB_DIR="$GPU_TERMINAL_SOURCE_HOME/pleb"
    KILIX_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix"
    KILIX95_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-95"
    KILIX_CAP_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-cap"
    KILIX_TUI_UTILS_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-tui-utils"
    KILIX_LAND_DESKTOP_DIR="$GPU_TERMINAL_SOURCE_HOME/kilix-desktops/kilix-land-desktop"
    PLEB_STORAGE_HOME="$GPU_TERMINAL_HOME/pleb"
    PLEB_CONFIG_HOME="$PLEB_STORAGE_HOME/config"
    PLEB_STATE_HOME="$PLEB_STORAGE_HOME/state"
    PLEB_CACHE_HOME="$PLEB_STORAGE_HOME/cache"
    PLEB_SESSION_HOME="$PLEB_STORAGE_HOME/session"
    PLEB_DATA_HOME="$PLEB_STORAGE_HOME/data"
    KILIX_STORAGE_HOME="$GPU_TERMINAL_HOME/kilix"
    KILIX_CONFIG_HOME="$KILIX_STORAGE_HOME/config"
    KILIX_STATE_DIRECTORY="$KILIX_STORAGE_HOME/state"
    KILIX_CACHE_HOME="$KILIX_STORAGE_HOME/cache"
    KILIX_SESSION_HOME="$KILIX_STORAGE_HOME/session"
    KILIX_BUILD_DIRECTORY="$KILIX_STORAGE_HOME/build"
    KILIX_DATA_HOME="$KILIX_STORAGE_HOME/data"
    KILIX_DESKTOP_DIR="$PLEB_DATA_HOME/desktop"
    KILIX_PREBUILT_HOME="$KILIX_STORAGE_HOME/prebuilt/kitty.app"
    KILIX95_STORAGE_HOME="$GPU_TERMINAL_HOME/kilix-95"
    KILIX95_CONFIG_HOME="$KILIX95_STORAGE_HOME/config"
    KILIX95_STATE_HOME="$KILIX95_STORAGE_HOME/state"
    KILIX95_CACHE_HOME="$KILIX95_STORAGE_HOME/cache"
    KILIX95_SESSION_HOME="$KILIX95_STORAGE_HOME/session"
    KILIX95_DATA_HOME="$KILIX95_STORAGE_HOME/data"
    PLEBIAN_OS_STORAGE_HOME="$GPU_TERMINAL_HOME/plebian-os"
    PLEBIAN_OS_SESSION_HOME="$PLEBIAN_OS_STORAGE_HOME/session"

    for key in PLEBIAN_OS_TARGET_SOURCE_HOME \
        PLEBIAN_OS_TARGET_GPU_TERMINAL_HOME GPU_TERMINAL_SOURCE_HOME \
        GPU_TERMINAL_HOME GPU_TERMINAL_SETTINGS_FILE \
        PLEBIAN_OS_STORAGE_HOME PLEBIAN_OS_SESSION_HOME \
        PLEBIAN_OS_DIR PLEB_DIR KILIX_DIR KILIX95_DIR KILIX_CAP_DIR \
        KILIX_TUI_UTILS_DIR KILIX_LAND_DESKTOP_DIR PLEB_STORAGE_HOME \
        PLEB_CONFIG_HOME PLEB_STATE_HOME PLEB_CACHE_HOME PLEB_SESSION_HOME \
        PLEB_DATA_HOME KILIX_STORAGE_HOME KILIX_CONFIG_HOME \
        KILIX_STATE_DIRECTORY KILIX_CACHE_HOME KILIX_SESSION_HOME \
        KILIX_BUILD_DIRECTORY KILIX_DATA_HOME KILIX_DESKTOP_DIR \
        KILIX_PREBUILT_HOME KILIX95_STORAGE_HOME KILIX95_CONFIG_HOME \
        KILIX95_STATE_HOME KILIX95_CACHE_HOME KILIX95_SESSION_HOME \
        KILIX95_DATA_HOME; do
        case "${!key}" in
            /*) ;;
            *) echo "target layout requires absolute $key: ${!key}" >&2; exit 1 ;;
        esac
    done
}
resolve_target_layout

manifest_kv() {
    printf '%s=%q\n' "$1" "$2"
}

env_kv() {
    local value="${2//\\/\\\\}"
    value="${value//\"/\\\"}"
    printf '%s="%s"\n' "$1" "$value"
}

release_mode_check() {
    validate_debian_go_selection || exit 1
    [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] || return 0
    local missing=()
    for key in \
        PLEBIAN_OS_REF PLEBIAN_OS_NETINST_URL PLEBIAN_OS_NETINST_SHA256 \
        PLEB_REF KILIX_REF KILIX95_REF \
        KILIX_PREBUILT_VERSION KILIX_PREBUILT_SHA256 \
        PLEBIAN_OS_KILIX_GO_VERSION \
        PLEBIAN_OS_KILIX_GO_SHA256_AMD64 \
        PLEBIAN_OS_KILIX_GO_SHA256_ARM64; do
        if [[ "$key" == PLEBIAN_OS_KILIX_GO_SHA256_* ]] && [ -n "${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}" ]; then continue; fi
        [ -n "${!key:-}" ] || missing+=("$key")
    done
    if [ "${PLEBIAN_OS_INSTALL_UV:-0}" = 1 ]; then
        for key in PLEBIAN_OS_UV_VERSION PLEBIAN_OS_UV_INSTALLER_SHA256; do
            [ -n "${!key:-}" ] || missing+=("$key")
        done
    fi
    if [ "${#missing[@]}" -gt 0 ]; then
        printf 'PLEBIAN_OS_RELEASE_MODE=1 requires pinned values for: %s\n' "${missing[*]}" >&2
        exit 1
    fi
    validate_uv_release_closure
    validate_f120_release_roots
    validate_kilix_secrets_release_root
    validate_neuronte_release_root
    validate_voice_release_closure
    case "${PLEBIAN_OS_APT_SNAPSHOT-unset}" in
        '') ;; # Explicit live Debian sources, including security updates.
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z|\
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
        *) echo "invalid PLEBIAN_OS_APT_SNAPSHOT=${PLEBIAN_OS_APT_SNAPSHOT-unset}" >&2; exit 1 ;;
    esac
    local actual_commit expected_commit
    actual_commit="$(git -C "$HERE" rev-parse HEAD 2>/dev/null || true)"
    expected_commit="$(git -C "$HERE" rev-parse "${PLEBIAN_OS_REF}^{commit}" 2>/dev/null || true)"
    [ -n "$expected_commit" ] || {
        echo "release ref PLEBIAN_OS_REF=$PLEBIAN_OS_REF does not resolve locally; finalize and tag before building" >&2
        exit 1
    }
    [ "$actual_commit" = "$expected_commit" ] || {
        echo "release checkout mismatch: HEAD=$actual_commit but PLEBIAN_OS_REF=$PLEBIAN_OS_REF resolves to $expected_commit" >&2
        exit 1
    }
    [ -z "$(git -C "$HERE" status --porcelain --untracked-files=normal 2>/dev/null)" ] || {
            echo "release mode refuses a dirty Plebian-OS checkout" >&2
            exit 1
        }
}

# Keep the original commit and licence. Kilix verifies a Git checkout at
# this ref even on its read-aloud-only path. A shallow archive is not a
# self-contained clone source. Never include tags or unrelated branches.
package_voice_source() {
    local out="$1" ref="$2" repo="$1/source.git" bundle="$1/kilix-voice.bundle"
    local url=https://github.com/itsmygithubacct/kilix-voice.git
    [[ "$ref" =~ ^[a-f0-9]{40}$ ]] || { echo "invalid Kilix Voice commit" >&2; exit 1; }
    mkdir "$out"
    git init -q --bare --template= "$repo"
    GIT_TERMINAL_PROMPT=0 GIT_ASKPASS=/bin/true timeout 120 \
        git -C "$repo" -c fetch.fsckObjects=true fetch -q --no-tags \
            --no-recurse-submodules "$url" "$ref:refs/heads/main"
    [ "$(git -C "$repo" rev-parse 'refs/heads/main^{commit}')" = "$ref" ] \
        && [ "$(git -C "$repo" rev-parse --is-shallow-repository)" = false ] \
        || { echo "incomplete Kilix Voice source for $ref" >&2; exit 1; }
    git -C "$repo" show "$ref:LICENSE" >"$out/LICENSE"
    test -s "$out/LICENSE"
    git -C "$repo" -c pack.threads=1 bundle create "$bundle" refs/heads/main
    git -C "$repo" bundle verify "$bundle" >/dev/null
    [ "$(git bundle list-heads "$bundle")" = "$ref refs/heads/main" ] \
        || { echo "unexpected Kilix Voice bundle refs" >&2; exit 1; }
}

write_build_info() {
    local out="$1" commit dirty iso_sha preseed_sha splash_sha banner_sha banner_dark_sha
    local desktop_wallpaper_sha lightdm_greeter_config_sha
    local installer_attribution_sha gpl2_license_sha
    commit="$(git -C "$HERE" rev-parse HEAD 2>/dev/null || true)"
    if [ -z "$(git -C "$HERE" status --porcelain --untracked-files=normal 2>/dev/null)" ]; then
        dirty=0
    else
        dirty=1
    fi
    iso_sha="$(sha256sum "$SRC_ISO" 2>/dev/null | awk '{print $1}')"
    preseed_sha="$(sha256sum "$PRESEED" 2>/dev/null | awk '{print $1}')"
    splash_sha="$(sha256sum "$INSTALLER_ASSETS/splash.png" | awk '{print $1}')"
    banner_sha="$(sha256sum "$INSTALLER_ASSETS/banner.png" | awk '{print $1}')"
    banner_dark_sha="$(sha256sum "$INSTALLER_ASSETS/banner-dark.png" | awk '{print $1}')"
    desktop_wallpaper_sha="$(sha256sum "$DESKTOP_WALLPAPER" | awk '{print $1}')"
    lightdm_greeter_config_sha="$(sha256sum "$LIGHTDM_GREETER_CONFIG" | awk '{print $1}')"
    installer_attribution_sha="$(sha256sum "$INSTALLER_ATTRIBUTION" | awk '{print $1}')"
    gpl2_license_sha="$(sha256sum "$GPL2_LICENSE" | awk '{print $1}')"
    {
        echo "# Generated by build/remaster-iso.sh. Sourced as shell by tools."
        manifest_kv PLEBIAN_OS_BUILD_TIME_UTC "$ISO_SOURCE_DATE_UTC"
        manifest_kv PLEBIAN_OS_VERSION "$PLEBIAN_OS_VERSION"
        manifest_kv PLEBIAN_OS_RELEASE "${PLEBIAN_OS_RELEASE:-}"
        manifest_kv PLEBIAN_OS_COMMIT "$commit"
        manifest_kv PLEBIAN_OS_DIRTY "$dirty"
        manifest_kv PLEBIAN_OS_ISO_VOLUME_ID "$PLEBIAN_OS_ISO_VOLUME_ID"
        manifest_kv PLEBIAN_OS_SOURCE_ISO "$(basename "$SRC_ISO")"
        manifest_kv PLEBIAN_OS_SOURCE_ISO_SHA256 "$iso_sha"
        manifest_kv PLEBIAN_OS_PRESEED_SHA256 "$preseed_sha"
        manifest_kv PLEBIAN_OS_INSTALLER_SPLASH_SHA256 "$splash_sha"
        manifest_kv PLEBIAN_OS_INSTALLER_BANNER_SHA256 "$banner_sha"
        manifest_kv PLEBIAN_OS_INSTALLER_BANNER_DARK_SHA256 "$banner_dark_sha"
        manifest_kv PLEBIAN_OS_DESKTOP_WALLPAPER_SHA256 "$desktop_wallpaper_sha"
        manifest_kv PLEBIAN_OS_LIGHTDM_GREETER_CONFIG_SHA256 "$lightdm_greeter_config_sha"
        manifest_kv PLEBIAN_OS_INSTALLER_ATTRIBUTION_SHA256 "$installer_attribution_sha"
        manifest_kv PLEBIAN_OS_GPL2_LICENSE_SHA256 "$gpl2_license_sha"
        manifest_kv PLEBIAN_OS_NETINST_URL "$PLEBIAN_OS_NETINST_URL"
        manifest_kv PLEBIAN_OS_NETINST_SHA256 "${PLEBIAN_OS_NETINST_SHA256:-}"
        # acceptance-release-iso.sh requires the artifact's build-info to record
        # EVERY key the release manifest declares. This one was declared from
        # 0.2.0 onward and never recorded, so every release ISO since has failed
        # that gate on a build input it does carry but does not state.
        manifest_kv PLEBIAN_OS_NETINST_MAX_BYTES "${PLEBIAN_OS_NETINST_MAX_BYTES:-}"
        manifest_kv PLEBIAN_OS_RELEASE_MODE "${PLEBIAN_OS_RELEASE_MODE:-0}"
        manifest_kv PLEBIAN_OS_NATIVE_DEB_URL "${PLEBIAN_OS_NATIVE_DEB_URL:-}"
        manifest_kv PLEBIAN_OS_NATIVE_DEB_SHA256 "${PLEBIAN_OS_NATIVE_DEB_SHA256:-}"
        manifest_kv PLEBIAN_OS_NATIVE_DEB_BYTES "${PLEBIAN_OS_NATIVE_DEB_BYTES:-}"
        manifest_kv PLEBIAN_OS_NATIVE_SOURCE_REF "${PLEBIAN_OS_NATIVE_SOURCE_REF:-}"
        manifest_kv PLEBIAN_OS_NATIVE_CONTENT_REF "${PLEBIAN_OS_NATIVE_CONTENT_REF:-}"
        manifest_kv PLEBIAN_OS_QT_RUNTIME_URL "${PLEBIAN_OS_QT_RUNTIME_URL:-}"
        manifest_kv PLEBIAN_OS_QT_RUNTIME_SHA256 "${PLEBIAN_OS_QT_RUNTIME_SHA256:-}"
        manifest_kv PLEBIAN_OS_QT_RUNTIME_BYTES "${PLEBIAN_OS_QT_RUNTIME_BYTES:-}"
        manifest_kv PLEBIAN_OS_MPV_URL "${PLEBIAN_OS_MPV_URL:-}"
        manifest_kv PLEBIAN_OS_MPV_SHA256 "${PLEBIAN_OS_MPV_SHA256:-}"
        manifest_kv PLEBIAN_OS_MPV_BYTES "${PLEBIAN_OS_MPV_BYTES:-}"
        manifest_kv PLEBIAN_OS_MPV_VERSION "${PLEBIAN_OS_MPV_VERSION:-}"
        manifest_kv PLEBIAN_OS_MPV_SOURCE_REF "${PLEBIAN_OS_MPV_SOURCE_REF:-}"
        manifest_kv PLEBIAN_OS_MPV_LAUNCHER_REF "${PLEBIAN_OS_MPV_LAUNCHER_REF:-}"
        manifest_kv PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES "${PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_BYTES:-}"
        manifest_kv PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256 "${PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_SHA256:-}"
        manifest_kv PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL "${PLEBIAN_OS_OLLAMA_RUNTIME_CARRIER_URL:-}"
        manifest_kv PLEBIAN_OS_APT_SNAPSHOT "${PLEBIAN_OS_APT_SNAPSHOT:-}"
        manifest_kv PLEBIAN_OS_DESKTOP "${PLEBIAN_OS_DESKTOP:-1}"
        manifest_kv PLEBIAN_OS_KIOSK "${PLEBIAN_OS_KIOSK:-0}"
        manifest_kv PLEBIAN_OS_IDENTITY_PROFILE "$PLEBIAN_OS_IDENTITY_PROFILE"
        manifest_kv PLEBIAN_OS_USER "${PLEBIAN_OS_USER:-}"
        manifest_kv PLEBIAN_OS_NOPASSWD_SUDO "${PLEBIAN_OS_NOPASSWD_SUDO:-0}"
        manifest_kv PLEBIAN_OS_LIVE_SECURITY_UPDATES "${PLEBIAN_OS_LIVE_SECURITY_UPDATES:-0}"
        manifest_kv PLEBIAN_OS_INSTALL_UV "${PLEBIAN_OS_INSTALL_UV:-0}"
        manifest_kv PLEBIAN_OS_INSTALL_VOICE_MODEL "${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}"
        # Record the portable manifest path, not the validator's host-local path.
        manifest_kv PLEBIAN_OS_VOICE_CARRIER_DIR "${VOICE_CARRIER_MANIFEST_DIR:-}"
        manifest_kv PLEBIAN_OS_VOICE_CARRIER_SHA256 "${PLEBIAN_OS_VOICE_CARRIER_SHA256:-}"
        manifest_kv PLEBIAN_OS_VOICE_CARRIER_RECEIPT_SHA256 "${PLEBIAN_OS_VOICE_CARRIER_RECEIPT_SHA256:-}"
        manifest_kv KILIX_LICENSE_REPO "${KILIX_LICENSE_REPO:-}"
        manifest_kv KILIX_LICENSE_BRANCH "${KILIX_LICENSE_BRANCH:-}"
        manifest_kv KILIX_LICENSE_REF "${KILIX_LICENSE_REF:-}"
        manifest_kv PLEBIAN_OS_VOICE_CARRIER_CONTENT_REF "${PLEBIAN_OS_VOICE_CARRIER_CONTENT_REF:-}"
        manifest_kv PLEBIAN_OS_INSTALL_WAYDROID "${PLEBIAN_OS_INSTALL_WAYDROID:-0}"
        manifest_kv PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 "${PLEBIAN_OS_WAYDROID_CLOSURE_SHA256:-}"
        manifest_kv PLEBIAN_OS_SSH_ENABLED "${PLEBIAN_OS_SSH_ENABLED:-0}"
        manifest_kv PLEBIAN_OS_AUTOBOOT "${PLEBIAN_OS_AUTOBOOT:-0}"
        manifest_kv PLEBIAN_OS_UNATTENDED_DISK "${PLEBIAN_OS_UNATTENDED_DISK:-0}"
        manifest_kv PLEBIAN_OS_UV_VERSION "${PLEBIAN_OS_UV_VERSION:-}"
        manifest_kv PLEBIAN_OS_UV_INSTALLER_SHA256 "${PLEBIAN_OS_UV_INSTALLER_SHA256:-}"
        manifest_kv PLEBIAN_OS_UV_INSTALLER_MAX_BYTES "${PLEBIAN_OS_UV_INSTALLER_MAX_BYTES:-}"
        manifest_kv GPU_TERMINAL_SOURCE_HOME "${GPU_TERMINAL_SOURCE_HOME:-}"
        manifest_kv GPU_TERMINAL_HOME "${GPU_TERMINAL_HOME:-}"
        manifest_kv GPU_TERMINAL_SETTINGS_FILE "${GPU_TERMINAL_SETTINGS_FILE:-}"
        manifest_kv PLEBIAN_OS_REPO "${PLEBIAN_OS_REPO:-https://github.com/itsmygithubacct/plebian-os.git}"
        manifest_kv PLEBIAN_OS_BRANCH "${PLEBIAN_OS_BRANCH:-}"
        manifest_kv PLEBIAN_OS_REF "${PLEBIAN_OS_REF:-}"
        manifest_kv PLEBIAN_OS_RELEASE_TAG "${BUILD_RELEASE_TAG:-}"
        manifest_kv PLEBIAN_OS_RELEASE_TAG_OBJECT "${BUILD_RELEASE_TAG_OBJECT:-}"
        manifest_kv PLEBIAN_OS_DIR "${PLEBIAN_OS_DIR:-}"
        manifest_kv PLEBIAN_OS_STORAGE_HOME "${PLEBIAN_OS_STORAGE_HOME:-}"
        manifest_kv PLEBIAN_OS_SESSION_HOME "${PLEBIAN_OS_SESSION_HOME:-}"
        manifest_kv PLEBIAN_OS_CDIMAGE "$PLEBIAN_OS_CDIMAGE"
        manifest_kv PLEB_REPO "${PLEB_REPO:-https://github.com/itsmygithubacct/pleb.git}"
        manifest_kv PLEB_BRANCH "${PLEB_BRANCH:-}"
        manifest_kv PLEB_REF "${PLEB_REF:-}"
        manifest_kv PLEB_DIR "${PLEB_DIR:-}"
        manifest_kv PLEB_STORAGE_HOME "${PLEB_STORAGE_HOME:-}"
        manifest_kv PLEB_CONFIG_HOME "${PLEB_CONFIG_HOME:-}"
        manifest_kv PLEB_STATE_HOME "${PLEB_STATE_HOME:-}"
        manifest_kv PLEB_CACHE_HOME "${PLEB_CACHE_HOME:-}"
        manifest_kv PLEB_SESSION_HOME "${PLEB_SESSION_HOME:-}"
        manifest_kv PLEB_DATA_HOME "${PLEB_DATA_HOME:-}"
        manifest_kv KILIX_REPO "${KILIX_REPO:-https://github.com/itsmygithubacct/kilix.git}"
        manifest_kv KILIX_BRANCH "${KILIX_BRANCH:-}"
        manifest_kv KILIX_REF "${KILIX_REF:-}"
        manifest_kv KILIX_PREBUILT_VERSION "${KILIX_PREBUILT_VERSION:-}"
        manifest_kv KILIX_PREBUILT_SHA256 "${KILIX_PREBUILT_SHA256:-}"
        manifest_kv KILIX_VOICE_REF "${KILIX_VOICE_REF:-}"
        if [ -n "${voice_bundle_sha256:-}" ]; then
            manifest_kv KILIX_VOICE_BUNDLE_SHA256 "$voice_bundle_sha256"
        fi
        manifest_kv KILIX_VOICE_LIB_VERSION "${KILIX_VOICE_LIB_VERSION:-}"
        manifest_kv KILIX_VOICE_LIB_URL "${KILIX_VOICE_LIB_URL:-}"
        manifest_kv KILIX_VOICE_LIB_SHA256 "${KILIX_VOICE_LIB_SHA256:-}"
        manifest_kv KILIX_VOICE_MODEL_URL "${KILIX_VOICE_MODEL_URL:-}"
        manifest_kv KILIX_VOICE_MODEL_SHA256 "${KILIX_VOICE_MODEL_SHA256:-}"
        manifest_kv PLEBIAN_OS_BUILD_KILIX_FORK "${PLEBIAN_OS_BUILD_KILIX_FORK:-1}"
        manifest_kv PLEBIAN_OS_KILIX_GO_MIN_VERSION "${PLEBIAN_OS_KILIX_GO_MIN_VERSION:-1.26}"
        manifest_kv PLEBIAN_OS_KILIX_GO_VERSION "${PLEBIAN_OS_KILIX_GO_VERSION:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION "${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_SHA256_AMD64 "${PLEBIAN_OS_KILIX_GO_SHA256_AMD64:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_SHA256_ARM64 "${PLEBIAN_OS_KILIX_GO_SHA256_ARM64:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE "${PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES "${PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256 "${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT "${PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT:-}"
        manifest_kv PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL "${PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL:-}"
        manifest_kv KILIX_DESKTOP_PROVIDER "${KILIX_DESKTOP_PROVIDER:-auto}"
        manifest_kv KILIX_DESKTOP_COMMAND "${KILIX_DESKTOP_COMMAND:-}"
        manifest_kv KILIX_DESKTOP_NAME "${KILIX_DESKTOP_NAME:-desktop}"
        manifest_kv KILIX_DESKTOP_FLAVOR "${KILIX_DESKTOP_FLAVOR:-95}"
        manifest_kv KILIX_RUN_ALIASES "${KILIX_RUN_ALIASES:-1}"
        manifest_kv KILIX_CAP_AUTO_INSTALL "${KILIX_CAP_AUTO_INSTALL:-1}"
        manifest_kv KILIX_CAP_DIR "${KILIX_CAP_DIR:-}"
        manifest_kv KILIX_CAP_REPO "${KILIX_CAP_REPO:-https://github.com/itsmygithubacct/kilix-cap.git}"
        manifest_kv KILIX_CAP_REF "${KILIX_CAP_REF:-}"
        manifest_kv KILIX_CAP_TRUST_EXISTING_CHECKOUT "${KILIX_CAP_TRUST_EXISTING_CHECKOUT:-0}"
        manifest_kv KILIX_CAP_ALLOW_MUTABLE_REF "${KILIX_CAP_ALLOW_MUTABLE_REF:-0}"
        manifest_kv KILIX_TUI_UTILS_AUTO_INSTALL "${KILIX_TUI_UTILS_AUTO_INSTALL:-1}"
        manifest_kv KILIX_TUI_UTILS_DIR "${KILIX_TUI_UTILS_DIR:-}"
        manifest_kv KILIX_TUI_UTILS_REPO "${KILIX_TUI_UTILS_REPO:-https://github.com/itsmygithubacct/kilix-tui-utils.git}"
        manifest_kv KILIX_TUI_UTILS_REF "${KILIX_TUI_UTILS_REF:-}"
        manifest_kv KILIX_CONTENT_REF "${KILIX_CONTENT_REF:-}"
        manifest_kv KILIX_NEEDLE_REF "${KILIX_NEEDLE_REF:-}"
        manifest_kv KILIX_ML_REF "${KILIX_ML_REF:-}"
        manifest_kv KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT "${KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT:-0}"
        manifest_kv KILIX_TUI_UTILS_ALLOW_MUTABLE_REF "${KILIX_TUI_UTILS_ALLOW_MUTABLE_REF:-0}"
        manifest_kv KILIX_LAND_DESKTOP_AUTO_INSTALL "${KILIX_LAND_DESKTOP_AUTO_INSTALL:-1}"
        manifest_kv KILIX_LAND_DESKTOP_DIR "${KILIX_LAND_DESKTOP_DIR:-}"
        manifest_kv KILIX_LAND_DESKTOP_REPO "${KILIX_LAND_DESKTOP_REPO:-https://github.com/itsmygithubacct/kilix-land-desktop.git}"
        manifest_kv KILIX_LAND_DESKTOP_REF "${KILIX_LAND_DESKTOP_REF:-}"
        manifest_kv KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT "${KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT:-0}"
        manifest_kv KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF "${KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF:-0}"
        manifest_kv KILIX_LAND_DESKTOP_ASSETS "${KILIX_LAND_DESKTOP_ASSETS:-}"
        manifest_kv KILIX_LAND_DESKTOP_CONFIG_HOME "${KILIX_LAND_DESKTOP_CONFIG_HOME:-}"
        manifest_kv KILIX_LAND_DESKTOP_EXTERNAL_APPS "${KILIX_LAND_DESKTOP_EXTERNAL_APPS:-}"
        manifest_kv KILIX_LAND_DESKTOP_AUDIO "${KILIX_LAND_DESKTOP_AUDIO:-}"
        manifest_kv KILIX95_REPO "${KILIX95_REPO:-https://github.com/itsmygithubacct/kilix-95.git}"
        manifest_kv KILIX95_BRANCH "${KILIX95_BRANCH:-}"
        manifest_kv KILIX95_REF "${KILIX95_REF:-}"
        manifest_kv KILIX_SYSTEM_MONITOR_REPO "${KILIX_SYSTEM_MONITOR_REPO:-}"
        manifest_kv KILIX_SYSTEM_MONITOR_BRANCH "${KILIX_SYSTEM_MONITOR_BRANCH:-}"
        manifest_kv KILIX_SYSTEM_MONITOR_REF "${KILIX_SYSTEM_MONITOR_REF:-}"
        manifest_kv KILIX_DESKTOP_SDK_REPO "${KILIX_DESKTOP_SDK_REPO:-}"
        manifest_kv KILIX_DESKTOP_SDK_BRANCH "${KILIX_DESKTOP_SDK_BRANCH:-}"
        manifest_kv KILIX_DESKTOP_SDK_REF "${KILIX_DESKTOP_SDK_REF:-}"
        manifest_kv KILIX_ICEWM_REPO "${KILIX_ICEWM_REPO:-}"
        manifest_kv KILIX_ICEWM_BRANCH "${KILIX_ICEWM_BRANCH:-}"
        manifest_kv KILIX_ICEWM_REF "${KILIX_ICEWM_REF:-}"
        manifest_kv KILIX_MEDIA_SDK_REPO "${KILIX_MEDIA_SDK_REPO:-}"
        manifest_kv KILIX_MEDIA_SDK_BRANCH "${KILIX_MEDIA_SDK_BRANCH:-}"
        manifest_kv KILIX_MEDIA_SDK_REF "${KILIX_MEDIA_SDK_REF:-}"
        manifest_kv KILIX_WAYDROID_REPO "${KILIX_WAYDROID_REPO:-}"
        manifest_kv KILIX_WAYDROID_BRANCH "${KILIX_WAYDROID_BRANCH:-}"
        manifest_kv KILIX_WAYDROID_REF "${KILIX_WAYDROID_REF:-}"
        manifest_kv KILIX_SECRETS_REPO "${KILIX_SECRETS_REPO:-}"
        manifest_kv KILIX_SECRETS_BRANCH "${KILIX_SECRETS_BRANCH:-}"
        manifest_kv KILIX_SECRETS_REF "${KILIX_SECRETS_REF:-}"
        manifest_kv NEURONTE_REPO "${NEURONTE_REPO:-}"
        manifest_kv NEURONTE_REF "${NEURONTE_REF:-}"
        manifest_kv KILIX95_AUTO_INSTALL "${KILIX95_AUTO_INSTALL:-1}"
        manifest_kv KILIX_DIR "${KILIX_DIR:-}"
        manifest_kv KILIX_STORAGE_HOME "${KILIX_STORAGE_HOME:-}"
        manifest_kv KILIX_CONFIG_HOME "${KILIX_CONFIG_HOME:-}"
        manifest_kv KILIX_STATE_DIRECTORY "${KILIX_STATE_DIRECTORY:-}"
        manifest_kv KILIX_CACHE_HOME "${KILIX_CACHE_HOME:-}"
        manifest_kv KILIX_SESSION_HOME "${KILIX_SESSION_HOME:-}"
        manifest_kv KILIX_BUILD_DIRECTORY "${KILIX_BUILD_DIRECTORY:-}"
        manifest_kv KILIX_DATA_HOME "${KILIX_DATA_HOME:-}"
        manifest_kv KILIX_DESKTOP_DIR "${KILIX_DESKTOP_DIR:-}"
        manifest_kv KILIX_PREBUILT_HOME "${KILIX_PREBUILT_HOME:-}"
        manifest_kv KILIX95_DIR "${KILIX95_DIR:-}"
        manifest_kv KILIX95_STORAGE_HOME "${KILIX95_STORAGE_HOME:-}"
        manifest_kv KILIX95_CONFIG_HOME "${KILIX95_CONFIG_HOME:-}"
        manifest_kv KILIX95_STATE_HOME "${KILIX95_STATE_HOME:-}"
        manifest_kv KILIX95_CACHE_HOME "${KILIX95_CACHE_HOME:-}"
        manifest_kv KILIX95_SESSION_HOME "${KILIX95_SESSION_HOME:-}"
        manifest_kv KILIX95_DATA_HOME "${KILIX95_DATA_HOME:-}"
    } > "$out"
}

write_firstboot_env() {
    local runtime_os_ref
    runtime_os_ref="$(firstboot_source_ref PLEBIAN_OS_REF)" || exit 1
    {
        echo "# Generated by build/remaster-iso.sh. Read by plebian-os-firstboot.service."
        env_kv PLEBIAN_OS_DESKTOP "${PLEBIAN_OS_DESKTOP:-1}"
        env_kv PLEBIAN_OS_KIOSK "${PLEBIAN_OS_KIOSK:-0}"
        env_kv PLEBIAN_OS_IDENTITY_PROFILE "$PLEBIAN_OS_IDENTITY_PROFILE"
        env_kv PLEBIAN_OS_USER "${PLEBIAN_OS_USER:-}"
        env_kv PLEBIAN_OS_NOPASSWD_SUDO "${PLEBIAN_OS_NOPASSWD_SUDO:-0}"
        env_kv PLEBIAN_OS_LIVE_SECURITY_UPDATES "${PLEBIAN_OS_LIVE_SECURITY_UPDATES:-0}"
        env_kv PLEBIAN_OS_INSTALL_UV "${PLEBIAN_OS_INSTALL_UV:-0}"
        env_kv PLEBIAN_OS_INSTALL_VOICE_MODEL "${PLEBIAN_OS_INSTALL_VOICE_MODEL:-0}"
        env_kv PLEBIAN_OS_INSTALL_WAYDROID "${PLEBIAN_OS_INSTALL_WAYDROID:-0}"
        env_kv PLEBIAN_OS_WAYDROID_CLOSURE_SHA256 "${PLEBIAN_OS_WAYDROID_CLOSURE_SHA256:-}"
        env_kv PLEBIAN_OS_SSH_ENABLED "${PLEBIAN_OS_SSH_ENABLED:-0}"
        env_kv PLEBIAN_OS_UV_VERSION "${PLEBIAN_OS_UV_VERSION:-}"
        env_kv PLEBIAN_OS_UV_INSTALLER_SHA256 "${PLEBIAN_OS_UV_INSTALLER_SHA256:-}"
        env_kv PLEBIAN_OS_UV_INSTALLER_MAX_BYTES "${PLEBIAN_OS_UV_INSTALLER_MAX_BYTES:-}"
        env_kv GPU_TERMINAL_SOURCE_HOME "${GPU_TERMINAL_SOURCE_HOME:-}"
        env_kv GPU_TERMINAL_HOME "${GPU_TERMINAL_HOME:-}"
        env_kv GPU_TERMINAL_SETTINGS_FILE "${GPU_TERMINAL_SETTINGS_FILE:-}"
        env_kv PLEBIAN_OS_VERSION "$PLEBIAN_OS_VERSION"
        env_kv PLEBIAN_OS_RELEASE "${PLEBIAN_OS_RELEASE:-}"
        env_kv PLEBIAN_OS_RELEASE_MODE "${PLEBIAN_OS_RELEASE_MODE:-0}"
        env_kv PLEBIAN_OS_NATIVE_DEB_URL "${PLEBIAN_OS_NATIVE_DEB_URL:-}"
        env_kv PLEBIAN_OS_NATIVE_DEB_SHA256 "${PLEBIAN_OS_NATIVE_DEB_SHA256:-}"
        env_kv PLEBIAN_OS_NATIVE_DEB_BYTES "${PLEBIAN_OS_NATIVE_DEB_BYTES:-}"
        env_kv PLEBIAN_OS_NATIVE_SOURCE_REF "${PLEBIAN_OS_NATIVE_SOURCE_REF:-}"
        env_kv PLEBIAN_OS_NATIVE_CONTENT_REF "${PLEBIAN_OS_NATIVE_CONTENT_REF:-}"
        env_kv PLEBIAN_OS_QT_RUNTIME_URL "${PLEBIAN_OS_QT_RUNTIME_URL:-}"
        env_kv PLEBIAN_OS_QT_RUNTIME_SHA256 "${PLEBIAN_OS_QT_RUNTIME_SHA256:-}"
        env_kv PLEBIAN_OS_QT_RUNTIME_BYTES "${PLEBIAN_OS_QT_RUNTIME_BYTES:-}"
        env_kv PLEBIAN_OS_MPV_URL "${PLEBIAN_OS_MPV_URL:-}"
        env_kv PLEBIAN_OS_MPV_SHA256 "${PLEBIAN_OS_MPV_SHA256:-}"
        env_kv PLEBIAN_OS_MPV_BYTES "${PLEBIAN_OS_MPV_BYTES:-}"
        env_kv PLEBIAN_OS_MPV_VERSION "${PLEBIAN_OS_MPV_VERSION:-}"
        env_kv PLEBIAN_OS_MPV_SOURCE_REF "${PLEBIAN_OS_MPV_SOURCE_REF:-}"
        env_kv PLEBIAN_OS_MPV_LAUNCHER_REF "${PLEBIAN_OS_MPV_LAUNCHER_REF:-}"
        env_kv PLEBIAN_OS_APT_SNAPSHOT "${PLEBIAN_OS_APT_SNAPSHOT:-}"
        env_kv PLEBIAN_OS_REPO "${PLEBIAN_OS_REPO:-https://github.com/itsmygithubacct/plebian-os.git}"
        env_kv PLEBIAN_OS_BRANCH "${PLEBIAN_OS_BRANCH:-}"
        # Installed release updates pin the resolved build commit. Build-info
        # separately retains the human release tag as artifact metadata.
        env_kv PLEBIAN_OS_REF "$runtime_os_ref"
        # The exact tag and tag object, so a candidate image can later tell
        # its published final apart from itself (same VERSION).
        env_kv PLEBIAN_OS_RELEASE_TAG "${BUILD_RELEASE_TAG:-}"
        env_kv PLEBIAN_OS_RELEASE_TAG_OBJECT "${BUILD_RELEASE_TAG_OBJECT:-}"
        env_kv PLEBIAN_OS_DIR "${PLEBIAN_OS_DIR:-}"
        env_kv PLEBIAN_OS_STORAGE_HOME "${PLEBIAN_OS_STORAGE_HOME:-}"
        env_kv PLEBIAN_OS_SESSION_HOME "${PLEBIAN_OS_SESSION_HOME:-}"
        env_kv PLEB_REPO "${PLEB_REPO:-https://github.com/itsmygithubacct/pleb.git}"
        env_kv PLEB_BRANCH "${PLEB_BRANCH:-}"
        env_kv PLEB_REF "${PLEB_REF:-}"
        env_kv PLEB_DIR "${PLEB_DIR:-}"
        env_kv PLEB_STORAGE_HOME "${PLEB_STORAGE_HOME:-}"
        env_kv PLEB_CONFIG_HOME "${PLEB_CONFIG_HOME:-}"
        env_kv PLEB_STATE_HOME "${PLEB_STATE_HOME:-}"
        env_kv PLEB_CACHE_HOME "${PLEB_CACHE_HOME:-}"
        env_kv PLEB_SESSION_HOME "${PLEB_SESSION_HOME:-}"
        env_kv PLEB_DATA_HOME "${PLEB_DATA_HOME:-}"
        env_kv KILIX_REPO "${KILIX_REPO:-https://github.com/itsmygithubacct/kilix.git}"
        env_kv KILIX_BRANCH "${KILIX_BRANCH:-}"
        env_kv KILIX_REF "${KILIX_REF:-}"
        env_kv KILIX_PREBUILT_VERSION "${KILIX_PREBUILT_VERSION:-}"
        env_kv KILIX_PREBUILT_SHA256 "${KILIX_PREBUILT_SHA256:-}"
        env_kv KILIX_VOICE_REF "${KILIX_VOICE_REF:-}"
        env_kv KILIX_VOICE_LIB_VERSION "${KILIX_VOICE_LIB_VERSION:-}"
        env_kv KILIX_VOICE_LIB_URL "${KILIX_VOICE_LIB_URL:-}"
        env_kv KILIX_VOICE_LIB_SHA256 "${KILIX_VOICE_LIB_SHA256:-}"
        env_kv KILIX_VOICE_MODEL_URL "${KILIX_VOICE_MODEL_URL:-}"
        env_kv KILIX_VOICE_MODEL_SHA256 "${KILIX_VOICE_MODEL_SHA256:-}"
        env_kv PLEBIAN_OS_BUILD_KILIX_FORK "${PLEBIAN_OS_BUILD_KILIX_FORK:-1}"
        env_kv PLEBIAN_OS_KILIX_GO_MIN_VERSION "${PLEBIAN_OS_KILIX_GO_MIN_VERSION:-1.26}"
        env_kv PLEBIAN_OS_KILIX_GO_VERSION "${PLEBIAN_OS_KILIX_GO_VERSION:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION "${PLEBIAN_OS_KILIX_GO_DEBIAN_VERSION:-}"
        env_kv PLEBIAN_OS_KILIX_GO_SHA256_AMD64 "${PLEBIAN_OS_KILIX_GO_SHA256_AMD64:-}"
        env_kv PLEBIAN_OS_KILIX_GO_SHA256_ARM64 "${PLEBIAN_OS_KILIX_GO_SHA256_ARM64:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_FILE:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_BYTES:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256 "${PLEBIAN_OS_KILIX_GO_DEB_AMD64_SHA256:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE "${PLEBIAN_OS_KILIX_GO_DEB_SRC_FILE:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES "${PLEBIAN_OS_KILIX_GO_DEB_SRC_BYTES:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256 "${PLEBIAN_OS_KILIX_GO_DEB_SRC_SHA256:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT "${PLEBIAN_OS_KILIX_GO_DEB_SNAPSHOT:-}"
        env_kv PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL "${PLEBIAN_OS_KILIX_GO_DEB_MIRROR_URL:-}"
        env_kv KILIX_DESKTOP_PROVIDER "${KILIX_DESKTOP_PROVIDER:-auto}"
        env_kv KILIX_DESKTOP_COMMAND "${KILIX_DESKTOP_COMMAND:-}"
        env_kv KILIX_DESKTOP_NAME "${KILIX_DESKTOP_NAME:-desktop}"
        env_kv KILIX_DESKTOP_FLAVOR "${KILIX_DESKTOP_FLAVOR:-95}"
        env_kv KILIX_RUN_ALIASES "${KILIX_RUN_ALIASES:-1}"
        env_kv KILIX_CAP_AUTO_INSTALL "${KILIX_CAP_AUTO_INSTALL:-1}"
        env_kv KILIX_CAP_DIR "${KILIX_CAP_DIR:-}"
        env_kv KILIX_CAP_REPO "${KILIX_CAP_REPO:-https://github.com/itsmygithubacct/kilix-cap.git}"
        env_kv KILIX_CAP_REF "${KILIX_CAP_REF:-}"
        env_kv KILIX_CAP_TRUST_EXISTING_CHECKOUT "${KILIX_CAP_TRUST_EXISTING_CHECKOUT:-0}"
        env_kv KILIX_CAP_ALLOW_MUTABLE_REF "${KILIX_CAP_ALLOW_MUTABLE_REF:-0}"
        env_kv KILIX_TUI_UTILS_AUTO_INSTALL "${KILIX_TUI_UTILS_AUTO_INSTALL:-1}"
        env_kv KILIX_TUI_UTILS_DIR "${KILIX_TUI_UTILS_DIR:-}"
        env_kv KILIX_TUI_UTILS_REPO "${KILIX_TUI_UTILS_REPO:-https://github.com/itsmygithubacct/kilix-tui-utils.git}"
        env_kv KILIX_TUI_UTILS_REF "${KILIX_TUI_UTILS_REF:-}"
        env_kv KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT "${KILIX_TUI_UTILS_TRUST_EXISTING_CHECKOUT:-0}"
        env_kv KILIX_TUI_UTILS_ALLOW_MUTABLE_REF "${KILIX_TUI_UTILS_ALLOW_MUTABLE_REF:-0}"
        env_kv KILIX_LAND_DESKTOP_AUTO_INSTALL "${KILIX_LAND_DESKTOP_AUTO_INSTALL:-1}"
        env_kv KILIX_LAND_DESKTOP_DIR "${KILIX_LAND_DESKTOP_DIR:-}"
        env_kv KILIX_LAND_DESKTOP_REPO "${KILIX_LAND_DESKTOP_REPO:-https://github.com/itsmygithubacct/kilix-land-desktop.git}"
        env_kv KILIX_LAND_DESKTOP_REF "${KILIX_LAND_DESKTOP_REF:-}"
        env_kv KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT "${KILIX_LAND_DESKTOP_TRUST_EXISTING_CHECKOUT:-0}"
        env_kv KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF "${KILIX_LAND_DESKTOP_ALLOW_MUTABLE_REF:-0}"
        env_kv KILIX_LAND_DESKTOP_ASSETS "${KILIX_LAND_DESKTOP_ASSETS:-}"
        env_kv KILIX_LAND_DESKTOP_CONFIG_HOME "${KILIX_LAND_DESKTOP_CONFIG_HOME:-}"
        env_kv KILIX_LAND_DESKTOP_EXTERNAL_APPS "${KILIX_LAND_DESKTOP_EXTERNAL_APPS:-}"
        env_kv KILIX_LAND_DESKTOP_AUDIO "${KILIX_LAND_DESKTOP_AUDIO:-}"
        env_kv KILIX95_REPO "${KILIX95_REPO:-https://github.com/itsmygithubacct/kilix-95.git}"
        env_kv KILIX95_BRANCH "${KILIX95_BRANCH:-}"
        env_kv KILIX95_REF "${KILIX95_REF:-}"
        env_kv KILIX_SYSTEM_MONITOR_REPO "${KILIX_SYSTEM_MONITOR_REPO:-}"
        env_kv KILIX_SYSTEM_MONITOR_BRANCH "${KILIX_SYSTEM_MONITOR_BRANCH:-}"
        env_kv KILIX_SYSTEM_MONITOR_REF "${KILIX_SYSTEM_MONITOR_REF:-}"
        env_kv KILIX_DESKTOP_SDK_REPO "${KILIX_DESKTOP_SDK_REPO:-}"
        env_kv KILIX_DESKTOP_SDK_BRANCH "${KILIX_DESKTOP_SDK_BRANCH:-}"
        env_kv KILIX_DESKTOP_SDK_REF "${KILIX_DESKTOP_SDK_REF:-}"
        env_kv KILIX_ICEWM_REPO "${KILIX_ICEWM_REPO:-}"
        env_kv KILIX_ICEWM_BRANCH "${KILIX_ICEWM_BRANCH:-}"
        env_kv KILIX_ICEWM_REF "${KILIX_ICEWM_REF:-}"
        env_kv KILIX_MEDIA_SDK_REPO "${KILIX_MEDIA_SDK_REPO:-}"
        env_kv KILIX_MEDIA_SDK_BRANCH "${KILIX_MEDIA_SDK_BRANCH:-}"
        env_kv KILIX_MEDIA_SDK_REF "${KILIX_MEDIA_SDK_REF:-}"
        env_kv KILIX_WAYDROID_REPO "${KILIX_WAYDROID_REPO:-}"
        env_kv KILIX_WAYDROID_BRANCH "${KILIX_WAYDROID_BRANCH:-}"
        env_kv KILIX_WAYDROID_REF "${KILIX_WAYDROID_REF:-}"
        env_kv KILIX_SECRETS_REPO "${KILIX_SECRETS_REPO:-}"
        env_kv KILIX_SECRETS_BRANCH "${KILIX_SECRETS_BRANCH:-}"
        env_kv KILIX_SECRETS_REF "${KILIX_SECRETS_REF:-}"
        env_kv NEURONTE_REPO "${NEURONTE_REPO:-}"
        env_kv NEURONTE_REF "${NEURONTE_REF:-}"
        env_kv KILIX95_AUTO_INSTALL "${KILIX95_AUTO_INSTALL:-1}"
        env_kv KILIX_DIR "${KILIX_DIR:-}"
        env_kv KILIX_STORAGE_HOME "${KILIX_STORAGE_HOME:-}"
        env_kv KILIX_CONFIG_HOME "${KILIX_CONFIG_HOME:-}"
        env_kv KILIX_STATE_DIRECTORY "${KILIX_STATE_DIRECTORY:-}"
        env_kv KILIX_CACHE_HOME "${KILIX_CACHE_HOME:-}"
        env_kv KILIX_SESSION_HOME "${KILIX_SESSION_HOME:-}"
        env_kv KILIX_BUILD_DIRECTORY "${KILIX_BUILD_DIRECTORY:-}"
        env_kv KILIX_DATA_HOME "${KILIX_DATA_HOME:-}"
        env_kv KILIX_DESKTOP_DIR "${KILIX_DESKTOP_DIR:-}"
        env_kv KILIX_PREBUILT_HOME "${KILIX_PREBUILT_HOME:-}"
        env_kv KILIX95_DIR "${KILIX95_DIR:-}"
        env_kv KILIX95_STORAGE_HOME "${KILIX95_STORAGE_HOME:-}"
        env_kv KILIX95_CONFIG_HOME "${KILIX95_CONFIG_HOME:-}"
        env_kv KILIX95_STATE_HOME "${KILIX95_STATE_HOME:-}"
        env_kv KILIX95_CACHE_HOME "${KILIX95_CACHE_HOME:-}"
        env_kv KILIX95_SESSION_HOME "${KILIX95_SESSION_HOME:-}"
        env_kv KILIX95_DATA_HOME "${KILIX95_DATA_HOME:-}"
    } > "$1"
}

release_mode_check

# The exact tag and tag object this image is built from, or none. Build-info
# and the firstboot environment both record them; the installed closure keeps
# them so a candidate can later tell its published final apart from itself.
BUILD_RELEASE_IDENTITY="$(firstboot_release_identity)" || exit 1
BUILD_RELEASE_TAG="${BUILD_RELEASE_IDENTITY%% *}"
BUILD_RELEASE_TAG_OBJECT=""
[ -z "$BUILD_RELEASE_IDENTITY" ] || BUILD_RELEASE_TAG_OBJECT="${BUILD_RELEASE_IDENTITY#* }"

mkdir -p "$PLEBIAN_OS_BUILD_HOME" "$(dirname "$OUT_ISO")"
WORK="$(mktemp -d "$PLEBIAN_OS_BUILD_HOME/remaster.XXXXXX")"
OUT_STAGE="$(mktemp -d --tmpdir="$(dirname "$OUT_ISO")" .plebian-os-iso.XXXXXX)"
trap 'rm -rf "$WORK" "$OUT_STAGE"' EXIT
EXTRACT="$WORK/iso"
mkdir -p "$EXTRACT"

replace_installer_asset() {
    local src="$1" dest="$2" metadata_ref mode
    [ -f "$src" ] || { echo "installer asset missing: $src" >&2; exit 1; }
    [ -f "$dest" ] && [ ! -L "$dest" ] \
        || { echo "installer destination missing or unsafe: $dest" >&2; exit 1; }
    metadata_ref="$(mktemp "$WORK/installer-metadata.XXXXXX")"
    touch --reference="$dest" "$metadata_ref"
    mode="$(stat -c '%a' "$dest")"
    install -m "$mode" "$src" "$dest"
    touch --reference="$metadata_ref" "$dest"
    rm -f "$metadata_ref"
}

brand_media_identity() {
    local disk_info="$EXTRACT/.disk/info" mkisofs_info="$EXTRACT/.disk/mkisofs"
    local metadata_ref mode
    [ -f "$disk_info" ] && [ ! -L "$disk_info" ] \
        || { echo "installer media identity missing or unsafe: $disk_info" >&2; exit 1; }
    metadata_ref="$(mktemp "$WORK/media-info-metadata.XXXXXX")"
    touch --reference="$disk_info" "$metadata_ref"
    mode="$(stat -c '%a' "$disk_info")"
    printf '%s\n' "$PLEBIAN_OS_MEDIA_INFO" > "$disk_info"
    chmod "$mode" "$disk_info"
    touch --reference="$metadata_ref" "$disk_info"
    rm -f "$metadata_ref"

    [ -f "$mkisofs_info" ] && [ ! -L "$mkisofs_info" ] \
        || { echo "installer build identity missing or unsafe: $mkisofs_info" >&2; exit 1; }
    metadata_ref="$(mktemp "$WORK/media-build-metadata.XXXXXX")"
    touch --reference="$mkisofs_info" "$metadata_ref"
    mode="$(stat -c '%a' "$mkisofs_info")"
    printf '%s\n' \
        "Plebian-OS $PLEBIAN_OS_VERSION remaster; source $(basename "$SRC_ISO"); see /plebian-os/build-info.env" \
        > "$mkisofs_info"
    chmod "$mode" "$mkisofs_info"
    touch --reference="$metadata_ref" "$mkisofs_info"
    rm -f "$metadata_ref"
}

brand_installer_main_menu() {
    local initrd="$1" label="$2"
    local template="$WORK/$label-main-menu.templates"
    local overlay="$WORK/$label-main-menu-overlay"
    local overlay_cpio="$WORK/$label-main-menu.cpio"
    local combined="$WORK/$label-main-menu-initrd.gz"
    local original_size mode

    [ -f "$initrd" ] && [ ! -L "$initrd" ] \
        || { echo "$label installer initrd missing or unsafe: $initrd" >&2; exit 1; }
    gzip -dc "$initrd" \
        | cpio -i --quiet --to-stdout var/lib/dpkg/info/main-menu.templates \
        > "$template" \
        || { echo "could not extract $label installer main-menu template" >&2; exit 1; }
    [ -s "$template" ] \
        || { echo "$label installer main-menu template is empty" >&2; exit 1; }
    python3 "$INSTALLER_BRANDER" patch-main-menu "$template" "$PLEBIAN_OS_VERSION"

    mkdir -p "$overlay/var/lib/dpkg/info"
    install -m 0644 "$template" "$overlay/var/lib/dpkg/info/main-menu.templates"
    touch -d @0 "$overlay/var/lib/dpkg/info/main-menu.templates"
    (
        cd "$overlay"
        printf '%s\0' var/lib/dpkg/info/main-menu.templates \
            | LC_ALL=C cpio --null --create --format=newc --owner=0:0 \
                --reproducible --quiet
    ) > "$overlay_cpio"
    [ -s "$overlay_cpio" ] \
        || { echo "$label installer main-menu overlay is empty" >&2; exit 1; }

    original_size="$(stat -c '%s' "$initrd")"
    mode="$(stat -c '%a' "$initrd")"
    cp --preserve=mode,timestamps "$initrd" "$combined"
    chmod u+w "$combined"
    gzip -n -9 -c "$overlay_cpio" >> "$combined"
    gzip -t "$combined"
    cmp -n "$original_size" "$initrd" "$combined" \
        || { echo "$label installer initrd prefix changed" >&2; exit 1; }
    tail -c "+$((original_size + 1))" "$combined" \
        | gzip -dc \
        | cpio -i --quiet --to-stdout var/lib/dpkg/info/main-menu.templates \
        | cmp - "$template" \
        || { echo "$label installer main-menu overlay validation failed" >&2; exit 1; }

    touch --reference="$initrd" "$combined"
    chmod "$mode" "$combined"
    mv -f "$combined" "$initrd"
}

brand_graphical_installer() {
    local initrd="$EXTRACT/install.amd/gtk/initrd.gz"
    local inventory="$WORK/gtk-initrd.inventory"
    local overlay="$WORK/gtk-banner-overlay"
    local overlay_cpio="$WORK/gtk-banner.cpio"
    local combined="$WORK/gtk-initrd.gz"
    local original_size mode path asset

    [ -f "$initrd" ] && [ ! -L "$initrd" ] \
        || { echo "graphical installer initrd missing or unsafe: $initrd" >&2; exit 1; }
    if ! gzip -dc "$initrd" | cpio -it --quiet > "$inventory"; then
        echo "could not inventory graphical installer initrd" >&2
        exit 1
    fi
    for path in \
        var/lib/dpkg/info/main-menu.templates \
        usr/share/graphics/logo_debian.png \
        usr/share/graphics/logo_debian_dark.png \
        usr/share/graphics/logo_installer.png \
        usr/share/graphics/logo_installer_dark.png; do
        grep -Fxq "$path" "$inventory" || {
            echo "graphical installer initrd lacks expected path: $path" >&2
            exit 1
        }
    done

    mkdir -p "$overlay/usr/share/graphics" "$overlay/var/lib/dpkg/info"
    gzip -dc "$initrd" \
        | cpio -i --quiet --to-stdout var/lib/dpkg/info/main-menu.templates \
        > "$overlay/var/lib/dpkg/info/main-menu.templates" \
        || { echo "could not extract graphical installer main-menu template" >&2; exit 1; }
    [ -s "$overlay/var/lib/dpkg/info/main-menu.templates" ] \
        || { echo "graphical installer main-menu template is empty" >&2; exit 1; }
    python3 "$INSTALLER_BRANDER" patch-main-menu \
        "$overlay/var/lib/dpkg/info/main-menu.templates" "$PLEBIAN_OS_VERSION"
    chmod 0644 "$overlay/var/lib/dpkg/info/main-menu.templates"
    install -m 0644 "$INSTALLER_ASSETS/banner.png" \
        "$overlay/usr/share/graphics/logo_debian.png"
    install -m 0644 "$INSTALLER_ASSETS/banner-dark.png" \
        "$overlay/usr/share/graphics/logo_debian_dark.png"
    touch -d @0 \
        "$overlay/var/lib/dpkg/info/main-menu.templates" \
        "$overlay/usr/share/graphics/logo_debian.png" \
        "$overlay/usr/share/graphics/logo_debian_dark.png"

    (
        cd "$overlay"
        printf '%s\0' \
            var/lib/dpkg/info/main-menu.templates \
            usr/share/graphics/logo_debian.png \
            usr/share/graphics/logo_debian_dark.png \
            | LC_ALL=C cpio --null --create --format=newc --owner=0:0 \
                --reproducible --quiet
    ) > "$overlay_cpio"
    [ -s "$overlay_cpio" ] \
        || { echo "graphical installer banner overlay is empty" >&2; exit 1; }

    original_size="$(stat -c '%s' "$initrd")"
    mode="$(stat -c '%a' "$initrd")"
    cp --preserve=mode,timestamps "$initrd" "$combined"
    chmod u+w "$combined"
    gzip -n -9 -c "$overlay_cpio" >> "$combined"
    gzip -t "$combined"
    cmp -n "$original_size" "$initrd" "$combined" \
        || { echo "graphical installer initrd prefix changed" >&2; exit 1; }

    for path in logo_debian.png logo_debian_dark.png; do
        case "$path" in
            logo_debian.png) asset="$INSTALLER_ASSETS/banner.png" ;;
            logo_debian_dark.png) asset="$INSTALLER_ASSETS/banner-dark.png" ;;
        esac
        tail -c "+$((original_size + 1))" "$combined" \
            | gzip -dc \
            | cpio -i --quiet --to-stdout "usr/share/graphics/$path" \
            | cmp - "$asset" \
            || { echo "graphical installer overlay validation failed: $path" >&2; exit 1; }
    done
    tail -c "+$((original_size + 1))" "$combined" \
        | gzip -dc \
        | cpio -i --quiet --to-stdout var/lib/dpkg/info/main-menu.templates \
        | cmp - "$overlay/var/lib/dpkg/info/main-menu.templates" \
        || { echo "graphical installer main-menu overlay validation failed" >&2; exit 1; }

    touch --reference="$initrd" "$combined"
    chmod "$mode" "$combined"
    mv -f "$combined" "$initrd"
}

configure_boot_menu_policy() {
    local extract="$1" autoboot="${2:-0}"
    local isolinux_dir="$extract/isolinux"
    local isolinux_main="$isolinux_dir/isolinux.cfg"
    local cfg bios_timeout grub_timeout grub_cfg grub_tmp

    [ -f "$isolinux_main" ] || {
        echo "source ISO is missing isolinux/isolinux.cfg" >&2
        return 1
    }
    case "$autoboot" in
        0)
            bios_timeout=0
            grub_timeout=-1
            echo "    boot policy: BIOS and UEFI menus wait for a selection"
            ;;
        1)
            bios_timeout=50
            grub_timeout=5
            echo "    boot policy: menus auto-select the preseeded install"
            ;;
        *)
            echo "invalid PLEBIAN_OS_AUTOBOOT value: $autoboot" >&2
            return 1
            ;;
    esac

    # Debian's configs include spkgtk.cfg late.  Its stock speech ontimeout and
    # timeout can override an earlier isolinux.cfg policy, so remove every
    # timeout action/countdown (and its menu countdown text) from the complete
    # include tree before adding one authoritative policy to isolinux.cfg.
    while IFS= read -r -d '' cfg; do
        sed -E -i \
            -e '/^[[:space:]]*ontimeout([[:space:]]|$)/Id' \
            -e '/^[[:space:]]*menu[[:space:]]+autoboot([[:space:]]|$)/Id' \
            -e '/^[[:space:]]*timeout([[:space:]]|$)/Id' \
            "$cfg"
    done < <(find "$isolinux_dir" -type f -name '*.cfg' -print0)
    # prompt.cfg is entered by the BIOS Help path and deliberately uses
    # `prompt 1`; only canonicalize the top-level menu's prompt policy.
    sed -E -i '/^[[:space:]]*prompt([[:space:]]|$)/Id' "$isolinux_main"
    printf '\nprompt 0\ntimeout %s\n' "$bios_timeout" >> "$isolinux_main"
    if [ "$autoboot" = 1 ]; then
        printf 'ontimeout install\n' >> "$isolinux_main"
    fi

    # Do not rely on a stock `set timeout=` being present: Debian's UEFI menu
    # can omit it.  Remove any inherited assignments and prepend exactly one.
    grub_cfg="$extract/boot/grub/grub.cfg"
    if [ -f "$grub_cfg" ]; then
        sed -E -i \
            '/^[[:space:]]*set[[:space:]]+timeout[[:space:]]*=/Id' \
            "$grub_cfg"
        grub_tmp="$(mktemp "$extract/boot/grub/.grub.cfg.XXXXXX")"
        chmod --reference="$grub_cfg" "$grub_tmp"
        {
            printf 'set timeout=%s\n' "$grub_timeout"
            cat "$grub_cfg"
        } > "$grub_tmp"
        mv -f "$grub_tmp" "$grub_cfg"
    fi
}

BUILD_PRESEED="$WORK/preseed.cfg"
cp "$PRESEED" "$BUILD_PRESEED"
INSTALLER_APT_SNAPSHOT="$WORK/installer-apt-snapshot"

apply_installer_snapshot() {
    local seed="$1" snapshot_carrier="$2" ts="${PLEBIAN_OS_APT_SNAPSHOT:-}"
    if [ -z "$ts" ]; then
        echo "    apt sources: live Debian trixie, updates and security"
        # Snapshot-only exact versions can disappear from live mirrors after a
        # security update, and pinning libssl3t64 conflicts with current headers.
        # Keep package names/ABIs; firstboot's dependency installer enforces the
        # release version floors. Snapshot remasters retain the original pins.
        sed -i -E '/^d-i pkgsel\/include string /,/^d-i pkgsel\/upgrade /s/([a-z0-9][a-z0-9+.-]*(:[a-z0-9-]+)?)=[^[:space:]\\]+/\1/g' "$seed"
        return 0
    fi
    case "$ts" in
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]Z|\
        [0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]) ;;
        *) echo "invalid PLEBIAN_OS_APT_SNAPSHOT=$ts" >&2; exit 1 ;;
    esac
    printf '%s\n' "$ts" > "$snapshot_carrier"
    chmod 0644 "$snapshot_carrier"
    echo "    apt snapshot: pinning Debian Installer and first boot to $ts"
    sed -i -E \
        -e 's#^d-i mirror/http/hostname string .*#d-i mirror/http/hostname string snapshot.debian.org#' \
        -e "s#^d-i mirror/http/directory string .*#d-i mirror/http/directory string /archive/debian/$ts#" \
        "$seed"
    cat >> "$seed" <<EOF

### Plebian-OS release snapshot (generated by remaster-iso.sh)
d-i mirror/suite string trixie
d-i apt-setup/services-select multiselect
d-i preseed/early_command string set -e; \\
    mkdir -p /usr/lib/pre-pkgsel.d; \\
    install -m 0755 /cdrom/plebian-os/plebian-os-offline-install /usr/lib/pre-pkgsel.d/05plebian-os-offline; \\
    mkdir -p /usr/lib/apt-setup/generators; \\
    install -m 0755 /cdrom/plebian-os/plebian-os-apt-snapshot-generator /usr/lib/apt-setup/generators/02plebian-snapshot; \\
    mkdir -p /usr/lib/finish-install.d; \\
    install -m 0755 /cdrom/plebian-os/plebian-os-installer-sources-digest /usr/lib/finish-install.d/93plebian-installer-sources; \\
    mkdir -p /etc/apt/apt.conf.d; \\
    printf '%s\\n' 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99plebian-os-snapshot
EOF
}

apply_installer_snapshot "$BUILD_PRESEED" "$INSTALLER_APT_SNAPSHOT"
if [ "${PLEBIAN_OS_UNATTENDED_DISK:-0}" = 1 ]; then
    echo "    disk setup: unattended partitioning enabled"
else
    echo "    disk setup: installer will ask for target disk/confirmation"
    # Strip ALL partman preseeding (any partman* namespace) so the installer
    # always asks for the target disk, regardless of which partman keys a custom
    # preseed carries — not just the four this used to enumerate.
    sed -i -E '/^d-i[[:space:]]+partman/d' "$BUILD_PRESEED"
fi
PRESEED="$BUILD_PRESEED"

# Derive network exposure from the effective transformed preseed rather than a
# caller-controlled metadata flag. Comments are ignored; any active ssh-server
# task/package/late-command token counts as SSH enabled.
if sed '/^[[:space:]]*#/d' "$PRESEED" \
    | grep -Eq '(^|[[:space:],])(ssh-server|openssh-server)([[:space:],\\]|$)'; then
    PLEBIAN_OS_SSH_ENABLED=1
else
    PLEBIAN_OS_SSH_ENABLED=0
fi
export PLEBIAN_OS_SSH_ENABLED
if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] \
    && [ "$PLEBIAN_OS_SSH_ENABLED" = 1 ]; then
    echo "release artifacts refuse an effective preseed that installs SSH" >&2
    exit 1
fi

echo "==> extracting $SRC_ISO"
xorriso -osirrox on -indev "$SRC_ISO" -extract / "$EXTRACT" >/dev/null 2>&1
chmod -R u+w "$EXTRACT"

echo "==> applying Plebian-OS installer branding ($PLEBIAN_OS_VERSION)"
replace_installer_asset \
    "$INSTALLER_ASSETS/splash.png" \
    "$EXTRACT/isolinux/splash.png"
python3 "$INSTALLER_BRANDER" patch-text "$EXTRACT" "$PLEBIAN_OS_VERSION"
brand_media_identity
brand_installer_main_menu "$EXTRACT/install.amd/initrd.gz" text
brand_graphical_installer

echo "==> injecting preseed + provisioner"
echo "    preseed: $PRESEED"
# The preseed itself, read by the installer.
cp "$PRESEED" "$EXTRACT/preseed.cfg"
# The files late_command copies into the target, staged under /cdrom/plebian-os.
mkdir -p "$EXTRACT/plebian-os"
install -m 0644 "$DEFAULT_MODELS_BUNDLE" "$EXTRACT/plebian-os/default-models.tar.xz"
install -m 0644 "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
    "$EXTRACT/plebian-os/basic-pitch-icassp-2022-onnx.tar.xz"
if [ -z "$DEMUCS_MODEL_BUNDLE" ]; then
    demucs_pin="$HERE/provision/demucs-model.json"
    demucs_url="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["url"])' "$demucs_pin")"
    demucs_weight_bytes="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["files"]["models/5c90dfd2-34c22ccb.th"]["bytes"])' "$demucs_pin")"
    echo "==> fetching the pinned Demucs weights for the image"
    _bounded_download "$demucs_weight_bytes" 1800 "$WORK/demucs-weights.th" \
        -fsSL --proto '=https' "$demucs_url" \
        || { echo "could not download the pinned Demucs weights" >&2; exit 1; }
    DEMUCS_MODEL_BUNDLE="$WORK/demucs-htdemucs-6s.tar"
    python3 "$HERE/provision/install-image-models.py" \
        --build-demucs-archive "$DEMUCS_MODEL_BUNDLE" --demucs-weights "$WORK/demucs-weights.th"
    rm -f -- "$WORK/demucs-weights.th"
fi
python3 "$HERE/provision/install-image-models.py" --verify-only \
    --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
    --demucs "$DEMUCS_MODEL_BUNDLE"
install -m 0644 "$DEMUCS_MODEL_BUNDLE" "$EXTRACT/plebian-os/demucs-htdemucs-6s.tar"
if [ -z "$PARADEE_MODEL_BUNDLE" ] || [ -z "$SPACY_MODEL_BUNDLE" ]; then
    paradee_pin="$HERE/provision/paradee-model.json"
    spacy_pin="$HERE/provision/en-core-web-sm-model.json"
    paradee_onnx_url="$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["files"]["onnx/paradee_int8.onnx"]["url"])' "$paradee_pin")"
    paradee_onnx_bytes="$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["files"]["onnx/paradee_int8.onnx"]["bytes"])' "$paradee_pin")"
    paradee_config_url="$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["files"]["config.json"]["url"])' "$paradee_pin")"
    paradee_config_bytes="$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["files"]["config.json"]["bytes"])' "$paradee_pin")"
    spacy_wheel_url="$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["files"]["en_core_web_sm-3.8.0-py3-none-any.whl"]["url"])' "$spacy_pin")"
    spacy_wheel_bytes="$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["files"]["en_core_web_sm-3.8.0-py3-none-any.whl"]["bytes"])' "$spacy_pin")"
    echo "==> fetching the pinned Paradee files for the image"
    _bounded_download "$paradee_onnx_bytes" 1800 "$WORK/paradee_int8.onnx" \
        -fsSL --proto '=https' "$paradee_onnx_url" \
        || { echo "could not download the pinned Paradee ONNX" >&2; exit 1; }
    _bounded_download "$paradee_config_bytes" 120 "$WORK/paradee-config.json" \
        -fsSL --proto '=https' "$paradee_config_url" \
        || { echo "could not download the pinned Paradee config.json" >&2; exit 1; }
    echo "==> fetching the pinned en_core_web_sm wheel for the image"
    _bounded_download "$spacy_wheel_bytes" 600 "$WORK/en_core_web_sm-3.8.0-py3-none-any.whl" \
        -fsSL --proto '=https' "$spacy_wheel_url" \
        || { echo "could not download the pinned en_core_web_sm wheel" >&2; exit 1; }
    PARADEE_MODEL_BUNDLE="$WORK/paradee-8m-v1.2.tar"
    SPACY_MODEL_BUNDLE="$WORK/en-core-web-sm-3.8.0.tar"
    python3 "$HERE/provision/install-image-models.py" \
        --build-paradee-archive "$PARADEE_MODEL_BUNDLE" \
        --paradee-onnx "$WORK/paradee_int8.onnx" \
        --paradee-config "$WORK/paradee-config.json"
    python3 "$HERE/provision/install-image-models.py" \
        --build-en-core-web-sm-archive "$SPACY_MODEL_BUNDLE" \
        --en-core-web-sm-wheel "$WORK/en_core_web_sm-3.8.0-py3-none-any.whl"
    rm -f -- "$WORK/paradee_int8.onnx" "$WORK/paradee-config.json" \
        "$WORK/en_core_web_sm-3.8.0-py3-none-any.whl"
fi
python3 "$HERE/provision/install-image-models.py" --verify-only \
    --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
    --paradee "$PARADEE_MODEL_BUNDLE" \
    --en-core-web-sm "$SPACY_MODEL_BUNDLE"
install -m 0644 "$PARADEE_MODEL_BUNDLE" "$EXTRACT/plebian-os/paradee-8m-v1.2.tar"
install -m 0644 "$SPACY_MODEL_BUNDLE" "$EXTRACT/plebian-os/en-core-web-sm-3.8.0.tar"
# Write one page OCR archive from its pin's Hugging Face files, each fetched
# through the bounded download at its pinned size; the builder checks them.
build_pp_ocr_bundle() {
    local asset_id="$1" files="$WORK/$1-files" name bytes url
    mkdir -p "$files"
    while IFS=$'\t' read -r name bytes url; do
        _bounded_download "$bytes" 600 "$files/$name" -fsSL --proto '=https' "$url" \
            || { echo "could not download the pinned $asset_id file $name" >&2; exit 1; }
    done < <(python3 -c 'import json,sys
for name, item in json.load(open(sys.argv[1]))["files"].items():
    if "url" in item:
        print(name, item["bytes"], item["url"], sep="\t")' "$HERE/provision/$asset_id-model.json")
    python3 "$HERE/provision/install-image-models.py" \
        --build-pp-ocr-archive "$asset_id" "$WORK/$asset_id.tar" --pp-ocr-files "$files"
    rm -rf -- "$files"
}
if [ -z "$PP_OCR_DET_MODEL_BUNDLE" ]; then
    echo "==> fetching the pinned PP-OCRv6 small detector for the image"
    build_pp_ocr_bundle pp-ocrv6-small-det
    PP_OCR_DET_MODEL_BUNDLE="$WORK/pp-ocrv6-small-det.tar"
fi
if [ -z "$PP_OCR_REC_MODEL_BUNDLE" ]; then
    echo "==> fetching the pinned PP-OCRv6 small recogniser for the image"
    build_pp_ocr_bundle pp-ocrv6-small-rec
    PP_OCR_REC_MODEL_BUNDLE="$WORK/pp-ocrv6-small-rec.tar"
fi
python3 "$HERE/provision/install-image-models.py" --verify-only \
    --basic-pitch "$HERE/provision/bundles/basic-pitch-icassp-2022-onnx.tar.xz" \
    --pp-ocrv6-small-det "$PP_OCR_DET_MODEL_BUNDLE" \
    --pp-ocrv6-small-rec "$PP_OCR_REC_MODEL_BUNDLE"
install -m 0644 "$PP_OCR_DET_MODEL_BUNDLE" "$EXTRACT/plebian-os/pp-ocrv6-small-det.tar"
install -m 0644 "$PP_OCR_REC_MODEL_BUNDLE" "$EXTRACT/plebian-os/pp-ocrv6-small-rec.tar"
# The Paradee Python environment is a hash-locked wheelhouse. docopt has no
# upstream wheel, so its wheel is the one file carried in provision/bundles.
mkdir -p "$WORK/paradee-wheels"
python3 - "$HERE/provision/paradee-wheels.json" "$HERE/provision/bundles" \
    "$WORK/paradee-wheels" "$WORK/paradee-wheel-downloads.tsv" << 'PY'
import json
import sys
from pathlib import Path
lock_path, bundles, dest, listing = sys.argv[1:]
lock = json.load(open(lock_path))
dest = Path(dest)
lines = []
for item in lock["wheels"]:
    if "bundle" in item:
        source = Path(bundles) / item["filename"]
        target = dest / item["filename"]
        target.write_bytes(source.read_bytes())
        target.chmod(0o644)
    else:
        lines.append(f"{item['bytes']}\t{item['url']}\t{item['filename']}")
Path(listing).write_text("\n".join(lines) + "\n")
PY
while IFS="$(printf '\t')" read -r wheel_bytes wheel_url wheel_name; do
    [ -n "$wheel_name" ] || continue
    if [ -n "${PLEBIAN_OS_PARADEE_MEDIA_DIR:-}" ]; then
        wheel_source="$PLEBIAN_OS_PARADEE_MEDIA_DIR/paradee-wheels/$wheel_name"
        [ -f "$wheel_source" ] && [ ! -L "$wheel_source" ] && [ "$(stat -c %s -- "$wheel_source")" = "$wheel_bytes" ] \
            || { echo "missing or invalid Paradee wheel $wheel_name" >&2; exit 1; }
        install -m 0644 -- "$wheel_source" "$WORK/paradee-wheels/$wheel_name"
    else
        _bounded_download "$wheel_bytes" 600 "$WORK/paradee-wheels/$wheel_name" \
            -fsSL --proto '=https' "$wheel_url" \
            || { echo "could not download Paradee wheel $wheel_name" >&2; exit 1; }
    fi
done < "$WORK/paradee-wheel-downloads.tsv"
python3 "$HERE/provision/install-image-models.py" \
    --verify-paradee-wheels "$WORK/paradee-wheels"
# libespeak-ng in the espeakng-loader wheel is GPL-3.0-or-later. The wheel
# ships no licence file. The image carries the loader's MIT text, the build
# script, and the espeak-ng 1.52.0 source that script compiles.
espeak_pin="$HERE/provision/espeak-ng-source.json"
espeak_url="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["url"])' "$espeak_pin")"
espeak_bytes="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["bytes"])' "$espeak_pin")"
if [ -n "${PLEBIAN_OS_PARADEE_MEDIA_DIR:-}" ]; then
    espeak_source="$PLEBIAN_OS_PARADEE_MEDIA_DIR/espeak-ng-1.52.0.tar.gz"
    [ -f "$espeak_source" ] && [ ! -L "$espeak_source" ] && [ "$(stat -c %s -- "$espeak_source")" = "$espeak_bytes" ] \
        || { echo "missing or invalid espeak-ng source" >&2; exit 1; }
    install -m 0644 -- "$espeak_source" "$WORK/espeak-ng-1.52.0.tar.gz"
else
    echo "==> fetching the espeak-ng 1.52.0 source for the bundled libespeak-ng"
    _bounded_download "$espeak_bytes" 600 "$WORK/espeak-ng-1.52.0.tar.gz" \
        -fsSL --proto '=https' "$espeak_url" \
        || { echo "could not download the espeak-ng source" >&2; exit 1; }
fi
python3 - "$espeak_pin" "$WORK/espeak-ng-1.52.0.tar.gz" << 'PY'
import hashlib, json, sys
pin = json.load(open(sys.argv[1]))
data = open(sys.argv[2], "rb").read()
if len(data) != pin["bytes"] or hashlib.sha256(data).hexdigest() != pin["sha256"]:
    raise SystemExit("espeak-ng source size or checksum mismatch")
PY
for notice in espeakng-loader-0.2.4-LICENSE espeakng-loader-0.2.4-build.txt espeakng-loader-0.2.4-build.sh; do
    install -m 0644 "$HERE/provision/bundles/$notice" "$WORK/paradee-wheels/$notice"
done
install -m 0644 "$WORK/espeak-ng-1.52.0.tar.gz" "$EXTRACT/plebian-os/espeak-ng-1.52.0.tar.gz"
for notice in espeakng-loader-0.2.4-LICENSE espeakng-loader-0.2.4-build.txt espeakng-loader-0.2.4-build.sh; do
    install -m 0644 "$HERE/provision/bundles/$notice" "$EXTRACT/plebian-os/$notice"
done
# Optional explicit source carrier is staged only after complete digest/graph checks.
# Its immutable manifest and helper bytes are reviewed with the final source tuple.
if [ -n "${KILIX_SOURCE_CARRIER_MANIFEST:-}${KILIX_SOURCE_CARRIER_SHA256:-}" ]; then
    python3 "$HERE/provision/plebian-os-source-carrier" stage "$EXTRACT/plebian-os/source-carrier"
fi
cp "$HERE/provision/plebian-os-source-carrier" "$EXTRACT/plebian-os/"

# Zell is not a default image carrier. The archive stays in the source tree
# for a supported upgrade. A build that has already staged
# plebian-os/zell-0.1.1-x86_64.tar.xz still gives that file to the image
# package through --payload-if. Nothing here copies it onto the disc, and
# the image package does not claim /usr/libexec/kilix-zell.

# The Neuronte faces Kilix 95 reads, for an installation without network: the
# files provision/neuronte-payload.json pins at NEURONTE_REF, as one xz tar that
# first boot verifies file by file before building build/libneuronte.so. A
# supplied PLEBIAN_OS_NEURONTE_ARCHIVE is checked the same way; without one the
# build fetches only the pinned files (blob-less, about 37 MB).
if [ -n "${NEURONTE_REF:-}" ]; then
    neuronte_archive="${PLEBIAN_OS_NEURONTE_ARCHIVE:-}"
    if [ -z "$neuronte_archive" ]; then
        echo "==> fetching the pinned Neuronte files for the image"
        neuronte_archive="$WORK/neuronte-$NEURONTE_REF.tar.xz"
        python3 "$HERE/provision/install-neuronte.py" fetch-archive --xz \
            --manifest "$HERE/provision/neuronte-payload.json" \
            --ref "$NEURONTE_REF" --repo "${NEURONTE_REPO:-}" --out "$neuronte_archive" \
            || { echo "could not fetch the pinned Neuronte files" >&2; exit 1; }
    fi
    xz -t -- "$neuronte_archive" \
        || { echo "the Neuronte image archive is not an xz file: $neuronte_archive" >&2; exit 1; }
    python3 "$HERE/provision/install-neuronte.py" verify \
        --manifest "$HERE/provision/neuronte-payload.json" --ref "$NEURONTE_REF" \
        --archive "$neuronte_archive"
    install -m 0644 "$neuronte_archive" "$EXTRACT/plebian-os/neuronte-$NEURONTE_REF.tar.xz"
elif release_requires_neuronte; then
    echo "$PLEBIAN_OS_VERSION carries Neuronte; NEURONTE_REF is not set" >&2
    exit 1
fi

cp "$HERE/provision/plebian-os-provision.sh"     "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-firstboot.service" "$EXTRACT/plebian-os/"
# Packaged first boot runs this copy against the disc payloads. The public
# default branch still resolves those archives beside the old shared data directory.
mkdir -p "$EXTRACT/plebian-os/image-models/bundles"
install -m 0644 "$HERE/provision/install-image-models.py" \
    "$EXTRACT/plebian-os/image-models/install-image-models.py"
for image_model_pin in \
    basic-pitch-model.json \
    command-model.json \
    demucs-model.json \
    paradee-model.json \
    en-core-web-sm-model.json \
    playalong-models.json \
    pp-ocrv6-small-det-model.json \
    pp-ocrv6-small-rec-model.json \
    paradee-wheels.json \
    espeak-ng-source.json
do
    install -m 0644 "$HERE/provision/$image_model_pin" \
        "$EXTRACT/plebian-os/image-models/$image_model_pin"
done
for image_model_notice in \
    espeakng-loader-0.2.4-LICENSE \
    espeakng-loader-0.2.4-build.txt \
    espeakng-loader-0.2.4-build.sh
do
    install -m 0644 "$HERE/provision/bundles/$image_model_notice" \
        "$EXTRACT/plebian-os/image-models/bundles/$image_model_notice"
done
cp "$HERE/provision/plebian-os-firstboot-attempt" "$EXTRACT/plebian-os/"
cp "$HERE/provision/install-deps.sh"             "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-install-ollama-converter" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-install-diarization-converter" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-install-encodec-converter" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-install-kilix-vulkan-tts" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-install-kilix-ollama-runtime" "$EXTRACT/plebian-os/"
if ollama_carrier_required "$PLEBIAN_OS_VERSION"; then
    install -m 0644 "$OLLAMA_MANIFEST" \
        "$EXTRACT/plebian-os/ollama-release.env"
fi
cp "$HERE/provision/plebian-os-native-runtime" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-qt-runtime" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-mpv-runtime" "$EXTRACT/plebian-os/"
for native_module in native_package.py native_state.py native_process.py native_runtime.py; do
    install -m 0644 "$HERE/provision/$native_module" "$EXTRACT/plebian-os/$native_module"
done
cp "$HERE/provision/plebian-os-update.sh"        "$EXTRACT/plebian-os/"
# The installer image does not carry the closure selector. The tools package
# does not install it either. Checkout provisioning installs it from the
# source tree when pleb and kilix are not both installed from apt.
cp "$HERE/provision/plebian-os-nvidia-driver" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-record-installed-user" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-apt-snapshot-generator" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-installer-sources-digest" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-offline-install" "$EXTRACT/plebian-os/"
cp "$HERE/provision/plebian-os-installer-apt" "$EXTRACT/plebian-os/"
if [ -n "${PLEBIAN_OS_APT_SNAPSHOT:-}" ]; then
    install -m 0644 "$INSTALLER_APT_SNAPSHOT" "$EXTRACT/plebian-os/apt-snapshot"
fi
printf '%s\n' "$PLEBIAN_OS_IDENTITY_PROFILE" > "$EXTRACT/plebian-os/identity-profile"
chmod 0644 "$EXTRACT/plebian-os/identity-profile"
install -m 0644 "$HERE/VERSION" "$EXTRACT/plebian-os/VERSION"
install -m 0644 "$DESKTOP_WALLPAPER" "$EXTRACT/plebian-os/desktop-wallpaper.png"
install -m 0644 "$LIGHTDM_GREETER_CONFIG" "$EXTRACT/plebian-os/lightdm-gtk-greeter.conf"
mkdir -p "$EXTRACT/plebian-os/doc/installer"
install -m 0644 "$INSTALLER_ATTRIBUTION" "$EXTRACT/plebian-os/doc/installer/ATTRIBUTION.md"
install -m 0644 "$GPL2_LICENSE" "$EXTRACT/plebian-os/doc/COPYING.GPL-2"
voice_bundle_sha256=""
if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ] && [ "$PLEBIAN_OS_VERSION" = 0.2.4 ]; then
    voice_dir="$(realpath "$WORK")/kilix-voice"
    package_voice_source "$voice_dir" "$KILIX_VOICE_REF"
    voice_bundle_sha256="$(sha256sum "$voice_dir/kilix-voice.bundle" | cut -d' ' -f1)"
fi
write_build_info "$EXTRACT/plebian-os/build-info.env"
write_firstboot_env "$EXTRACT/plebian-os/firstboot.env"

# Point the installer at the preseed and run it unattended. The language,
# country and keyboard questions are asked by localechooser BEFORE the preseed
# file is read, so priority=critical alone won't skip them — pass locale=/keymap=
# on the kernel command line. Both come from the preseed itself (edit them
# there), so the whole thing stays configurable in one place.
LOCALE="$(sed -n 's/^d-i debian-installer\/locale string //p'          "$PRESEED" | head -1)"
KEYMAP="$(sed -n 's/^d-i keyboard-configuration\/xkb-keymap select //p' "$PRESEED" | head -1)"
: "${LOCALE:=en_US.UTF-8}"; : "${KEYMAP:=us}"
# priority=high, not critical. Everything the preseed answers stays silent
# either way — debconf never asks a question it already has an answer for — but
# netcfg asks for the wireless network list and its passphrase at *high*
# priority. At critical those two are skipped, so a machine with no Ethernet
# auto-selected its wireless interface, was never shown the available networks,
# and went straight to a passphrase prompt for an empty ESSID, reporting
# "invalid passphrase" with no way to choose a network. An installer that
# cannot reach the network cannot finish first boot. The packages are already
# on the disc; first boot still needs the network for payloads that are not
# packages.
BOOTARGS="auto=true priority=high locale=$LOCALE keymap=$KEYMAP file=/cdrom/preseed.cfg"
echo "    boot args: $BOOTARGS"

# Patch both the BIOS (isolinux) and UEFI (grub) boot configs where present.
# CRUCIAL: insert our args right after the initrd/vmlinuz path — i.e. BEFORE the
# `---` marker. d-i's localechooser (language/country/keyboard) runs before it
# reads the preseed, and only honours locale=/keymap=/priority= that appear
# before `---`; args after `---` are processed too late to skip those prompts.
add_bootarg() { sed -i "/append/ s#\(initrd=[^[:space:]]*\)#\1 $BOOTARGS#" "$1" 2>/dev/null || true; }
for cfg in "$EXTRACT"/isolinux/*.cfg "$EXTRACT"/isolinux/*/*.cfg; do
    [ -f "$cfg" ] && add_bootarg "$cfg"
done
if [ -f "$EXTRACT/boot/grub/grub.cfg" ]; then
    sed -i "/vmlinuz/ s#\(vmlinuz\)#\1 $BOOTARGS#" "$EXTRACT/boot/grub/grub.cfg" || true
fi

# Default media must never start an install merely because nobody pressed a
# key.  Autoboot is an explicit VM/kiosk opt-in and gets a deterministic BIOS
# and UEFI countdown even when the source image omitted one.
configure_boot_menu_policy "$EXTRACT" "${PLEBIAN_OS_AUTOBOOT:-0}"

echo "==> building the Plebian-OS packages"
pkg_debs="$WORK/core-debs"
mkdir -p "$pkg_debs"
# Core package versions are shared across images. Use their changelog epoch.
env -u SOURCE_DATE_EPOCH "$HERE/build/build-debs.sh" "$pkg_debs"
echo "==> packaging per-image files so dpkg owns them"
image_version="$(dpkg-parsechangelog -l "$HERE/debian/changelog" -S Version)"
image_arch="$(dpkg --print-architecture)"
image_deb="$pkg_debs/plebian-os-image-files_${image_version}_${image_arch}.deb"
image_cmd=(
    "$HERE/build/package-owned-image.sh"
    --version "$image_version"
    --output "$image_deb"
    --record "$EXTRACT/plebian-os/build-info.env:/etc/plebian-os/build-info.env"
    --record "$EXTRACT/plebian-os/identity-profile:/etc/plebian-os/identity-profile"
    --record "$EXTRACT/plebian-os/firstboot.env:/etc/default/plebian-os"
    --payload "$EXTRACT/plebian-os/default-models.tar.xz:default-models.tar.xz"
    --payload "$EXTRACT/plebian-os/basic-pitch-icassp-2022-onnx.tar.xz:basic-pitch-icassp-2022-onnx.tar.xz"
    --payload "$EXTRACT/plebian-os/demucs-htdemucs-6s.tar:demucs-htdemucs-6s.tar"
    --payload "$EXTRACT/plebian-os/paradee-8m-v1.2.tar:paradee-8m-v1.2.tar"
    --payload "$EXTRACT/plebian-os/en-core-web-sm-3.8.0.tar:en-core-web-sm-3.8.0.tar"
    --payload "$EXTRACT/plebian-os/pp-ocrv6-small-det.tar:pp-ocrv6-small-det.tar"
    --payload "$EXTRACT/plebian-os/pp-ocrv6-small-rec.tar:pp-ocrv6-small-rec.tar"
    --payload-if "$EXTRACT/plebian-os/zell-0.1.1-x86_64.tar.xz:zell-0.1.1-x86_64.tar.xz"
    --payload-dir-if "$EXTRACT/plebian-os/source-carrier:source-carrier"
    --file "$EXTRACT/plebian-os/espeak-ng-1.52.0.tar.gz:/usr/share/plebian-os/notices/espeak-ng/espeak-ng-1.52.0.tar.gz"
    --untar "$EXTRACT/plebian-os/paradee-8m-v1.2.tar:/usr/lib/kilix/paradee:onnx/paradee_int8.onnx,config.json,notices/LICENSE-apache-2.0.txt"
)
if [ -n "$voice_bundle_sha256" ]; then
    image_cmd+=(--file "$voice_dir/kilix-voice.bundle:/usr/share/plebian-os/kilix-voice.bundle"
                --file "$voice_dir/LICENSE:/usr/share/plebian-os/notices/kilix-voice/LICENSE")
fi
for neuronte in "$EXTRACT"/plebian-os/neuronte-*.tar.xz; do
    [ -f "$neuronte" ] || continue
    image_cmd+=(--payload "$neuronte:${neuronte##*/}")
done
echo "==> installing the locked Paradee wheels into the image package"
python3 "$HERE/provision/install-image-models.py" \
    --materialize-paradee-venv "$WORK/paradee-venv" \
    --paradee-wheels "$WORK/paradee-wheels"
image_cmd+=(--tree "$WORK/paradee-venv:/usr/lib/kilix/pd")
if ollama_carrier_required "$PLEBIAN_OS_VERSION"; then
    python3 "$HERE/build/stage-image-ollama.py" "$OLLAMA_MANIFEST" "$OLLAMA_CARRIER" \
        "$PLEBIAN_OS_VERSION" "$WORK/image-ollama"
    python3 "$HERE/build/stage-image-pocket-converter.py" "$WORK/image-pocket-converter"
    image_cmd+=(--tree "$WORK/image-ollama/runtime:/usr/lib/plebian-os/ollama"
                --tree "$WORK/image-ollama/doc:/usr/share/doc/ollama-runtime")
    image_cmd+=(--tree "$WORK/image-pocket-converter:/usr/lib/plebian-os/ollama")
    if [ "$image_arch" = amd64 ]; then
        python3 "$HERE/build/stage-image-diarization.py" "$WORK/image-diarization"
        image_cmd+=(--tree "$WORK/image-diarization:/usr/lib/plebian-os/kilix-diarization-convert")
    fi
fi
if [ "${PLEBIAN_OS_INSTALL_UV:-0}" = 1 ]; then
    bash "$HERE/build/stage-image-uv.sh" "$PLEBIAN_OS_UV_VERSION" "$image_arch" "$WORK/image-uv"
    image_cmd+=(--tree "$WORK/image-uv:/usr")
fi
"${image_cmd[@]}"
# The installer gets these files from the image package, so the disc does not
# carry a second, loose copy of them.
for packaged_file in default-models.tar.xz basic-pitch-icassp-2022-onnx.tar.xz \
    demucs-htdemucs-6s.tar paradee-8m-v1.2.tar en-core-web-sm-3.8.0.tar \
    pp-ocrv6-small-det.tar pp-ocrv6-small-rec.tar espeak-ng-1.52.0.tar.gz; do
    rm -- "$EXTRACT/plebian-os/$packaged_file"
done
rm -f -- "$EXTRACT"/plebian-os/neuronte-*.tar.xz
# The image package owns these bytes now. Release the private staging trees
# before copying the signed package repository and writing the finished ISO.
rm -rf -- "$WORK/paradee-venv" "$WORK/paradee-wheels" "$WORK/image-ollama" \
    "$WORK/image-pocket-converter" "$WORK/image-diarization" "$WORK/image-uv"
image_payload_package="$(dpkg-deb -f "$image_deb" Package)"
image_payload_version="$(dpkg-deb -f "$image_deb" Version)"
image_payload_arch="$(dpkg-deb -f "$image_deb" Architecture)"
image_final="$pkg_debs/${image_payload_package}_${image_payload_version}_${image_payload_arch}.deb"
[ "$image_final" != "$image_deb" ]
mv -- "$image_deb" "$image_final"
echo "==> adding the pinned Debian and project dependencies"
"$HERE/build/fetch-disc-closure.sh" "$pkg_debs"
"$HERE/build/fetch-disc-closure.sh" --project "$pkg_debs"
echo "==> signing the installer package repository"
"$HERE/build/write-disc-apt.sh" "$pkg_debs" "$EXTRACT/plebian-os/apt"
rm -rf -- "$pkg_debs"

echo "==> storing repeated installer files once"
python3 "$HERE/build/link-repeated-files.py" "$EXTRACT"

echo "==> refreshing installer media checksums"
python3 "$INSTALLER_BRANDER" refresh-md5 "$EXTRACT"

echo "==> repacking -> $OUT_ISO"
OUT_TMP="$OUT_STAGE/output.iso"
# Reuse the source ISO's own boot layout so BIOS + UEFI both keep working.
xorriso -indev "$SRC_ISO" -report_el_torito as_mkisofs 2>/dev/null > "$WORK/mkisofs.args" \
    || { echo "could not read the source ISO boot layout" >&2; exit 1; }
[ -s "$WORK/mkisofs.args" ] || { echo "source ISO reported an empty boot layout" >&2; exit 1; }
mapfile -t mkisofs_argv < <(python3 - "$WORK/mkisofs.args" <<'PY'
import shlex
import sys

text = []
for line in open(sys.argv[1], encoding="utf-8", errors="replace"):
    if line.lstrip().startswith("-outdev"):
        continue
    text.append(line)
tokens = shlex.split("".join(text))
i = 0
while i < len(tokens):
    token = tokens[i]
    if token in ("-V", "-volid"):
        i += 2
        continue
    print(token)
    i += 1
PY
)
[ "${#mkisofs_argv[@]}" -gt 0 ] || {
    echo "source ISO boot layout parsed to an empty argument list" >&2
    exit 1
}
# Normalize public image ownership and modes without widening permissions on
# the build machine. Keep executable files executable, regardless of its umask.
xorriso -as mkisofs -V "$PLEBIAN_OS_ISO_VOLUME_ID" \
    --modification-date="$ISO_SOURCE_DATE_XORRISO" \
    --set_all_file_dates "$ISO_SOURCE_DATE_XORRISO" \
    "${mkisofs_argv[@]}" -r -o "$OUT_TMP" "$EXTRACT"

# Refuse to replace a known-good output with a nominally successful but
# non-bootable image. Debian amd64 netinst media should retain both an MBR boot
# signature and at least one El Torito boot entry.
sig="$(dd if="$OUT_TMP" bs=1 skip=510 count=2 2>/dev/null | od -An -tx1 | tr -d ' ')"
[ "$sig" = 55aa ] || { echo "rebuilt ISO lacks an isohybrid MBR signature" >&2; exit 1; }
xorriso -indev "$OUT_TMP" -report_el_torito plain 2>/dev/null > "$WORK/boot-report"
grep -q 'El Torito boot img.*BIOS' "$WORK/boot-report" \
    || { echo "rebuilt ISO has no BIOS El Torito boot image" >&2; exit 1; }
grep -q 'El Torito boot img.*UEFI' "$WORK/boot-report" \
    || { echo "rebuilt ISO has no UEFI El Torito boot image" >&2; exit 1; }
actual_volume_id="$(xorriso -indev "$OUT_TMP" -pvd_info 2>&1 \
    | sed -n "s/^Volume id    : '\(.*\)'$/\1/p" | head -1)"
[ "$actual_volume_id" = "$PLEBIAN_OS_ISO_VOLUME_ID" ] \
    || { echo "rebuilt ISO has wrong volume ID: $actual_volume_id" >&2; exit 1; }
mv -f "$OUT_TMP" "$OUT_ISO"

echo "==> done: $OUT_ISO"
echo "    install it like normal Debian; the disc installs task-pleb-desktop"
echo "    and first boot uses the packaged pleb and kilix session."
