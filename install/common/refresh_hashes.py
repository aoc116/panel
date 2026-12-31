#!/usr/bin/env python3
"""Regenerate the integrity pins after reviewing changes to the scripts."""
from pathlib import Path
import hashlib
import re

ROOT = Path(__file__).resolve().parents[2]


def digest(path):
    if not path.is_file() or path.is_symlink():
        raise ValueError(str(path))
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    pins = {}
    for mode in range(5):
        folder = ROOT / 'install' / str(mode)
        for name in ('gd.sh', 'mbstring.sh'):
            if not (folder / name).is_file() or (folder / name).is_symlink():
                raise ValueError('Missing physical wrapper: ' + str(folder / name))
        for script in sorted(folder.glob('*.sh')):
            data = script.read_text(encoding='utf8')
            data, count = re.subn(
                r'^(fetch (install/common/[a-z0-9_.-]+) "[^"]+" )[0-9a-f]{64}$',
                lambda m: m[1] + digest(ROOT / m[2]), data, flags=re.M)
            if not count:
                raise ValueError(str(script))
            script.write_text(data, encoding='utf8')
            value = digest(script)
            if pins.setdefault(script.stem, value) != value:
                raise ValueError('Inconsistent mode wrappers: ' + script.name)
    panel = ROOT / 'panel/install/install_soft.sh'
    data = panel.read_text(encoding='utf8')
    for name, value in pins.items():
        if name == 'lib':
            continue
        data, count = re.subn(r'^(    ' + re.escape(name) + r'\) sha=)[a-f0-9]{64}',
                              lambda m: m[1] + value, data, flags=re.M)
        if count != 1:
            raise ValueError(name)
    panel.write_text(data, encoding='utf8')


if __name__ == '__main__':
    main()
