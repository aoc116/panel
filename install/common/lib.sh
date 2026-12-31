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

# Each build has its own working directory. The kernel releases the task lock on exit.
prepare() {
    action=${1:?action}
    branch=${2:?branch}
    case "$action" in install|update|uninstall) ;; *) die "invalid action";; esac
    d=${PANEL_WORK:?}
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
    meta=$("$PY" "$d/runtime_fetch.py" --out "$d" -- "$pkg" "$branch")
    read -r engine full archive <<< "$meta"
    echo "Verified $archive"
    mkdir "$d/src"
    tar --no-same-owner --no-same-permissions -xf "$d/$archive" -C "$d/src" --strip-components=1
    cd "$d/src"
    stage=$d/image$prefix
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
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then deps "${1:-base}" "${2:-}"; fi
