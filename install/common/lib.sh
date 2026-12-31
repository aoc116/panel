#!/usr/bin/env bash
set -Eeuo pipefail
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
S=/www/server
P=$S/panel
PY=$P/pyenv/bin/python
[[ -x $PY ]] || PY=python3
J=${PANEL_JOBS:-2}
[[ $J =~ ^[1-9][0-9]*$ ]] || exit 2
die() { echo "runtime: $*" >&2; exit 1; }

detect() {
    . /etc/os-release
    major=${VERSION_ID%%.*}
    case "$ID" in
        ubuntu|debian) pm=apt-get ;;
        centos|rhel|rocky|almalinux|ol)
            pm=yum
            if command -v dnf >/dev/null; then pm=dnf; fi ;;
        *) die "unsupported OS $ID" ;;
    esac
}
apt_run() {
    local t=${PANEL_APT_TIMEOUT:-180} end file busy
    [[ $t =~ ^[0-9]+$ ]] || die "invalid apt timeout"
    end=$((SECONDS+t))
    while :; do
        busy=0
        for file in /var/lib/apt/lists/lock /var/lib/dpkg/lock{,-frontend} /var/cache/apt/archives/lock; do
            if "$PY" -c 'import fcntl,sys,os
try:
    f=open(sys.argv[1],"r+b")
    fcntl.lockf(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
except FileNotFoundError: pass
except BlockingIOError: sys.exit(1)' "$file"; then continue; fi
            busy=1; break
        done
        ((busy)) || break
        ((SECONDS<end)) || die "timeout: $file"
        echo "Waiting for $file"; sleep 5
    done
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout="$t" -y "$@"
}
deps() {
    detect
    local -a packages=()
    local optional_repo=
    if [[ $pm == apt-get ]]; then
        packages=(build-essential pkg-config libssl-dev zlib1g-dev ca-certificates curl tar gzip xz-utils bzip2 util-linux)
        case $1 in
            nginx) packages+=(libpcre2-dev)
                case $2 in 1.18*|1.20*) packages+=(libpcre3-dev);; esac ;;
            apache|httpd) packages+=(libapr1-dev libaprutil1-dev libexpat1-dev libpcre2-dev)
                if [[ $2 == 2.2* ]]; then packages+=(libpcre3-dev); fi ;;
            php) packages+=(perl patch libxml2-dev libcurl4-openssl-dev libsqlite3-dev libonig-dev libzip-dev libpng-dev libjpeg-dev libfreetype6-dev libxslt1-dev libreadline-dev libicu-dev libbz2-dev libssl-dev autoconf bison re2c) ;;
            mysql|mariadb) packages+=(cmake bison libncurses-dev libaio-dev libtirpc-dev libnuma-dev libevent-dev liblz4-dev libzstd-dev libboost-dev libreadline-dev rpcsvc-proto) ;;
            memcached) packages+=(libevent-dev) ;;
        esac
        if [[ $1 == php && ( $2 == 52 || $2 == 5.2* ) ]]; then packages+=(spawn-fcgi); fi
        apt_run update
        apt_run install "${packages[@]}"
    else
        packages=(gcc gcc-c++ make pkgconfig openssl-devel zlib-devel ca-certificates tar gzip xz bzip2 util-linux)
        case $1 in
            nginx) case $2 in 1.18*|1.20*) packages+=(pcre-devel);; *) packages+=(pcre2-devel);; esac ;;
            apache|httpd) packages+=(apr-devel apr-util-devel expat-devel)
                if [[ $major == 7 || $2 == 2.2* ]]; then packages+=(pcre-devel); else packages+=(pcre2-devel); fi ;;
            php) packages+=(patch perl-core libxml2-devel libcurl-devel sqlite-devel libpng-devel libjpeg-turbo-devel freetype-devel autoconf bison) ;;
            mysql|mariadb) packages+=(bison ncurses-devel libaio-devel libtirpc-devel numactl-devel libevent-devel boost-devel readline-devel)
                if [[ $major == 7 ]]; then packages+=(cmake3); else packages+=(cmake rpcgen); fi ;;
            memcached) packages+=(libevent-devel) ;;
        esac
        if [[ $1 == php && ( $2 == 52 || $2 == 5.2* ) ]]; then packages+=(spawn-fcgi); fi
        if [[ $major != 7 ]] && command -v dnf >/dev/null; then
            local repo
            for repo in crb powertools "codeready-builder-for-rhel-$major-$(uname -m)-rpms"; do
                if dnf -q repolist --all | awk '{print $1}' | grep -Fx "$repo" >/dev/null; then
                    if [[ $1 == php ]]; then
                        optional_repo="--enablerepo=$repo"
                    else
                        packages+=("--enablerepo=$repo")
                    fi
                    break
                fi
            done
        fi
        "$pm" install -y "${packages[@]}"
        if [[ $1 == php ]]; then
            if ! perl -MIPC::Cmd -e 1 2>/dev/null; then
                "$pm" install -y perl-IPC-Cmd
            fi
            local feature
            for feature in oniguruma libzip; do
                if pkg-config --exists "$feature"; then continue; fi
                if ! "$pm" install -y ${optional_repo:+"$optional_repo"} "${feature}-devel"; then
                    echo "Optional ${feature}-devel not available. PHP will use the detected features." >&2
                fi
            done
        fi
    fi
    account www
    mkdir -p "$S" /www/{wwwlogs,wwwroot} "$P"/vhost/{nginx,apache}
}
account() {
    getent group "$1" >/dev/null || groupadd -r "$1"
    id "$1" >/dev/null 2>&1 || useradd -r -g "$1" -M -s /sbin/nologin "$1"
}

detect_os_key() (
    [[ $(uname -m) == x86_64 && -r /etc/os-release ]] || return 0
    . /etc/os-release
    case "${ID:-}:${VERSION_ID:-}" in
        centos:*|rhel:*|rocky:*|almalinux:*)
            case ${VERSION_ID%%.*} in 8|9) echo "el${VERSION_ID%%.*}";; esac ;;
        debian:12|debian:13) echo "debian$VERSION_ID" ;;
        ubuntu:22.04|ubuntu:24.04) echo "ubuntu${VERSION_ID%%.*}" ;;
    esac
)

# Resolve without downloading a source tarball. CI also checks runtime_fetch's
# verified engine/version before it can publish a release under these names.
prebuilt_target() {
    case "$1:$2" in
        nginx:1.31|nginx:1.31.11) echo 'nginx 1.31.11' ;;
        php:74|php:7.4|php:7.4.33) echo 'php 7.4.33' ;;
        php:83|php:8.3|php:8.3.38) echo 'php 8.3.38' ;;
        php:84|php:8.4|php:8.4.29) echo 'php 8.4.29' ;;
        mysql:mariadb_11.4|mysql:mariadb_11.4.14|mariadb:11.4|mariadb:mariadb_11.4) echo 'mariadb 11.4.14' ;;
        redis:8.12|redis:8.12.2) echo 'redis 8.12.2' ;;
        *) return 1 ;;
    esac
}

runtime_libs() (
    local engine=$1 os=$2 name alt
    local -a libs=() missing=()
    detect
    if [[ $pm == apt-get ]]; then
        libs=(zlib1g ca-certificates libssl3)
        case $engine in
            nginx) libs+=(libpcre2-8-0) ;;
            php) libs+=(libxml2 libcurl4 libsqlite3-0 libjpeg62-turbo libpng16-16 libwebp7
                libfreetype6 libonig5 libzip4 libstdc++6) ;;
            mariadb) libs+=(perl libaio1 libevent-2.1-7 libncurses6 libtinfo6 libnuma1
                libtirpc3 libstdc++6 liblz4-1 libzstd1 libreadline8 liburing2 libpcre2-8-0) ;;
        esac
        for name in "${libs[@]}"; do
            if [[ $os == ubuntu* && $name == libjpeg62-turbo ]]; then name=libjpeg-turbo8; fi
            if [[ $os == debian13 || $os == ubuntu24 ]]; then
                case $name in
                    libssl3|libcurl4|libpng16-16|libzip4|libaio1|libevent-2.1-7|libtirpc3|libreadline8) name+=t64 ;;
                esac
            fi
            if [[ $os == debian13 && $name == libzip4t64 ]]; then name=libzip5; fi
            if ! dpkg-query -W -f='${db:Status-Status}' "$name" 2>/dev/null | grep -qx installed; then missing+=("$name"); fi
        done
        if ((${#missing[@]})); then
            apt_run update || return 1
            apt_run install --no-install-recommends "${missing[@]}" || {
                for name in "${missing[@]}"; do
                    alt=${name%t64}
                    if [[ $name == libzip5 ]]; then alt=libzip4t64; fi
                    apt_run install --no-install-recommends "$name" ||
                        apt_run install --no-install-recommends "$alt" || echo "Unavailable: $name" >&2
                done
            }
        fi
    else
        libs=(openssl-libs zlib ca-certificates)
        case $engine in
            nginx) libs+=(pcre2) ;;
            php) libs+=(libxml2 libcurl sqlite-libs libjpeg-turbo libpng libwebp freetype oniguruma libzip libstdc++) ;;
            mariadb) libs+=(perl-interpreter libaio libevent ncurses-libs numactl-libs libtirpc libstdc++
                lz4-libs libzstd readline pcre2) ;;
        esac
        for name in "${libs[@]}"; do
            rpm -q "$name" >/dev/null || missing+=("$name")
        done
        if ((${#missing[@]})); then
            "$pm" install -y --setopt=install_weak_deps=False "${missing[@]}" || {
                for name in "${missing[@]}"; do
                    "$pm" install -y "$name" || echo "Unavailable: $name" >&2
                done
            }
        fi
    fi
)

prebuilt_get() {
    local tag=prebuilt-2026.12
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        cp -- "$PANEL_ASSETS/$tag/$1" "$2"
    else
        curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --connect-timeout 10 \
            --max-time "$3" "https://github.com/aoc116/panel/releases/download/$tag/$1" -o "$2"
    fi
}

# Extract regular files first, then relative symlinks confined to their own tree.
# Never follow archive links while writing. Compatible with Python before 3.12.
unpack_prebuilt() {
    "$PY" - "$1" "$2" "${prefix#"$S"/}" "$3" <<'PYARCH'
import os, posixpath, shutil, sys, tarfile
from pathlib import Path
archive, dest, tree, oskey = sys.argv[1:]
roots = [tree]
if tree == 'php/74' and oskey != 'el8':
    roots.append('php/openssl11')
seen, links = set(), []
total = 0
with tarfile.open(archive, 'r|gz') as archive_file:
    for m in archive_file:
        name = m.name.rstrip('/')
        root = next((p for p in roots if name == p or name.startswith(p + '/')), None)
        total += m.size
        if (not root or name in seen or set(name.split('/')) & {'', '.', '..'}
                or len(seen) >= 100000 or total > 6 * 1024**3 or m.size < 0):
            raise ValueError('invalid prebuilt member: ' + name)
        seen.add(name)
        path = Path(dest) / name
        if m.isdir():
            path.mkdir(mode=0o755, parents=True, exist_ok=True)
            os.chmod(str(path), 0o755)
        elif m.isfile():
            path.parent.mkdir(parents=True, exist_ok=True)
            with archive_file.extractfile(m) as src, path.open('xb') as dst:
                shutil.copyfileobj(src, dst, 1024 * 1024)
            os.chmod(str(path), m.mode & 0o755)
        elif m.issym():
            target = posixpath.normpath(posixpath.join(posixpath.dirname(name), m.linkname))
            if not target.startswith(root + '/') or m.linkname.startswith('/'):
                raise ValueError('unsafe prebuilt link: ' + name)
            links.append((path, m.linkname, root))
        else:
            raise ValueError('special prebuilt member: ' + name)
for path, target, root in links:
    path.symlink_to(target)
for path, target, root in links:
    path.resolve().relative_to((Path(dest) / root).resolve())
PYARCH
}

install_private_ssl() (
    local src=$d/image$S/php/openssl11 dest=$S/php/openssl11 ca tmp
    [[ -s $src/lib/libssl.so.1.1 && -s $src/lib/libcrypto.so.1.1 ]] || return 1
    mkdir -p "$S/php" || return 1
    exec 8>"$S/php/.openssl11.lock" || return 1
    flock -w 300 8 || return 1
    if [[ -e $dest ]]; then
        [[ -s $dest/lib/libssl.so.1.1 && -s $dest/lib/libcrypto.so.1.1 ]]
        return
    fi
    tmp=$(mktemp -d "$S/php/.ssl11.XXXXXXXX") || return 1
    trap 'rm -rf -- "$tmp"' EXIT
    cp -a "$src" "$tmp/tree" || return 1
    for ca in /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/certs/ca-certificates.crt /etc/ssl/cert.pem; do
        if [[ -s $ca ]]; then ln -sfT "$ca" "$tmp/tree/ssl/cert.pem" || return 1; break; fi
    done
    mv -T "$tmp/tree" "$dest"
)

probe_runtime() (
    unset LD_LIBRARY_PATH
    local out
    case "$1" in
        nginx)
            [[ -s $stage/luajit/lib/lua/5.1/cjson.so && -s $stage/luajit/share/lua/5.1/resty/core.lua &&
               -s $stage/luajit/share/lua/5.1/resty/lrucache.lua && -s $stage/conf/fastcgi.conf ]] || return 1
            export LD_LIBRARY_PATH="$stage/luajit/lib"
            ldd "$stage/sbin/nginx" | grep -F "libluajit-5.1.so.2 => $LD_LIBRARY_PATH/libluajit-5.1.so.2 " || return 1
            "$stage/sbin/nginx" -v || return 1
            out=$("$stage/sbin/nginx" -V 2>&1) || return 1
            [[ $out == *lua-nginx-module* && $out == *ndk* && $out == *"nginx/$2"$'\n'* ]] || return 1
            return 0 ;;
        php)
            [[ -s $stage/etc/php.ini-production ]] || return 1
            env -u LD_LIBRARY_PATH "$stage/bin/php" -n -m >/dev/null || return 1
            "$stage/sbin/php-fpm" -n -v || return 1
            out=$("$stage/bin/php" -n -r 'if (!extension_loaded("openssl") || !curl_init() || !openssl_get_md_methods()) exit(1); echo PHP_VERSION;') || return 1
            [[ $out == "$2" ]] || return 1
            return 0 ;;
        mariadb)
            "$stage/bin/mysql" --no-defaults --version || return 1
            [[ -x $stage/scripts/mariadb-install-db || -x $stage/bin/mariadb-install-db ||
               -x $stage/scripts/mysql_install_db || -x $stage/bin/mysql_install_db ]] || return 1
            out=$("$stage/bin/mysqld" --no-defaults --version) || return 1
            [[ $out == *" $2-MariaDB"* ]] || return 1
            return 0 ;;
        redis)
            "$stage/bin/redis-cli" --version || return 1
            out=$("$stage/bin/redis-server" --version) || return 1 ;;
        *) return 1 ;;
    esac
    [[ $out == *"v=$2 "* ]]
)

fetch_prebuilt() {
    local file=prebuilt-$1-$2-$3-x86_64.tar.gz sum
    prebuilt_get PREBUILT_SHA256SUMS "$d/prebuilt.sums" 40 || return 1
    sum=$(awk -v f="$file" 'NF==2 && $2==f {print $1}' "$d/prebuilt.sums") || return 1
    [[ $sum =~ ^[a-f0-9]{64}$ ]] || return 1
    prebuilt_get "$file" "$d/$file" 900 || return 1
    printf '%s  %s\n' "$sum" "$d/$file" | sha256sum -c - || return 1
    runtime_libs "$1" "$3" || return 1
    unpack_prebuilt "$d/$file" "$d/image$S" "$3" || return 1
    if [[ $1 == php && $2 == 7.4.33 && $3 != el8 ]]; then
        install_private_ssl || return 1
    fi
    probe_runtime "$1" "$2" || return 1
    if [[ $1 == php && $2 == 7.4.33 && $3 != el8 ]]; then
        verify_ssl11 || return 1
    fi
}

try_prebuilt() {
    local os
    [[ ${PANEL_BUILD_FROM_SOURCE:-0} != 1 && ${PANEL_PREBUILT_STAGE_ONLY:-0} != 1 ]] || return 1
    os=$(detect_os_key)
    [[ -n $os ]] || return 1
    [[ -n $d && $d != / && ! -e $d/image && ! -L $d/image ]] || return 1
    echo "Checking prebuilt $1 $2 $os"
    if fetch_prebuilt "$1" "$2" "$os"; then
        echo "Verified prebuilt $1 $2 $os"
        return 0
    fi
    echo "Prebuilt $1 $2 $os missing or failed validation; falling back to source" >&2
    rm -rf -- "$d/image" || die "Cannot clean failed prebuilt"
    return 1
}

stage_done() {
    [[ ${PANEL_PREBUILT_STAGE_ONLY:-0} == 1 ]] || return 0
    probe_runtime "$engine" "$full" || die "Staged $engine $full failed validation"
    printf '%s %s\n' "$engine" "$full" > "$d/staged"
    exit 0
}

# Each build has its own working directory. The kernel releases the task lock on exit.
prepare() {
    action=${1:?action}
    branch=${2:?branch}
    case "$action" in install|update|uninstall) ;; *) die "invalid action";; esac
    d=${PANEL_WORK:?}
    if [[ ${PANEL_PREBUILT_STAGE_ONLY:-0} == 1 && $action != install ]]; then die 'stage requires install'; fi
    if [[ $action == uninstall ]]; then
        [[ -d $prefix ]] || die "No installed runtime at $prefix"
        if [[ -n $svc && -x /etc/init.d/$svc ]]; then
            "/etc/init.d/$svc" stop
            if [[ -f /etc/systemd/system/$svc.service ]] && grep -q '^Description=Panel runtime ' "/etc/systemd/system/$svc.service"; then
                systemctl disable "$svc.service"
                rm -f "/etc/systemd/system/$svc.service"
                systemctl daemon-reload
            elif command -v update-rc.d >/dev/null; then update-rc.d -f "$svc" remove
            elif command -v chkconfig >/dev/null; then chkconfig --del "$svc"
            fi
            rm -f "/etc/init.d/$svc"
        fi
        if [[ $pkg == phpmyadmin ]]; then
            for web in nginx apache; do
                conf="$P/vhost/$web/phpmyadmin.conf"
                if [[ -f $conf ]] && grep -q '^# panel-runtime' "$conf"; then
                    rm -f "$conf"
                    if [[ $web == nginx ]]; then /etc/init.d/nginx reload; else /etc/init.d/httpd reload; fi
                fi
            done
        fi
        if [[ -d $prefix ]]; then
            saved=$(mktemp -d "$S/.removed.XXXXXXXX")
            mv "$prefix" "$saved/"
            echo "Archived in $saved"
            if [[ $pkg == php ]]; then
                rm -f "$S/nginx/conf/enable-php-$v.conf" "$S/nginx/conf/enable-php-$v-pathinfo.conf"
                rmdir "$S/php" 2>/dev/null || :
            fi
        fi
        exit 0
    fi
    stage=$d/image$prefix
    prebuilt=0
    local selection=
    if selection=$(prebuilt_target "$pkg" "$branch"); then
        read -r engine full <<< "$selection"
        if try_prebuilt "$engine" "$full"; then
            prebuilt=1
            account www
            mkdir -p "$S" /www/{wwwlogs,wwwroot} "$P"/vhost/{nginx,apache}
            return 0
        fi
        deps "$engine" "$branch"
    elif [[ ${PANEL_PREBUILT_STAGE_ONLY:-0} == 1 ]]; then
        die "Not a prebuilt target"
    fi
    meta=$("$PY" "$d/runtime_fetch.py" --out "$d" -- "$pkg" "$branch")
    read -r engine full archive <<< "$meta"
    if [[ ${PANEL_PREBUILT_STAGE_ONLY:-0} == 1 && "$engine $full" != "$selection" ]]; then
        die "Catalog version mismatch: expected $selection, got $engine $full"
    fi
    echo "Verified $archive"
    mkdir "$d/src"
    tar --no-same-owner --no-same-permissions -xf "$d/$archive" -C "$d/src" --strip-components=1
    cd "$d/src"
    mkdir -p "$stage"
    detect
}
compile() {
    make -j"$J"
    make DESTDIR="$d/image" install
}
# Shared by both installation orders. Keep custom FastCGI settings.
nginx_php_files() {
    local dir=$1 ver=$2
    [[ $ver =~ ^[0-9]{2}$ ]] || die "Invalid PHP version"
    mkdir -p "$dir"
    nginx_pathinfo "$dir"
    nginx_php_locations "$dir" "$ver"
}

nginx_pathinfo() {
    local dir=$1
    if [[ ! -s $dir/pathinfo.conf ]]; then
        cat > "$dir/pathinfo.conf" <<'PATHINFO'
fastcgi_split_path_info ^(.+?\.php)(/.*)$;
set $panel_path_info $fastcgi_path_info;
fastcgi_param PATH_INFO $panel_path_info;
fastcgi_param PATH_TRANSLATED $document_root$panel_path_info;
PATHINFO
    fi
}

nginx_php_locations() {
    local dir=$1 ver=$2
    if [[ ! -s $dir/enable-php-$ver.conf ]]; then
        cat > "$dir/enable-php-$ver.conf" <<EOF
location ~ [^/]\.php(/|$) {
    try_files \$uri =404;
    fastcgi_pass unix:/tmp/php-cgi-$ver.sock;
    fastcgi_index index.php;
    include fastcgi.conf;
}
EOF
    fi
    if [[ ! -s $dir/enable-php-$ver-pathinfo.conf ]]; then
        cat > "$dir/enable-php-$ver-pathinfo.conf" <<EOF
location ~ [^/]\.php(/|$) {
    include pathinfo.conf;
    try_files \$fastcgi_script_name =404;
    fastcgi_pass unix:/tmp/php-cgi-$ver.sock;
    fastcgi_index index.php;
    include fastcgi.conf;
}
EOF
    fi
}

# Publish only after compilation. Keep the previous tree available for recovery.
publish() {
    local path backup
    if [[ -n $svc && -e /etc/init.d/$svc && ! -d $prefix ]]; then
        die "Existing system service /etc/init.d/$svc is not managed by the panel"
    fi
    if [[ -n $svc && -x /etc/init.d/$svc ]]; then "/etc/init.d/$svc" stop || true; fi
    if [[ -d $prefix ]]; then
        for path in "$@"; do
            if [[ -e $prefix/$path ]]; then
                mkdir -p "$(dirname "$stage/$path")"
                rm -rf -- "$stage/$path"
                cp -a "$prefix/$path" "$stage/$path"
            fi
        done
        backup=$(mktemp -d "$S/.previous.XXXXXXXX")
        mv "$prefix" "$backup/"
        echo "Previous version: $backup"
    fi
    mkdir -p "$(dirname "$prefix")"
    if ! mv "$stage" "$prefix"; then
        if [[ -n ${backup:-} && ! -e $prefix ]]; then mv "$backup/${prefix##*/}" "$prefix"; fi
        die "Cannot publish $prefix"
    fi
}
finish() {
    local ver=$full
    case $engine in mariadb) ver=mariadb_$full;; tengine) ver=-Tengine$full;; esac
    printf '%s' "$ver" > "$prefix/version_check.pl"
    printf '%s' "${1:-$ver}" > "$prefix/version.pl"
}
# Generate standalone SysV control scripts. All command arguments are shell quoted.
service_file() {
    local pid=$1 bin=$2 signal=$3
    shift 3
    {
        echo '#!/bin/bash'
        echo '# chkconfig: 345 85 15'
        echo '### BEGIN INIT INFO'
        echo "# Provides: $svc"
        echo '# Required-Start: $network $remote_fs'
        echo '# Required-Stop: $network $remote_fs'
        echo '# Default-Start: 2 3 4 5'
        echo '# Default-Stop: 0 1 6'
        echo '### END INIT INFO'
        printf 'pidfile=%q\nbin=%q\nsignal=%q\n' "$pid" "$bin" "$signal"
        if [[ $bin == */spawn-fcgi ]]; then printf 'expected=%q\n' "$prefix/bin/php-cgi"; fi
        printf 'args=('; printf ' %q' "$@"; echo ')'
        if [[ $svc == memcached ]]; then
            cat <<'MEM'
IP=127.0.0.1
PORT=11211
MAXCONN=1024
CACHESIZE=64
args+=(-l "$IP" -p "$PORT" -c "$MAXCONN" -m "$CACHESIZE")
MEM
        fi
        cat <<'INIT'
set -eu
running() {
    [[ -f $pidfile ]] && pid=$(cat "$pidfile") &&
    [[ $pid =~ ^[1-9][0-9]*$ && /proc/$pid/exe -ef ${expected:-$bin} ]] && kill -0 "$pid" 2>/dev/null
}
case ${1:-} in
    start)
        if running; then exit 0; fi
        case "$bin" in
            */mysqld) "$bin" "${args[@]}" </dev/null >>/www/server/data/panel-start.log 2>&1 & ;;
            */redis-server)
                prefix=${bin%/bin/redis-server}
                conf=$prefix/redis.conf
                data=$prefix/data
                redis_error() {
                    echo "Redis start failed: $conf" >&2
                    if [[ -f $data/redis.log && ! -L $data/redis.log ]]; then
                        runuser -u redis -- tail -n 30 -- "$data/redis.log" >&2 || :
                    fi
                    exit 1
                }
                [[ -f $conf && ! -L $conf && ! -L $data ]] || redis_error
                install -d -o redis -g redis -m755 "$data" || redis_error
                chown root:redis "$conf" && chmod 640 "$conf" || redis_error
                runuser -u redis -- test -r "$conf" || redis_error
                cd "$prefix" || redis_error
                runuser -u redis -- "$bin" "${args[@]}" || redis_error
                ;;
            *) "$bin" "${args[@]}" ;;
        esac
        for i in {1..120}; do if running; then exit 0; fi; sleep 1; done
        if [[ $bin == */redis-server ]]; then redis_error; fi
        echo "Start timeout: $bin" >&2; exit 1 ;;
    stop)
        if running; then
            kill -TERM "$pid"
            for i in {1..120}; do if ! running; then exit 0; fi; sleep 1; done
            exit 1
        fi ;;
    reload|graceful)
        if [[ $signal == restart ]]; then "$0" restart; else running && kill "-$signal" "$pid"; fi ;;
    restart) "$0" stop; "$0" start ;;
    status)
        if running; then
            echo "${0##*/} (pid $pid) is running..."
            exit 0
        fi
        echo "${0##*/} is stopped"
        exit 3 ;;
    *) exit 2 ;;
esac
INIT
    } > "$d/init"
    bash -n "$d/init"
    install -m755 "$d/init" "/etc/init.d/$svc"
    if command -v update-rc.d >/dev/null; then update-rc.d "$svc" defaults
    elif command -v chkconfig >/dev/null; then chkconfig --add "$svc"
    fi
    if [[ -d /run/systemd/system ]]; then
        systemctl daemon-reload
        if ! command -v chkconfig >/dev/null && ! command -v update-rc.d >/dev/null; then
            install -d /etc/systemd/system/multi-user.target.wants
            if [[ -e /etc/systemd/system/$svc.service ]] && ! grep -q '^Description=Panel runtime ' "/etc/systemd/system/$svc.service"; then
                die "Unmanaged unit $svc.service"
            fi
            cat > "/etc/systemd/system/$svc.service" <<UNIT
[Unit]
Description=Panel runtime $svc
After=network.target
[Service]
Type=forking
PIDFile=$pid
ExecStart=/etc/init.d/$svc start
ExecStop=/etc/init.d/$svc stop
ExecReload=/etc/init.d/$svc reload
TimeoutStartSec=180
TimeoutStopSec=180
[Install]
WantedBy=multi-user.target
UNIT
            systemctl daemon-reload
            systemctl enable "$svc.service"
        fi
    fi
    (cd / && "/etc/init.d/$svc" start 9>&-)
}
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    # Wrappers call lib.sh before the engine. Defer the toolchain until a miss.
    if ! prebuilt_target "${1:-base}" "${2:-}" >/dev/null; then
        deps "${1:-base}" "${2:-}"
    fi
fi
