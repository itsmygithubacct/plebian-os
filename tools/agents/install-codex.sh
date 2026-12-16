#!/usr/bin/env bash
#
# install-codex.sh — install or update the OpenAI Codex CLI (@openai/codex) to latest.
#
set -euo pipefail

PKG="@openai/codex"

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarn:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# --- prerequisites -----------------------------------------------------------
command -v npm  >/dev/null 2>&1 || die "npm not found — install Node.js first."
command -v node >/dev/null 2>&1 || die "node not found — install Node.js first."

NODE_MAJOR="$(node -p 'process.versions.node.split(".")[0]')"
[ "$NODE_MAJOR" -ge 20 ] || warn "Node $(node --version) detected; Codex recommends Node >= 20. Continuing anyway."

PREFIX="$(npm config get prefix)"
log "npm global prefix: $PREFIX"

# --- decide whether we need sudo --------------------------------------------
SUDO=()
probe="$PREFIX/lib/node_modules"
while [[ ! -e $probe && $probe == /* && $probe != / ]]; do
  probe=$(dirname -- "$probe")
done
if [[ $(id -u) != 0 && ! -w $probe ]]; then
  if ! sudo -n true 2>/dev/null && ! { : </dev/tty; } 2>/dev/null; then
    die "codex needs a sudo password. Run this in a terminal."
  fi
  SUDO=(sudo)
  log "The global prefix is not writable. Using sudo."
fi

# --- show what we're moving from/to -----------------------------------------
CURRENT="$(codex --version 2>/dev/null || echo 'not installed / not runnable')"
LATEST="$(npm view "$PKG" version 2>/dev/null || echo 'unknown')"
log "Current: $CURRENT"
log "Latest on npm: $LATEST"

# --- install with a sane umask ----------------------------------------------
# Set the install umask inside the child. Leave unrelated files alone.
log "Installing ${PKG}@latest ..."
# The inner sh expands its own positional parameter.
# shellcheck disable=SC2016
"${SUDO[@]}" sh -c 'umask 022 && exec npm install -g "$1"' sh "$PKG@latest"

# --- verify ------------------------------------------------------------------
hash -r 2>/dev/null || true   # clear the shell's command-path cache
case ":$PATH:" in
  *":$PREFIX/bin:"*) : ;;
  *) warn "$PREFIX/bin is not on your PATH — add it if 'codex' isn't found." ;;
esac

if command -v codex >/dev/null 2>&1; then
  log "Done. Installed: $(codex --version)"
else
  die "codex installed to $PREFIX/bin but isn't on PATH. Add '$PREFIX/bin' to PATH and retry."
fi
