#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
# The panel uses compact PHP versions. Dotted Redis branches take priority.
[[ $# == 2 && $1 =~ ^(install|update|uninstall)$ ]] || die 'Usage: redis.sh install|update|uninstall VERSION'
v=${2//./}
target=${PANEL_REDIS_TARGET:-auto}
case $target in
    auto)
        case $2 in
            5[3-6]|7[0-4]|8[0-6]) target=php ;;
            5.[3-6]|7.[13]|8.[135])
                [[ -x $S/php/$v/bin/phpize ]] || die "Missing PHP $v phpize"
                target=php ;;
            52|5.2) die 'phpredis requires PHP 5.3 or newer' ;;
            *) target=server ;;
        esac ;;
    php|server) ;;
    *) die 'Invalid PANEL_REDIS_TARGET' ;;
esac

if [[ $target == php ]]; then
    [[ $2 =~ ^(5\.?[3-6]|7\.?[0-4]|8\.?[0-6])$ ]] || die 'Unsupported PHP version'
    action=$1
    d=$PANEL_WORK
    prefix=$S/php/$v
    php=$prefix/bin/php
    ini=$prefix/etc/php.ini
    service=/etc/init.d/php-fpm-$v
    [[ -x $php && -f $ini && ! -L $ini && -x $service ]] || die "Check PHP $v, $ini and $service"
    builtin_modules=$("$php" -n -m)
    if grep -iqx redis <<< "$builtin_modules"; then
        echo "PHP $v has built-in Redis support; cannot replace or remove it separately."
        exit 0
    fi
    ext=$("$php" -d display_startup_errors=0 -r 'echo ini_get("extension_dir");')
    [[ $ext == /* && $(readlink -m -- "$ext") == "$(readlink -f -- "$prefix")/"* ]] || die "Unsafe extension_dir: $ext"
    module=$ext/redis.so
    [[ ! -L $module && ( ! -e $module || -f $module ) ]] || die "Unsafe module: $module"
    if [[ $action != uninstall ]]; then
        [[ -x $prefix/bin/phpize && -x $prefix/bin/php-config ]] || die 'Missing phpize/php-config'
        case $v in
            5*) release=4.3.0; sha=c854a39a691e7fbb813f948145a8d9042a9455295c50cc6766766c5f0693c92d ;;
            7[0-3]) release=5.3.7; sha=6f5cda93aac8c1c4bafa45255460292571fb2f029b0ac4a5a4dc66987a9529e6 ;;
            *) release=6.4.0; sha=0b4d88ac48a6a895d4875a872bd0634371949797b789aa4dadc76efaf8ed5ea8 ;;
        esac
        file=phpredis-$release.tar.gz
        tag=runtimes-2026.12
        if [[ -n ${PANEL_ASSETS:-} ]]; then
            for dir in "$PANEL_ASSETS" "$PANEL_ASSETS/$tag" "$PANEL_ASSETS/runtimes"; do
                if [[ -f $dir/$file ]]; then
                    cp -- "$dir/$file" "$d/$file"
                    break
                fi
            done
        fi
        if [[ ! -e $d/$file ]]; then
            curl --proto '=https' --proto-redir '=https' -fsSL --retry 2 --connect-timeout 15 --max-time 180 \
                "https://github.com/aoc116/panel/releases/download/$tag/$file" -o "$d/$file"
        fi
        printf '%s  %s\n' "$sha" "$d/$file" | sha256sum -c -
        mkdir "$d/src"
        tar --no-same-owner --no-same-permissions -xf "$d/$file" -C "$d/src" --strip-components=1
        cd "$d/src"
        "$prefix/bin/phpize"
        args=(--with-php-config="$prefix/bin/php-config" --enable-redis)
        if ! grep -iqx session <<< "$builtin_modules"; then args+=(--disable-redis-session); fi
        if ((v >= 70)) && ! grep -iqx json <<< "$builtin_modules"; then args+=(--disable-redis-json); fi
        ./configure "${args[@]}"
        make -j"$J"
        # Stage make install so the current FPM workers keep their original inode.
        make install INSTALL_ROOT="$d/image" EXTENSION_DIR=/modules
        built=$d/image/modules/redis.so
        [[ -s $built ]] || die "Missing staged redis.so"
        "$php" -n -d "extension_dir=$d/image/modules" -d extension=redis.so -m | grep -ix redis
        mkdir -p "$ext"
    fi

    cp -p "$ini" "$d/original.ini"
    if [[ -f $module ]]; then cp -p "$module" "$d/original.so"; fi
    candidate=$(mktemp "$prefix/etc/.redis-ini.XXXXXXXX")
    trap 'rm -f -- "$candidate"' EXIT
    cp -p "$ini" "$candidate"
    "$PY" - "$candidate" "$action" <<'PYINI'
import re, sys
from pathlib import Path
path = Path(sys.argv[1])
body = path.read_bytes()
pattern = rb"""(?im)^[ \t]*extension[ \t]*=[ \t]*["']?(?:/[^\r\n;"']*/)?redis(?:\.so)?["']?[ \t]*(?:;[^\r\n]*)?\r?(?:\n|$)"""
body = re.sub(pattern, b'', body)
if sys.argv[2] != 'uninstall':
    body = b'extension=redis.so\n' + body
path.write_bytes(body)
PYINI
    replace_module() {
        local tmp
        tmp=$(mktemp "$ext/.redis.XXXXXXXX") || return 1
        install -m755 "$1" "$tmp" && mv -fT "$tmp" "$module" || { rm -f "$tmp"; return 1; }
    }
    rollback() {
        if [[ -f $d/original.so ]]; then replace_module "$d/original.so"; else rm -f "$module"; fi
        cp -p "$d/original.ini" "$candidate"
        mv -fT "$candidate" "$ini"
        "$service" reload 9>&- || echo "Check PHP-FPM $v" >&2
        die "phpredis $action failed; restored previous module and php.ini"
    }
    verify_module() {
        local modules
        modules=$("$php" -m) || return 1
        if grep -iqx redis <<< "$modules"; then
            [[ $action != uninstall ]] || return 1
            [[ $("$php" -r 'echo phpversion("redis");') == "$release" ]]
        else
            [[ $action == uninstall ]]
        fi
    }
    if [[ $action != uninstall ]]; then replace_module "$built"; fi
    mv -fT "$candidate" "$ini" || rollback
    if [[ $action == uninstall ]]; then rm -f -- "$module" || rollback; fi
    verify_module || rollback
    "$service" reload 9>&- || rollback
    verify_module || rollback
    echo "phpredis $action PHP $v OK"
    exit 0
fi

if [[ $1 != uninstall ]] && ! prebuilt_target redis "$2" >/dev/null; then
    py=/www/server/panel/pyenv/bin/python
    [[ -x $py ]] || py=python3
    "$py" -m py_compile "$PANEL_WORK/runtime_fetch.py"
    "$py" "$PANEL_WORK/runtime_fetch.py" --resolve -- redis "$2"
    bash "$PANEL_WORK/lib.sh" redis "$2"
fi
pkg=redis svc=redis prefix=$S/redis
prepare "$@"
if (( ! prebuilt )); then
# Redis 8 can dispatch optional module builds from both top-level targets.
make -C src -j"$J" BUILD_TLS=yes MALLOC=libc BUILD_WITH_MODULES=no SKIP_VEC_SETS=yes
make -C src PREFIX="$stage" BUILD_TLS=yes MALLOC=libc BUILD_WITH_MODULES=no SKIP_VEC_SETS=yes install
fi
[[ -x $stage/bin/redis-server && -x $stage/bin/redis-cli ]] || die "Incomplete Redis installation"
stage_done
cat > "$stage/redis.conf" <<EOF
bind 127.0.0.1
port 6379
timeout 0
maxclients 10000
databases 16
maxmemory 0
protected-mode yes
daemonize yes
pidfile $prefix/data/redis.pid
dir $prefix/data
logfile $prefix/data/redis.log
EOF
account redis
# service_file runs redis-server as redis. Preserve existing configuration and data.
publish redis.conf data
[[ -f $prefix/redis.conf && ! -L $prefix/redis.conf && ! -L $prefix/data ]] || die 'Unsafe Redis configuration or data directory'
chmod 755 "$prefix" "$prefix/bin"
chown root:redis "$prefix/redis.conf"
chmod 640 "$prefix/redis.conf"
install -d -o redis -g redis -m755 "$prefix/data"
for parent in /www "$S"; do
    if ! runuser -u redis -- test -x "$parent"; then
        if command -v setfacl >/dev/null; then
            setfacl -m u:redis:--x "$parent"
        else
            chmod a+x "$parent"
        fi
        runuser -u redis -- test -x "$parent" || die "Redis cannot traverse $parent"
    fi
done
service_file "$prefix/data/redis.pid" "$prefix/bin/redis-server" restart "$prefix/redis.conf"
finish
