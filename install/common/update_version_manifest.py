#!/usr/bin/env python3
"""Run after rebuilding install/src/panel6.zip, before publishing version.json."""
import argparse
import hashlib
import json
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / 'panel/class'))
import panel_upgrade as upgrade


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--message', help='本次更新说明，默认保留 version.json 中的说明')
    args = parser.parse_args()
    dest = ROOT / 'version.json'
    message = args.message
    if message is None and dest.exists():
        message = json.loads(dest.read_bytes()).get('updateMsg')
    package = ROOT / 'install/src/panel6.zip'
    with package.open('rb') as fp:
        blob = fp.read(upgrade.LIMIT + 1)
    version = upgrade.code_version((ROOT / 'panel' / upgrade.COMMON).read_bytes())
    info = dict(version=version, uptime=int(time.time()), updateMsg=message or '面板更新 ' + version,
                downUrl=upgrade.source.FULL_PACKAGE_URL, sha256=hashlib.sha256(blob).hexdigest(),
                is_beta=0, force=False)
    raw = (json.dumps(info, ensure_ascii=False, indent=2) + '\n').encode('utf-8')
    # Validate with the same policy as the live updater before replacing the manifest.
    files = upgrade.files_for(blob, upgrade.manifest(raw))
    for name in (upgrade.COMMON, 'class/panel_source.py', 'class/panel_upgrade.py',
                 'class/ajax.py', 'BTPanel/static/js/index.js', 'BTPanel/static/js/public_backup.js',
                 'BTPanel/templates/default/index.html', 'BTPanel/templates/default/layout.html'):
        if files.get(name) != (ROOT / 'panel' / name).read_bytes():
            raise SystemExit('请重新打包，文件缺失或内容不一致 ' + name)
    upgrade.source.atomic(str(dest), raw, 0o644)
    print(dest, version, info['sha256'])


if __name__ == '__main__':
    main()
