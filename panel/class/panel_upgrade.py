# coding: utf-8
import fcntl
import hashlib
import html
import io
import json
import logging
import os
from pathlib import Path
import re
import stat
import subprocess
import tempfile
import zipfile

import panel_source as source

ROOT = Path('/www/server/panel')
LIMIT = 32 * 1024 * 1024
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
    url = source.PACKAGE_BASE + 'LinuxPanel-' + version + '.zip'
    if obj['downUrl'] != url or not re.fullmatch('[0-9a-f]{64}', obj['sha256']):
        raise UpdateError('升级包地址或摘要格式错误')
    msg = obj['updateMsg']
    if not isinstance(msg, str) or len(msg) > 4096:
        raise UpdateError('升级说明格式错误')
    return dict(version=version, downUrl=url, sha256=obj['sha256'],
                updateMsg=html.escape(msg), is_beta=0, force=False)


def code_version(data):
    found = re.findall(rb"(?m)^[ \t]*g\.version\s*=\s*'([0-9.]+)'", data)
    if len(found) != 1:
        raise UpdateError('无法确认 common.py 中的版本')
    return found[0].decode('ascii')


def files_for(blob, info):
    if len(blob) > LIMIT or hashlib.sha256(blob).hexdigest() != info['sha256']:
        raise UpdateError('升级包 SHA256 不匹配或超限')
    files = {}
    with zipfile.ZipFile(io.BytesIO(blob)) as archive:
        if len(archive.infolist()) > 512:
            raise UpdateError('升级包文件过多')
        total = 0
        for entry in archive.infolist():
            name = entry.orig_filename
            if name in ('panel/', 'panel/class/') and entry.is_dir():
                continue
            mode = entry.external_attr >> 16
            if (not re.fullmatch(r'panel/class/[A-Za-z_][A-Za-z_0-9]*\.py', name)
                    or stat.S_IFMT(mode) not in (0, stat.S_IFREG)
                    or entry.flag_bits & 1 or name[6:] in files):
                raise UpdateError('升级包包含非法路径、重复文件或特殊文件')
            total += entry.file_size
            if entry.file_size > 4194304 or total > LIMIT:
                raise UpdateError('解压大小超限')
            data = archive.read(entry)
            compile(data, name, 'exec', dont_inherit=True)
            files[name[6:]] = data
    if COMMON not in files or code_version(files[COMMON]) != info['version']:
        raise UpdateError('升级包版本与清单不符')
    return files


def restart():
    subprocess.run(['/etc/init.d/bt', 'restart'], check=True, timeout=120)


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
        if (root / COMMON).is_symlink() or (root / 'class' / '__pycache__').is_symlink():
            raise UpdateError('升级路径包含软链接')
        if number(code_version((root / COMMON).read_bytes())) >= number(info['version']):
            raise UpdateError('拒绝重复升级或降级')
        # Commit the version last, then request a restart.
        common = files.pop(COMMON)
        files[COMMON] = common
        if not offline:
            files['data/restart.pl'] = b'True'
        backup = Path(tempfile.mkdtemp(prefix='.open-panel-backup-', dir=str(root.parent)))
        previous = {}
        for name in files:
            path = root / name
            if path.is_symlink() or (not path.exists() and name != 'data/restart.pl'):
                raise UpdateError('仅允许更新已有的普通模块')
            previous[name] = None
            if path.exists():
                st = path.lstat()
                if (not stat.S_ISREG(st.st_mode) or not st.st_mode & 0o222
                        or not os.access(str(path), os.W_OK)):
                    raise UpdateError('升级目标只读或文件类型错误')
                old = path.read_bytes()
                previous[name] = old
                dest = backup / name
                dest.parent.mkdir(exist_ok=True)
                source.atomic(str(dest), old, st.st_mode & 0o777)
        changed = []
        restarting = False
        try:
            for name, data in files.items():
                path = root / name
                source.atomic(str(path), data)
                changed.append(name)
                if name.endswith('.py'):
                    # Avoid loading stale timestamp-based bytecode after a fast update.
                    for pyc in (root / 'class' / '__pycache__').glob(path.stem + '.*.pyc'):
                        if pyc.parent.is_symlink():
                            raise UpdateError('字节码目录异常')
                        pyc.unlink()
            if offline:
                restarting = True
                restart()
        except Exception:
            failed = []
            for name in reversed(changed):
                try:
                    if previous[name] is None:
                        (root / name).unlink()
                    else:
                        source.atomic(str(root / name), previous[name])
                except OSError:
                    failed.append(name)
            if restarting:
                try:
                    restart()
                except Exception:
                    failed.append('restart')
            logging.exception('Upgrade failed, backup=%s failures=%s', backup, failed)
            if failed:
                raise UpdateError('回滚或重启不完整，请检查备份 ' + str(backup))
            raise UpdateError('升级失败，已恢复被替换的文件，备份 ' + str(backup))
        return str(backup)


if __name__ == '__main__':
    import sys
    if sys.argv[1:] == ['--online']:
        if (ROOT / 'data/not_network.pl').exists():
            raise SystemExit('面板处于离线模式')
        metadata = manifest(source.download(source.CUSTOM_UPDATE_JSON_URL, 65536))
        if number(code_version((ROOT / COMMON).read_bytes())) >= number(metadata['version']):
            print('当前版本无需升级')
        else:
            blob = source.download(metadata['downUrl'], LIMIT, 60)
            print('升级完成，备份目录', apply(metadata, blob, offline=True))
        sys.exit(0)
    if len(sys.argv) != 3:
        raise SystemExit('需要 --online 或 version.json package.zip')
    with open(sys.argv[1], 'rb') as fp:
        metadata = manifest(fp.read(65537))
    with open(sys.argv[2], 'rb') as fp:
        print('升级完成，备份目录', apply(metadata, fp.read(LIMIT + 1), offline=True))
