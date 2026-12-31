# coding: utf-8
import fcntl
import hashlib
import io
import json
import logging
import os
from pathlib import Path
import re
import socket
import stat
import sys
import time
import subprocess
import tempfile
import zipfile

import panel_source as source

ROOT = Path('/www/server/panel')
LIMIT = 50 * 1024 * 1024
COMMON = 'class/common.py'


class UpdateError(Exception):
    pass


def number(value):
    if not isinstance(value, str) or not re.fullmatch(r'[0-9]{1,6}(?:\.[0-9]{1,6}){2}', value):
        raise UpdateError('版本格式错误')
    return tuple(map(int, value.split('.')))


def manifest(raw):
    if len(raw) > 65536:
        raise UpdateError('清单过大')
    obj = json.loads(raw)
    version = obj['version']
    number(version)
    url = obj['downUrl']
    if (url not in (source.FULL_PACKAGE_URL, source.PACKAGE_BASE + 'LinuxPanel-' + version + '.zip')
            or not re.fullmatch('[0-9a-f]{64}', obj['sha256']) or obj['sha256'] == '0' * 64):
        raise UpdateError('升级包地址或摘要格式错误')
    uptime = obj.get('uptime', 0)
    if type(uptime) is not int or not 0 <= uptime <= 253402300799:
        raise UpdateError('更新时间格式错误')
    msg = obj['updateMsg']
    if not isinstance(msg, str) or len(msg) > 4096:
        raise UpdateError('升级说明格式错误')
    return dict(version=version, downUrl=url, sha256=obj['sha256'],
                uptime=uptime, updateMsg=msg, is_beta=0, force=False)


def code_version(data):
    found = re.findall(rb"(?m)^[ \t]*g\.version\s*=\s*'([0-9.]+)'", data)
    if len(found) != 1:
        raise UpdateError('无法确认 common.py 中的版本')
    return found[0].decode('ascii')


# Only distribution-owned content can be replaced. In particular, config.json,
# dns_api.json and site-specific files never inherit defaults from a fresh install.
CATALOG = {
    'config/php_versions.json', 'config/lib.json', 'config/dns_api_init.json',
    'data/plugin.json', 'data/phplib.conf', 'data/phplib.json', 'data/softList.conf',
    'data/libList.conf', 'data/list.json', 'data/default.sql', 'data/system.sql',
    'plugin.json', 'requirements.txt', 'license.txt'
}
PROGRAMS = {
    'BT-Panel', 'BT-Task', 'init.sh', 'update.sh', 'line.sh', 'notLine.sh',
    'runserver.py', 'runconfig.py', 'task.py', 'tools.py', 'script/backup', 'script/logsBackup'
}


def managed(name):
    if '__pycache__' in name.split('/') or name.lower().endswith(('.pyc', '.pyo', '.so', '.pem', '.key')):
        return False
    if name in CATALOG or name in PROGRAMS:
        return True
    if name.startswith(('BTPanel/static/', 'BTPanel/templates/', 'vhost/template/')):
        return not name.startswith(('BTPanel/static/upload/', 'BTPanel/static/uploads/'))
    if name.startswith(('class/', 'BTPanel/')):
        return name.endswith(('.py', '.php', '.ttf')) or name in (
            'class/runtime_seed.json', 'class/runtime_recommend.json')
    return name.startswith(('install/', 'script/')) and name.endswith(('.sh', '.py', '.json'))


def files_for(blob, info):
    if len(blob) > LIMIT or hashlib.sha256(blob).hexdigest() != info['sha256']:
        raise UpdateError('升级包 SHA256 不匹配或超限')
    files = {}
    with zipfile.ZipFile(io.BytesIO(blob)) as archive:
        entries = archive.infolist()
        if len(entries) > 12000:
            raise UpdateError('升级包文件过多')
        wrapped = any(e.orig_filename == 'panel/' + COMMON for e in entries)
        seen = set()
        total = 0
        for entry in entries:
            raw = entry.orig_filename
            directory = raw.endswith('/')
            path = raw[:-1] if directory else raw
            parts = path.split('/')
            kind = stat.S_IFMT(entry.external_attr >> 16)
            if (not path or len(raw) > 1024 or re.search(r'[\\:\x00-\x1f\x7f]', raw)
                    or any(p in ('', '.', '..') for p in parts)
                    or kind not in (0, stat.S_IFDIR if directory else stat.S_IFREG)
                    or entry.flag_bits & 1 or path in seen
                    or (wrapped and parts[0] != 'panel') or (not wrapped and parts[0] == 'panel')):
                raise UpdateError('升级包包含非法路径、重复条目或特殊文件')
            seen.add(path)
            total += entry.file_size
            if entry.file_size > LIMIT or total > 256 * 1024 * 1024:
                raise UpdateError('解压大小超限')
            name = path[6:] if wrapped else path
            if directory or not managed(name):
                continue
            data = archive.read(entry)
            if name.endswith('.py'):
                compile(data, name, 'exec', dont_inherit=True)
            files[name] = data
    if COMMON not in files or code_version(files[COMMON]) != info['version']:
        raise UpdateError('升级包版本与清单不符')
    return files


def restart():
    for command in ('/etc/init.d/bt', '/usr/bin/bt', '/usr/local/bin/bt', '/usr/sbin/bt'):
        if os.path.isfile(command) and os.access(command, os.X_OK):
            subprocess.run([command, 'restart'], check=True, timeout=120)
            break
    else:
        raise UpdateError('未找到 bt 服务命令')
    # Some legacy init scripts return 0 even when the daemon failed to start.
    port_file = ROOT / 'data/port.pl'
    if port_file.is_file():
        port = int(port_file.read_text().strip())
        for _ in range(30):
            for host in ('127.0.0.1', '::1'):
                try:
                    with socket.create_connection((host, port), timeout=1):
                        return
                except OSError:
                    pass
            time.sleep(1)
        raise UpdateError('重启后面板端口未就绪')


def target(root, name, mkdir=False):
    path = root
    for part in name.split('/')[:-1]:
        path = path / part
        if path.is_symlink() or (path.exists() and not path.is_dir()):
            raise UpdateError('升级目录异常 ' + name)
        if mkdir and not path.exists():
            path.mkdir(mode=0o755)
    path = root / name
    if path.is_symlink() or (path.exists() and not path.is_file()):
        raise UpdateError('目标不是普通文件 ' + name)
    if name.endswith('.py') and (path.parent / '__pycache__').is_symlink():
        raise UpdateError('字节码目录异常')
    return path


def invalidate(path):
    if path.suffix == '.py':
        for pyc in (path.parent / '__pycache__').glob(path.stem + '.*.pyc'):
            pyc.unlink()


def restore(root, backup, changed, retry=False):
    failed = []
    for name in reversed(changed):
        try:
            path = target(root, name)
            old = backup / name
            if old.exists():
                source.atomic(str(path), old.read_bytes(), old.stat().st_mode & 0o777)
            elif path.exists():
                path.unlink()
            invalidate(path)
        except Exception:
            logging.exception('Rollback failed for %s', name)
            failed.append(name)
    dirs = json.loads((backup / '.dirs.json').read_bytes())
    for name in sorted(dirs, key=lambda d: d.count('/'), reverse=True):
        try:
            (root / name).rmdir()  # Only remove empty directories created by this upgrade.
        except OSError:
            pass
    if retry:
        try:
            restart()
        except Exception:
            logging.exception('Restart after rollback failed')
            failed.append('restart')
    if failed:
        raise UpdateError('回滚或重启不完整，请检查备份 ' + str(backup))


def response_sent(backup):
    try:
        (Path(backup) / '.sent').touch()
    except OSError:
        logging.exception('Unable to notify restart worker')


def delayed_restart(backup):
    for _ in range(50):
        if (backup / '.sent').exists():
            break
        time.sleep(0.1)
    time.sleep(3)
    try:
        restart()
    except Exception:
        logging.exception('Restart failed; rolling back')
        restore(ROOT, backup, json.loads((backup / '.changes.json').read_text()), retry=True)
        raise


def schedule(backup, lock):
    # Use a private copy of the pre-upgrade code, even if the new updater is broken.
    worker = backup / '.worker'
    with (backup / 'restart.log').open('ab') as log:
        subprocess.Popen([sys.executable, '-I', '-B', '-c',
                          'import sys; sys.path.insert(0,sys.argv[1]); '
                          'import panel_upgrade as u; u.ROOT=u.Path(sys.argv[2]); '
                          'u.delayed_restart(u.Path(sys.argv[1]).parent)',
                          str(worker), str(ROOT)], cwd='/', start_new_session=True,
                         pass_fds=(lock.fileno(),), stdin=subprocess.DEVNULL,
                         stdout=log, stderr=log)


def apply(info, blob, offline=False):
    files = files_for(blob, info)
    root = ROOT
    for path in (root, root / 'class', root / 'data'):
        if path.resolve() != path or not path.is_dir() or not os.access(str(path), os.W_OK):
            raise UpdateError('面板目录不可写或包含软链接')
    with open(str(root / '.open-panel.lock'), 'a+b', opener=lambda p, f:
              os.open(p, f | os.O_NOFOLLOW, 0o600)) as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise UpdateError('已有升级任务运行中')
        if number(code_version(target(root, COMMON).read_bytes())) >= number(info['version']):
            raise UpdateError('拒绝重复升级或降级')
        files[COMMON] = files.pop(COMMON)
        backup = Path(tempfile.mkdtemp(prefix='.open-panel-backup-', dir=str(root.parent)))
        if not offline:
            worker = backup / '.worker'
            worker.mkdir(mode=0o700)
            for module in ('panel_source.py', 'panel_upgrade.py'):
                (worker / module).write_bytes((Path(__file__).resolve().parent / module).read_bytes())
        pending = {}
        for name, data in files.items():
            path = target(root, name)
            if path.exists():
                st = path.lstat()
                if st.st_nlink != 1 or not st.st_mode & 0o222 or not os.access(str(path), os.W_OK):
                    raise UpdateError('升级目标只读或包含硬链接 ' + name)
                old = path.read_bytes()
                if old == data:
                    continue
                dest = backup / name
                dest.parent.mkdir(parents=True, exist_ok=True)
                source.atomic(str(dest), old, st.st_mode & 0o777)
            pending[name] = data
        source.atomic(str(backup / '.changes.json'), json.dumps(list(pending)).encode())
        dirs = {str(p.relative_to(root)) for name in pending for p in (root / name).parents
                if root in p.parents and not p.exists()}
        source.atomic(str(backup / '.dirs.json'), json.dumps(sorted(dirs)).encode())
        changed = []
        restarting = False
        try:
            for name, data in pending.items():
                path = target(root, name, mkdir=True)
                mode = 0o755 if name.endswith('.sh') or name in PROGRAMS else 0o644
                source.atomic(str(path), data, mode)
                changed.append(name)
                invalidate(path)
            if offline:
                restarting = True
                restart()
            else:
                schedule(backup, lock)
        except Exception as exc:
            logging.exception('Upgrade failed, backup=%s', backup)
            restore(root, backup, changed, restarting)
            raise UpdateError('升级失败，已回滚。备份目录 ' + str(backup)) from exc
        return str(backup)


if __name__ == '__main__':
    if sys.argv[1:] == ['--online']:
        if (ROOT / 'data/not_network.pl').exists():
            raise SystemExit('面板处于离线模式')
        metadata = manifest(source.download(source.CUSTOM_UPDATE_JSON_URL, 65536))
        if number(code_version((ROOT / COMMON).read_bytes())) >= number(metadata['version']):
            print('当前版本无需升级')
        else:
            blob = source.download(metadata['downUrl'], LIMIT, 120)
            print('升级完成，备份目录', apply(metadata, blob, offline=True))
        sys.exit(0)
    if len(sys.argv) != 3:
        raise SystemExit('需要 --online 或 version.json package.zip')
    with open(sys.argv[1], 'rb') as fp:
        metadata = manifest(fp.read(65537))
    with open(sys.argv[2], 'rb') as fp:
        print('升级完成，备份目录', apply(metadata, fp.read(LIMIT + 1), offline=True))
