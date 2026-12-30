#!/usr/bin/env bash
# install-deps.sh — install every APT runtime dependency Plebian-OS needs.
#
# The single source of truth for the first-boot dependency set: the provisioner
# (plebian-os-provision) calls this, and it is deployed to the target as
# /usr/sbin/plebian-os-install-deps so you can re-run it to debug a bad
# dependency later.  Packages are installed in labelled groups, and a summary at
# the end names any group that failed — so a broken/renamed package is easy to
# find instead of hiding inside one giant apt line.
#
#   sudo plebian-os-install-deps            # install everything
#   plebian-os-install-deps --dry-run       # just print what it would do
#   plebian-os-install-deps --packaged-runtime # dependencies for packaged Pleb and Kilix
#   plebian-os-install-deps --qualification # add qualification-only packages
#   plebian-os-install-deps --vulkan        # add the Mesa Vulkan runtime
#   plebian-os-install-deps --vulkan-nouveau # add Mesa Vulkan + Nouveau firmware
#   plebian-os-install-deps --vulkan-tts    # add Vulkan plus the optional,
#                                           # pinned Pocket converter closure
#   plebian-os-install-deps --qualification --vulkan
#                                           # also add vulkaninfo for qualification
#
# preseed/preseed.cfg's pkgsel/include mirrors the packaged runtime set.
# The checkout path also installs the build toolchain and LicheeRV host compilers.
set -uo pipefail

DRY_RUN=0
PACKAGED_RUNTIME=0
QUALIFICATION=0
VULKAN=0
VULKAN_NOUVEAU=0
VULKAN_TTS=0
MODEL_CONVERTERS=0
for arg in "$@"; do
    case "$arg" in
        --dry-run) DRY_RUN=1 ;;
        --packaged-runtime) PACKAGED_RUNTIME=1 ;;
        --qualification) QUALIFICATION=1 ;;
        --vulkan) VULKAN=1 ;;
        --vulkan-nouveau) VULKAN=1; VULKAN_NOUVEAU=1 ;;
        --vulkan-tts) VULKAN=1; VULKAN_TTS=1 ;;
        --model-converters) MODEL_CONVERTERS=1 ;;
        *)
            printf 'usage: %s [--dry-run] [--packaged-runtime] [--qualification] [--vulkan|--vulkan-nouveau] [--vulkan-tts] [--model-converters]\n' \
                "$0" >&2
            exit 2
            ;;
    esac
done
PLEBIAN_OS_ROOT_SESSION_HOME="${PLEBIAN_OS_ROOT_SESSION_HOME:-/var/lib/plebian-os/session}"

log()  { printf '\033[1;36m[deps]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[deps]\033[0m %s\n' "$*" >&2; }

die()  { printf '\033[1;31m[deps] %s\033[0m\n' "$*" >&2; exit 1; }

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
# repository from becoming a candidate. Hiding that source is not enough to
# keep an installed package: the install itself has to refuse removals, because
# apt would otherwise remove a package whose dependency only the hidden source
# can satisfy. The private apt.conf sets Dir::Etc::main to /dev/null and
# points Dir::Etc::Parts at an empty directory, so the operator apt.conf and
# an apt.conf.d snippet cannot add a package either. Validated
# Acquire::{http,https,ftp}::Proxy values, including a per-host DIRECT and an
# optional userinfo, are copied into that file. A value with userinfo makes
# the file mode 0600. A proxy auto-detect program is not. A copied proxy
# cannot forge a package, because the signed Release check still applies.
# $1 is an
# absolute directory this function fills. $2 is install or lifetime. $3 is the
# install snapshot id, empty outside that phase. $4 is the codename. $5 is the
# operator apt directory, the one that contains sources.list. On success,
# $1/indexes lists the release indexes. On failure, $1/failure names the
# provenance refusal and the function returns 1.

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
# sources, pins, list cache, and apt.conf snippets are not on this command.
# The private apt.conf sets Dir::Etc::main to /dev/null, because APT_CONFIG
# does not replace apt's default main file, and points Dir::Etc::Parts at an
# empty directory so apt.conf.d is not read. Validated Acquire proxy values
# from the operator configuration are the only settings copied into that file.
# A copied value that contains userinfo is a credential, so that file is then
# mode 0600.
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

bounded_curl() {
    local output="$1" max_bytes="$2"
    shift 2
    local connect_time="${PLEBIAN_OS_DOWNLOAD_CONNECT_TIMEOUT:-20}"
    local max_time="${PLEBIAN_OS_UV_DOWNLOAD_MAX_TIME:-120}"
    local size=0 rc=0
    case "$max_bytes:$max_time:$connect_time" in
        *[!0-9:]*|0:*|*:0:*|*:0) warn "download limits must be positive integers"; return 2 ;;
    esac
    curl --connect-timeout "$connect_time" --max-time "$max_time" \
        --max-filesize "$max_bytes" "$@" -o "$output" || rc=$?
    if [ -e "$output" ]; then
        size="$(wc -c < "$output")" || return 1
        if [ "$size" -gt "$max_bytes" ]; then
            rm -f -- "$output"
            warn "download exceeded $max_bytes bytes"
            return 63
        fi
    fi
    return "$rc"
}

prepare_root_session_home() {
    local resolved metadata
    case "$PLEBIAN_OS_ROOT_SESSION_HOME" in
        /var/lib/plebian-os/*) ;;
        *) warn "privileged staging must stay under /var/lib/plebian-os"; return 1 ;;
    esac
    resolved="$(readlink -m -- "$PLEBIAN_OS_ROOT_SESSION_HOME" 2>/dev/null)" \
        || { warn "could not resolve privileged staging path"; return 1; }
    [ "$resolved" = "$PLEBIAN_OS_ROOT_SESSION_HOME" ] \
        || { warn "privileged staging path contains a symlink"; return 1; }
    [ ! -L "$PLEBIAN_OS_ROOT_SESSION_HOME" ] \
        || { warn "privileged staging path is a symlink"; return 1; }
    if [ -e "$PLEBIAN_OS_ROOT_SESSION_HOME" ] \
        && [ ! -d "$PLEBIAN_OS_ROOT_SESSION_HOME" ]; then
        warn "privileged staging path is not a directory"
        return 1
    fi
    install -d -o root -g root -m 0700 -- "$PLEBIAN_OS_ROOT_SESSION_HOME" \
        || { warn "could not create privileged staging directory"; return 1; }
    if [ ! -d "$PLEBIAN_OS_ROOT_SESSION_HOME" ] \
        || [ -L "$PLEBIAN_OS_ROOT_SESSION_HOME" ]; then
        warn "privileged staging directory became unsafe"
        return 1
    fi
    if ! chown root:root -- "$PLEBIAN_OS_ROOT_SESSION_HOME" \
        || ! chmod 0700 -- "$PLEBIAN_OS_ROOT_SESSION_HOME"; then
        warn "could not secure privileged staging directory"
        return 1
    fi
    metadata="$(stat -c '%u:%g:%a' -- "$PLEBIAN_OS_ROOT_SESSION_HOME" 2>/dev/null)" \
        || { warn "could not inspect privileged staging directory"; return 1; }
    [ "$metadata" = 0:0:700 ] \
        || { warn "privileged staging directory must be root:root mode 0700"; return 1; }
}

# uv 0.12.3 adds its Rust target triple to `uv --version` while retaining the
# pinned semantic version as the second field. Accept that documented shape,
# but reject arbitrary suffix text so the release check still proves the exact
# requested binary version.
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

# "group label|space-separated packages" — grouped so a failure is easy to
# locate. The base graphical stack + git/curl are usually already present from
# the Debian install; re-listing them here keeps this a complete, self-standing
# dependency manifest.
DEP_GROUPS=(
    "X + display manager + window manager|xserver-xorg xinit lightdm accountsservice openbox x11-xserver-utils x11-utils xterm"
    # X has no clipboard *store*: a selection is owned by a live client and
    # transferred on demand, so it ceases to exist when that client exits.
    # Full desktops hide this with a clipboard manager; a bare openbox
    # session has none, which is why copying in one app and pasting after
    # closing it yields nothing. autocutsel supplies the missing owner and
    # can also keep PRIMARY and CLIPBOARD in step, which are otherwise
    # entirely independent here. xclip is not required for that, but it is
    # how anyone diagnoses the next clipboard report.
    "clipboard ownership + inspection|autocutsel xclip"
    # Scripted X input and window control: agents and pane tooling send keys,
    # move the pointer and find windows through it on every release image.
    "X input + window automation|xdotool"
    # ShellCheck lints shell scripts. Agents and people editing the stack's own
    # scripts run it before commit, and CI runs it on every push; a machine
    # without it cannot run the same check locally.
    "shell script linting|shellcheck"
    # htop shows processes, CPU and memory interactively; the first thing a
    # person reaches for when the machine is slow, and not in Debian's base.
    "interactive process viewer|htop"
    # strace shows the system calls a process makes: why a program hangs, which
    # file it cannot open, which socket it waits on. Not in Debian's base.
    "system call tracer|strace"
    "base system glue|sudo network-manager"
    "repo clone + engine fetch|git curl tar unzip ca-certificates"
    "ISO authoring + inspection|xorriso"
    "bash tutorial prerequisites|bash python3 coreutils findutils grep sed gawk diffutils procps util-linux"
    # Provide /usr/bin/python for scripts and tools that use the unversioned
    # command. Debian owns the symlink and follows its default Python 3.
    "Python command compatibility|python-is-python3"
    "kilix GL + keyboard|libgl1 libegl1 libxkbcommon0 libxkbcommon-x11-0 libxcb-xkb1"
    # Ollama's Vulkan backend is carried in the base image on 0.2.2. Mesa's
    # CPU Vulkan device is ignored by ggml's default device enumeration, so a
    # machine without a hardware GPU retains Ollama's optimized CPU backend.
    "Vulkan loader + Mesa ICDs|libvulkan1 mesa-vulkan-drivers"
    # The session runs with TERM=xterm-kitty. Kilix installs the engine's own
    # entry into the user's ~/.terminfo, but root, sudo and any other account
    # resolve through the system database, so a strict ncurses program run
    # there would see an unknown terminal without this.
    "terminfo for the engine|kitty-terminfo"
    "fonts|fonts-jetbrains-mono fonts-noto-color-emoji"
    # PDF Conversion uses this standard-library venv support with a
    # hash-locked pip install independently of uv. The coordinated 0.1.9
    # release also installs its required, verified uv pin as system tooling.
    "kilix desktop + app providers (python)|python3-pil python3-numpy python3-scipy python3-xlib python3-websockets python3-venv python3-tk"
    # Playalong links SDL2 for output and libsndfile for stem decode. Keep the
    # runtime libraries explicit rather than relying on the -dev toolchain.
    # Kilix Amp links libfluidsynth in-process and reads a General MIDI
    # SoundFont; it never runs the fluidsynth *player*, and the player's
    # package ships a systemd user unit Debian enables for every login, which
    # opens and holds the default sound card -- the card dictation records
    # from. So the runtime library package is what belongs here, next to the
    # SoundFont the renderer loads. (The player still reaches the image as a
    # hard dependency of libfluidsynth-dev below; disable_audio_holding_user_units
    # in plebian-os-provision.sh is what keeps its unit from running.)
    "audio|pulseaudio pulseaudio-utils pulsemixer alsa-utils libfluidsynth3 fluid-soundfont-gm timgm6mb-soundfont libsdl2-2.0-0 libsndfile1"
    # Read-aloud's synthesizer, plus the mbrola runtime its optional quality
    # tier drives. The mbrola *voice databases* (mbrola-us1) are non-free. The
    # image now enables the non-free component, so they are installable — but
    # they stay off this list deliberately: the quality tier is a user opt-in,
    # and plain espeak-ng remains the fallback. Enabling a component only makes
    # a package reachable; it does not oblige the image to ship it.
    # Dictation's library and model are pinned downloads owned by Kilix's
    # installer; unzip is listed in the fetch group above to extract both
    # verified archives.
    "voice (tts/stt)|espeak-ng mbrola poppler-utils"
    # mpv is the image's general media player: ffmpeg above is the codec and
    # capture toolchain rather than something a user opens, and kilix-amp
    # covers music only. Video, and anything else a file manager or desktop
    # link hands off, needs a player that is present on a fresh install.
    "media + nested-X auth + X dialogs|ffmpeg mpv xauth zenity"
    # Browsers can render a PDF, but a desktop install still needs a dedicated
    # local-document handler for file associations, printing, forms, and
    # annotations. Evince is the GTK viewer shipped by the image from 0.1.9.
    "documents|okular evince"
    # feh is the still-image viewer. Evince is PDF, mpv is video, and
    # xfce4-screenshooter captures rather than opens an existing file. A file
    # manager or desktop link handing off a PNG or JPEG needs a viewer present
    # on a fresh install. 3.10.3-1 is in the 0.2.2 apt snapshot.
    "images|feh"
    # PDF Conversion's page OCR runs Debian's Tesseract as a program, beside
    # RapidOCR in its own locked runtime. It reads scans when no Granite model
    # is installed. tesseract-ocr depends on the eng and osd language data;
    # eng is named because the converter requires it. Apache-2.0.
    "page OCR|tesseract-ocr tesseract-ocr-eng"
    "session-log archiving|zstd"
    "optional diarization converter GCC runtimes|libgomp1 libgfortran5 libquadmath0"
    # F103 exposes the common archive formats from both its TUI and app. Keep
    # the command providers and their runtime libraries present independently
    # of its uv-locked Python/Brotli application environment.
    # Kilix builds the object detector on first use, including on packaged desktops.
    "0.2.1 compression providers|zlib1g zlib1g-dev libbz2-1.0 liblzma5 libzstd1 bzip2 xz-utils zip"
    # Packaged desktops also build game text renderers on first use.
    "game font headers|libfreetype-dev libfontconfig-dev"
    # Kilix builds Camera Recorder on first use, including on packaged desktops.
    # libsqlite3-dev supplies both sqlite3.h and the unversioned linker input.
    "camera recorder headers|libsqlite3-dev libssl-dev libpng-dev"
    # Chromium is the always-present graphical browser and default link
    # handler. Firefox ESR is deliberately absent here: F107-B installs it in
    # the same transaction that selects it as the alternative default. The
    # text browser (Chawan, via `kilix chawan`) is built from source on first
    # use rather than packaged, so what it needs from apt is headers, not a
    # program:
    # libssh2 is what gives it sftp://, and brotli is what lets it decode the
    # encoding most of the web now serves. Kilix's installer can build libssh2
    # itself and can drop SFTP entirely when it is missing, but both are
    # fallbacks — listing them here is what makes the ordinary install
    # complete.
    "base browser + terminal browser build|chromium libssh2-1-dev libbrotli-dev"
    # The Pleb desktop binds Print, Alt+Print and Shift+Print to XFCE's
    # screenshot tool. It must be explicit because no XFCE desktop task is
    # installed and --no-install-recommends cannot supply it incidentally.
    "desktop screenshots|xfce4-screenshooter"
    "desktop lock + power + authorization|xss-lock i3lock libxss1 libx11-6 libxres1 xfce4-power-manager xfconf lxpolkit"
    "desktop file and URI handlers|xdg-utils xdg-user-dirs desktop-file-utils shared-mime-info"
    "desktop bluetooth + removable media|blueman pulseaudio-module-bluetooth udisks2 udiskie gnome-disk-utility gir1.2-notify-0.7"
    "desktop physical printers|cups cups-client system-config-printer system-config-printer-udev"
    "desktop sound + input methods + accessibility|pavucontrol ibus ibus-gtk ibus-gtk3 ibus-gtk4 orca at-spi2-core"
    # PulseAudio owns audio. Pleb supplies an X11 capture backend and the
    # distribution installs WirePlumber's video-only profile. Neither
    # pipewire-pulse nor an audio-hardware monitor is part of this group.
    "desktop capture transport|pipewire pipewire-bin wireplumber libpipewire-0.3-dev gstreamer1.0-pipewire gstreamer1.0-x gstreamer1.0-plugins-base gstreamer1.0-plugins-good gir1.2-gst-plugins-base-1.0 gir1.2-gtk-3.0 python3-gi-cairo"
    # The shared Kilix SDK creates one delegated transient user scope per bus.
    # PAM owns the user manager; no ambient private cgroup path or global
    # service/manager environment override is installed.
    "desktop notifications + portal|systemd libpam-systemd polkitd python3-dbus python3-gi dbus-user-session dbus-x11 xfce4-notifyd libnotify-bin xdg-desktop-portal xdg-desktop-portal-gtk"
    # Kilix fingerlock uses Debian fprintd over the system bus. Packaged
    # installs get the same daemon from pleb-desktop. The fingerprint PAM
    # module is a separate package and is not selected here.
    "fingerprint reader runtime|fprintd"
    # F100's sandbox must not depend on portal/systemd dependency accidents.
    # These are the minimum F118-S0 identities; newer Debian security builds are accepted.
    "F100 sandbox runtime|bubblewrap=0.11.0-2+deb13u1 libseccomp2=2.6.0-2"
    # F101 shares one native codec library between Amp and the multiplexer.
    # ORT API21 is selected explicitly; no model or converter environment is
    # installed by this package group. Crypto headers remain in build toolchain.
    "F101 native codec dependencies|libonnxruntime1.21=1.21.0+dfsg-1 libonnxruntime-dev=1.21.0+dfsg-1 libsamplerate0=0.2.2-4+b2 libsamplerate0-dev=0.2.2-4+b2 libssl3t64=3.5.6-1~deb13u2"
    "disk management|gparted"
    "Zell operating-system stations|upower bluez scrot brightnessctl power-profiles-daemon nftables wtmpdb"
    # Redshift warms the display colour temperature at night. geoclue (its
    # Recommends) is not installed, so it needs a location from -l LAT:LON or
    # ~/.config/redshift.conf.
    "desktop colour temperature|redshift"
    "app streaming (Xvfb/VNC)|xvfb tigervnc-standalone-server tigervnc-common x11-xkb-utils xfonts-base"
    # Native Wayland applications reuse Kilix's existing X surfaces through a
    # supervised Weston X11 backend. Waydroid itself is a separately pinned
    # third-party closure and must not be pulled from an ambient apt index.
    # Plebian-OS 0.2.0 offers Kilix IceWM as an on-demand program. Keep every
    # development module selected by its pinned CMake configuration explicit;
    # relying on transitive packages makes a fresh --no-install-recommends
    # image fail one pkg-config check at a time on first selection.
    # kilix-secrets links libsodium 1.0.18 and libsystemd at provision time.
    # kilix-llm builds llama.cpp on first use with the CPU (OpenBLAS) and
    # Vulkan backends; packaged installs get the same set from pleb-desktop.
    "build toolchain|build-essential cmake pkg-config glslc libvulkan-dev spirv-headers libopenblas-dev libavformat-dev libavcodec-dev libavfilter-dev libavutil-dev golang-go nodejs npm python3-dev libx11-dev libxres-dev libxrandr-dev libxinerama-dev libxcursor-dev libxrender-dev libxcomposite-dev libxdamage-dev libxfixes-dev libimlib2-dev libxi-dev libxkbcommon-dev libxkbcommon-x11-dev libx11-xcb-dev libxcb-xkb-dev libdbus-1-dev libgl1-mesa-dev libxft-dev libxext-dev liblcms2-dev libcairo2-dev libglib2.0-dev libpoppler-glib-dev libharfbuzz-dev libxxhash-dev libsimde-dev libwayland-dev wayland-protocols libsdl2-dev libsdl2-image-dev libsndfile1-dev libfluidsynth-dev libsodium-dev libsystemd-dev"
    # F106's collector is read-only. dmidecode is invoked only through its
    # separately reviewed fixed privileged helper; no mutating hardware tools
    # or automatic sensors-detect run is part of provisioning.
    "0.2.1 hardware discovery|pciutils usbutils dmidecode lshw lm-sensors kmod ethtool smartmontools nvme-cli"
    # Required for 0.2.1 CPU-efficiency and release-performance evidence. The
    # package alone does not grant counter access: qualification records kernel
    # compatibility, perf_event_paranoid and least-privilege capabilities.
    "0.2.1 performance qualification|linux-perf"
    # ripgrep is what the coding agents reach for to search a tree. None of
    # the three bundles a copy, so without it here they fall back to
    # something slower or search nothing at all.
    # progress reports how far a running cp, mv, dd or tar has actually got by
    # reading its file descriptors from /proc. Without it a long image or
    # payload copy is indistinguishable from a hung one, and the usual reaction
    # to that is to kill it and start again.
    "cli utilities|tmux ncdu rsync ufw jq glances ripgrep progress"
    # Release machines track live Debian once first boot commits; this applies
    # its security updates daily (policy written by plebian-os-provision).
    "security updates|unattended-upgrades"
    # LicheeRV-Nano / SG2002 SDK host build dependencies. Taken from the
    # SDK's own host/debian and host/ubuntu Dockerfiles, minus the
    # developer-convenience packages those images carry (neovim,
    # asciinema, cscope, bzr, mercurial, cvs, subversion), and with the
    # Debian 13 substitutions the SDK predates: python3-setuptools for
    # python3-distutils, lz4 for liblz4-tool. tcl, openssh-client and
    # libncurses-dev are named directly rather than via their virtual
    # names so the install does not depend on Provides resolution.
    "licheerv-nano SDK host build|android-libext4-utils e2fsprogs android-sdk-libsparse-utils autoconf autoconf-archive automake bc bison ccache chrpath ckermit clang cpio debianutils device-tree-compiler diffstat dosfstools erofs-utils fakechroot fakeroot fatcat file flex gcc genext2fs gettext iputils-ping libacl1 libconfuse-dev libncurses-dev libtool locales lz4 mtools ninja-build openssh-client parallel parted picocom proot python3-flake8 python3-git python3-jinja2 python3-nose2 python3-pexpect python3-pip python3-setuptools python3-subunit scons slib socat squashfs-tools tcl texinfo tio tree u-boot-tools wget"
)

# Additive qualification-image packages. The distinct separator keeps these
# out of the parser that enforces exact base/preseed package parity.
QUAL_GROUPS=(
    "qualification nested X :: xserver-xephyr"
)

# The 0.2.2 base group already provides the loader and Mesa ICDs. Keep the
# accepted --vulkan switch as an idempotent compatibility spelling.
VULKAN_GROUPS=()

# Nouveau needs redistributable GPU firmware from non-free-firmware. Keep this
# provider-specific so Intel, AMD and software Vulkan selections do not acquire
# NVIDIA firmware. --vulkan-nouveau implies the common Vulkan closure above.
VULKAN_NOUVEAU_GROUPS=(
    "Nouveau firmware :: firmware-nvidia-graphics"
)

# vulkaninfo is evidence tooling, not an application runtime. It is installed
# only for a qualification image whose Vulkan lane was explicitly selected.
QUAL_VULKAN_GROUPS=(
    "qualification Vulkan probe :: vulkan-tools"
)

# Model Setup requires conversion software from 0.2.2.1 onward. These direct
# pins reproduced the catalog's Q8_0 model and projector hashes against the
# release Debian snapshot. python3-torch brings a large transitive closure, so
# this group stays separate from DEP_GROUPS and preseed.cfg. Provisioning
# selects --model-converters before installing the converter helpers.
# The runtime Vulkan path does not need these Python conversion packages after
# the user's local GGUF derivation has completed.
VULKAN_TTS_CONVERTER_GROUPS=(
    "Pocket TTS local converter :: python3-torch=2.6.0+dfsg-7 python3-numpy=1:2.2.4+ds-1 python3-sentencepiece=0.2.0-1+b3 python3-protobuf=3.21.12-11+deb13u1 python3-yaml=6.0.2-1+b2 python3-tqdm=4.67.1-5"
)

# The persistent speech runtime is also built locally and published only after
# its output closure matches exact hashes. The base toolchain already supplies
# CMake and the compiler; these two opt-in packages provide the pinned Vulkan
# headers and shader compiler. Neither is needed after the build, but automatic
# removal is unsafe because another local source build may share them.
VULKAN_TTS_BUILD_GROUPS=(
    "Pocket TTS Vulkan local build :: libvulkan-dev=1.4.309.0-1 glslc=2025.2-1"
)

if [ "$DRY_RUN" != 1 ] && [ "$(id -u)" -ne 0 ]; then
    warn "must run as root (try: sudo $0)"; exit 1
fi

# Release installs consult only the private Debian configuration. A development
# run keeps the previous system apt command, including whatever the operator
# configured. The updater passes the configuration it already prepared so every
# later install, and the final provenance record, use that same directory.
RELEASE_APT_CONFIG=""
RELEASE_APT_CONFIG_OWNED=0
cleanup_release_apt_config() {
    [ "$RELEASE_APT_CONFIG_OWNED" = 1 ] || return 0
    [ -n "$RELEASE_APT_CONFIG" ] || return 0
    rm -rf -- "$RELEASE_APT_CONFIG"
}
if [ "${PLEBIAN_OS_RELEASE_MODE:-0}" = 1 ]; then
    if [ -n "${PLEBIAN_OS_RELEASE_APT_CONFIG:-}" ]; then
        RELEASE_APT_CONFIG="$PLEBIAN_OS_RELEASE_APT_CONFIG"
        if [ ! -d "$RELEASE_APT_CONFIG" ] || [ -L "$RELEASE_APT_CONFIG" ] \
                || [ ! -f "$RELEASE_APT_CONFIG/apt.conf" ] \
                || [ ! -f "$RELEASE_APT_CONFIG/indexes" ]; then
            die "release apt configuration is missing; refusing the system apt configuration"
        fi
    else
        release_codename="${PLEBIAN_OS_APT_CODENAME:-}"
        release_phase="${APT_PROVENANCE_PHASE:-lifetime}"
        case "$release_phase" in
            install|lifetime) ;;
            *) die "unknown apt provenance phase" ;;
        esac
        if [ -z "$release_codename" ]; then
            # shellcheck disable=SC1091
            release_codename="$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-trixie}")"
        fi
        RELEASE_APT_CONFIG="$(mktemp -d)" || die "could not prepare the release apt configuration"
        RELEASE_APT_CONFIG_OWNED=1
        trap cleanup_release_apt_config EXIT
        if ! prepare_release_apt_config "$RELEASE_APT_CONFIG" "$release_phase" \
                "${PLEBIAN_OS_APT_SNAPSHOT:-}" "$release_codename" \
                "${PLEBIAN_OS_APT_SOURCES_ROOT:-/etc/apt}"; then
            release_reason="$(cat -- "$RELEASE_APT_CONFIG/failure" 2>/dev/null || true)"
            die "${release_reason:-could not prepare the release apt configuration}"
        fi
    fi
fi

deps_apt() {
    if [ -n "$RELEASE_APT_CONFIG" ]; then
        release_apt_get "$RELEASE_APT_CONFIG" "$@"
    else
        apt-get "$@"
    fi
}

deps_apt_plan() {
    if [ -n "$RELEASE_APT_CONFIG" ]; then
        echo "    + APT_CONFIG=$RELEASE_APT_CONFIG/apt.conf apt-get -o Dir::Etc::SourceList=$RELEASE_APT_CONFIG/sources.list -o Dir::Etc::SourceParts=$RELEASE_APT_CONFIG/sources.list.d $*"
    else
        echo "    + apt-get $*"
    fi
}

# Release installs never remove a package. A hidden operator source can make
# apt plan Remv for a package whose dependency only that source can upgrade.
# Simulate first, name those packages, and leave them installed.
release_install() {
    local plan="" removals="" plan_rc=0
    if [ -n "$RELEASE_APT_CONFIG" ]; then
        # Simulate without --no-remove so a planned Remv is visible and can
        # be named. The install itself still passes --no-remove.
        plan="$(deps_apt -s -o DPkg::Lock::Timeout=600 install -y --no-install-recommends "$@")" || plan_rc=$?
        removals="$(printf '%s\n' "$plan" | sed -n 's/^Remv \([^ ]\{1,\}\).*/\1/p')"
        if [ -n "$removals" ]; then
            warn "installing release packages would remove: $(printf '%s\n' "$removals" | tr '\n' ' ')"
            warn "those packages stay installed; the release packages were not changed"
            return 1
        fi
        if [ "$plan_rc" != 0 ]; then
            warn "could not plan the release package install"
            [ -z "$plan" ] || printf '%s\n' "$plan" >&2
            return 1
        fi
        deps_apt -o DPkg::Lock::Timeout=600 install -y --no-install-recommends --no-remove "$@"
        return $?
    fi
    deps_apt -o DPkg::Lock::Timeout=600 install -y --no-install-recommends "$@"
}

plan_install() {
    if [ -n "$RELEASE_APT_CONFIG" ]; then
        deps_apt_plan install -y --no-install-recommends --no-remove "$@"
    else
        deps_apt_plan install -y --no-install-recommends "$@"
    fi
}

# Keep version pins on the selected tokens. Base groups use them as floors,
# while optional groups pass exact versions to apt.
# The lists name the amd64 packages. On arm64, Debian has no libquadmath0, and
# its sentencepiece is the same source in one more binary rebuild.
DEPS_ARCH="$(dpkg --print-architecture 2>/dev/null || true)"
select_group_packages() {
    local group="$1" token
    local -n selected="$3"
    local -a candidates
    selected=()
    if [ "$PACKAGED_RUNTIME" = 1 ] && [ "$group" = "build toolchain" ]; then
        return 1
    fi
    read -r -a candidates <<< "$2"
    for token in "${candidates[@]}"; do
        if [ "$DEPS_ARCH" = arm64 ]; then
            case "$token" in
                libquadmath0) continue ;;
                python3-sentencepiece=0.2.0-1+b3) token=python3-sentencepiece=0.2.0-1+b4 ;;
            esac
        fi
        if [ "$PACKAGED_RUNTIME" = 1 ]; then
            case "${token%%=*}" in
                libssh2-1-dev|libbrotli-dev|libpipewire-0.3-dev|libonnxruntime-dev|libsamplerate0-dev|\
                gcc|clang|autoconf|autoconf-archive|automake|bison|ccache|device-tree-compiler|\
                flex|libconfuse-dev|libncurses-dev|libtool|ninja-build|scons) continue ;;
            esac
        fi
        selected+=("$token")
    done
    [ "${#selected[@]}" -gt 0 ]
}

export DEBIAN_FRONTEND=noninteractive
if [ "$DRY_RUN" = 1 ]; then
    deps_apt_plan update -y
elif [ -n "$RELEASE_APT_CONFIG" ]; then
    # apt-get update exits 0 when a fetch fails. --error-on=any makes that
    # failure visible. The message names no proxy value.
    deps_apt -o DPkg::Lock::Timeout=600 update -y --error-on=any \
        || die "could not reach the Debian archive; check the network connection and the apt proxy"
else
    deps_apt -o DPkg::Lock::Timeout=600 update -y || warn "apt-get update failed (continuing; installs may still work)"
fi

failed=()
for entry in "${DEP_GROUPS[@]}"; do
    name="${entry%%|*}"
    select_group_packages "$name" "${entry#*|}" packages || continue
    # A name=version token is a release floor: apt installs the current Debian
    # build, which must be at least that version. Background security upgrades
    # therefore never turn a re-run into a refused downgrade.
    request=(); floors=()
    for pkg in "${packages[@]}"; do
        request+=("${pkg%%=*}")
        [ "$pkg" = "${pkg%%=*}" ] || floors+=("$pkg")
    done
    log "installing group: $name"
    if [ "$DRY_RUN" = 1 ]; then
        plan_install "${request[@]}"
        for floor in "${floors[@]}"; do
            echo "    + require ${floor%%=*} >= ${floor#*=}"
        done
        continue
    fi
    # Wait for the dpkg lock rather than fail while unattended-upgrades holds it.
    if ! release_install "${request[@]}"; then
        warn "GROUP FAILED: $name"
        warn "    packages: ${packages[*]}"
        failed+=("$name")
        continue
    fi
    for floor in "${floors[@]}"; do
        pkg="${floor%%=*}"
        # dpkg-query expands these package fields; the shell must not.
        # shellcheck disable=SC2016
        # One line per installed architecture: a multiarch host (i386 for Steam,
        # for example) has several, and every one must meet the floor.
        installed="$(dpkg-query -W -f='${Status}\t${Version}\n' "$pkg" 2>/dev/null || true)"
        below=0
        [ -n "$installed" ] || below=1
        while IFS=$'\t' read -r status version; do
            if [ "$status" != "install ok installed" ] \
                || ! dpkg --compare-versions "$version" ge "${floor#*=}"; then
                below=1
            fi
        done <<<"$installed"
        if [ "$below" = 1 ]; then
            warn "GROUP FAILED: $name ($pkg is below the release floor ${floor#*=})"
            failed+=("$name")
            break
        fi
    done
done

# Qualification and optional groups pass their selected tokens directly to apt.
install_package_group() {
    local heading="$1" name="$2"
    local -a packages
    select_group_packages "$name" "$3" packages || return 0
    log "$heading: $name"
    if [ "$DRY_RUN" = 1 ]; then
        plan_install "${packages[@]}"
        return 0
    fi
    if ! release_install "${packages[@]}"; then
        warn "GROUP FAILED: $name"
        warn "    packages: ${packages[*]}"
        failed+=("$name")
    fi
}

if [ "$QUALIFICATION" -eq 1 ]; then
    for entry in "${QUAL_GROUPS[@]}"; do
        name=${entry%% :: *}
        pkgs=${entry#* :: }
        install_package_group "installing group" "$name" "$pkgs"
    done
    if [ "$VULKAN" -eq 1 ]; then
        for entry in "${QUAL_VULKAN_GROUPS[@]}"; do
            name=${entry%% :: *}; pkgs=${entry#* :: }
            install_package_group "qualification group" "$name" "$pkgs"
        done
    fi
fi

if [ "$VULKAN" -eq 1 ]; then
    for entry in "${VULKAN_GROUPS[@]}"; do
        name=${entry%% :: *}; pkgs=${entry#* :: }
        install_package_group "optional runtime group" "$name" "$pkgs"
    done
fi

if [ "$VULKAN_NOUVEAU" -eq 1 ]; then
    for entry in "${VULKAN_NOUVEAU_GROUPS[@]}"; do
        name=${entry%% :: *}; pkgs=${entry#* :: }
        install_package_group "optional runtime group" "$name" "$pkgs"
    done
fi

if [ "$VULKAN_TTS" -eq 1 ] || [ "$MODEL_CONVERTERS" -eq 1 ]; then
    for entry in "${VULKAN_TTS_CONVERTER_GROUPS[@]}"; do
        name=${entry%% :: *}; pkgs=${entry#* :: }
        install_package_group "optional converter group" "$name" "$pkgs"
    done
fi

if [ "$VULKAN_TTS" -eq 1 ]; then
    for entry in "${VULKAN_TTS_BUILD_GROUPS[@]}"; do
        name=${entry%% :: *}; pkgs=${entry#* :: }
        install_package_group "optional build group" "$name" "$pkgs"
    done
fi

# uv is useful system tooling but is not a runtime prerequisite for Kilix's
# Python apps: their release installers use Debian's python3-venv and locked
# dependencies. Uncoordinated local builds retain a conservative opt-in
# default; the 0.1.9 release policy requires an immutable version and installer
# checksum and the release loader rejects any different setting.
if [ "${PLEBIAN_OS_INSTALL_UV:-0}" = 1 ] && [ "$PACKAGED_RUNTIME" = 1 ]; then
    if [ "$DRY_RUN" = 1 ]; then
        log "would verify uv and uvx from the installed image package"
    else
        uv_owner="$(dpkg-query -S /usr/bin/uv 2>/dev/null || true)"
        uvx_owner="$(dpkg-query -S /usr/bin/uvx 2>/dev/null || true)"
        uv_package="${uv_owner%: /usr/bin/uv}"
        uv_actual="$(/usr/bin/uv --version 2>/dev/null || true)"
        if [[ "$uv_package" =~ ^plebian-os-image-files(\+[0-9a-f]{64})?$ ]] \
            && [ "$uvx_owner" = "$uv_package: /usr/bin/uvx" ] \
            && [ -x /usr/bin/uvx ] \
            && uv_version_matches_pin "$uv_actual" "${PLEBIAN_OS_UV_VERSION:-}"; then
            log "verified packaged $uv_actual"
        else
            warn "the installed image package must provide the pinned uv and uvx"
            failed+=("packaged uv")
        fi
    fi
elif [ "${PLEBIAN_OS_INSTALL_UV:-0}" = 1 ]; then
    # Pin the uv version via the versioned installer URL, download to a file (not
    # a pipe), and verify its sha256 before executing it as root. Set
    # PLEBIAN_OS_UV_VERSION (e.g. 0.5.11) and PLEBIAN_OS_UV_INSTALLER_SHA256 to
    # pin + verify; without the sha it runs unverified with a loud warning.
    uv_ver="${PLEBIAN_OS_UV_VERSION:-}"
    uv_sha="${PLEBIAN_OS_UV_INSTALLER_SHA256:-}"
    uv_release="${PLEBIAN_OS_RELEASE_MODE:-0}"
    uv_ok=1
    if [ "$uv_release" = 1 ]; then
        if ! [[ "$uv_ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            warn "release mode requires an exact PLEBIAN_OS_UV_VERSION when uv is enabled"
            uv_ok=0
        fi
        if ! [[ "$uv_sha" =~ ^[0-9a-fA-F]{64}$ ]]; then
            warn "release mode requires a 64-character PLEBIAN_OS_UV_INSTALLER_SHA256 when uv is enabled"
            uv_ok=0
        fi
    fi
    uv_url="https://astral.sh/uv/${uv_ver:+$uv_ver/}install.sh"
    log "installing uv (image policy enabled; $uv_url -> /usr/local/bin)"
    if [ "$DRY_RUN" = 1 ]; then
        echo "    + stage the uv installer under $PLEBIAN_OS_ROOT_SESSION_HOME (root:root 0700)"
        echo "    + bounded curl -LsSf $uv_url -o <tmp>"
        if [ -n "$uv_sha" ]; then echo "    + verify sha256=$uv_sha"
        else echo "    + (WARNING: PLEBIAN_OS_UV_INSTALLER_SHA256 unset — installer unverified)"; fi
        echo "    + UV_INSTALL_DIR=<staging> UV_NO_MODIFY_PATH=1 sh <tmp>"
        echo "    + verify staged uv --version reports pinned uv $uv_ver (optional target triple accepted), then install it into /usr/local/bin"
    else
        uv_tmp=""; uv_stage=""
        if [ "$uv_ok" = 1 ]; then
            if prepare_root_session_home; then
                uv_tmp="$(mktemp "$PLEBIAN_OS_ROOT_SESSION_HOME/uv-installer.XXXXXX")" \
                    || { warn "could not create uv installer temp file"; uv_ok=0; }
                uv_stage="$(mktemp -d "$PLEBIAN_OS_ROOT_SESSION_HOME/uv-stage.XXXXXX")" \
                    || { warn "could not create uv staging directory"; uv_ok=0; }
            else
                warn "could not prepare privileged uv staging directory"
                uv_ok=0
            fi
        fi
        if [ "$uv_ok" = 1 ] \
            && ! bounded_curl "$uv_tmp" "${PLEBIAN_OS_UV_INSTALLER_MAX_BYTES:-4194304}" \
                -LsSf "$uv_url"; then
            warn "uv installer download failed"
            uv_ok=0
        fi
        if [ "$uv_ok" = 1 ] && [ -n "$uv_sha" ] \
            && ! printf '%s  %s\n' "$uv_sha" "$uv_tmp" | sha256sum -c --status; then
            warn "uv installer sha256 mismatch — refusing to run it (expected $uv_sha)"
            uv_ok=0
        fi
        if [ "$uv_ok" = 1 ]; then
            [ -n "$uv_sha" ] \
                || warn "uv installer NOT pinned — set PLEBIAN_OS_UV_INSTALLER_SHA256 to verify it"
            # The installer we just verified runs its OWN curl to fetch the uv
            # tarball, and that curl carries no timeout. On a degraded link it
            # blocks forever, so first boot hangs silently instead of failing:
            # observed 2026-09-01, a 10-minute stall with no output while the
            # tunnel clamped the MSS. bounded_curl covers what WE fetch; it
            # cannot reach inside a third-party script, so bound the script.
            if ! timeout "${PLEBIAN_OS_UV_INSTALL_TIMEOUT:-300}" \
                env UV_INSTALL_DIR="$uv_stage" UV_NO_MODIFY_PATH=1 sh "$uv_tmp"; then
                warn "uv install failed or exceeded ${PLEBIAN_OS_UV_INSTALL_TIMEOUT:-300}s"
                uv_ok=0
            fi
        fi
        if [ "$uv_ok" = 1 ]; then
            uv_actual="$("$uv_stage/uv" --version 2>/dev/null || true)"
            if [ -n "$uv_ver" ] && ! uv_version_matches_pin "$uv_actual" "$uv_ver"; then
                warn "uv version verification failed (expected 'uv $uv_ver', got '${uv_actual:-<missing>}')"
                uv_ok=0
            elif [ -z "$uv_actual" ]; then
                warn "uv installer completed but /usr/local/bin/uv is not runnable"
                uv_ok=0
            else
                install -m 0755 "$uv_stage/uv" /usr/local/bin/uv || uv_ok=0
                if [ -x "$uv_stage/uvx" ]; then
                    install -m 0755 "$uv_stage/uvx" /usr/local/bin/uvx || uv_ok=0
                fi
                if [ "$uv_ok" = 1 ]; then
                    uv_actual="$(/usr/local/bin/uv --version 2>/dev/null || true)"
                    if [ -n "$uv_ver" ]; then
                        uv_version_matches_pin "$uv_actual" "$uv_ver" || uv_ok=0
                    else
                        [ -n "$uv_actual" ] || uv_ok=0
                    fi
                fi
                if [ "$uv_ok" = 1 ]; then
                    log "verified installed $uv_actual"
                else
                    warn "uv final installation verification failed"
                fi
            fi
        fi
        [ -z "$uv_tmp" ] || rm -f "$uv_tmp"
        [ -z "$uv_stage" ] || rm -rf "$uv_stage"
    fi
    if [ "$uv_ok" != 1 ]; then
        if [ "$uv_release" = 1 ]; then
            failed+=("uv (release-required)")
        else
            warn "uv is optional outside release mode; continuing without a verified install"
        fi
    fi
else
    log "skipping optional uv installer; python3-venv runtimes remain available (set PLEBIAN_OS_INSTALL_UV=1 to opt in)"
fi

if [ "${#failed[@]}" -gt 0 ]; then
    warn "dependency groups with failures: ${failed[*]}"
    warn "re-run this script to retry, or install the group's packages by hand."
    exit 1
fi
[ "$DRY_RUN" = 1 ] && { log "dry run complete."; exit 0; }
log "all dependency groups installed."
