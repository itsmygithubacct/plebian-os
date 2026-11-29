from pathlib import Path
from runpy import run_path
import re
import socket
import subprocess
import sys
import time

from pexpect import EOF
from pexpect.fdpexpect import fdspawn

guest, driver, pleb_version, provider_version = sys.argv[1:]
root = Path(guest)
passwd = (root / "guest-password").read_text().strip()
monitor = run_path(driver)
q = monitor["QemuMonitor"](root / "boot.monitor")


def screenshot(name):
    picture = root / (name + ".ppm")
    q.cmd("screendump " + str(picture))
    time.sleep(0.5)
    # Small bitmap fonts OCR poorly at native size; read a 2x copy as well.
    from PIL import Image
    big = root / (name + "-2x.png")
    with Image.open(picture) as im:
        im.resize((im.width * 2, im.height * 2), Image.LANCZOS).save(big)
    text = ""
    for source in (picture, big):
        text += subprocess.check_output(
            ["tesseract", source, "stdout", "--psm", "11"], text=True,
            stderr=subprocess.DEVNULL).lower() + "\n"
    return text


def wait_screen(name, term, timeout=120):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        screen = screenshot(name)
        if any(t in screen for t in (term if isinstance(term, tuple) else (term,))):
            return
        time.sleep(2)
    raise RuntimeError("screen did not contain " + term)


def keys(seq):
    for char in seq:
        q.cmd("sendkey " + monitor["key_name"](char) + " 20")
        time.sleep(.08)


with socket.socket(socket.AF_UNIX) as sock:
    sock.connect(str(root / "serial.sock"))
    tty = fdspawn(sock, encoding="utf-8", codec_errors="replace", timeout=180)
    tty.logfile_read = (root / "serial-transcript.log").open("a")
    prompt = r"pleb@[^\r\n ]+\$ "
    tty.sendline("")
    if tty.expect([r"login: ", prompt]) == 0:
        tty.sendline("pleb")
        tty.expect("Password:")
        tty.sendline(passwd)
        tty.expect(prompt)
    for attempt in range(3):
        tty.sendline("sudo -k; sudo -S -p 'PACKAGE_AUTH ' -v; echo AUTH_RESULT=$?")
        while tty.expect([r"PACKAGE_AUTH $", r"\nAUTH_RESULT=(\d+)"]) == 0:
            time.sleep(1)
            tty.sendline(passwd)
        ok = tty.match.group(1) == "0"
        tty.expect(prompt)
        if ok:
            break
    else:
        raise RuntimeError("guest sudo authentication failed")

    def command(line):
        tty.sendline(line + "; echo VERIFY_STATUS=$?")
        tty.expect(r"VERIFY_STATUS=(\d+)")
        output = re.sub(r"\x1b\[[0-?]*[ -/]*[@-~]", "", tty.before).replace("\r", "")
        with (root / "guest.log").open("a") as log:
            log.write(output + "\n")
        status = int(tty.match.group(1))
        tty.expect(prompt)
        if status:
            raise RuntimeError(f"guest command exited {status}")

    command("media=$(mktemp -d); sudo -n mount -o ro /dev/sr0 \"$media\"")
    command('(cd "$media" && sha256sum -c --strict SHA256SUMS) && '
            'sudo -n dpkg -i "$media"/packages/*.deb && test -z "$(dpkg --audit)"')
    command("test \"$(dpkg-query -W -f='${Version}' pleb)\" = '" + pleb_version +
            "' && test \"$(dpkg-query -W -f='${Version}' kilix-95)\" = '" +
            provider_version + "'")
    command("kilix default-desktop set external")
    wait_screen("greeter", "plebian")
    keys("pleb")
    q.cmd("sendkey ret 20")   # LightDM GTK: Enter on the user starts auth and focuses the password
    time.sleep(2)
    keys(passwd)
    q.cmd("sendkey ret 20")
    time.sleep(5)
    if "password is incorrect" in screenshot("greeter-after"):
        time.sleep(2)
        keys(passwd)
        q.cmd("sendkey ret 20")

    deadline = time.monotonic() + 120
    while time.monotonic() < deadline:
        screen = screenshot("desktop")
        if ("enable the ssh server" in screen or "enable ssh server" in screen
                or "turn on the ssh server" in screen):
            keys("n")
            q.cmd("sendkey ret 20")
        if "recycle bin" in screen or ("my computer" in screen and "shut down" not in screen):
            break
        time.sleep(2)
    else:
        raise RuntimeError("Kilix 95 desktop did not appear")

    command("export XDG_RUNTIME_DIR=/run/user/1000 "
            "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus")
    # dbus-send (dbus-bin) ships in the image; gdbus (libglib2.0-bin) does not.
    command("dbus-send --session --print-reply --dest=org.freedesktop.DBus "
            "/org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner "
            "string:org.xfce.SessionManager | grep -qx '   boolean true' "
            "&& pgrep -u 1000 -f '^xfce4-power-manager' >/dev/null")
    q.cmd("system_powerdown")
    wait_screen("shutdown-dialog", ("what do you want to do?", "shut down kilix 95"), 60)
    command("echo POWER_DIALOG_OPEN_GUEST_STILL_RUNNING")
    q.sock.close()
    tty.sendline("sudo -k && sudo -S -p 'STOP_AUTH ' -v")
    tty.expect(r"STOP_AUTH $")
    tty.sendline(passwd)
    tty.expect(prompt)
    tty.sendline("sudo -n systemctl poweroff")
    tty.expect(EOF, timeout=120)
