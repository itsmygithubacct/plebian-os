#!/usr/bin/env bash
# package-owned-image.sh --version VERSION --output DEB [inputs...]
#
# Build one binary package, plebian-os-image-files, from files the remaster has
# already staged. The package is not part of debian/control: its bytes are
# per-image records and payloads, so a source-package build cannot see them.
# dpkg-deb --root-owner-group records root:root without this script running as
# root. Paths under /etc are conffiles. Every regular file gets an md5sums
# entry, which dpkg-deb does not write on its own.
set -euo pipefail
umask 022

PACKAGE=plebian-os-image-files
MAINTAINER='itsmygithubacct <itsmygithubacct@users.noreply.github.com>'

die() {
    echo "package-owned-image: $*" >&2
    exit 1
}

usage() {
    echo "usage: package-owned-image.sh --version VERSION --output DEB \\" >&2
    echo "  [--record SRC:DEST] [--payload SRC:NAME] [--payload-if SRC:NAME] \\" >&2
    echo "  [--payload-dir SRC:NAME] [--payload-dir-if SRC:NAME] \\" >&2
    echo "  [--file SRC:DEST] [--file-if SRC:DEST] \\" >&2
    echo "  [--untar SRC:DEST:MEMBERS] [--untar-if SRC:DEST:MEMBERS]" >&2
    exit 2
}

version=""
output=""
declare -a jobs=()

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version)
            [ "$#" -ge 2 ] || usage
            version="$2"
            shift 2
            ;;
        --output)
            [ "$#" -ge 2 ] || usage
            output="$2"
            shift 2
            ;;
        --record|--payload|--payload-if|--payload-dir|--payload-dir-if|--file|--file-if|--untar|--untar-if)
            [ "$#" -ge 2 ] || usage
            jobs+=("$1" "$2")
            shift 2
            ;;
        -h|--help) usage ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ -n "$version" ] && [ -n "$output" ] || usage
[[ "$version" =~ ^[0-9][0-9A-Za-z.+~:-]*$ ]] || die "refusing version: $version"
case "$output" in
    *.deb) ;;
    *) die "output must be a .deb path" ;;
esac

declare -A claimed=()

claim() {
    local dest="$1"
    case "$dest" in
        /*) ;;
        *) die "destination is not absolute: $dest" ;;
    esac
    case "$dest" in
        /usr/local|/usr/local/*) die "refusing /usr/local destination: $dest" ;;
        *"/../"*|*/..|/*../*) die "refusing destination: $dest" ;;
    esac
    [ -z "${claimed[$dest]+x}" ] || die "duplicate destination: $dest"
    claimed["$dest"]=1
}

require_file() {
    local src="$1"
    [ -f "$src" ] && [ ! -L "$src" ] || die "not a regular file: $src"
}

require_dir() {
    local src="$1"
    [ -d "$src" ] && [ ! -L "$src" ] || die "not a directory: $src"
}

split_src_dest() {
    local spec="$1"
    case "$spec" in
        *:/*) ;;
        *) die "expected SRC:DEST with an absolute destination: $spec" ;;
    esac
    src_part="${spec%%:/*}"
    dest_part="/${spec#*:/}"
    [ -n "$src_part" ] && [ "$dest_part" != "/" ] || die "empty SRC or DEST: $spec"
}

work="$(mktemp -d "${TMPDIR:-/tmp}/plebian-os-image.XXXXXX")"
cleanup() { rm -rf -- "$work"; }
trap cleanup EXIT
pkg="$work/pkg"
mkdir -p "$pkg/DEBIAN"
chmod 0755 "$pkg/DEBIAN"
file_count=0

place_file() {
    local src="$1" dest="$2"
    require_file "$src"
    claim "$dest"
    install -D -m 0644 -- "$src" "$pkg$dest"
    file_count=$((file_count + 1))
}

copy_tree() {
    local src="$1" name="$2" dest_root path rel target added=0
    require_dir "$src"
    case "$name" in
        ""|/*|..|../*|*/..|*/../*|*"/../"*) die "refusing payload name: $name" ;;
    esac
    dest_root="$pkg/var/lib/plebian-os/payloads/$name"
    mkdir -p "$dest_root"
    chmod 0755 "$dest_root"
    while IFS= read -r -d '' path; do
        rel="${path#"$src"/}"
        case "$rel" in
            ""|/*|..|../*|*/..|*/../*) die "refusing payload path: $rel" ;;
        esac
        target="$dest_root/$rel"
        if [ -L "$path" ]; then
            die "refusing symlink in payload: $src/$rel"
        elif [ -d "$path" ]; then
            mkdir -p "$target"
            chmod 0755 "$target"
        elif [ -f "$path" ]; then
            claim "/var/lib/plebian-os/payloads/$name/$rel"
            install -D -m 0644 -- "$path" "$target"
            added=$((added + 1))
            file_count=$((file_count + 1))
        else
            die "unsupported payload entry: $src/$rel"
        fi
    done < <(find "$src" -mindepth 1 -print0)
    [ "$added" -ge 1 ] || die "payload directory has no files: $src"
}

untar_members() {
    local src="$1" dest="$2" members_csv="$3" member stage_dest path
    require_file "$src"
    case "$dest" in
        /*) ;;
        *) die "untar destination is not absolute: $dest" ;;
    esac
    case "$dest" in
        /usr/local|/usr/local/*|*"/../"*|*/..) die "refusing untar destination: $dest" ;;
    esac
    [ -n "$members_csv" ] || die "untar names no members"
    stage_dest="$pkg$dest"
    mkdir -p "$stage_dest"
    chmod 0755 "$stage_dest"
    IFS=',' read -r -a member_list <<< "$members_csv"
    [ "${#member_list[@]}" -ge 1 ] || die "untar names no members"
    for member in "${member_list[@]}"; do
        case "$member" in
            ""|/*|..|../*|*/..|*/../*|*\\*) die "unsafe archive member: $member" ;;
        esac
        tar -tf "$src" -- "$member" | grep -qx -- "$member" \
            || die "archive is missing $member: $src"
        claim "$dest/$member"
    done
    tar -x -C "$stage_dest" -f "$src" --no-same-owner --no-same-permissions \
        -- "${member_list[@]}"
    for member in "${member_list[@]}"; do
        path="$stage_dest/$member"
        if [ -L "$path" ]; then
            die "archive member is a symlink: $member"
        elif [ ! -f "$path" ]; then
            die "archive member is not a regular file: $member"
        fi
        chmod 0644 "$path"
        file_count=$((file_count + 1))
    done
    while IFS= read -r -d '' path; do
        if [ -L "$path" ]; then
            die "archive extracted a symlink under $dest"
        elif [ -d "$path" ]; then
            chmod 0755 "$path"
        fi
    done < <(find "$stage_dest" -mindepth 1 -print0)
}

present() {
    local src="$1" kind="$2"
    if [ "$kind" = dir ]; then
        [ -d "$src" ] && [ ! -L "$src" ]
    else
        [ -f "$src" ] && [ ! -L "$src" ]
    fi
}

index=0
while [ "$index" -lt "${#jobs[@]}" ]; do
    flag="${jobs[$index]}"
    spec="${jobs[$((index + 1))]}"
    index=$((index + 2))
    optional=0
    case "$flag" in
        --payload-if|--payload-dir-if|--file-if|--untar-if) optional=1 ;;
    esac
    case "$flag" in
        --record|--file|--file-if)
            split_src_dest "$spec"
            if [ "$optional" -eq 1 ] && ! present "$src_part" file; then
                continue
            fi
            place_file "$src_part" "$dest_part"
            ;;
        --payload|--payload-if)
            case "$spec" in
                *:*) ;;
                *) die "expected SRC:NAME: $spec" ;;
            esac
            src_part="${spec%%:*}"
            name_part="${spec#*:}"
            case "$name_part" in
                ""|/*|..|../*|*/..|*/../*) die "refusing payload name: $name_part" ;;
            esac
            if [ "$optional" -eq 1 ] && ! present "$src_part" file; then
                continue
            fi
            place_file "$src_part" "/var/lib/plebian-os/payloads/$name_part"
            ;;
        --payload-dir|--payload-dir-if)
            case "$spec" in
                *:*) ;;
                *) die "expected SRC:NAME: $spec" ;;
            esac
            src_part="${spec%%:*}"
            name_part="${spec#*:}"
            if [ "$optional" -eq 1 ] && ! present "$src_part" dir; then
                continue
            fi
            copy_tree "$src_part" "$name_part"
            ;;
        --untar|--untar-if)
            case "$spec" in
                *:/*:*) ;;
                *) die "expected SRC:DEST:MEMBERS: $spec" ;;
            esac
            rest="${spec#*:/}"
            src_part="${spec%%:/*}"
            dest_part="/${rest%%:*}"
            members_part="${rest#*:}"
            if [ "$optional" -eq 1 ] && ! present "$src_part" file; then
                continue
            fi
            untar_members "$src_part" "$dest_part" "$members_part"
            ;;
        *) die "internal flag: $flag" ;;
    esac
done

[ "$file_count" -ge 1 ] || die "package would contain no files"

conffiles="$pkg/DEBIAN/conffiles"
while IFS= read -r dest; do
    case "$dest" in
        /etc/*) printf '%s\n' "$dest" ;;
    esac
done < <(printf '%s\n' "${!claimed[@]}") | LC_ALL=C sort -u > "$conffiles"
if [ ! -s "$conffiles" ]; then
    rm -f "$conffiles"
else
    chmod 0644 "$conffiles"
fi

(
    cd "$pkg"
    find . -type f ! -path './DEBIAN/*' -printf '%P\n' | LC_ALL=C sort | while IFS= read -r rel; do
        md5sum -- "$rel"
    done
) > "$pkg/DEBIAN/md5sums"
chmod 0644 "$pkg/DEBIAN/md5sums"

arch="$(dpkg --print-architecture)"
cat > "$pkg/DEBIAN/control" <<EOF
Package: $PACKAGE
Version: $version
Architecture: $arch
Maintainer: $MAINTAINER
Section: misc
Priority: optional
Description: Plebian-OS files staged for one installer image
 Per-image records, model payloads and notice archives copied onto the
 installed system. These bytes are produced while the image is assembled
 and are not files of the source package.
EOF
chmod 0644 "$pkg/DEBIAN/control"

mkdir -p -- "$(dirname -- "$output")"
dpkg-deb --root-owner-group --build "$pkg" "$output" >/dev/null
echo "package-owned-image: $PACKAGE $version ($file_count file(s)) -> $output"
