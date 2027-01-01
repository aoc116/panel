#!/bin/bash
# Run with bash. A local install/ tree takes precedence over the mirror.
if [ -z "${BASH_VERSION:-}" ]; then exec /bin/bash "$0" "$@"; fi
entry=${BASH_SOURCE[0]:-}
base=
if [[ -n $entry && ${PANEL_REMOTE_ONLY:-0} != 1 ]]; then
    base=$(cd "$(dirname "$entry")" && pwd -P)
fi
# Never trust the caller's current directory as an implicit overlay in pipe mode.
assets=${PANEL_ASSETS:-$base}
mirror=${PANEL_MIRROR:-https://raw.githubusercontent.com/aoc116/panel/main}
root=/www/server/panel
python_bin=$root/pyenv/bin/python
offline=${PANEL_OFFLINE:-0}
die() { echo "安装中止：$*" >&2; exit 1; }

panel_ipv4() {
    local octet='(0|[1-9][0-9]?|1[0-9]{2}|2[0-4][0-9]|25[0-5])'
    [[ $1 =~ ^$octet\.$octet\.$octet\.$octet$ ]] || return 1
    [[ ${1%%.*} -gt 0 && ${1%%.*} -ne 127 && ${1%%.*} -lt 224 ]]
}

panel_public_ip() {
    local url addr
    for url in https://api.ipify.org https://ifconfig.me/ip https://icanhazip.com https://ip.sb; do
        addr=$(curl -4 -fsS --connect-timeout 3 --max-time 5 "$url" 2>/dev/null) || continue
        addr=${addr%$'\r'}
        if panel_ipv4 "$addr"; then printf '%s\n' "$addr"; return 0; fi
    done
    return 1
}

panel_local_ip() {
    local addr
    addr=$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for(i=1;i<NF;i++) if($i=="src"){print $(i+1); exit}}') || addr=
    if panel_ipv4 "$addr"; then printf '%s\n' "$addr"; return 0; fi
    for addr in $(hostname -I 2>/dev/null); do
        if panel_ipv4 "$addr"; then printf '%s\n' "$addr"; return 0; fi
    done
    return 1
}

detect_os() {
    local ID= VERSION_ID= NAME= PRETTY_NAME=
    . "$1"
    distro=${ID,,}
    major=${VERSION_ID%%.*}
    stream=0
    if [[ $distro == centos && "$NAME $PRETTY_NAME" == *Stream* ]]; then stream=1; fi
    case "$distro:$major" in
        ubuntu:20|ubuntu:22|ubuntu:24|debian:11|debian:12|debian:13)
            manager=apt-get
            preferred=python3
            if [[ $distro:$major == debian:13 ]]; then preferred=python3.12; fi
            case "$distro:$major" in
                ubuntu:20|debian:11) modern=0 ;;
                *) modern=1 ;;
            esac ;;
        centos:7) manager=yum; preferred=python3.7; modern=0 ;;
        rhel:8|centos:8|rocky:8|almalinux:8) manager=dnf; preferred=python3.9; modern=0 ;;
        rhel:9|centos:9|rocky:9|almalinux:9) manager=dnf; preferred=python3.11; modern=1 ;;
        *) die "未知系统 $ID $VERSION_ID" ;;
    esac
}

fetch() {
    local rel=$1 out=$2 status
    if [[ -n $assets && -s "$assets/$rel" ]]; then
        cp -- "$assets/$rel" "$out"
    else
        [[ $offline != 1 ]] || die "离线包缺少 $rel"
        status=$(curl --proto '=https' -fsS --retry 2 --connect-timeout 12 --max-time 360 \
            -w '%{http_code}' -o "$out" "${mirror%/}/$rel")
        [[ $status == 200 ]] || die "HTTP $status $rel"
    fi
    [[ -s "$out" ]] || die "空文件 $rel"
}

# Keep system .repo files intact. Only use the archive if CentOS metadata is unavailable.
centos_archive() {
    local version key section path
    local sections=()
    if [[ $major == 7 ]]; then
        version=7.9.2009
        key=/etc/pki/rpm-gpg/RPM-GPG-KEY-CentOS-7
        sections=(os updates extras)
    else
        version=8.5.2111
        if [[ $stream == 1 ]]; then version=8-stream; fi
        key=/etc/pki/rpm-gpg/RPM-GPG-KEY-centosofficial
        sections=(BaseOS AppStream extras)
    fi
    [[ -r $key ]] || die "缺少发行版签名密钥 $key，请配置 PANEL_REPOSDIR"
    mkdir -p "$stage/repos"
    for section in "${sections[@]}"; do
        path="$section/\$basearch"
        if [[ $major == 8 ]]; then path="$path/os"; fi
        cat >> "$stage/repos/panel.repo" <<REPO
[panel-$section]
name=CentOS $version $section
baseurl=https://vault.centos.org/$version/$path/
enabled=1
sslverify=1
gpgcheck=1
gpgkey=file://$key
REPO
    done
}

rpm_install() {
    local packages=(ca-certificates gzip gcc gcc-c++ make wget tar unzip zip openssl openssl-devel
        libcurl-devel libffi-devel libjpeg-devel zlib-devel bzip2-devel sqlite-devel
        xz xz-devel readline-devel libattr-devel lsof iproute net-tools chrony cronie crontabs)
    case $major in
        7) packages+=(curl) ;;
        8) packages+=(python39 python39-devel python39-pip) ;;
        9) packages+=(python3.11 python3.11-devel python3.11-pip) ;;
    esac
    # Optional private repository directory for EOL CentOS / air-gapped hosts.
    local opts=()
    if [[ -n ${PANEL_REPOSDIR:-} ]]; then
        opts+=("--setopt=reposdir=$PANEL_REPOSDIR")
    elif [[ $distro == centos && $major != 9 ]] && ! "$manager" -q makecache; then
        centos_archive
        opts+=("--setopt=reposdir=$stage/repos")
    fi
    "$manager" "${opts[@]}" -y install "${packages[@]}"
    if ! command -v curl >/dev/null; then "$manager" "${opts[@]}" -y install curl; fi
    "$manager" "${opts[@]}" -y install libdb-devel || echo "libdb-devel 不在当前仓库，跳过可选 Berkeley DB 开发包" >&2
}

wait_for_apt_locks() {
    local timeout=$1 start=$SECONDS remaining lock busy
    local locks=(/var/lib/apt/lists/lock /var/lib/dpkg/lock
                 /var/lib/dpkg/lock-frontend /var/cache/apt/archives/lock)
    while :; do
        busy=
        for lock in "${locks[@]}"; do
            if command -v fuser >/dev/null; then
                fuser "$lock" >/dev/null 2>&1 || continue
            elif command -v lsof >/dev/null; then
                lsof -t -- "$lock" >/dev/null 2>&1 || continue
            elif command -v lslocks >/dev/null; then
                lslocks -rn -o PATH 2>/dev/null | grep -Fx "$lock" >/dev/null || continue
            else
                # Minimal images: apt_with_lock retries lock errors directly.
                return 0
            fi
            busy=$lock
            break
        done
        [[ -n $busy ]] || return 0
        remaining=$((timeout - (SECONDS - start)))
        (( remaining > 0 )) || die "等待 APT 锁超时：$busy"
        echo "等待 APT 锁释放：$busy（剩余 ${remaining}s）" >&2
        sleep "$((remaining < 5 ? remaining : 5))"
    done
}

apt_with_lock() {
    local timeout=${PANEL_APT_LOCK_TIMEOUT:-180} start=$SECONDS remaining rc
    local log="$stage/apt-lock.log"
    [[ $timeout =~ ^(0|[1-9][0-9]{0,8})$ ]] || die 'PANEL_APT_LOCK_TIMEOUT 必须是非负整数秒（最多 9 位）'
    while :; do
        remaining=$((timeout - (SECONDS - start)))
        wait_for_apt_locks "$((remaining > 0 ? remaining : 0))"
        remaining=$((timeout - (SECONDS - start)))
        # The lists lock can be taken after the pre-check. Only retry lock failures.
        if LC_ALL=C apt-get -o "DPkg::Lock::Timeout=$((remaining > 0 ? remaining : 0))" "$@" 2>"$log"; then
            cat "$log" >&2
            return 0
        else
            rc=$?
        fi
        cat "$log" >&2
        remaining=$((timeout - (SECONDS - start)))
        if (( remaining <= 0 )) || ! grep -Eq '^E: (Could not get lock |Unable to acquire the dpkg frontend lock)' "$log"; then
            return "$rc"
        fi
        echo "APT 锁被占用，等待重试（剩余 ${remaining}s）" >&2
        sleep "$((remaining < 5 ? remaining : 5))"
    done
}

install_deps() {
    if [[ $offline == 1 || ${PANEL_SKIP_PACKAGES:-0} == 1 ]]; then return; fi
    if [[ $manager == apt-get ]]; then
        export DEBIAN_FRONTEND=noninteractive
        apt_with_lock update
        apt_with_lock install -y --no-install-recommends ca-certificates curl wget tar gzip zip unzip \
            python3 python3-venv python3-dev build-essential openssl libssl-dev libffi-dev \
            libcurl4-openssl-dev zlib1g-dev libjpeg-dev libattr1-dev libsqlite3-dev \
            libbz2-dev liblzma-dev libreadline-dev libdb-dev lsof cron iproute2 net-tools
    else
        rpm_install
    fi
}

build_el7_python() {
    local prefix=/opt/open-panel/python-3.7.17
    if [[ ! -x $prefix/bin/python3.7 ]]; then
        if [[ -n $assets && -s $assets/src/Python-3.7.17.tar.xz ]]; then
            cp "$assets/src/Python-3.7.17.tar.xz" "$stage/python.tar.xz"
        else
            [[ $offline != 1 ]] || die "缺少 src/Python-3.7.17.tar.xz"
            curl -fsS --proto '=https' --max-time 360 -o "$stage/python.tar.xz" \
                https://www.python.org/ftp/python/3.7.17/Python-3.7.17.tar.xz
        fi
        (cd "$stage"
         echo '7911051ed0422fd54b8f59ffc030f7cf2ae30e0f61bda191800bb040dce4f9d2  python.tar.xz' | sha256sum -c -
         tar xf python.tar.xz
         cd Python-3.7.17
         ./configure --prefix="$prefix" --with-ensurepip=install
         make -j"${PANEL_JOBS:-2}"
         make altinstall)
    fi
    candidate=$prefix/bin/python3.7
}

python_probe() {
    "$1" -I - "$modern" "$2" <<'PY'
import ctypes, ensurepip, sqlite3, ssl, sys, venv
v = sys.version_info[:2]
if not (3, 7) <= v <= (3, 12):
    sys.exit('Only Python 3.7-3.12 are supported')
if sys.argv[2] == '1' and v != (3, 12):
    sys.exit('Python 3.12 required')
if sys.argv[1] == '1' and (v < (3, 10) or ssl.OPENSSL_VERSION_INFO < (3, 0)):
    sys.exit('This system requires Python 3.10+ and OpenSSL 3+')
print('modern' if v >= (3, 10) else 'py37')
PY
}

install_python312() {
    local arch digest filename prefix archive url
    arch=$(uname -m)
    case $arch in
        x86_64) digest=cd332a11067f6b347839bc5f88a350b0bc00437a1e1db7629d66e03a7d4fba56 ;;
        aarch64) digest=f6ef16a71467610f47734e0621aaf4e7d3ea14e8000ca62999e43a02e25065a0 ;;
        *) die "架构 $arch 请通过 PANEL_PYTHON 指定 Python 3.12" ;;
    esac
    filename="cpython-3.12.16+20261211-$arch-unknown-linux-gnu-install_only_stripped.tar.gz"
    prefix="${PANEL_RUNTIME_DIR:-/opt/open-panel}/cpython-3.12.16-20261211-$arch"
    [[ $prefix == /* ]] || die 'PANEL_RUNTIME_DIR 必须是绝对路径'
    candidate=$prefix/bin/python3.12
    if [[ -x $candidate ]]; then
        python_probe "$candidate" 1 >/dev/null || die "已有独立 Python 环境无效：$prefix"
        return
    fi
    [[ ! -e $prefix && ! -L $prefix ]] || die "独立 Python 路径已存在但不完整：$prefix"
    archive=$stage/python312.tar.gz
    if [[ -n $assets && -s $assets/install/pyenv/$filename ]]; then
        cp "$assets/install/pyenv/$filename" "$archive"
    else
        [[ $offline != 1 ]] || die "离线包缺少 install/pyenv/$filename"
        url="https://releases.astral.sh/github/python-build-standalone/releases/download/20261211/${filename/+/%2B}"
        curl -fsSL --proto '=https' --proto-redir '=https' --retry 2 \
            --connect-timeout 15 --max-time 480 -o "$archive" "$url"
    fi
    echo "$digest  $archive" | sha256sum -c - || die '独立 Python SHA256 不匹配'
    mkdir -p "$(dirname "$prefix")"
    (
        set -e
        tmp=$(mktemp -d "$prefix.tmp.XXXXXXXX")
        trap 'rm -rf -- "$tmp"' EXIT
        tar -xzf "$archive" --no-same-owner -C "$tmp"
        python_probe "$tmp/python/bin/python3.12" 1 >/dev/null
        mv -T "$tmp/python" "$prefix"
    )
    rm -f "$archive"
    python_probe "$candidate" 1 >/dev/null
}

choose_python() {
    local name only312=0
    candidate=
    if [[ $distro:$major == debian:13 ]]; then only312=1; fi
    if [[ -n ${PANEL_PYTHON:-} ]]; then
        candidate=$(command -v "$PANEL_PYTHON") || die "找不到 $PANEL_PYTHON"
        stack=$(python_probe "$candidate" "$only312") || die 'PANEL_PYTHON 不兼容'
    else
        for name in "/usr/bin/$preferred" "$preferred" python3.12 python3.11 python3.10 python3.9 python3.8 python3.7 python3; do
            if command -v "$name" >/dev/null && stack=$(python_probe "$name" "$only312" 2>/dev/null); then
                candidate=$(command -v "$name")
                break
            fi
        done
        if [[ -z $candidate ]]; then
            if [[ $distro:$major == centos:7 ]] && ! command -v python3 >/dev/null; then
                build_el7_python
            elif [[ $distro:$major == centos:7 ]] && python3 -c 'import sys; sys.exit(sys.version_info[:2] >= (3,13))'; then
                build_el7_python
            else
                install_python312
            fi
            stack=$(python_probe "$candidate" "$only312") || die '独立 Python 不可用'
        fi
    fi
    echo "面板 Python $candidate ($stack)"
}

prepare_env() {
    local wheels=${PANEL_WHEELHOUSE:-${assets:+$assets/wheelhouse}} req=pip-$stack.txt
    # Standalone Linux Python can be built with clang. System packages supply gcc.
    export CC=${CC:-gcc} CXX=${CXX:-g++}
    local opts=(--disable-pip-version-check --no-input)
    fetch install/pyenv/pip-common.txt "$stage/pip-common.txt"
    fetch "install/pyenv/$req" "$stage/$req"
    if [[ -d $wheels ]]; then opts+=(--find-links "$wheels"); fi
    if [[ $offline == 1 ]]; then
        [[ -d $wheels ]] || die '离线安装需要目标系统的 wheelhouse'
        opts+=(--no-index --only-binary=:all:)
    fi
    # Create at the permanent location, never relocate venv entry points.
    runtime=$(mktemp -d /www/server/.panel-venv.XXXXXXXX)
    "$candidate" -m venv --copies "$runtime"
    local py=$runtime/bin/python
    if [[ $stack == py37 ]]; then
        "$py" -m pip install "${opts[@]}" -U 'pip<24.1' 'setuptools<69' 'wheel<0.43'
    else
        "$py" -m pip install "${opts[@]}" -U pip 'setuptools<81' wheel
    fi
    "$py" -m pip install "${opts[@]}" -r "$stage/$req"
    if [[ ${PANEL_CLOUD_SDKS:-0} == 1 ]]; then
        fetch install/pyenv/pip-cloud.txt "$stage/pip-cloud.txt"
        "$py" -m pip install "${opts[@]}" -r "$stage/$req" -r "$stage/pip-cloud.txt"
    fi
    "$py" -m pip check
    "$py" - <<'PY'
import pkg_resources
pkg_resources.require('gevent')
from gevent import monkey
monkey.patch_all()
PY
    "$py" - <<'PY'
import ssl, sqlite3, ctypes, certifi, requests, pycurl, OpenSSL, cryptography
import pkg_resources, gevent.events
import gevent, geventwebsocket, flask, flask_session, flask_compress, cachelib
import flask_sqlalchemy, sqlalchemy, jinja2, werkzeug, psutil, pyinotify, pyotp
print(ssl.OPENSSL_VERSION, pycurl.version)
PY
    cp "$stage/$req" "$stage/pip-common.txt" "$runtime/"
}

prepare_panel() {
    fetch install/src/panel6.zip "$stage/panel.zip"
    fetch install/src/bt7.init "$stage/bt"
    fetch install/public.sh "$stage/public.sh"
    if [[ -n $assets && -s $assets/install/conf/softList.conf ]]; then
        cp "$assets/install/conf/softList.conf" "$stage/softList.conf"
    elif [[ $offline != 1 ]]; then
        if ! (set -e; fetch install/conf/softList.conf "$stage/softList.conf"); then
            rm -f "$stage/softList.conf"
            echo '未提供可选 softList.conf，使用包内列表或空列表' >&2
        fi
    fi
    bash -n "$stage/bt"
    bash -n "$stage/public.sh"
    if [[ -n ${PANEL_SHA256:-} ]]; then
        [[ $PANEL_SHA256 =~ ^[a-fA-F0-9]{64}$ ]] || die '错误的摘要'
        echo "$PANEL_SHA256  $stage/panel.zip" | sha256sum -c -
    fi
    "$candidate" - "$stage" <<'PY'
from pathlib import Path
import stat, sys, zipfile
base = Path(sys.argv[1])
with zipfile.ZipFile(str(base / 'panel.zip')) as archive:
    members = archive.infolist()
    wrapped = any(m.orig_filename == 'panel/class/common.py' for m in members)
    if not wrapped and not any(m.orig_filename == 'class/common.py' for m in members):
        sys.exit('Missing class/common.py in panel archive')
    seen = set()
    selected = []
    for member in members:
        path = member.orig_filename
        directory = path.endswith('/')
        name = path[:-1] if directory else path
        if (path.startswith('panel/') != wrapped or '\\' in path or '\x00' in path or ':' in path
                or any(bit in ('', '.', '..') for bit in name.split('/')) or name in seen
                or stat.S_IFMT(member.external_attr >> 16) not in (0, stat.S_IFDIR if directory else stat.S_IFREG)):
            sys.exit('Invalid archive entry: ' + repr(path))
        seen.add(name)
        rel = name[6:] if wrapped else name
        if rel in ('data/default.db', 'data/system.db', 'pyenv') or rel.startswith(
                ('data/default.db-', 'data/system.db-', 'pyenv/')):
            continue
        selected.append(member)
    dest = base if wrapped else base / 'panel'
    if not wrapped:
        dest.mkdir()
    for member in selected:
        archive.extract(member, str(dest))
PY
    local dest=$stage/panel f overlay=${PANEL_OVERLAY:-}
    if [[ -z $overlay && -n $base && ${base##*/} == outer ]]; then overlay=$base/../panel; fi
    # Copy only audited paths. Never overlay a database, config or plugin.json.
    for f in BTPanel/__init__.py class/{ajax,btkill,config,files,firewalls,firewalld,jobs,panelPing,panelPlugin,panelPort,panelSafe,public,system,tools,panel_source,panel_upgrade}.py \
             class/runtime_seed.json plugin/webssh/install.sh script/{ftp,install}.sh data/{default,system}.sql update.sh; do
        if [[ -n $overlay && -f $overlay/$f ]]; then
            mkdir -p "$(dirname "$dest/$f")"
            cp -f "$overlay/$f" "$dest/$f"
        fi
    done
    for f in tools.py BT-Panel class/common.py class/panel_source.py class/panel_upgrade.py class/runtime_seed.json BTPanel/__init__.py; do
        [[ -s $dest/$f ]] || die "安装包缺失 $f，请先完成补丁叠加"
    done
    grep -q 'def _checked_catalog' "$dest/class/panelPlugin.py" || die 'panel6.zip 未应用第二轮补丁'
    # Check missing templates before an existing panel is stopped.
    for f in default system; do
        if [[ ! -e $root/data/$f.db && ! -s $dest/data/$f.sql && ! -s $root/data/$f.sql ]]; then
            die "安装包缺少 panel/data/$f.sql"
        fi
    done
    mkdir -p "$dest"/{install,logs,ssl,data,vhost/apache,vhost/nginx,vhost/rewrite}
    install -m 755 "$stage/bt" "$dest/init.sh"
    install -m 644 "$stage/public.sh" "$dest/install/public.sh"
    if [[ -s $stage/softList.conf ]]; then
        install -m 600 "$stage/softList.conf" "$dest/data/softList.conf"
    elif [[ ! -s $dest/data/softList.conf ]]; then
        echo '[]' > "$dest/data/softList.conf"
    fi
    find "$dest" -type f -name '*.pyc' -delete
    "$candidate" -m compileall -q "$dest/class" "$dest/BTPanel"
    "$candidate" -m py_compile "$dest/tools.py" "$dest/BT-Panel"
    chmod 700 "$dest/BT-Panel"
    if [[ -f $dest/BT-Task ]]; then chmod 700 "$dest/BT-Task"; fi
    find "$dest" -type f -name '*.sh' -exec chmod 700 {} +
}

service_add() {
    if [[ -d /run/systemd/system ]]; then
        cat > /etc/systemd/system/btpanel.service <<'UNIT'
[Unit]
Description=Open Panel
After=network.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/etc/init.d/bt start
ExecStop=/etc/init.d/bt stop
ExecReload=/etc/init.d/bt reload
[Install]
WantedBy=multi-user.target
UNIT
        chmod 644 /etc/systemd/system/btpanel.service
        systemctl daemon-reload
        systemctl enable btpanel.service
    elif [[ $manager == apt-get ]]; then
        update-rc.d bt defaults
    else
        chkconfig --add bt
        chkconfig bt on
    fi
}

init_panel_databases() {
    "$python_bin" -I - "$root/data" <<'PY'
import os
import sqlite3
import sys
import tempfile
from contextlib import closing
from pathlib import Path

data = Path(sys.argv[1])
if data.is_symlink() or not data.is_dir():
    sys.exit('数据库目录不存在或为软链接')
required = {'default': {'users', 'config', 'tasks', 'sites', 'firewall'},
            'system': {'network', 'cpuio', 'diskio'}}
pending = []
with tempfile.TemporaryDirectory(prefix='.init-', dir=str(data)) as tmp:
    for name, tables in required.items():
        dest = data / (name + '.db')
        if os.path.lexists(str(dest)):
            if dest.is_symlink() or not dest.is_file() or dest.stat().st_size == 0:
                sys.exit('保留异常数据库，请人工检查 ' + str(dest))
            print('保留', dest)
            continue
        if any(os.path.lexists(str(dest) + suffix) for suffix in ('-wal', '-shm', '-journal')):
            sys.exit('发现遗留数据库日志，请先恢复 ' + str(dest))
        template = data / (name + '.sql')
        if template.is_symlink() or not template.is_file():
            sys.exit('缺少可信 SQL 模板 ' + str(template))
        sql = template.read_text(encoding='utf-8-sig')
        temp = Path(tmp) / dest.name
        with closing(sqlite3.connect(str(temp))) as db:
            db.executescript(sql)
            actual = {r[0] for r in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            if not tables <= actual:
                sys.exit('SQL 模板缺表 ' + str(sorted(tables - actual)))
            if name == 'default':
                for table in ('users', 'config'):
                    if db.execute('SELECT 1 FROM ' + table + ' WHERE id=1').fetchone() is None:
                        sys.exit('缺少初始记录 ' + table)
                # Disable the sample credential until tools.py sets a fresh password.
                db.execute("UPDATE users SET password='!', login_ip='', login_time='', email='' WHERE id=1")
                db.commit()
            if db.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
                sys.exit('数据库完整性检查失败 ' + name)
        temp.chmod(0o600)
        pending.append((temp, dest))
    # Validate both templates before publishing. link() cannot replace an existing file.
    for temp, dest in pending:
        os.link(str(temp), str(dest))
        print('初始化', dest)
PY
}

# Reuse the standard-library-only panel helper with the deployed database.
panel_firewall() {
    (cd "$root" && "$python_bin" -I class/firewalls.py "$1" "$port") ||
        echo "警告：防火墙同步失败 ($1)，请检查 SSH、面板 $port、80、443 的 TCP 规则" >&2
}

configure_panel() {
    cd "$root"
    local new_admin=0
    if [[ ! -e data/default.db ]]; then new_admin=1; fi
    init_panel_databases
    panel_firewall --seed
    if ! id www >/dev/null 2>&1; then
        getent group www >/dev/null || groupadd www
        useradd -s /sbin/nologin -g www www
    fi
    printf '%s\n' "$port" > data/port.pl
    if [[ -n $safe_path || ! -s data/admin_path.pl || $existing == 0 ]]; then
        safe_path=${safe_path:-$(openssl rand -hex 6)}
        printf '/%s\n' "${safe_path#/}" > data/admin_path.pl
    fi
    if [[ $new_admin == 1 || -n $password ]]; then
        password=${password:-$(openssl rand -hex 10)}
        "$python_bin" tools.py username
        username=$("$python_bin" tools.py panel "$password")
        "$python_bin" -I - <<'PY'
import sqlite3
from contextlib import closing
with closing(sqlite3.connect('file:data/default.db?mode=ro', uri=True)) as db:
    row = db.execute('SELECT username,password FROM users WHERE id=1').fetchone()
    if not row or not row[0] or not row[1] or row[1] == '!':
        raise SystemExit('管理员初始化失败，停止启动')
PY
        printf '%s\n' "$password" >default.pl
        chmod 600 default.pl
    fi
    if [[ -n $user ]]; then
        "$python_bin" -c 'import sys,tools; tools.set_panel_username(sys.argv[1])' "$user"
        username=$user
    fi
    if [[ $tls == 1 ]]; then
        if [[ ! -s ssl/certificate.pem || ! -s ssl/privateKey.pem ]]; then
            "$python_bin" -c 'import sys; sys.path.insert(0,"class"); import tools; tools.CreateSSL()'
        fi
        "$python_bin" -c 'import ssl; ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER).load_cert_chain("ssl/certificate.pem","ssl/privateKey.pem")'
        echo True > data/ssl.pl
    else
        rm -f data/ssl.pl
    fi
    "$python_bin" -c 'import BTPanel; assert BTPanel.app'
}

rollback() {
    local rc=$?
    trap - EXIT
    set +e
    if [[ $rc != 0 && $switched == 1 ]]; then
        /etc/init.d/bt stop </dev/null 8>&- 9>&- || echo "警告：回滚时停止面板返回非零状态" >&2
        if [[ -d $root ]]; then mv "$root" "$stage/failed-panel"; fi
        if [[ -d $stage/previous ]]; then mv "$stage/previous" "$root"; fi
        for f in /etc/init.d/bt /usr/bin/bt /usr/bin/btpython /usr/bin/btpip /etc/systemd/system/btpanel.service; do
            key=${f//\//_}
            if [[ -e $stage/$key || -L $stage/$key ]]; then
                cp -a --remove-destination "$stage/$key" "$f"
            else
                rm -f "$f"
            fi
        done
        if [[ -d /run/systemd/system ]]; then systemctl daemon-reload; fi
        if [[ $existing == 1 && -x /etc/init.d/bt ]]; then
            /etc/init.d/bt start </dev/null 8>&- 9>&- || echo "警告：回滚后请检查旧面板是否已启动" >&2
        fi
        echo "安装未完成，请核查回滚状态，保留现场 $stage" >&2
    elif [[ $rc != 0 && $switched == 0 ]]; then
        echo "安装在切换前中止（退出码 $rc），清理临时目录" >&2
        if [[ -n $runtime ]]; then rm -rf -- "$runtime" || echo "警告：无法清理 $runtime" >&2; fi
        rm -rf -- "$stage" || echo "警告：无法清理 $stage" >&2
    fi
    exit "$rc"
}

deploy() {
    local f key
    (umask 022; mkdir -p /etc/init.d /etc/letsencrypt /www/{wwwroot,wwwlogs,backup/database,backup/site})
    for f in /etc/init.d/bt /usr/bin/bt /usr/bin/btpython /usr/bin/btpip /etc/systemd/system/btpanel.service; do
        key=${f//\//_}
        if [[ -e $f || -L $f ]]; then cp -a "$f" "$stage/$key"; fi
    done
    if [[ $existing == 1 ]]; then
        if [[ -f $root/data/plugin.json ]] && command -v lsattr >/dev/null &&                 lsattr -d "$root/data/plugin.json" 2>/dev/null | awk 'NR==1{print $1}' | grep -q i; then
            # Preserve the original immutable file in the backup, never run chattr.
            echo '旧缓存受保护，备份保留原文件，新目录使用独立副本。'
        fi
        exec 8>"$root/.open-panel.lock"
        flock -n 8 || die '已有面板升级任务'
        if ! /etc/init.d/bt stop </dev/null 8>&- 9>&-; then
            echo "警告：旧版 /etc/init.d/bt stop 返回非零状态，等待进程退出后继续升级" >&2
            local i pattern="(^|[[:space:]])$root/BT-(Panel|Task)([[:space:]]|$)"
            if command -v pgrep >/dev/null; then
                for i in {1..10}; do
                    pgrep -f -- "$pattern" >/dev/null || break
                    sleep 1
                done
                if pgrep -f -- "$pattern" >/dev/null; then
                    die "旧面板进程仍在运行，请确认停服后重试"
                fi
            else
                sleep 3
            fi
        fi
        mv "$root" "$stage/previous" || {
            /etc/init.d/bt start </dev/null 8>&- 9>&- || true
            die "无法备份旧面板"
        }
    fi
    switched=1
    if [[ $existing == 1 ]]; then
        for f in data config ssl vhost plugin logs; do
            if [[ -d $stage/previous/$f ]]; then
                mkdir -p "$stage/panel/$f"
                cp -a "$stage/previous/$f/." "$stage/panel/$f/"
            fi
        done
        if [[ -f $stage/webssh-install.sh ]]; then
            cp "$stage/webssh-install.sh" "$stage/panel/plugin/webssh/install.sh"
        fi
    fi
    ln -s "$runtime" "$stage/panel/pyenv"
    mv "$stage/panel" "$root"
    install -m 755 "$stage/bt" /etc/init.d/bt
    ln -sfn /etc/init.d/bt /usr/bin/bt
    ln -sfn "$python_bin" /usr/bin/btpython
    ln -sfn "$root/pyenv/bin/pip" /usr/bin/btpip
    export PATH="$root/pyenv/bin:$PATH"
    configure_panel
    (umask 022; /etc/init.d/bt start </dev/null 8>&- 9>&-)
    local ok=0 scheme=http
    if [[ $tls == 1 ]]; then scheme=https; fi
    for i in {1..20}; do
        if [[ $(curl -kfsS --max-time 3 "$scheme://127.0.0.1:$port/service_status") == True ]]; then ok=1; break; fi
        sleep 1
    done
    [[ $ok == 1 ]] || die '面板健康检查失败'
    service_add
    switched=2
    panel_firewall --install
    local public_ip= local_ip= admin_path
    admin_path=$(cat data/admin_path.pl)
    local_ip=$(panel_local_ip) || local_ip=
    if [[ $offline != 1 ]]; then public_ip=$(panel_public_ip) || public_ip=; fi
    echo "外网面板地址: $scheme://${public_ip:-${local_ip:-SERVER_IP}}:$port$admin_path"
    if [[ -n $local_ip && -n $public_ip && $local_ip != "$public_ip" ]]; then
        echo "内网面板地址: $scheme://$local_ip:$port$admin_path"
    fi
    if [[ -n $password ]]; then printf 'username: %s\npassword: %s\n' "$username" "$password"; fi
    echo "保留安装记录和备份 $stage"
}

main() {
    set -euo pipefail
    umask 022
    export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    unset PYTHONHOME PYTHONPATH
    local yes=0 plan=0
    port=${PANEL_PORT:-}
    user=${PANEL_USER:-}
    password=${PANEL_PASSWORD:-}
    safe_path=${SAFE_PATH:-}
    tls=${PANEL_SSL:-}
    while (( $# )); do
        case $1 in
            -y) yes=1 ;;
            --plan) plan=1 ;;
            -u|--user) user=${2:?}; shift ;;
            -p|--password) password=${2:?}; shift ;;
            -P|--port) port=${2:?}; shift ;;
            --safe-path) safe_path=${2:?}; shift ;;
            *) die "未知参数 $1" ;;
        esac
        shift
    done
    if (( plan )); then
        detect_os "${PANEL_OS_RELEASE:-/etc/os-release}"
    else
        detect_os /etc/os-release
    fi
    echo "$distro $major stream=$stream manager=$manager preferred=$preferred modern=$modern"
    if (( plan )); then return; fi
    [[ $EUID == 0 && $(getconf LONG_BIT) == 64 ]] || die '需要 root 和 64 位系统'
    if [[ -n $assets ]]; then assets=$(cd "$assets" && pwd -P); fi
    [[ $mirror == https://* ]] || die '镜像地址必须使用 HTTPS'
    existing=0
    if [[ -e $root || -L $root ]]; then
        [[ ! -L $root && -f $root/BT-Panel && -x /etc/init.d/bt ]] || die '已有不完整安装，请先检查目录'
        existing=1
        port=${port:-$(cat "$root/data/port.pl")}
        if [[ -z $tls ]]; then
            if [[ -f $root/data/ssl.pl ]]; then tls=1; else tls=0; fi
        fi
    fi
    port=${port:-$((10000 + RANDOM))}
    [[ $port =~ ^[1-9][0-9]{0,4}$ && $port -le 65535 ]] || die '端口范围应为 1–65535'
    [[ -z $safe_path || $safe_path =~ ^/?[A-Za-z0-9_-]+$ ]] || die '入口路径无效'
    if [[ -n $user ]]; then
        [[ $user =~ ^[a-zA-Z0-9_-]{5,64}$ && $user != admin ]] || die '面板用户名无效'
    fi
    local prompt_input=/dev/tty
    if [[ -t 0 ]]; then prompt_input=/dev/stdin; fi
    if [[ $yes == 0 ]] && ! ( : <"$prompt_input" ) 2>/dev/null; then
        if [[ $existing == 1 ]]; then
            die '检测到已有面板，无终端重装须显式传入 -y'
        else
            echo '标准输入安装，无交互终端，使用新装默认配置'
            yes=1
        fi
    fi
    if [[ $yes == 0 ]]; then
        read -rp "安装到 $root（已有面板将在切换时重启）？[y/N] " confirm <"$prompt_input"
        [[ $confirm == y ]] || exit 1
        if [[ -z $tls ]]; then
            IFS= read -rp '开启 SSL？[y/N] ' reply <"$prompt_input" || reply=
            if [[ $reply == [yY] ]]; then tls=1; else tls=0; fi
        fi
    fi
    tls=${tls:-0}
    [[ $tls == 0 || $tls == 1 ]] || die 'PANEL_SSL 仅支持 0 或 1'
    mkdir -p /www/server
    exec 9>/www/server/.panel-install.lock
    flock -n 9 || die '安装器已在运行'
    stage=$(mktemp -d /www/server/.panel-install.XXXXXXXX)
    switched=0
    runtime=
    trap rollback EXIT
    install_deps
    choose_python
    umask 077
    prepare_panel
    if [[ -f $stage/panel/plugin/webssh/install.sh ]]; then
        cp "$stage/panel/plugin/webssh/install.sh" "$stage/webssh-install.sh"
    fi
    prepare_env
    deploy
    trap - EXIT
}
if [[ -z ${BASH_SOURCE[0]:-} || ${BASH_SOURCE[0]:-} == "$0" ]]; then
    main "$@"
    exit $?
fi
