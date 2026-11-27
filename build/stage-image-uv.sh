#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$here/lib.sh"

version="$1" architecture="$2" dest="$3"
case "$architecture" in
    amd64) target=x86_64-unknown-linux-gnu ;;
    arm64) target=aarch64-unknown-linux-gnu ;;
    *) _lib_die "no uv archive for $architecture" ;;
esac
case "$version:$architecture" in
    0.12.5:amd64) archive_sha=68a509da24b06b4223a1c0175fb5eb5bc79342b76cbeff0cfe51ac3f5b17b6b2 ;;
    0.12.5:arm64) archive_sha=9bf43b4d1a07665bf64d4c4e710930b382321a785e0eb10aac07f46471f86a31 ;;
    0.12.3:amd64) archive_sha=600cf9a742aca00d292673b16b5acffaa7b8c269a364ad0c2e79498dcb1fe101 ;;
    0.12.3:arm64) archive_sha=bb66cb52e7b1823aed1183630d8d8e5c958840d584a4c55ec10a4cfc168dcca2 ;;
    *) _lib_die "no pinned uv archive for $version on $architecture" ;;
esac

cache="${PLEBIAN_OS_DISC_CLOSURE_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/plebian-os/disc-closure}/uv/$version"
mkdir -p -- "$cache"
fetch_verified() (
    local name="$1" digest="$2" limit="$3" url="$4" tmp
    if printf '%s  %s\n' "$digest" "$cache/$name" | sha256sum --check --status 2>/dev/null; then
        return
    fi
    [ "${PLEBIAN_OS_DISC_CLOSURE_OFFLINE:-0}" != 1 ] || _lib_die "missing verified uv cache file: $name"
    tmp="$(mktemp "$cache/.download.XXXXXX")"
    trap 'rm -f -- "$tmp"' EXIT
    _bounded_download "$limit" 180 "$tmp" -fsSL --proto '=https' --proto-redir '=https' "$url"
    printf '%s  %s\n' "$digest" "$tmp" | sha256sum --check --status
    mv -fT -- "$tmp" "$cache/$name"
)

archive="uv-$target.tar.gz"
fetch_verified "$archive" "$archive_sha" 50000000 "https://releases.astral.sh/github/uv/releases/download/$version/$archive"
licenses=https://raw.githubusercontent.com/astral-sh/uv/$version
fetch_verified LICENSE-MIT 860e3d7a86b84e6a7012c7a635fc64df475cebc6cce34dfeb73a5982ec58176c 64000 "$licenses/LICENSE-MIT"
fetch_verified LICENSE-APACHE c71d239df91726fc519c6eb72d318ec65820627232b2f796219e87dcf35d0ab4 64000 "$licenses/LICENSE-APACHE"

mkdir -p -- "$dest/bin"
for name in uv uvx; do
    tar -xOzf "$cache/$archive" -- "uv-$target/$name" > "$dest/bin/$name"
    chmod 0755 "$dest/bin/$name"
done
for name in LICENSE-MIT LICENSE-APACHE; do
    install -D -m 0644 -- "$cache/$name" "$dest/share/plebian-os/notices/uv/$name"
done
