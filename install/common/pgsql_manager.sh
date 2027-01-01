#!/usr/bin/env bash
set -Eeuo pipefail
source "${PANEL_WORK:?}/lib.sh"
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ && ( $2 =~ ^1(\.6)?$ || $1 == uninstall ) ]] || die '仅支持 pgsql_manager 1.6'
umask 022
plugin=$P/plugin/pgsql_manager
meta=$P/plugin/pgsql_manager_dbuser_info.json
init=/etc/init.d/pgsql
mkdir -p "$P/plugin"
for path in "$P/plugin" "$plugin" "$plugin/config.json" "$meta" "$init" "$S/pgsql" "$S/pgsql/data_directory"; do
    [[ ! -L $path ]] || die "拒绝操作软链接 $path"
done
exec 8>"$S/.pgsql-manager.lock"
flock -n 8 || die 'PostgreSQL 正在安装'
if [[ $1 == uninstall ]]; then
    if [[ -f $init ]]; then
        if [[ -d /run/systemd/system ]]; then systemctl disable pgsql.service || echo '请检查 pgsql 自启状态' >&2; fi
        if command -v update-rc.d >/dev/null; then update-rc.d -f pgsql remove
        elif command -v chkconfig >/dev/null; then chkconfig --del pgsql
        fi
    fi
    rm -rf -- "$plugin"
    echo '已卸载管理器，保留 PostgreSQL 服务脚本、数据、备份及用户元数据'
    exit 0
fi

tmp=$(mktemp -d "$P/plugin/.pgsql-install.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
new=$tmp/pgsql_manager
mkdir "$new"
cat > "$new/fetch.inc" <<'FETCH'
fetch_pg() {
    local file=$1 sha=$2 dest=$3 src= base tag=runtimes-2026.12
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        for base in "$PANEL_ASSETS" "$PANEL_ASSETS/$tag" "$PANEL_ASSETS/runtimes"; do
            if [[ -f $base/$file ]]; then src=$base/$file; break; fi
        done
    fi
    if [[ -n $src ]]; then
        cp -- "$src" "$dest"
    else
        curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --connect-timeout 15 --max-time 900 \
            "https://github.com/aoc116/panel/releases/download/$tag/$file" -o "$dest"
    fi
    printf '%s  %s\n' "$sha" "$dest" | sha256sum -c -
}
FETCH
source "$new/fetch.inc"
fetch_pg pgsql_manager-1.6.zip dd5d4d362ecc980c04da9deb03475b75d02ee591138bb0b7442f85affc11dcb1 "$tmp/plugin.zip"
"$PY" - "$tmp/plugin.zip" "$new" <<'PY'
import ast, json, re, stat, sys, zipfile
from pathlib import Path
dest = Path(sys.argv[2])
with zipfile.ZipFile(sys.argv[1]) as z:
    seen = set()
    for m in z.infolist():
        parts = m.orig_filename.split('/')
        if (len(parts) != 2 or parts[0] != 'pgsql_manager'
                or not re.fullmatch(r'[\w-]+\.[a-z]+', parts[1])
                or parts[1] in seen or m.file_size > 2**20
                or stat.S_IFMT(m.external_attr >> 16) not in (0, stat.S_IFREG)):
            raise ValueError(m.orig_filename)
        seen.add(parts[1])
        if parts[1] in ('info.json', 'index.html', 'icon.png', 'pgsql_manager_main.py'):
            (dest / parts[1]).write_bytes(z.read(m))
info = dest / 'info.json'
obj = json.loads(info.read_bytes())
obj.update(home='', versions='1.6', type='免费插件')
info.write_text(json.dumps(obj, ensure_ascii=False, indent=2), encoding='utf8')
main = dest / 'pgsql_manager_main.py'
s = main.read_text(encoding='utf8')
def replace(start, end, text):
    global s
    i = s.index(start)
    s = s[:i] + text + s[s.index(end, i):]

replace('        u_bashrc =', '    def get_data(', r'''
    def _write_users(self, path, text, mode):
        flags = os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW
        fd = os.open(path, flags | (os.O_APPEND if mode == 'a' else os.O_TRUNC), 0o600)
        with os.fdopen(fd, mode, encoding='utf8') as f:
            os.fchmod(fd, 0o600)
            f.write(text)

    def _ports(self, only_pg=True):
        import subprocess
        for cmd in (['netstat', '-tlnp'], ['ss', '-tlnp']):
            try:
                out = subprocess.check_output(cmd, timeout=5, stderr=subprocess.DEVNULL)
            except (OSError, subprocess.SubprocessError):
                continue
            for line in out.decode(errors='replace').splitlines():
                fields = line.split()
                if len(fields) < 5 or (only_pg and not re.search(r'\b(?:postgres|postmaster)\b', line)):
                    continue
                port = fields[3].rsplit(':', 1)[-1]
                if port.isdigit():
                    yield port
            return

''')
s = s.replace('public.WriteFile(dbuser_info_path,', 'self._write_users(dbuser_info_path,')
replace('        shell_str = ', '        if result:', '        result = next(self._ports(), None)\n')
replace('        str_shell = ', '    def save_port(', r'''        port = next(self._ports(), None)
        if port:
            return {'data': port, 'status': True}
        conf = public.ReadFile(self.get_data_directory(args)['data'] + '/postgresql.conf') or ''
        m = re.search(r'(?m)^[ \t]*port[ \t]*=[ \t]*(\d+)', conf)
        return {'data': m.group(1) if m else '5432', 'status': False}

''')
replace("        if public.ExecShell('''netstat", ' or int(port) >', '        if str(port) in self._ports(False)')
s = s.replace('/tmp/pgsql_install.log', '/www/server/panel/plugin/pgsql_manager/pgsql_install.log')
replace('            bt_down_url =', '            pgsql_version = public.', '''            pgsql_install_info = [
                {'pgsql_version': 'postgresql ' + v, 'down_url': url}
                for url, v in PG_SOURCES.items()]
''')
replace('        if int(args.pgsql_unInstall)', '    def processing_parameter(', '''        if int(args.pgsql_unInstall):
            return {'status': False, 'data': '请在软件商店卸载管理器，数据库和备份将保留'}
        import subprocess
        v = PG_SOURCES.get(args.pgsql_version)
        if not v:
            return {'status': False, 'data': '不支持的 PostgreSQL 版本'}
        base = self.__plugin_path
        with open(base + 'pgsql_install.log', 'wb') as log:
            subprocess.Popen(['/bin/bash', base + 'pgsql_install.sh', v],
                             stdin=subprocess.DEVNULL, stdout=log,
                             stderr=subprocess.STDOUT, start_new_session=True)
        return {'status': True, 'data': '正在安装 PostgreSQL ' + v}

''')
s = s.replace('class pgsql_manager_main:', '''PG_SOURCES = {
    'https://github.com/aoc116/panel/releases/download/runtimes-2026.12/postgresql-' + v + '.tar.gz': v
    for v in ('15.20', '16.16', '17.12', '18.7', '19.0')
}

class pgsql_manager_main:''')
s = s.replace('(http://bt' + '.cn)', '').replace(' <wzj@bt' + '.cn>', '')
s = s.replace('chmod 777 /www/server/pgsql/logs/pgsql.log', 'chmod 640 /www/server/pgsql/logs/pgsql.log')
ast.parse(s)
main.write_text(s, encoding='utf8')
html = dest / 'index.html'
s = html.read_text(encoding='utf8')
replace('                        _this.send({\n                            url: \'/firewall?action=AddAcceptPort', '                                _this.create_version_view', '')
replace('                            }\n                        });\n                    }\n                });\n            }, 2000);', '                    }\n                });\n            }, 2000);', '')
s = s.replace('if (res.data.indexOf("SUCCESS")', '''if (res.data.indexOf("PG_INSTALL_FAILED") !== -1) {
                        clearInterval(timeout);
                        $('.install_pgsql').text('安装版本').removeAttr('disabled');
                        layer.msg('安装失败，请查看安装日志', {icon: 2});
                        return;
                    }
                    if (res.data.indexOf("SUCCESS INSTALLATION OF POSTGRESQL")''')
replace('            // 卸载版本', '            // 保存PgSQL性能配置', '''            $('.uninstall_pgsql').click(function () {
                layer.msg('请在软件商店卸载管理器。数据库和备份将保留。');
            });

''')
s = s.replace('切换版本，请先卸载当前版本，同时手动备份当前数据库文件。', '切换主版本前请备份并迁移数据库。卸载管理器不会删除数据库。')
s = s.replace('卸载版本</button>', '卸载说明</button>')
s = s.replace('if (res.status) $(\'.install_version_box .install_log\').val($(\'.install_version_box .install_log\').val() + res.data);',
              "if (res.status) $('.install_version_box .install_log').val(res.data);")
html.write_text(s, encoding='utf8')
PY

cat > "$new/install.sh" <<'SH'
#!/bin/bash
set -eu
case ${1:-} in install|update|uninstall) ;; *) exit 2 ;; esac
exec /bin/bash /www/server/panel/install/install_soft.sh 0 "$1" pgsql_manager 1.6
SH

cat > "$new/pgsql.sh" <<'INIT'
#!/bin/bash
# chkconfig: 2345 55 25
# description: PostgreSQL database server
### BEGIN INIT INFO
# Provides:          pgsql
# Required-Start:    $local_fs $network
# Required-Stop:     $local_fs $network
# Default-Start:     2 3 4 5
# Default-Stop:      0 1 6
# Short-Description: PostgreSQL database server
### END INIT INFO
set -eu
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
cd /www/server/pgsql
data=$(cat data_directory)
[[ $data == /* && -f $data/PG_VERSION && -x bin/pg_ctl ]] || exit 3
ctl() { runuser -u postgres -- "$PWD/bin/pg_ctl" -D "$data" "$@"; }
case ${1:-} in
    start) ctl status >/dev/null || ctl -w -l "$PWD/logs/pgsql.log" start ;;
    stop) if ctl status >/dev/null; then ctl -w -m fast stop; fi ;;
    restart) "$0" stop && "$0" start ;;
    reload|status) ctl "$1" ;;
    *) exit 2 ;;
esac
INIT

cat > "$new/pgsql_install.sh" <<'BUILD'
#!/bin/bash
set -Eeuo pipefail
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
umask 022
work=
finish() {
    local rc=$?
    if [[ -n $work ]]; then rm -rf -- "$work" || :; fi
    if (( rc )); then echo PG_INSTALL_FAILED; fi
    exit "$rc"
}
trap finish EXIT
fail() { echo "$*" >&2; exit 1; }
v=${1:-}
case $v in
    15.20) sha=9f47c08bb886abf66cdaf3ec871252793cf35083a6b0150e63776c5eb0ca005a ;;
    16.16) sha=3e930f3366f675ab26e873d16201201f8e9b6d9bc13686e4465380271145ea2d ;;
    17.12) sha=b46f61048797e9cf1728dd4ac459831f5126c4745581f729500541c86e59a8ac ;;
    18.7) sha=19c2dc7d8520e10532d082b43c36c4d2dcc6cd9e40506c6f598e7338f84bbde7 ;;
    19.0) sha=763a0da85d78278db309b7fdc63dc7f980b256507a97384f074a6c78dd6d926a ;;
    *) fail '不支持的 PostgreSQL 版本' ;;
esac
exec 8>/www/server/.pgsql-manager.lock
flock -n 8 || fail '已有 PostgreSQL 安装任务'
plugin=/www/server/panel/plugin/pgsql_manager
source "$plugin/fetch.inc"
base=/www/server/pgsql
[[ ! -L $base && ! -L $base/data_directory ]] || fail '请检查 PostgreSQL 路径'
mkdir -p "$base"
data=$(cat "$base/data_directory")
[[ $data == /* && $data != / && $data != "$base" && ! -L $data && $(realpath -m -- "$data") == "$data" ]] || fail '数据目录无效'
if [[ -f $data/PG_VERSION ]]; then
    [[ $(cat "$data/PG_VERSION") == "${v%%.*}" ]] || fail '已有不同主版本的数据，请先迁移'
    [[ ! -e $data/postmaster.pid ]] || fail '数据库可能正在运行，请先核实状态'
elif [[ -d $data ]]; then
    first=$(find "$data" -mindepth 1 -maxdepth 1 -print -quit)
    [[ -z $first ]] || fail '数据目录非空，拒绝初始化'
elif [[ $data != "$base/data" ]]; then
    fail '自定义数据目录不存在，请核对挂载状态'
fi
if [[ -x $base/bin/postgres ]]; then
    [[ $("$base/bin/postgres" --version) == *" $v" ]] || fail '已安装其他版本，请手工升级'
else
    [[ ! -e $base/bin && ! -L $base/bin ]] || fail '已有程序目录，请检查后重试'
    work=$(mktemp -d /var/tmp/pgsql-build.XXXXXXXX)
    if command -v apt-get >/dev/null; then
        export DEBIAN_FRONTEND=noninteractive
        apt-get -o DPkg::Lock::Timeout=180 update
        apt-get -o DPkg::Lock::Timeout=180 install -y build-essential bison flex zlib1g-dev libssl-dev pkg-config perl curl iproute2
    else
        pm=$(command -v dnf || command -v yum)
        "$pm" install -y gcc make bison flex zlib-devel openssl-devel pkgconfig perl-core curl iproute
    fi
    fetch_pg "postgresql-$v.tar.gz" "$sha" "$work/src.tar.gz"
    cd "$work"
    tar --no-same-owner -xzf src.tar.gz
    cd "postgresql-$v"
    ./configure --prefix="$base" --without-icu --without-readline --with-openssl
    make -j2
    make DESTDIR="$work/image" install
    "$work/image$base/bin/postgres" --version
    for dir in "$work/image$base"/*; do
        case ${dir##*/} in bin|lib|share|include) ;; *) fail "异常安装目录 $dir" ;; esac
        [[ ! -e $base/${dir##*/} && ! -L $base/${dir##*/} ]] || fail "已有目录 ${dir##*/}"
    done
    mv "$work/image$base"/* "$base/"
fi
cd "$base"
if ! id postgres >/dev/null 2>&1; then useradd -m -U -s /bin/bash postgres; fi
[[ ! -L logs ]] || fail '日志目录不能是软链接'
install -d -o postgres -g "$(id -gn postgres)" -m 0750 logs
if [[ ! -f $data/PG_VERSION ]]; then
    mkdir -p -- "$data"
    first=$(find "$data" -mindepth 1 -maxdepth 1 -print -quit)
    [[ -z $first ]] || fail '数据目录非空，拒绝初始化'
    [[ $data == "$base/data" || $(stat -c %U "$data") == postgres ]] || fail '自定义空目录需预先归 postgres 所有'
    chown postgres: "$data"
    chmod 0700 "$data"
    runuser -u postgres -- "$base/bin/initdb" -D "$data" -E UTF8 --locale=C --auth-local=peer --auth-host=scram-sha-256
    cat >> "$data/postgresql.conf" <<'CONF'
logging_collector = on
log_directory = '/www/server/pgsql/logs'
log_filename = 'postgresql-%Y-%m-%d.log'
log_min_duration_statement = 5000
CONF
fi
if [[ -d /run/systemd/system ]]; then
    systemctl start pgsql.service 8>&-
fi
/etc/init.d/pgsql start 8>&-
/etc/init.d/pgsql status 8>&-
echo 'SUCCESS INSTALLATION OF POSTGRESQL'
BUILD

chmod 0644 "$new"/*
chmod 0755 "$new"/*.sh "$new/pgsql_manager_main.py" "$new"
for file in "$new"/*.sh; do bash -n "$file"; done
if [[ -f $plugin/config.json ]]; then cp -p -- "$plugin/config.json" "$new/"; fi
if [[ -f $meta ]]; then chmod 0600 "$meta"; fi
mkdir -p "$S/pgsql"
if [[ ! -e $S/pgsql/data_directory ]]; then printf '%s\n' "$S/pgsql/data" > "$S/pgsql/data_directory"; fi
install -m 0755 "$new/pgsql.sh" "$init"
if command -v update-rc.d >/dev/null; then
    update-rc.d pgsql defaults
    update-rc.d pgsql enable
elif command -v chkconfig >/dev/null; then
    chkconfig --add pgsql
    chkconfig pgsql on
fi
if [[ -d /run/systemd/system ]]; then
    if [[ ! -e /etc/systemd/system/pgsql.service && ! -L /etc/systemd/system/pgsql.service &&
          ! -e /usr/lib/systemd/system/pgsql.service && ! -e /lib/systemd/system/pgsql.service ]]; then
        cat > /etc/systemd/system/pgsql.service <<'UNIT'
[Unit]
Description=Panel PostgreSQL
After=network.target local-fs.target
ConditionPathExists=/www/server/pgsql/bin/pg_ctl
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/etc/init.d/pgsql start
ExecStop=/etc/init.d/pgsql stop
ExecReload=/etc/init.d/pgsql reload
[Install]
WantedBy=multi-user.target
UNIT
    fi
    systemctl daemon-reload
    systemctl enable pgsql.service || echo '请检查 pgsql 自启状态' >&2
fi
if [[ -d $plugin ]]; then mv -T "$plugin" "$tmp/previous"; fi
if ! mv -T "$new" "$plugin"; then
    if [[ -d $tmp/previous ]]; then mv -T "$tmp/previous" "$plugin" || { trap - EXIT; die "备份保留在 $tmp"; }; fi
    die '部署管理器失败'
fi
echo 'PostgreSQL 管理器 1.6 安装完成'
