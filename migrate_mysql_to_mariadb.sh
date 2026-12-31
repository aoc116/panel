#!/usr/bin/env bash
# Standalone panel migration. Run in a maintenance window, with an independent
# tested backup. Stop writers, event consumers, watchdogs and panel install jobs.
# --account-passwords /root/accounts.json: {"name@host":"current or new password"}
# Set mode 0600. Never put credentials on the command line.
set -euo pipefail
umask 077
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
PY=/www/server/panel/pyenv/bin/python
[[ -x $PY ]] || PY=python3
exec "$PY" -IB - "$0" "$@" <<'PYTHON'
import argparse
import contextlib
import fcntl
import gzip
import json
import os
from pathlib import Path
import re
import shutil
import signal
import sqlite3
import stat
import subprocess as sp
import sys
import tempfile
import time

SCRIPT = Path(sys.argv[1]).resolve()
BASE = Path('/www/server')
DATA = BASE / 'data'
HOME = BASE / 'mysql'
PANEL = BASE / 'panel'
DB = PANEL / 'data/default.db'
INSTALL = PANEL / 'install/install_soft.sh'
CNF = Path('/etc/my.cnf')
INIT = Path('/etc/init.d/mysqld')
UNIT = Path('/etc/systemd/system/mysqld.service')
WANT = UNIT.parent / 'multi-user.target.wants/mysqld.service'
EXCLUDE = "('mysql','sys','performance_schema','information_schema')"
LOCAL = ('localhost', '127.0.0.1')
ENV = dict(os.environ, MYSQL_HISTFILE='/dev/null', LC_ALL='C')
for key in ('MYSQL_ROOT_PASSWORD', 'MYSQL_PWD', 'MYSQL_HOST', 'MYSQL_TCP_PORT', 'MYSQL_UNIX_PORT'):
    ENV.pop(key, None)


def require(ok, msg):
    if not ok:
        raise RuntimeError(msg)


def say(*args):
    print(*args, flush=True)


def run(args, **kwargs):
    return sp.run([str(x) for x in args], env=ENV, check=True, **kwargs)


def syncdir(path):
    fd = os.open(str(path), os.O_DIRECTORY | os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write(path, content, mode=0o600):
    with tempfile.NamedTemporaryFile(dir=str(path.parent), delete=False) as out:
        os.fchmod(out.fileno(), mode)
        out.write(content.encode())
        out.flush()
        os.fsync(out.fileno())
    os.replace(out.name, str(path))
    syncdir(path.parent)


def space(size):
    return (5 * size + 1) // 2 + 10 * 1024**3


def clean_config(body, port, sock):
    # Keep server tuning. Never copy host-specific pid paths or binary logs.
    result = ['# panel-runtime', '[client]', 'port = %s' % port,
              'socket = %s' % sock, '[mysqld]', 'user = mysql',
              'basedir = %s' % HOME, 'datadir = %s' % DATA,
              'pid-file = %s/mysql.pid' % DATA, 'socket = %s' % sock,
              'port = %s' % port]
    removed = []
    section = ''
    packet = '1G'
    for raw in body.splitlines():
        line = raw.strip()
        if not line or line.startswith(('#', ';')):
            continue
        require(not line.startswith('!'), '请先将 !include/!includedir 合并到独立 my.cnf')
        if line.startswith('['):
            section = line.split(']')[0][1:].lower()
            continue
        if section not in ('mysqld', 'server'):
            continue
        name, _, val = line.partition('=')
        key = name.strip().lower().replace('-', '_')
        if key.startswith('loose_'):
            key = key[6:]
        if key == 'event_scheduler':
            continue
        if key in ('user', 'basedir', 'datadir', 'pid_file', 'socket', 'port'):
            continue
        if key == 'max_allowed_packet':
            m = re.fullmatch(r'([0-9]+)([kmgt]?)b?', val.split('#')[0].strip().strip('"\'').lower())
            require(m, 'max_allowed_packet 的单位无效')
            n = int(m[1]) * 1024**['', 'k', 'm', 'g', 't'].index(m[2])
            packet = '1G' if n >= 2**30 else str(n)
            if n > 2**30:
                removed.append('max_allowed_packet -> 1G')
        elif key.startswith(('mysqlx', 'mysql_x', 'mysql_native_password', 'validate_password',
                             'innodb_redo_log', 'innodb_undo_', 'authentication_policy',
                             'binlog_transaction_', 'gtid_', 'enforce_gtid', 'log_bin',
                             'relay_log', 'early_plugin_load', 'plugin_load', 'plugin_dir')) or key in (
                'default_authentication_plugin', 'server_id', 'skip_mysqlx', 'log_error',
                'log_error_verbosity', 'log_timestamps', 'innodb_log_files_in_group',
                'innodb_buffer_pool_instances', 'innodb_file_format', 'innodb_large_prefix',
                'innodb_force_recovery', 'innodb_dedicated_server', 'init_file', 'daemonize',
                'secure_file_priv', 'skip_grant_tables', 'persisted_globals_load',
                'transaction_write_set_extraction', 'binlog_expire_logs_seconds'):
            removed.append(key)
        else:
            result.append(collations(line))
    result.append('max_allowed_packet = ' + packet)
    return '\n'.join(result) + '\n', removed


def collations(line):
    # Replace collation identifiers, not user strings or quoted identifiers.
    def change(m):
        if not m['name']:
            return m[0]
        dest = 'utf8mb4_bin' if m['name'].lower().endswith('_bin') else 'utf8mb4_unicode_ci'
        return m['head'] + m['quote'] + dest + m['quote']
    return COLLATION.sub(change, line)


COLLATION = re.compile(
    r"""(?P<head>\b(?:collate|collation[_-](?:server|connection|database))\b\s*=?\s*)"""
    r"""(?P<quote>[`"']?)(?P<name>utf8mb4_(?:[a-z0-9]+_)*0900_[a-z0-9_]+)\b(?P=quote)"""
    r"""|'(?:\\.|''|[^'\\])*'|"(?:\\.|""|[^"\\])*"|`(?:``|[^`])*`""", re.I)


def panel_password(readonly=False):
    require(DB.is_file(), '找不到面板 default.db')
    if readonly:
        wal = Path(str(DB) + '-wal')
        require(not wal.exists() or not wal.stat().st_size, '面板 SQLite WAL 非空，无法保证只读快照为最新')
    uri = DB.as_uri() + '?mode=ro' + ('&immutable=1' if readonly else '')
    with contextlib.closing(sqlite3.connect(uri, uri=True, timeout=15)) as con:
        row = con.execute('SELECT mysql_root FROM config WHERE id=1').fetchone()
        require(row and isinstance(row[0], str), '面板配置缺少 mysql_root')
        return row[0]


def set_panel(password):
    require(DB.is_file(), '找不到面板 default.db')
    with contextlib.closing(sqlite3.connect(str(DB), timeout=30)) as con, con:
        require(con.execute('UPDATE config SET mysql_root=? WHERE id=1', (password,)).rowcount == 1,
                '更新面板凭据失败')


def processes():
    result = {}
    for entry in Path('/proc').glob('[0-9]*'):
        try:
            exe = os.readlink(str(entry / 'exe'))
            if exe.endswith(' (deleted)') and Path(exe[:-10]).name in ('mysqld', 'mariadbd'):
                raise RuntimeError('数据库程序已被替换，需人工检查')
            if Path(exe).name in ('mysqld', 'mariadbd', 'mysqld-debug'):
                result[int(entry.name)] = exe
        except FileNotFoundError:
            continue
    return result


def only_pid():
    ps = processes()
    require(len(ps) == 1, '要求唯一的本地 mysqld/mariadbd 进程，检测到 %s' % ps)
    pid, exe = next(iter(ps.items()))
    require(pid > 1 and Path(exe).parent == HOME / 'bin', '数据库进程不属于当前面板')
    return pid


def sockets(pid):
    inodes = set()
    for f in Path('/proc/%d/fd' % pid).iterdir():
        try:
            inodes.add(os.readlink(str(f)))
        except FileNotFoundError:
            pass
    result = []
    for line in Path('/proc/net/unix').read_text().splitlines():
        row = line.split()
        if len(row) == 8 and row[3] == '00010000' and 'socket:[%s]' % row[6] in inodes:
            if row[7].startswith('/') and Path(row[7]).is_socket():
                result.append(row[7])
    return sorted(set(result), key=lambda s: (s != '/tmp/mysql.sock', 'mysqlx' in s))


def stop(pid):
    require(only_pid() == pid, 'mysqld PID 已变化，拒绝误停')
    # Never feed an init script a stale PID belonging to an unrelated process.
    stale = False
    for f in DATA.glob('*.pid'):
        if f.is_file() and f.read_text().strip() != str(pid):
            stale = True
    if INIT.exists() and not stale:
        try:
            run([INIT, 'stop'], timeout=180)
        except sp.TimeoutExpired:
            raise RuntimeError('init stop 超时，需先确认服务状态')
        except (OSError, sp.CalledProcessError):
            say('init stop 未确认退出，复核实际 PID')
    if pid in processes():
        require(only_pid() == pid, '检测到额外实例')
        say('发送 SIGTERM，等待干净退出', pid)
        os.kill(pid, signal.SIGTERM)
    for _ in range(600):
        if not processes():
            time.sleep(2)
            require(not processes(), '数据库被守护进程重新启动')
            return
        time.sleep(1)
    raise RuntimeError('停服超时，禁止强杀或移动数据')


def literal(s):
    require(isinstance(s, str) and '\x00' not in s, '无效 SQL 参数')
    return "'" + s.replace("'", "''") + "'"


def ident(s):
    return '`' + s.replace('`', '``') + '`'


class Client:
    def __init__(self, sock, password):
        self.sock = sock
        self.env = dict(ENV, MYSQL_PWD=password)

    def cmd(self, name):
        binary = HOME / 'bin' / name
        if not binary.exists():
            binary = HOME / 'bin' / name.replace('mysql', 'mariadb')
        return [str(binary), '--no-defaults', '--protocol=SOCKET', '--socket=' + self.sock,
                '--user=root', '--connect-timeout=8'] if name == 'mysql' else [
                str(binary), '--no-defaults', '--protocol=SOCKET', '--socket=' + self.sock, '--user=root']

    def query(self, sql, timeout=90):
        cmd = self.cmd('mysql') + ['-N', '-B', '--raw', '--binary-mode', '--default-character-set=utf8mb4']
        r = sp.run(cmd, input=(sql + ';\n').encode(), stdout=sp.PIPE, stderr=sp.PIPE,
                   env=self.env, timeout=timeout)
        if r.returncode:
            error = re.search(rb'ERROR [0-9]+', r.stderr)
            raise RuntimeError('SQL 执行失败 ' + (error[0].decode() if error else '请检查 socket、root 凭据及权限'))
        return [line.split('\t') for line in r.stdout.decode().splitlines()]

    def load(self, stream, log):
        with log.open('ab') as err:
            p = sp.Popen(self.cmd('mysql') + ['--binary-mode', '--max-allowed-packet=1G',
                         '--default-character-set=utf8mb4'], stdin=sp.PIPE, env=self.env,
                         stdout=err, stderr=err)
            with p, p.stdin:
                shutil.copyfileobj(stream, p.stdin, 1024*1024)
            require(p.returncode == 0, '导入失败，查看受保护的 ' + str(log))

    def check(self, names, log, repair=False):
        args = self.cmd('mysqlcheck') + ['--check']
        if repair:
            args.append('--auto-repair')
        with log.open('wb') as out:
            result = sp.run(args + ['--databases'] + names, env=self.env, stdout=out, stderr=sp.STDOUT)
        require(result.returncode == 0, '检查失败，查看 ' + str(log))
        if not repair:
            require(not re.search(rb'(?im)^\s*(?:error|corrupt|failed)\b', log.read_bytes()),
                    '仍有损坏的表，查看 ' + str(log))


def connect(password, expected=None):
    for sock in sockets(only_pid()):
        if expected and sock != expected:
            continue
        c = Client(sock, password)
        try:
            row = c.query('SELECT VERSION(),@@datadir,@@socket,@@port,@@pid_file,@@global.event_scheduler')[0]
        except (RuntimeError, sp.TimeoutExpired):
            continue
        require(Path(row[1]) == DATA and row[2] == sock, '进程、socket、datadir 不一致')
        require(re.fullmatch(r'/[a-zA-Z0-9_./-]+', sock), '不支持此 socket 路径')
        return c, row
    raise RuntimeError('未找到可用的 MySQL socket 或 root 认证失败')


def inventory(c, exact=False):
    dbs = [x[0] for x in c.query('SELECT SCHEMA_NAME FROM information_schema.SCHEMATA '
                                 'WHERE SCHEMA_NAME NOT IN ' + EXCLUDE + ' ORDER BY 1')]
    require(dbs and all(re.fullmatch(r'[\w$][\w$.-]*', x) for x in dbs), '没有业务库或库名不安全')
    result = {x: {} for x in dbs}
    for db, table, engine in c.query("SELECT TABLE_SCHEMA,TABLE_NAME,IFNULL(ENGINE,'VIEW') "
                                   "FROM information_schema.TABLES WHERE TABLE_SCHEMA NOT IN " + EXCLUDE):
        require(engine in ('InnoDB', 'MyISAM', 'VIEW'), '存在未支持的存储引擎 ' + engine)
        require(not re.search(r'[\x00-\x1f]', table), '表名含控制字符')
        count = None
        if exact and engine != 'VIEW':
            count = int(c.query('SELECT COUNT(*) FROM ' + ident(db) + '.' + ident(table), None)[0][0])
        result[db][table] = [engine, count]
    return result


def account_rows(c, version):
    col = 'Password' if version.startswith('5.6.') else 'authentication_string'
    locked = "'N'" if version.startswith('5.6.') else 'account_locked'
    rows = c.query("SELECT User,Host,plugin,HEX(%s),%s,ssl_type FROM mysql.user "
                   "WHERE User NOT IN ('','mysql.infoschema','mysql.session','mysql.sys') ORDER BY 1,2" % (col, locked))
    accounts = []
    for user, host, plugin, auth, lock, ssl in rows:
        if user == 'root' and host in LOCAL:
            continue
        require(re.fullmatch(r'[\w.$-]+', user) and re.fullmatch(r'[\w%./:-]+', host),
                '账号名或主机含特殊字符，需人工审查')
        require(lock == 'N' and not ssl, '需单独处理锁定账号、角色或 TLS 限制 ' + user + '@' + host)
        accounts.append((user, host, plugin, auth))
    return accounts


def grants(c, accounts, passwords):
    lines = []
    resets = []
    for user, host, plugin, auth in accounts:
        who = literal(user) + '@' + literal(host)
        name = user + '@' + host
        if plugin in ('mysql_native_password', ''):
            hashed = bytes.fromhex(auth).decode('ascii')
            require(re.fullmatch(r'\*[0-9A-Fa-f]{40}', hashed), '空密码或不支持的哈希 ' + name)
            lines.append('CREATE USER %s IDENTIFIED BY PASSWORD %s;' % (who, literal(hashed)))
        elif plugin in ('caching_sha2_password', 'sha256_password'):
            require(isinstance(passwords.get(name), str) and passwords[name], '需要提供账号密码 ' + name)
            resets.append((who, passwords[name]))
        else:
            raise RuntimeError('不支持的认证插件 ' + plugin + ' ' + name)
        for row in c.query('SHOW GRANTS FOR ' + who):
            stmt = re.sub(r"(?i)\s+IDENTIFIED BY PASSWORD '\*[0-9A-F]{40}'", '', row[0])
            require(stmt.startswith('GRANT ') and not re.search(r'(?i)\bIDENTIFIED\b', stmt),
                    '授权语句需人工处理 ' + name)
            lines.append(stmt + ';')
    return lines, resets


def dump(c, names, dest):
    cmd = c.cmd('mysqldump') + ['--single-transaction', '--quick', '--routines', '--triggers',
        '--events', '--hex-blob', '--set-gtid-purged=OFF', '--max-allowed-packet=1G',
        '--default-character-set=utf8mb4', '--comments', '--dump-date', '--databases'] + names
    tmp = dest.with_suffix('.partial')
    with (dest.parent / 'dump.log').open('wb') as err, gzip.open(str(tmp), 'wb', compresslevel=3) as out:
        p = sp.Popen(cmd, env=c.env, stdout=sp.PIPE, stderr=err)
        with p, p.stdout:
            shutil.copyfileobj(p.stdout, out, 1024*1024)
        require(p.returncode == 0, 'mysqldump 失败，请检查 dump.log')
    run(['gzip', '-t', tmp])
    with gzip.open(str(tmp), 'rb') as stream:
        tail = b''
        for chunk in iter(lambda: stream.read(1024*1024), b''):
            tail = (tail + chunk)[-4096:]
    require(tail.rstrip().split(b'\n')[-1].startswith(b'-- Dump completed'), '缺失导出完成标记')
    os.replace(str(tmp), str(dest))
    os.sync()


def converted(source, target):
    # Keep the original gzip intact. Ordinary INSERT data must never be rewritten.
    with gzip.open(str(source), 'rb') as src, gzip.open(str(target), 'wb', compresslevel=3) as dst:
        for line in src:
            if b'0900_' in line and not line.startswith((b'INSERT ', b'REPLACE ')):
                line = collations(line.decode('utf8', 'surrogateescape')).encode('utf8', 'surrogateescape')
            dst.write(line)
    run(['gzip', '-t', target])


def fetch_assets(b, version):
    """Stage the pinned installer inputs before any outage."""
    import hashlib
    root = b / 'assets'
    src = ENV.get('PANEL_ASSETS')
    base = ENV.get('PANEL_MIRROR', 'https://raw.githubusercontent.com/aoc116/panel/f6bcf19').rstrip('/')
    tag = 'runtimes-2026.12'
    release = ENV.get('PANEL_RELEASE', 'https://github.com/aoc116/panel/releases/download/' + tag)
    if src:
        repo = Path(src).resolve()
        packages = next((p for p in (repo / tag, repo / 'runtimes', repo) if (p / 'SHA256SUMS').is_file()), repo)

    def fetch(name, digest=None, package=False):
        file = root / name
        file.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        if src:
            shutil.copyfile(str((packages if package else repo) / name), str(file))
        else:
            run(['curl', '-q', '-fsSL', '--proto', '=https', '--proto-redir', '=https',
                 '--retry', '2', '--connect-timeout', '15', '--max-time', '1800',
                 '-o', file, (release if package else base) + '/' + name])
        if digest:
            h = hashlib.sha256()
            with file.open('rb') as stream:
                for block in iter(lambda: stream.read(1048576), b''):
                    h.update(block)
            require(h.hexdigest() == digest, '脚本或源码摘要不匹配 ' + name)
        return file

    # f6bcf19 installer family: common/mariadb.sh forwards the
    # unqualified branch to pkg=mysql. Its pinned mysql wrapper understands
    # mariadb_ prefixes in BOTH the resolver and the actual build.
    pins = dict(re.findall(r'^    (mysql|mariadb)\) sha=([a-f0-9]{64})', INSTALL.read_text(), re.M))
    legacy = pins['mariadb'] == '7eac86aba875279df6ea030a463c78cbac99c73d693071c461a9a069f29590fa'
    name, branch = ('mysql', 'mariadb_' + version) if legacy else ('mariadb', version)
    wrapper = fetch('install/0/' + name + '.sh', pins[name])
    for path, pin in re.findall(r'^fetch (install/common/[a-z0-9_.-]+) "[^"]+" ([a-f0-9]{64})$', wrapper.read_text(), re.M):
        fetch(path, pin)
    fetch('runtimes/runtimes_latest.json')
    fetch('SHA256SUMS', package=True)
    resolver = root / 'install/common/runtime_fetch.py'
    env = dict(ENV, PANEL_ASSETS=str(root), PANEL_MANIFEST=str(root / 'runtimes/runtimes_latest.json'))
    arg = [sys.executable, '-IB', str(resolver)]
    engine, full, archive, _ = sp.check_output(arg + ['--resolve', '--', name, branch], env=env).decode().split(' ', 3)
    require(engine == 'mariadb' and full.startswith(version + '.') and archive == 'mariadb-%s.tar.gz' % full,
            '安装器未正确解析 MariaDB 版本')
    if version == '10.11':
        require(full == '10.11.20', '清单与指定 10.11.20 版本不一致')
    sums = (root / 'SHA256SUMS').read_text().splitlines()
    hashes = [x.split()[0] for x in sums if len(x.split()) == 2 and x.split()[1].lstrip('*') == archive]
    require(len(hashes) == 1, '清单缺少唯一的 ' + archive)
    fetch(archive, hashes[0], True)
    # The trusted resolver also validates the release-wide SHA256SUMS pin.
    with tempfile.TemporaryDirectory(dir=str(b)) as out:
        sp.run(arg + ['--out', out, '--', name, branch], env=env, check=True)
    say('已校验', archive, '安装参数', name, branch)
    return [name, branch], env, full


@contextlib.contextmanager
def private_server(b, password, source8=False, target=False):
    # Only mysql and root can traverse this socket directory. No public
    # listener, replication threads or scheduled events during repair/import.
    import pwd
    user = pwd.getpwnam('mysql')
    folder = Path(tempfile.mkdtemp(prefix='.migration-', dir=str(DATA)))
    os.chown(str(folder), user.pw_uid, user.pw_gid)
    sock = str(folder / 'private.sock')
    cmd = [str(HOME / 'bin/mysqld'), '--defaults-file=/etc/my.cnf', '--user=mysql',
           '--skip-networking', '--skip-slave-start', '--event-scheduler=OFF',
           '--socket=' + sock, '--pid-file=' + str(folder / 'pid'),
           '--log-error=' + str(DATA / 'panel-migration.err'), '--skip-log-bin',
           '--max-allowed-packet=1G']
    if source8:
        cmd += ['--mysqlx=OFF']
    if target:
        cmd += ['--general-log=OFF', '--slow-query-log=OFF']
    with (b / 'server.log').open('ab') as log:
        child = sp.Popen(cmd, env=ENV, cwd='/', stdout=log, stderr=log)
        try:
            client = Client(sock, password)
            for _ in range(300):
                require(child.poll() is None, '隔离实例启动失败，检查 server.log 和 panel-migration.err')
                if Path(sock).is_socket():
                    try:
                        if client.query('SELECT 1') == [['1']]:
                            break
                    except RuntimeError:
                        pass
                time.sleep(1)
            else:
                raise RuntimeError('隔离实例未能认证')
            require(only_pid() == child.pid, '隔离实例 PID 不一致')
            yield client
        finally:
            if child.poll() is None:
                child.terminate()
            require(child.wait(600) == 0, '隔离实例未干净退出')
            require(not processes(), '仍有数据库进程')
            folder.rmdir()


def move(src, dest):
    require(not os.path.lexists(str(dest)), '目标已存在 ' + str(dest))
    os.rename(str(src), str(dest))
    syncdir(src.parent)
    syncdir(dest.parent)


def restore_file(src, dest):
    with tempfile.TemporaryDirectory(dir=str(dest.parent)) as temp:
        copy = Path(temp) / dest.name
        run(['cp', '-a', '--', src, copy])
        os.replace(str(copy), str(dest))
    syncdir(dest.parent)


def rollback(b):
    require(b.is_dir() and b.stat().st_uid == 0 and not b.stat().st_mode & 0o077,
            '备份目录必须归 root 且权限为 0700')
    if (b / 'restored').exists():
        say('已经回滚')
        return
    require((b / 'armed').exists(), '备份尚未准备完成')
    state = json.loads((b / 'state.json').read_text())
    for name in ('my.cnf', 'mysqld'):
        require((b / name).is_file(), '回滚文件缺失 ' + name)
    for live, old in [(DATA, b / 'data.old'), (HOME, b / 'mysql.old')]:
        current = old if old.exists() else live
        require(current.is_dir() and current.stat().st_ino == state[live.name],
                '找不到原始目录或目录已更换：' + str(current))
    if processes():
        stop(only_pid())
    for live, old in [(DATA, b / 'data.old'), (HOME, b / 'mysql.old')]:
        if old.exists():
            if live.exists():
                move(live, b / (live.name + '.failed'))
            move(old, live)
    for f in (CNF, INIT):
        restore_file(b / f.name, f)
    for f, name in ((WANT, 'enabled'), (UNIT, 'unit')):
        if os.path.lexists(str(b / name)):
            restore_file(b / name, f)
        elif os.path.lexists(str(f)):
            require(f.is_symlink() or 'Description=Panel runtime ' in f.read_text(),
                    '拒绝替换非面板 systemd 单元')
            run(['cp', '-a', '--', f, b / (name + '.failed')])
            f.unlink()
    if Path('/run/systemd/system').is_dir():
        run(['systemctl', 'daemon-reload'])
    set_panel(state['panel'])
    for pidfile in DATA.glob('*.pid'):
        if pidfile.is_file() and not pidfile.is_symlink() and pidfile.read_text().strip().isdigit():
            saved = b / ('stale-' + pidfile.name)
            if not saved.exists():
                move(pidfile, saved)
    run([INIT, 'start'])
    wait_ready(state['password'], state['socket'], state['version'])
    write(b / 'restored', 'ok\n')
    say('原 MySQL 已恢复，已验证 root 连接。新库如存在，保留在 data.failed')


def wait_ready(password, sock, version):
    for _ in range(180):
        if processes():
            try:
                client, row = connect(password, sock)
                require(row[0].startswith(version), '数据库版本错误')
                return client
            except RuntimeError:
                pass
        time.sleep(1)
    raise RuntimeError('数据库没有在指定 socket 上就绪')


def preflight(args, b):
    require(os.geteuid() == 0, '请使用 root 执行')
    for cmd in ('gzip', 'cp', 'du', 'bash', 'curl'):
        require(shutil.which(cmd), '缺少命令 ' + cmd)
    # /www 可以是独立挂载点。只检查目标本身，包括 ismount 漏掉的同设备绑定挂载。
    with open('/proc/self/mountinfo', 'rb') as mounts:
        mountpoints = {line.split()[4] for line in mounts}
    for path in (HOME, DATA, CNF, INIT, INSTALL, DB):
        # RHEL 的 /etc/init.d 指向 /etc/rc.d/init.d，文件本身仍须为普通文件。
        allowed = (INIT, Path('/etc/rc.d/init.d/mysqld')) if path == INIT else (path,)
        require(not path.is_symlink() and (path.is_dir() if path in (HOME, DATA) else path.is_file()),
                '路径不存在、类型错误或目标本身是软链 ' + str(path))
        real = path.resolve(strict=True)
        require(real in allowed and not os.path.ismount(str(real)) and os.fsencode(real) not in mountpoints,
                '非标准面板路径或目标本身是挂载点 ' + str(path))
    for path in (INIT, INSTALL):
        meta = path.stat()
        require(meta.st_uid == 0 and not meta.st_mode & 0o022,
                '需要 root 所有且不可被组或其他用户修改 ' + str(path))
    # 旧版宝塔可能以 mysql:mysql 0600 安装 my.cnf。
    import pwd
    owners = {0}
    try:
        owners.add(pwd.getpwnam('mysql').pw_uid)
    except KeyError:
        pass  # 未创建 mysql 用户时只允许 root
    cnf_stat = CNF.stat()
    require(cnf_stat.st_uid in owners and not cnf_stat.st_mode & 0o002,
            '需要 root 或 mysql 所有且不可被其他用户修改 ' + str(CNF))
    require(os.access(str(INIT), os.X_OK), 'mysqld init 不可执行')
    for cmd in ('mysql', 'mysqldump', 'mysqlcheck', 'mysqld'):
        require(os.access(str(HOME / 'bin' / cmd), os.X_OK), '缺少 ' + cmd)
    require(not os.path.lexists(str(b)) and b == b.resolve() and
            not any(p == b or p in b.parents for p in (DATA, HOME, PANEL)),
            '备份目录必须是不存在的独立路径，不能经由符号链接')
    ancestor = next(p for p in b.parents if p.exists())
    require(ancestor.is_dir() and ancestor.stat().st_uid == 0 and not ancestor.stat().st_mode & 0o022,
            '备份上级目录不安全')
    require(len({s.stat().st_dev for s in (BASE, DATA, HOME, ancestor, Path('/www'))}) == 1,
            '备份与数据必须同一文件系统，确保目录原子移动')
    size = int(run(['du', '-s', '-B1', DATA], stdout=sp.PIPE).stdout.split()[0])
    free = shutil.disk_usage('/www').free
    say('目标 MariaDB', args.version, '备份目录', b)
    say('datadir %.2f GiB，/www 可用 %.2f GiB，最低 %.2f GiB' %
        tuple(n / 2**30 for n in (size, free, space(size))))
    panel = panel_password(args.check_only)
    password = os.getenv('MYSQL_ROOT_PASSWORD', panel)
    require(password and not re.search(r'[\x00\r\n]', password), '缺少 MySQL root 密码或包含不支持的换行')
    pid = only_pid()
    c, row = connect(password)
    version, _, sock, port, pidfile, events = row
    require(re.match(r'^(5\.[67]|8\.[04])\.', version) and 'mariadb' not in version.lower(),
            '源版本不支持 ' + version)
    require(port.isdigit() and 0 < int(port) <= 65535, '非标准服务端口')
    say('MySQL', version, 'PID', pid, 'socket', sock, 'port', port, 'pid-file', pidfile)
    conf, removed = clean_config(CNF.read_text(), port, sock)
    require(events in ('ON', 'OFF', 'DISABLED'), '无法识别事件调度设置')
    conf += 'event_scheduler = ' + events + '\n'
    say('配置兼容处理', ', '.join(removed) or '无')
    inv = inventory(c)
    for name, tables in inv.items():
        engines = [x[0] for x in tables.values()]
        say(name, '表及视图', len(tables), 'MyISAM', engines.count('MyISAM'), 'InnoDB', engines.count('InnoDB'))
    accounts = account_rows(c, version)
    passwords = {}
    if args.account_passwords:
        path = Path(args.account_passwords)
        require(path.is_file() and not path.is_symlink() and path.stat().st_uid == 0
                and not path.stat().st_mode & 0o077, '账号文件权限必须为 root 0600')
        passwords = json.loads(path.read_text())
        require(isinstance(passwords, dict), '账号文件必须为 JSON 对象')
    missing = [u + '@' + h for u, h, plugin, _ in accounts if plugin in
               ('caching_sha2_password', 'sha256_password') and not passwords.get(u + '@' + h)]
    say('非系统账号', len(accounts), '待提供密码', ', '.join(missing) or '无')
    require(not missing, '请通过 --account-passwords 提供列出的账号密码，不能将 SHA-2 哈希直接转换为 native 哈希')
    grants(c, accounts, passwords)
    require(free >= space(size), '磁盘空间不足')
    if version.startswith('8.'):
        require(not c.query("SELECT FILE_NAME FROM information_schema.FILES WHERE ENGINE='InnoDB' "
                            "AND FILE_NAME LIKE '/%' AND FILE_NAME NOT LIKE '/www/server/data/%' LIMIT 1"),
                '存在数据目录外的 InnoDB 表空间')
        require(not c.query('SELECT 1 FROM mysql.role_edges LIMIT 1'), '存在角色授权，需先人工迁移')
    require(not c.query('SHOW REPLICA STATUS' if version.startswith('8.4.') else 'SHOW SLAVE STATUS'),
            '不支持自动迁移复制拓扑')
    require(not c.query("SELECT ID FROM information_schema.PROCESSLIST WHERE COMMAND LIKE 'Binlog Dump%'"),
            '发现下游复制连接')
    require(c.query('SELECT @@innodb_force_recovery')[0][0] == '0', '恢复模式下禁止切换')
    for root, dirs, files in os.walk(str(DATA), onerror=lambda exc: sys.exit('无法遍历数据目录')):
        for name in dirs + files:
            p = Path(root) / name
            require(not p.is_symlink() and p.lstat().st_dev == DATA.stat().st_dev and
                    not name.endswith('.isl'), '不支持外部表空间、链接或跨卷文件 ' + str(p))
    config = CNF.read_text()
    # 逐项检查，避免后面的标准值掩盖前面的外部路径。
    for line in config.splitlines():
        name, _, value = line.partition('=')
        key = name.strip().lower().replace('-', '_')
        if key not in ('innodb_data_home_dir', 'innodb_log_group_home_dir'):
            continue
        value = value.partition('#')[0].strip()
        if len(value) >= 2 and value[0] in ("'", '"') and value[-1] == value[0]:
            value = value[1:-1]
        require(value.rstrip('/') == str(DATA), key + ' 未指向标准数据目录 ' + str(DATA) + '，需手工评估')
    require(not re.search(r'(?im)^\s*(?:innodb[-_](?:undo[-_]directory|directories)|keyring.*|plugin[-_]load.*|init[-_]file|skip[-_]grant[-_]tables)\s*(?:=|$)', config),
            '存在外部数据路径、插件或认证特殊配置，需手工评估')
    return dict(data=DATA.stat().st_ino, mysql=HOME.stat().st_ino, panel=panel, password=password,
                version=version, socket=sock, pid=pid, events=events, size=size), conf, inv, passwords


def native_hash(c, password):
    require(isinstance(password, str) and password and '\n' not in password and '\r' not in password,
            '密码为空或含不支持的换行符')
    rows = c.query("SET SESSION sql_mode='NO_BACKSLASH_ESCAPES'; SET SESSION old_passwords=0; "
                   "SELECT PASSWORD(" + literal(password) + ")")
    require(re.fullmatch(r'\*[0-9A-Fa-f]{40}', rows[0][0]), '目标密码插件不符合预期')
    return literal(rows[0][0])


def migrate(args, b, state, conf, initial, passwords):
    b.mkdir(mode=0o700, parents=True)
    original_cnf = CNF.read_bytes()
    say('校验安装器与离线源码，尚未停服')
    target_args, env, full = fetch_assets(b, args.version)
    for path, name in ((INIT, 'mysqld'), (CNF, 'my.cnf'), (UNIT, 'unit'), (WANT, 'enabled')):
        if os.path.lexists(str(path)):
            run(['cp', '-a', '--', path, b / name])
    write(b / 'state.json', json.dumps(state))
    write(b / 'my.cnf.target', conf)
    write(b / 'migration.sh', SCRIPT.read_text(), 0o700)
    write(b / 'rollback.sh', '''#!/usr/bin/env bash
set -eu
cd -- "$(dirname -- "$0")"
exec bash ./migration.sh --rollback "$PWD"
''', 0o700)
    say('回滚命令：bash', repr(str(b / 'rollback.sh')))
    require(shutil.disk_usage('/www').free >= space(state['size']), '缓存安装包后空间不足')
    old8 = state['version'].startswith('8.')
    names = sorted(initial)
    original = b / 'databases.sql.gz'
    # Detect service replacement or a configuration edit while staging downloads.
    require(only_pid() == state['pid'] and DATA.stat().st_ino == state['data'] and
            HOME.stat().st_ino == state['mysql'] and panel_password() == state['panel'] and
            CNF.read_bytes() == (b / 'my.cnf').read_bytes() == original_cnf, '预检后实例或配置发生变化')
    write(b / 'armed', 'prepared')
    os.sync()
    try:
        stop(state['pid'])
        move(DATA, b / 'data.old')
        # The cold original is never started, repaired or imported into.
        run(['cp', '-a', '--reflink=auto', '--', b / 'data.old', DATA])
        with private_server(b, state['password'], source8=old8) as c:
            require(sorted(inventory(c)) == names, '备份过程中库名发生变化')
            say('隔离副本检查与修复，原目录保持不变')
            c.check(names, b / 'repair.log', True)
            c.check(names, b / 'source-check.log')
            before = inventory(c, True)
            require({k: sorted(v) for k, v in before.items()} ==
                    {k: sorted(v) for k, v in initial.items()}, '源库表清单发生变化')
            write(b / 'tables.before.json', json.dumps(before, ensure_ascii=False, indent=2))
            accounts = account_rows(c, state['version'])
            lines, resets = grants(c, accounts, passwords)
            write(b / 'grants.sql', '\n'.join(lines) + '\n')
            dump(c, names, original)
        move(DATA, b / 'data.repaired')
        sql = original
        if old8:
            sql = b / 'databases.mariadb.sql.gz'
            converted(original, sql)
        require(shutil.disk_usage('/www').free >= state['size'] + 10 * 1024**3,
                '导出后不足以容纳目标库与编译，停止切换')
        move(HOME, b / 'mysql.old')
        INIT.unlink()
        write(CNF, '# panel-runtime\n', 0o644)
        say('正在编译并安装 MariaDB', full)
        with (b / 'install.log').open('wb') as log:
            # The build needs traversable directories. The backup stays 0700.
            sp.run(['bash', '-c', 'umask 022; exec bash "$@"', 'panel-installer',
                    str(INSTALL), '0', 'install'] + target_args,
                   cwd='/', env=env, check=True, stdout=log, stderr=sp.STDOUT)
        fresh = panel_password()
        require(fresh, '安装器未写入新 root 密码')
        expected = full + '-MariaDB'
        wait_ready(fresh, '/tmp/mysql.sock', expected)
        stop(only_pid())
        write(CNF, conf, 0o644)
        with private_server(b, fresh, target=True) as c:
            require(c.query('SELECT VERSION()')[0][0].startswith(expected), 'MariaDB 版本不符')
            # Some mariadb-install-db builds create an empty test schema.
            if 'test' not in names and c.query("SHOW DATABASES LIKE 'test'"):
                require(not c.query('SHOW FULL TABLES FROM `test`'), '目标 test 库非空，停止导入')
                c.query('DROP DATABASE `test`')
            for user, host in c.query("SELECT User,Host FROM mysql.user WHERE User=''"):
                require(re.fullmatch(r'[\w.%-]+', host), '匿名账号主机名异常')
                c.query("DROP USER ''@" + literal(host))
            prepend = ['CREATE USER %s IDENTIFIED BY PASSWORD %s;' % (who, native_hash(c, pw))
                       for who, pw in resets]
            write(b / 'grants.sql', '\n'.join(prepend + lines + ['FLUSH PRIVILEGES;']) + '\n')
            say('导入业务库及账号授权')
            with gzip.open(str(sql), 'rb') as stream:
                c.load(stream, b / 'import.log')
            with (b / 'grants.sql').open('rb') as stream:
                c.load(stream, b / 'grants.log')
            root_hash = native_hash(c, state['password'])
            c.query("CREATE USER IF NOT EXISTS 'root'@'127.0.0.1' IDENTIFIED BY PASSWORD %s; "
                    "GRANT ALL PRIVILEGES ON *.* TO 'root'@'127.0.0.1' WITH GRANT OPTION; "
                    "ALTER USER 'root'@'127.0.0.1' IDENTIFIED BY PASSWORD %s; "
                    "ALTER USER 'root'@'localhost' IDENTIFIED BY PASSWORD %s; FLUSH PRIVILEGES"
                    % (root_hash, root_hash, root_hash))
            c = Client(c.sock, state['password'])
            require(c.query("SELECT COUNT(*) FROM mysql.user WHERE User='root' AND Host IN "
                            "('localhost','127.0.0.1') AND plugin='mysql_native_password' "
                            "AND authentication_string=" + root_hash) == [['2']], 'root 认证验证失败')
            for user, host, plugin, auth in accounts:
                if plugin in ('mysql_native_password', ''):
                    found = c.query("SELECT authentication_string FROM mysql.user WHERE User=" +
                                    literal(user) + " AND Host=" + literal(host))
                    require(found and found[0][0].upper() == bytes.fromhex(auth).decode().upper(),
                            '账号密码哈希不一致 ' + user + '@' + host)
            c.check(names, b / 'target-check.log')
            after = inventory(c, True)
            write(b / 'tables.after.json', json.dumps(after, ensure_ascii=False, indent=2))
            require(before == after, '库、表、引擎或逐表行数不一致')
            for u, h, _, _ in accounts:
                require(c.query('SHOW GRANTS FOR ' + literal(u) + '@' + literal(h)), '授权缺失')
        set_panel(state['password'])
        write(b / 'validated', full)
        run([INIT, 'start'])
        wait_ready(state['password'], state['socket'], expected)
        require(panel_password() == state['password'], '面板密码未同步')
    except BaseException:
        say('迁移异常。请保持业务停写，备份目录', b)
        if (b / 'validated').exists():
            say('已到公开启动阶段，不能排除新写入。请核对后手动回滚。')
        else:
            try:
                rollback(b)
            except BaseException as exc:
                say('自动回滚未完成：', str(exc), '请核实服务状态后运行', b / 'rollback.sh')
        raise
    report = ['已完成 MySQL %s -> MariaDB %s' % (state['version'], full),
              '业务账号 %d，重新设置密码 %d' % (len(accounts), len(resets))]
    for name in names:
        report.append('%s 表及视图 %d -> %d，逐表行数及引擎一致' %
                      (name, len(before[name]), len(after[name])))
    report.extend(['源库修复记录 ' + str(b / 'repair.log'),
                   '请核查业务、事件调度及权限后恢复流量。回滚不会合并切换后的写入。',
                   '回滚：bash ' + repr(str(b / 'rollback.sh'))])
    write(b / 'report.txt', '\n'.join(report) + '\n')
    say('\n'.join(report))


def main():
    parser = argparse.ArgumentParser(prog=SCRIPT.name, description='单机面板 MySQL → MariaDB，需停写及独立备份')
    parser.add_argument('--version', choices=('10.11', '11.4'), default='10.11')
    parser.add_argument('--check-only', action='store_true', help='只读预检，不下载、不修复、不停服')
    parser.add_argument('--backup-dir', default='/www/backup/mysql-to-mariadb-' + time.strftime('%Y%m%d-%H%M%S'))
    parser.add_argument('--account-passwords', help='root 0600 JSON 对象，键为 user@host，值为账号密码')
    parser.add_argument('--yes', action='store_true', help='确认已有独立备份、停写及维护窗口')
    parser.add_argument('--rollback', help=argparse.SUPPRESS)
    args = parser.parse_args(sys.argv[2:])
    require(os.geteuid() == 0, '需要 root 权限')
    if args.check_only:
        require(not args.rollback, '只读模式不能回滚')
        preflight(args, Path(args.backup_dir).absolute())
        say('只读预检通过。未下载、修复或停服，不代表实际导入一定成功。')
        return
    lock = os.open(str(BASE), os.O_DIRECTORY | os.O_RDONLY)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    if args.rollback:
        b = Path(args.rollback).resolve()
        require(SCRIPT == b / 'migration.sh', '请使用备份目录中的 rollback.sh')
        say('回滚不会同步新写入，务必先停写。')
        rollback(b)
        return
    b = Path(args.backup_dir).absolute()
    plan = preflight(args, b)
    say('将停库、复制、修复副本并源码编译。耗时可能数小时。确认已有可恢复的异机备份，已停止业务写入和守护任务。')
    if not args.yes:
        with open('/dev/tty', 'r') as tty:
            print('键入 MIGRATE 继续：', end='', file=sys.stderr, flush=True)
            require(tty.readline().strip() == 'MIGRATE', '取消')
    migrate(args, b, *plan)


if __name__ == '__main__':
    try:
        main()
    except (Exception, KeyboardInterrupt) as exc:
        sys.exit('迁移停止：' + str(exc))
PYTHON
