#!/bin/bash
set -euo pipefail
umask 077
root=${RC_LANES_ROOT:?set RC_LANES_ROOT to the lane root (holds bases/ and vm-launch.lock)}
cd "$root/power"
exec 9>"$root/vm-launch.lock"
flock 9
rm -f "$PWD/boot.pid"  # a stale pid must never reach the EXIT trap
trap 'test -s "$PWD/boot.pid" && kill "$(cat "$PWD/boot.pid")" 2>/dev/null || true' EXIT
while (( $(ps -C qemu-system-x86_64,qemu-system-aarch64 -o pid= | wc -l) >= 2 )); do sleep 20; done
(cd "$root/bases" && sha256sum --strict -c dev9-uefi.sha256)
base=$root/bases/dev9-uefi.qcow2
driver=$PWD/qemu_keys.py
(cd media && sha256sum --strict -c SHA256SUMS) >input-check.log
xorriso -as mkisofs -quiet -R -J -o driver.iso media >iso.log 2>&1
stat -c '%d %i %s %Y' "$base" >backing-before.stat
qemu-img create -q -f qcow2 -F qcow2 -b "$base" guest.qcow2
qemu-system-x86_64 -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive "if=pflash,format=raw,file=$PWD/vars.fd" -daemonize -pidfile "$PWD/boot.pid" -machine q35,accel=kvm -cpu host -smp 2 -m 3072 \
    -nic none -display none -serial "unix:$PWD/serial.sock,server=on,wait=off" \
    -monitor "unix:$PWD/boot.monitor,server=on,wait=off" -boot order=c -cdrom "$PWD/driver.iso" \
    -drive "file=$PWD/guest.qcow2,if=virtio,format=qcow2" 9>&-
pleb_version=$(dpkg-deb -f media/packages/pleb_*.deb Version)
provider_version=$(dpkg-deb -f media/packages/kilix-95_*.deb Version)
python3 -B verify.py "$PWD" "$driver" "$pleb_version" "$provider_version" >collector.log 2>&1
rg -x POWER_DIALOG_OPEN_GUEST_STILL_RUNNING guest.log >/dev/null
stat -c '%d %i %s %Y' "$base" >backing-after.stat
cmp backing-before.stat backing-after.stat
qemu-img check --output=json guest.qcow2 >disk-check.json
printf '%s\n' PASS >result
