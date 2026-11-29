#!/bin/bash
set -euo pipefail
umask 077
d=$(mktemp -d)
mkdir "$d"/{media,home,config,data,state,cache,runtime,proof}
sudo -n mount -o ro /dev/sr0 "$d/media"
(cd "$d/media" && sha256sum -c --strict SHA256SUMS)
sudo -n dpkg -i "$d"/media/packages/*.deb
test -z "$(dpkg --audit)"
for x in Xvfb ffmpeg dbus-run-session; do command -v "$x"; done
dpkg-query -W kilix kilix-95 kilix-amp
env -i PATH=/usr/bin:/bin HOME="$d/home" XDG_CONFIG_HOME="$d/config" \
    XDG_DATA_HOME="$d/data" XDG_STATE_HOME="$d/state" XDG_CACHE_HOME="$d/cache" \
    XDG_RUNTIME_DIR="$d/runtime" KILIX_HOME=/usr/share/kilix \
    KILIX_STATE_LIBRARY=/usr/lib/kilix/native/libkilix-state.so \
    GPU_TERMINAL_SETTINGS_FILE="$d/config/settings.conf" \
    dbus-run-session -- /usr/bin/python3 -B "$d/media/check-amp.py" "$d/proof"
printf '%s\n' AMP_IMAGES_BEGIN
tar -C "$d/proof" -czf - . | base64 -w 64
printf '%s\n' AMP_IMAGES_END SPEECH_RECEIPT_END
