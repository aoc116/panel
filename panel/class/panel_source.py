# coding: utf-8
import copy
import http.client
import json
import os
import re
import ssl
import stat
import tempfile
import time
from urllib.parse import urlsplit

BASE = 'https://raw.githubusercontent.com/aoc116/panel/main/'
CUSTOM_PLUGIN_URL = BASE + 'plugin.json'
CUSTOM_UPDATE_JSON_URL = BASE + 'version.json'
PACKAGE_BASE = BASE + 'packages/'
FULL_PACKAGE_URL = BASE + 'install/src/panel6.zip'
CACHE = 'data/plugin.json'
SEED = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'runtime_seed.json')


def download(url, limit, seconds=8):
    target = urlsplit(url)
    if (target.scheme != 'https' or target.netloc != 'raw.githubusercontent.com'
            or not re.fullmatch(r'/[A-Za-z0-9_./-]+', target.path)
            or '..' in target.path or target.query or target.fragment):
        raise ValueError('source')
    # Independent TLS context, no redirects, cookies or panel credentials.
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    ctx.load_default_certs()
    conn = http.client.HTTPSConnection(target.hostname, timeout=seconds, context=ctx)
    deadline = time.monotonic() + seconds
    try:
        conn.request('GET', target.path, headers={'User-Agent': 'OpenPanel/7.7'})
        with conn.getresponse() as response:
            if response.status != 200 or (response.length or 0) > limit:
                raise ValueError('HTTP')
            expected = response.length
            buf = bytearray()
            while len(buf) <= limit:
                chunk = response.read1(min(65536, limit + 1 - len(buf)))
                if time.monotonic() > deadline:
                    raise TimeoutError()
                if not chunk:
                    if expected is not None and len(buf) != expected:
                        raise ValueError('short read')
                    return bytes(buf)
                buf.extend(chunk)
            raise ValueError('size')
    finally:
        conn.close()


def atomic(path, data, mode=0o600):
    old = os.lstat(path) if os.path.lexists(path) else None
    if old and (not stat.S_ISREG(old.st_mode) or not old.st_mode & 0o222
                or not os.access(path, os.W_OK)):
        raise PermissionError(path)
    tmp = tempfile.NamedTemporaryFile(dir=os.path.dirname(path) or '.', delete=False)
    try:
        with tmp:
            tmp.write(data)
            tmp.flush()
            if old:
                os.fchown(tmp.fileno(), old.st_uid, old.st_gid)
                mode = old.st_mode & 0o777
            os.fchmod(tmp.fileno(), mode)
            os.fsync(tmp.fileno())
        os.replace(tmp.name, path)
    except BaseException:
        try:
            os.unlink(tmp.name)
        except OSError:
            pass
        raise


def save(path, text):
    try:
        atomic(path, text.encode('utf-8'))
        return True
    except OSError:
        return False


def load(path, default):
    try:
        with open(path, encoding='utf-8-sig') as fp:
            obj = json.load(fp)
        if isinstance(obj, type(default)):
            return obj
    except (OSError, ValueError, RecursionError):
        pass
    return default


def catalog(path):
    obj = load(path, {})
    rows = obj.get('list')
    if not isinstance(rows, list) or not rows:
        return None
    for row in rows:
        if not isinstance(row, dict) or not all(isinstance(row.get(k), str)
                                                for k in ('name', 'title', 'ps')):
            return None
        if not isinstance(row.get('type'), (str, int)):
            return None
    if not isinstance(obj.get('recommend'), list):
        obj.pop('recommend', None)
    for key in ('pro', 'ltd'):
        if not isinstance(obj.get(key), (int, float)):
            obj[key] = -1
    for row in rows:
        if 'endtime' in row and not isinstance(row['endtime'], (int, float)):
            row['endtime'] = -1
    return obj


def recommended(local):
    seed = catalog(os.path.join(os.path.dirname(__file__), 'runtime_recommend.json'))
    if not seed:
        return local
    if not local:
        return seed
    known = {row['name']: row for row in seed['list']}
    # The shipped recommendation owns all metadata, including category and price.
    # Retain newer patch numbers only for unpinned branches of existing runtimes.
    other = []
    for row in local['list']:
        name = row['name']
        if name not in known:
            other.append(row)
            continue
        if row.get('type') != 5 or name in ('redis', 'memcached', 'total', 'pgsql_manager', 'golang', 'nodejs', 'supervisor'):
            continue
        current = {v.get('m_version'): v for v in (row.get('versions') or [])
                   if isinstance(v, dict) and isinstance(v.get('m_version'), str)}
        for v in known[name]['versions']:
            patch = current.get(v['m_version'], {}).get('version', '')
            if isinstance(patch, str) and re.fullmatch(r'[0-9]{1,5}(?:\.[0-9]{1,5}){0,2}', patch):
                if tuple(map(int, patch.split('.'))) > tuple(map(int, v['version'].split('.'))):
                    v['version'] = patch
    local['list'] = list(known.values()) + other
    return local


def merge(local, remote):
    # Only version identifiers cross the network trust boundary.
    result = copy.deepcopy(local)
    templates = {x['name']: x for x in result['list']
                 if x['type'] == 5 and x['name'] in ('php', 'mysql', 'nginx', 'apache', 'pureftpd', 'phpmyadmin', 'redis', 'memcached')}
    seen = set()
    if not isinstance(remote, dict) or not isinstance(remote.get('list'), list):
        raise ValueError('list')
    for row in remote['list']:
        if not isinstance(row, dict):
            raise ValueError('row')
        name = row.get('name')
        if name not in templates:
            continue
        versions = row.get('versions')
        if name in seen or not isinstance(versions, list) or not 1 <= len(versions) <= 256:
            raise ValueError('versions')
        seen.add(name)
        target = templates[name]
        originals = {v['m_version']: v for v in target['versions']}
        updated = {}
        for item in versions:
            major, patch = item['m_version'], item['version']
            pattern = {'php': r'[0-9]{1,2}\.[0-9]{1,2}',
                       'mysql': r'(?:mariadb_)?[0-9]{1,2}\.[0-9]{1,2}|AliSQL',
                       'nginx': r'(?:-Tengine)?[0-9]{1,2}\.[0-9]{1,2}(?:\.gmssl)?'}
            if (not re.fullmatch(pattern.get(name, r'[0-9]{1,2}\.[0-9]{1,2}'), major) or major in updated
                    or not re.fullmatch(r'[0-9]{1,5}(?:\.[0-9]{1,5}){0,2}', patch)):
                raise ValueError('version')
            entry = dict(originals.get(major, target['versions'][0]))
            entry.update(m_version=major, version=patch)
            updated[major] = entry
        target['versions'] = list(updated.values()) + [
            v for k, v in originals.items() if k not in updated]
    if not seen:
        raise ValueError('no runtime')
    return result


def refresh(local):
    try:
        obj = merge(local, json.loads(download(CUSTOM_PLUGIN_URL, 4194304)))
        if save(CACHE, json.dumps(obj, ensure_ascii=False)):
            return obj
    except (OSError, http.client.HTTPException, ValueError, TypeError,
            KeyError, IndexError, RecursionError):
        pass
    return None
