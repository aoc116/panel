"""Local Redis administration. Only fixed operations are exposed to AJAX."""
import base64
import codecs
import json
import math
import os
import re
import shlex
import socket
import stat
import time
from contextlib import contextmanager
from functools import wraps

from flask import request


class Problem(Exception):
    pass


def number(value, maximum, minimum=0):
    if not re.fullmatch('[0-9]{1,20}', str(value)) or not minimum <= int(value) <= maximum:
        raise Problem('数字参数超出允许范围')
    return int(value)


def endpoint(fn):
    @wraps(fn)
    def call(self, get):
        try:
            if request.method != 'POST':
                raise Problem('请使用 POST 请求')
            args = get if isinstance(get, dict) else vars(get)
            if 'payload' in args:
                args = json.loads(args['payload'])
            if not isinstance(args, dict):
                raise Problem('请求格式错误')
            return fn(self, args)
        except Problem as exc:
            return dict(status=False, msg=str(exc))
        except (ValueError, TypeError, KeyError, OverflowError, RecursionError):
            return dict(status=False, msg='请检查参数、JSON 格式及 Redis 配置')
        except (OSError, EOFError):
            return dict(status=False, msg='操作未确认，请检查 Redis 服务、文件权限并刷新状态')
    return call


def text(value):
    if isinstance(value, bytes):
        try:
            return value.decode()
        except UnicodeError:
            return '[base64] ' + base64.b64encode(value).decode()
    return str(value)


class RESP:
    """RESP2 over one short-lived socket per panel request."""
    def __init__(self, sock, stream):
        self.sock, self.stream = sock, stream
        self.remaining = 16 * 1024 * 1024

    def __call__(self, *args):
        parts = [a if isinstance(a, bytes) else str(a).encode() for a in args]
        self.sock.sendall(b'*%d\r\n' % len(parts) + b''.join(
            b'$%d\r\n' % len(a) + a + b'\r\n' for a in parts))
        return self.read()

    def read(self, depth=0):
        line = self.stream.readline(65536)
        self.remaining -= len(line)
        if not line.endswith(b'\r\n') or self.remaining < 0 or depth > 10:
            raise Problem('Redis 响应过大或不完整')
        tag, data = line[:1], line[1:-2]
        if tag == b'-':
            code = data.split(b' ', 1)[0]
            if code in (b'NOAUTH', b'WRONGPASS', b'NOPERM'):
                raise Problem('Redis 认证失败或命令权限不足')
            if code == b'WRONGTYPE':
                raise Problem('键类型已改变，请刷新')
            raise Problem('Redis 拒绝操作，请检查服务状态、配置和后台任务')
        if tag == b'+':
            return data
        size = int(data)
        if tag == b':':
            return size
        if size == -1:
            return None
        if tag == b'*' and 0 <= size <= 100000:
            return [self.read(depth + 1) for _ in range(size)]
        if tag != b'$' or not 0 <= size <= self.remaining:
            raise Problem('Redis 返回值超过本次读取上限')
        self.remaining -= size
        data = self.stream.read(size + 2)
        if len(data) != size + 2 or not data.endswith(b'\r\n'):
            raise EOFError()
        return data[:-2]


def key_bytes(a):
    if 'id' in a:
        return base64.b64decode(a['id'], validate=True)
    if not isinstance(a.get('key'), str):
        raise Problem('缺少键名')
    return a['key'].encode()


def page_token(value):
    parts = str(value).split(':')
    if len(parts) > 2:
        raise Problem('游标无效')
    return number(parts[0], 2**64 - 1), number(parts[1], 100000) if len(parts) == 2 else 0


def scan(r, command, cursor, *options):
    # COUNT is a hint. Replay the last bucket with an offset on overflow.
    token, offset = page_token(cursor)
    result = []
    for _ in range(16):
        nxt, batch = r(*command, token, *options, 'COUNT', 100)
        if command[0] == 'HSCAN':
            batch = list(zip(batch[::2], batch[1::2]))
        end = offset + 100 - len(result)
        result.extend(batch[offset:end])
        if end < len(batch):
            return result, '%d:%d' % (token, end)
        token, offset = int(nxt), 0
        if not token or len(result) >= 100:
            break
    return result, str(token)


def summary(r, k, kind):
    if kind == 'string':
        return text(r('GETRANGE', k, 0, 96))[:96]
    if kind == 'list':
        return text(r('LINDEX', k, 0))[:96]
    if kind == 'set':
        return text(r('SRANDMEMBER', k))[:96]
    if kind == 'hash':
        items = r('HSCAN', k, 0, 'COUNT', 1)[1]
        return ' → '.join(text(x)[:48] for x in items[:2])
    if kind == 'zset':
        return ' · '.join(text(x)[:48] for x in r('ZRANGE', k, 0, 0, 'WITHSCORES'))
    if kind == 'stream':
        rows = r('XREVRANGE', k, '+', '-', 'COUNT', 1)
        return ' '.join(text(x)[:40] for x in rows[0][1][:2]) if rows else ''
    return ''


def detail(r, k, kind, cursor):
    if kind == 'string':
        size = r('STRLEN', k)
        if size > 4194304 or str(cursor) != '0':
            # Do not cut through a multibyte character at the page boundary.
            start = number(cursor, max(0, size - 1))
            chunk = r('GETRANGE', k, start, start + 262143)
            try:
                value, used = codecs.utf_8_decode(chunk, 'strict', start + len(chunk) >= size)
            except UnicodeDecodeError:
                value, used = text(chunk), len(chunk)
            if not used:
                raise Problem('键已改变，请重新读取')
            end = start + used
            return value, str(end) if end < size else '0', False
        raw = r('GET', k)
        if raw is None:
            raise Problem('键已过期')
        try:
            return raw.decode(), '0', True
        except UnicodeError:
            return text(raw), '0', False
    if kind in ('hash', 'set'):
        rows, nxt = scan(r, ['HSCAN' if kind == 'hash' else 'SSCAN', k], cursor)
    elif kind in ('list', 'zset'):
        start = number(cursor, 2**53)
        rows = (r('LRANGE', k, start, start + 100) if kind == 'list' else
                r('ZRANGE', k, start, start + 100, 'WITHSCORES'))
        if kind == 'zset':
            rows = list(zip(rows[::2], rows[1::2]))
        nxt = str(start + 100) if len(rows) > 100 else '0'
        rows = rows[:100]
    elif kind == 'stream':
        if not re.fullmatch(r'0|[0-9]{1,20}-[0-9]{1,20}', str(cursor)):
            raise Problem('无效的消息编号')
        rows = r('XRANGE', k, '-' if str(cursor) == '0' else cursor, '+', 'COUNT', 101)
        nxt = text(rows[100][0]) if len(rows) > 100 else '0'
        rows = rows[:100]
    else:
        raise Problem('暂不支持此类型')
    return json.dumps(rows, default=text, ensure_ascii=False, indent=2), nxt, False


def create_command(k, kind, value):
    if not k:
        raise Problem('请填写键名')
    if kind == 'string' and isinstance(value, str):
        return ['SET', k, value]
    obj = json.loads(value)
    if not obj or not isinstance(obj, (list, dict)) or len(obj) > 10000:
        raise Problem('请提供 1 至 10000 个条目')
    if kind in ('set', 'list') and isinstance(obj, list) and all(isinstance(x, str) for x in obj):
        return ['RPUSH' if kind == 'list' else 'SADD', k] + obj
    if isinstance(obj, dict):
        if kind in ('hash', 'stream') and all(isinstance(x, str) for x in obj.values()):
            cmd = ['HSET', k] if kind == 'hash' else ['XADD', k, '*']
            return cmd + [x for pair in obj.items() for x in pair]
        if kind == 'zset' and all(type(x) in (int, float) and math.isfinite(x) for x in obj.values()):
            return ['ZADD', k] + [x for member, score in obj.items() for x in (score, member)]
    raise Problem('值与选择的类型不匹配，请按示例输入 JSON')


class RedisManager:
    @contextmanager
    def _redis_connection(self, db=0):
        cfg = self._redis_parse(self._redis_read(self._redis_path))[0]
        hosts = cfg['bind'].split()
        host = hosts[0].lstrip('-') if len(hosts) == 1 else '127.0.0.1'
        host = {'0.0.0.0': '127.0.0.1', '::': '::1'}.get(host, host)
        count = int(cfg['databases'])
        index = number(db, count - 1)
        with socket.create_connection((host, int(cfg['port'])), timeout=5) as sock:
            with sock.makefile('rb') as stream:
                r = RESP(sock, stream)
                if cfg['requirepass']:
                    r('AUTH', cfg['requirepass'])
                if r('SELECT', index) != b'OK':
                    raise Problem('选择数据库失败')
                r.databases = count
                yield r

    @endpoint
    def GetRedisData(self, a):
        with self._redis_connection(a.get('db', 0)) as r:
            counts = {text(i): int(n) for i, n in re.findall(rb'(?m)^db([0-9]+):keys=([0-9]+)', r('INFO', 'keyspace'))}
            pattern = a.get('pattern') or '*'
            if not isinstance(pattern, str) or len(pattern) > 512:
                raise Problem('搜索表达式过长')
            keys, cursor = scan(r, ['SCAN'], a.get('cursor', '0'), 'MATCH', pattern)
            rows = []
            for k in dict.fromkeys(keys):
                kind, ttl = text(r('TYPE', k)), r('TTL', k)
                if kind != 'none' and ttl != -2:
                    rows.append(dict(id=base64.b64encode(k).decode(), key=text(k), type=kind,
                                     ttl=ttl, preview=summary(r, k, kind)))
            return dict(databases=r.databases, counts=counts, rows=rows, cursor=cursor)

    @endpoint
    def GetRedisKey(self, a):
        k = key_bytes(a)
        with self._redis_connection(a['db']) as r:
            kind = text(r('TYPE', k))
            if kind == 'none':
                raise Problem('键不存在或已过期')
            value, cursor, editable = detail(r, k, kind, a.get('cursor', '0'))
            return dict(key=text(k), type=kind, ttl=r('TTL', k), value=value,
                        cursor=cursor, editable=editable)

    @endpoint
    def SetRedisKey(self, a):
        k, mode = key_bytes(a), a['mode']
        ttl = number(a.get('ttl') or 0, 2147483647)
        with self._redis_connection(a['db']) as r:
            r('WATCH', k)
            kind = text(r('TYPE', k))
            if mode in ('edit', 'create') and (not isinstance(a['value'], str) or
                                               len(a['value'].encode()) > 4194304):
                raise Problem('单次写入的值不能超过 4 MiB')
            if mode == 'create':
                if kind != 'none':
                    raise Problem('键名已存在')
                cmd = create_command(k, a['type'], a['value'])
            elif kind == 'none':
                raise Problem('键已过期或不存在')
            elif mode == 'edit' and kind == 'string' and isinstance(a['value'], str):
                cmd = ['SET', k, a['value'], 'XX']
            elif mode == 'ttl':
                cmd = None
            else:
                raise Problem('仅字符串支持编辑值')
            r('MULTI')
            if cmd:
                r(*cmd)
            if ttl:
                r('EXPIRE', k, ttl)
            elif not cmd:
                r('PERSIST', k)
            result = r('EXEC')
            if not result or result[0] is None:
                raise Problem('键已发生变化，请刷新')
        return dict(status=True, msg='已保存')

    @endpoint
    def DelRedisKey(self, a):
        with self._redis_connection(a['db']) as r:
            if not r('UNLINK', key_bytes(a)):
                raise Problem('键不存在或已过期')
        return dict(status=True, msg='已删除')

    @endpoint
    def ClearRedisDb(self, a):
        index = number(a['db'], 65534)
        if a.get('confirm') != 'db%d' % index:
            raise Problem('库名确认不一致')
        with self._redis_connection(index) as r:
            r('FLUSHDB', 'ASYNC')
        return dict(status=True, msg='已清空 db%d' % index)

    @staticmethod
    def _rules(value):
        pairs = []
        if not isinstance(value, str):
            raise Problem('快照规则格式错误')
        for line in value.splitlines():
            tokens = line.split()
            if len(tokens) % 2:
                raise Problem('快照规则每行填写秒数和变化次数')
            for i in range(0, len(tokens), 2):
                pairs.append('%d %d' % (number(tokens[i], 2147483647, 1),
                                         number(tokens[i + 1], 2147483647)))
        if len(pairs) > 64:
            raise Problem('快照规则最多 64 条')
        return '\n'.join(pairs)

    def _persistence(self, body):
        values = dict(appendonly='no', appendfsync='everysec', save=None)
        for line in body.splitlines():
            parts = line.split(None, 1)
            if len(parts) < 2 or parts[0].lower() not in values:
                continue
            key = parts[0].lower()
            val = ' '.join(shlex.split(parts[1])).lower()
            if key == 'save' and val:
                val = self._rules((values[key] or '') + '\n' + val)
            values[key] = val
        return values

    @endpoint
    def GetRedisPersistence(self, a):
        values = self._persistence(self._redis_read(self._redis_path))
        if values['save'] is None:
            with self._redis_connection() as r:
                current = r('CONFIG', 'GET', 'save')
                if not current:
                    raise Problem('未能读取当前快照规则')
                values['save'] = self._rules(text(current[1]))
        return values

    @endpoint
    def SetRedisPersistence(self, a):
        if a['appendonly'] not in ('yes', 'no') or a['appendfsync'] not in ('always', 'everysec', 'no'):
            raise Problem('AOF 参数不正确')
        values = dict(appendonly=a['appendonly'], appendfsync=a['appendfsync'], save=self._rules(a['save']))
        return self._save_redis(values, persistence=True)

    def _render_persistence(self, body, values):
        lines = [line for line in body.splitlines(True)
                 if not re.match(r'^\s*(appendonly|appendfsync|save)\s', line, re.I)]
        nl = '\r\n' if '\r\n' in body else '\n'
        if lines and not lines[-1].endswith('\n'):
            lines.append(nl)
        for key in ('appendonly', 'appendfsync'):
            lines.append(key + ' ' + values[key] + nl)
        for rule in values['save'].splitlines() or ['""']:
            lines.append('save ' + rule + nl)
        return ''.join(lines)

    @contextmanager
    def _prepare_persistence(self, values):
        # Keep a fresh RDB for the non-AOF start and for rollback.
        with self._redis_connection() as r:
            def info():
                return dict(line.split(b':', 1) for line in r('INFO', 'persistence').splitlines() if b':' in line)

            def wait_for(busy, status):
                for _ in range(120):
                    time.sleep(0.2)
                    state = info()
                    if state.get(busy) == b'0' and state.get(b'aof_rewrite_scheduled', b'0') == b'0':
                        if state.get(status) == b'ok':
                            return
                        break
                raise Problem('持久化任务失败或超时，未重启。请检查运行日志')

            state = info()
            if state.get(b'aof_rewrite_in_progress') != b'0' or state.get(b'rdb_bgsave_in_progress') != b'0':
                raise Problem('已有持久化任务运行，请稍后重试')
            enable = values['appendonly'] == 'yes'
            if enable and state.get(b'aof_enabled') == b'1':
                yield
                return
            r('BGSAVE')
            wait_for(b'rdb_bgsave_in_progress', b'rdb_last_bgsave_status')
            if not enable:
                yield
                return
            # Build the initial AOF while the original dataset is still live.
            r('CONFIG', 'SET', 'appendonly', 'yes')
            try:
                wait_for(b'aof_rewrite_in_progress', b'aof_last_bgrewrite_status')
                yield
            except Exception:
                r('CONFIG', 'SET', 'appendonly', 'no')
                raise

    @endpoint
    def RunRedisPersistAction(self, a):
        if a.get('command') not in ('BGSAVE', 'BGREWRITEAOF'):
            raise Problem('不支持的持久化操作')
        with self._redis_connection() as r:
            r(a['command'])
        return dict(status=True, msg='已提交后台任务')

    @endpoint
    def GetRedisSlowlog(self, a):
        with self._redis_connection() as r:
            current = r('CONFIG', 'GET', 'slowlog-log-slower-than')
            if not current:
                raise Problem('未能读取慢日志阈值')
            threshold = int(current[1])
            rows = []
            for entry in r('SLOWLOG', 'GET', 50):
                argv = [text(x) for x in entry[3]]
                if argv and (argv[0].upper() in ('AUTH', 'HELLO', 'ACL', 'MIGRATE')
                             or [x.upper() for x in argv[:2]] == ['CONFIG', 'SET']):
                    argv = [argv[0], '***']
                rows.append(dict(id=entry[0], time=entry[1], duration=entry[2],
                                 command=' '.join(json.dumps(x, ensure_ascii=False) for x in argv)))
            return dict(threshold=threshold, rows=rows)

    @endpoint
    def ClearRedisSlowlog(self, a):
        with self._redis_connection() as r:
            r('SLOWLOG', 'RESET')
        return dict(status=True, msg='慢日志已清空')

    def _runtime_log(self, clear):
        base = os.path.dirname(self._redis_path)
        directory = os.path.join(base, 'data')
        logfile = os.path.join(directory, 'redis.log')
        for line in self._redis_read(self._redis_path).splitlines():
            pair = line.split(None, 1)
            if len(pair) == 2 and pair[0].lower() in ('logfile', 'dir'):
                value, = shlex.split(pair[1])
                if pair[0].lower() == 'logfile':
                    logfile = value
                else:
                    directory = value
        path = os.path.abspath(os.path.join(base, directory, logfile))
        parent, name = os.path.split(path)
        if (not logfile or not name.endswith('.log') or os.path.realpath(parent) != parent or
                parent not in (base, os.path.join(base, 'data'), os.path.join(base, 'logs'),
                               '/var/log/redis', '/var/log')):
            raise Problem('请配置 Redis 目录或系统日志目录中的 .log 文件')
        if parent == '/var/log' and not re.fullmatch(r'redis[\w.-]*\.log', name):
            raise Problem('仅允许访问 Redis 日志')
        folder = os.open(parent, os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            mode = os.O_WRONLY if clear else os.O_RDONLY
            fd = os.open(name, mode | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
        finally:
            os.close(folder)
        with os.fdopen(fd, 'wb' if clear else 'rb') as f:
            meta = os.fstat(fd)
            if not stat.S_ISREG(meta.st_mode) or meta.st_nlink != 1:
                raise Problem('仅允许操作普通 Redis 日志')
            if clear:
                f.truncate(0)
                return dict(status=True, msg='运行日志已清空')
            start = max(0, meta.st_size - 2097152)
            f.seek(start)
            lines = f.read(2097152).decode('utf-8', 'replace').splitlines()
            return dict(lines=lines[-200:], truncated=bool(start and len(lines) <= 200))

    @endpoint
    def GetRedisLog(self, a):
        return self._runtime_log(False)

    @endpoint
    def ClearRedisLog(self, a):
        return self._runtime_log(True)
