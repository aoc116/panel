#!/usr/bin/env python3
"""Resolve a panel branch and verify an immutable release before publishing it."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import urllib.request

TAG = 'runtimes-2026.12'
RAW = 'https://raw.githubusercontent.com/aoc116/panel/main'
RELEASE = 'https://github.com/aoc116/panel/releases/download/' + TAG
SUMS_HASH = '2bc5feb660d548b32361d812bc1db1026bb8667bd196b264045d5c4c88ec1d84'


class HTTPSOnly(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if not newurl.startswith('https://'):
            raise ValueError('insecure redirect')
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def source(path):
    if path.startswith('https://'):
        return urllib.request.build_opener(HTTPSOnly).open(path, timeout=90)
    if '://' in path:
        raise ValueError('HTTPS required')
    return open(path, 'rb')


def read(path):
    with source(path) as f:
        data = f.read(4194305)
    if not data or len(data) > 4194304:
        raise ValueError('invalid metadata size')
    return data


def resolve(rows, name, branch):
    name = {'httpd': 'apache', 'pure-ftpd': 'pureftpd'}.get(name.lower(), name.lower())
    if name == 'mysql' and branch.startswith('mariadb_'):
        name, branch = 'mariadb', branch[8:]
    if name == 'nginx' and branch.lower().startswith('-tengine'):
        name, branch = 'tengine', branch[8:]
    if name == 'pureftpd' and branch == '1.0.49':
        branch = '1.0'
    if not re.fullmatch('[a-z0-9]+', name) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+)*', branch):
        raise ValueError('invalid runtime or version')
    options = rows[name]['versions']
    hits = [i['version'] for i in options if branch in
            (i['branch'], i['version'], i['branch'].replace('.', ''))]
    if len(hits) != 1 or not re.fullmatch(r'[0-9]+(?:\.[0-9]+){1,3}', hits[0]):
        raise ValueError('missing or ambiguous branch: ' + name + ' ' + branch)
    return name, hits[0]


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--manifest')
    p.add_argument('--out', default='.')
    p.add_argument('--resolve', action='store_true')
    p.add_argument('name')
    p.add_argument('version')
    argv = sys.argv[1:]
    if argv and argv[-1].lower().startswith('-tengine') and '--' not in argv:
        argv.insert(-1, '--')
    args = p.parse_args(argv)
    assets = os.getenv('PANEL_ASSETS')
    mirror = (os.getenv('PANEL_MIRROR') or RAW).rstrip('/')
    local = Path(__file__).resolve().parent.parent.parent / 'runtimes/runtimes_latest.json'
    manifest = args.manifest or os.getenv('PANEL_MANIFEST')
    if not manifest:
        if assets:
            manifest = str(Path(assets) / 'runtimes/runtimes_latest.json')
        elif local.is_file() and not os.getenv('PANEL_MIRROR'):
            manifest = str(local)
        else:
            manifest = mirror + '/runtimes/runtimes_latest.json'
    name, version = resolve(json.loads(read(manifest))['runtimes'], args.name, args.version)
    filename = name + '-' + version + ('.tgz' if name in ('pm2', 'docker') else '.tar.gz')
    base = os.getenv('PANEL_RELEASE') or (mirror + '/' + TAG if mirror != RAW else RELEASE)
    if assets:
        base = next((str(d) for d in (Path(assets)/TAG, Path(assets)/'runtimes', Path(assets))
                     if (d/'SHA256SUMS').is_file()), assets)
    url = base.rstrip('/') + '/' + filename
    if args.resolve:
        print(name, version, filename, url)
        return
    sums = read(base.rstrip('/') + '/SHA256SUMS')
    if hashlib.sha256(sums).hexdigest() != SUMS_HASH:
        raise ValueError('SHA256SUMS digest mismatch for ' + TAG)
    matches = [line.split()[0] for line in sums.decode().splitlines()
               if len(line.split()) == 2 and line.split()[1].lstrip('*') == filename]
    if len(matches) != 1:
        raise ValueError('missing or duplicate checksum for ' + filename)
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    digest = hashlib.sha256()
    tmp = None
    try:
        with source(url) as response, tempfile.NamedTemporaryFile(dir=str(out), delete=False) as f:
            tmp = f.name
            for block in iter(lambda: response.read(1048576), b''):
                digest.update(block)
                f.write(block)
        if digest.hexdigest() != matches[0]:
            raise ValueError('SHA256 mismatch for ' + filename)
        os.replace(tmp, str(out/filename))
        tmp = None
    finally:
        if tmp:
            os.unlink(tmp)
    print(name, version, filename)


if __name__ == '__main__':
    try:
        main()
    except Exception as exc:
        sys.exit('runtime_fetch: ' + str(exc))
