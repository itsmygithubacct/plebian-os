# Guest lanes: power button and Amp

Two disposable-guest checks used for the 0.2.4 RC1 qualification. Each boots a
copy-on-write overlay of a verified UEFI base, installs the candidate packages
from an attached disc, drives the desktop, and writes `result` = `PASS` only if
every step succeeded and the base image is unchanged.

- `power/` - installs the packages, logs in through the LightDM greeter, waits
  for the Kilix 95 desktop, checks the Xfce session manager and power manager,
  then presses the ACPI power button and requires the "Shut Down kilix 95 /
  What do you want to do?" dialog while the guest keeps running.
- `amp/` - installs the packages and runs `media/check-amp.py`, which requires
  Amp to dock at 275x348, keep playing when the playlist closes, reopen the
  playlist, and close its pane from the taskbar, with two screenshots.

## Layout

`run.sh` needs `RC_LANES_ROOT`, a directory holding:

- `bases/dev9-uefi.qcow2` and `bases/dev9-uefi.sha256` (verified before use);
- `vm-launch.lock`, shared by every VM job on the host;
- `<lane>/` with this lane's files, plus `media/packages/*.deb` and
  `media/SHA256SUMS` for the candidate, `vars.fd` (a copy of the base's UEFI
  variables) and `guest-password` (mode 600, never logged).

At most two system VMs run per host: each job takes the lock, then waits while
two or more QEMU processes exist. QEMU does not inherit the lock (`9>&-`), and
the script stops its own guest on exit, so a failed collector cannot leave a
guest that holds the lock.

## Collector fixes made during RC1

- sudo `-S` can read a stray newline as an empty password; the power collector
  now retries `sudo -v` until it reports `AUTH_RESULT=0`.
- Bash prints a bracketed-paste escape between the newline and command output,
  so status lines are matched as `VERIFY_STATUS=(\d+)` without a leading `\n`.
- The greeter is driven with Enter after the user name and a pause before the
  password; keys sent while it switches fields can be lost.
- The first-login SSH question now reads "Turn on the SSH server now?".
- `dbus-send` replaces `gdbus`: the image ships `dbus-bin`, not
  `libglib2.0-bin`.
- Screen text is read from the screendump and from a 2x copy; the small bitmap
  font of the shutdown dialog is otherwise unreadable. Dialog-free screens were
  checked to give no match.
- `amp/media/check-amp.py` imports `main` before `apps.xpane`, as the desktop
  does, because `main` puts the Kilix SDK on `sys.path`.
