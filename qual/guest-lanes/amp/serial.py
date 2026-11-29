import base64
from pathlib import Path
import socket
import sys
import re
from pexpect.fdpexpect import fdspawn

guest, probe, destination = map(Path, sys.argv[1:])
with socket.socket(socket.AF_UNIX) as sock:
    sock.connect(str(guest / 'serial.sock'))
    tty=fdspawn(sock,encoding='utf-8',codec_errors='replace',timeout=10800)
    prompt=r'pleb@[^\r\n ]+\$ '
    tty.sendline('')
    if tty.expect([r'login: ',prompt]) == 0:
        tty.sendline('pleb');tty.expect('Password:')
        tty.sendline((guest/'guest-password').read_text().strip());tty.expect(prompt)
    tty.sendline("sudo -k && sudo -S -p 'AUDIT_AUTH ' -v")
    tty.expect(r'AUDIT_AUTH $')
    tty.sendline((guest/'guest-password').read_text().strip())
    tty.expect(prompt)
    def command(line):
        tty.sendline(line);tty.expect(prompt)
        return tty.before
    command('umask 077; proof=$(mktemp -d)')
    payload = probe.read_bytes()
    data=base64.b64encode(payload).decode()
    for i in range(0,len(data),64):
        command('echo '+data[i:i+64]+' >> "$proof/data"')
    result=command('base64 -d "$proof/data" | bash; echo PROOF_EXIT=$?')
    output=re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]','',result).replace('\r','')
    destination.write_text(output)
    assert 'SPEECH_RECEIPT_END' in output and 'PROOF_EXIT=0' in output
    tty.sendline("sudo -k && sudo -S -p 'SHUTDOWN_AUTH ' -v")
    tty.expect(r"SHUTDOWN_AUTH $")
    tty.sendline((guest / "guest-password").read_text().strip())
    tty.expect(prompt)
    tty.sendline('sudo -n systemctl poweroff')
    import pexpect
    tty.expect(pexpect.EOF, timeout=120)
