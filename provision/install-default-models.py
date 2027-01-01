#!/usr/bin/python3
"""Install the release's checksummed default model bundle as the desktop user."""
import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import urllib.request


# Same values as provision/plebian-os-paths.sh. Fixed; not taken from the environment.
PLEBIAN_OS_SBINDIR = "/usr/sbin"
PLEBIAN_OS_BINDIR = "/usr/bin"
PLEBIAN_OS_LIBEXECDIR = "/usr/libexec/plebian-os"
PLEBIAN_OS_LIBDIR = "/usr/lib/plebian-os"
PLEBIAN_OS_DATADIR = "/usr/share/plebian-os"
PLEBIAN_OS_NOTICEDIR = "/usr/share/plebian-os/notices"
PLEBIAN_OS_PAYLOADDIR = "/var/lib/plebian-os/payloads"
PLEBIAN_OS_UNITDIR = "/usr/lib/systemd/system"


def pin_path():
    """A checkout selects by VERSION. A package carries just the selected pin."""
    directory = Path(__file__).absolute().parent
    name = 'default-models.json'
    if directory.name == 'provision':
        version = (directory.parent / 'VERSION').read_text().strip()
        if version == '0.2.5':
            name = 'default-models-0.2.5.json'
    path = directory / name
    if not path.is_file():
        raise FileNotFoundError(f'missing default model inventory: {path}')
    return path


def verify(path, pin):
    with path.open('rb') as stream:
        if path.stat().st_size != pin['bytes'] or hashlib.file_digest(stream, 'sha256').hexdigest() != pin['sha256']:
            raise ValueError('default model bundle size or checksum mismatch')
        stream.seek(0)
        with tarfile.open(fileobj=stream, mode='r:xz') as archive:
            manifests = [member for member in archive
                         if member.name.removeprefix('./') == 'manifest.json']
            if (len(manifests) != 1 or not manifests[0].isfile()
                    or manifests[0].size > 16384):
                raise ValueError('default model bundle has no unique regular manifest')
            with archive.extractfile(manifests[0]) as manifest:
                inventory = json.load(manifest)
            if inventory != {'schema': 'plebian-os.default-models/v1', 'assets': pin['assets']}:
                raise ValueError('default model bundle inventory differs from the release')


def previous_archive(path, pin):
    # An online checkout upgrade can still have its original installation
    # media on disk. Only the exact previous payload can trigger a new fetch.
    previous = pin.get('previous_archive')
    if not previous or path.stat().st_size != previous['bytes']:
        return False
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest() == previous['sha256']


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--kilix', type=Path)
    parser.add_argument('--archive', type=Path)
    parser.add_argument('--verify-only', action='store_true')
    parser.add_argument('--offline', action='store_true')
    parser.add_argument('--print-pin', action='store_true',
                        help='print the selected inventory path for the image and package build')
    argv = sys.argv[1:] if argv is None else argv
    args = parser.parse_args(argv)
    if args.print_pin:
        if len(argv) != 1:
            parser.error('--print-pin must be used alone')
        print(pin_path())
        return 0
    pin = json.loads(pin_path().read_bytes())
    archive = args.archive or Path(PLEBIAN_OS_PAYLOADDIR) / 'default-models.tar.xz'
    if args.verify_only:
        verify(archive, pin)
        return 0
    if args.kilix is None:
        parser.error('--kilix is required')
    command = ['/usr/bin/python3', str(args.kilix / 'config/default_models.py')]
    # An older Kilix can successfully verify its own, smaller set of models.
    inventory = json.loads(subprocess.check_output(command + ['inventory'], text=True))
    if inventory != {'schema': 'plebian-os.default-models/v1', 'assets': pin['assets']}:
        raise ValueError('Kilix default model inventory differs from the release')
    if subprocess.run(command + ['verify'], stdout=subprocess.DEVNULL,
                      stderr=subprocess.DEVNULL).returncode == 0:
        print('Default models already verified; no bundle download needed.')
        return 0
    with tempfile.TemporaryDirectory(prefix='plebian-default-models-') as temporary:
        if not archive.exists() or (args.archive is None and not args.offline
                                    and previous_archive(archive, pin)):
            if args.offline:
                raise ValueError('the installation media did not supply the default model bundle')
            archive = Path(temporary) / 'default-models.tar.xz'
            with urllib.request.urlopen(pin['url'], timeout=120) as source, archive.open('xb') as target:
                remaining = pin['bytes']
                while remaining:
                    block = source.read(min(1024 * 1024, remaining))
                    if not block:
                        raise ValueError('incomplete default model bundle download')
                    target.write(block)
                    remaining -= len(block)
                if source.read(1):
                    raise ValueError('default model bundle exceeds its pinned size')
        verify(archive, pin)
        subprocess.run(command + ['install', '--archive', str(archive),
                                  '--sha256', pin['sha256']], check=True)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
