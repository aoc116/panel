#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
[[ $# == 2 && $1 =~ ^(install|uninstall)$ && $2 =~ ^(5\.?[2-6]|7\.?[0-4]|8\.?[0-6])$ ]] || die 'Usage: gd.sh install|uninstall 84|8.4'
v=${2//./}
prefix=$S/php/$v
php=$prefix/bin/php
ini=$prefix/etc/php.ini
service=/etc/init.d/php-fpm-$v
d=$PANEL_WORK
[[ -x $php ]] || die "PHP $v is not installed"
loaded() {
    local modules
    modules=$("$php" "$@" -m) || return 1
    grep -iqx gd <<< "$modules"
}
if loaded -n; then
    echo "PHP $v 已静态内置 GD，无需安装，不能单独卸载。"
    exit 0
fi
if [[ $1 == install ]] && loaded; then
    echo "PHP $v 已加载 GD。"
    exit 0
fi
[[ -f $ini && ! -L $ini && -x $service ]] || die "Check $ini and $service"
if [[ $1 == install ]]; then
    [[ -x $prefix/bin/phpize && -x $prefix/bin/php-config ]] || die 'Missing phpize/php-config'
    meta=$("$PY" "$d/runtime_fetch.py" --out "$d" -- php "$v")
    read -r engine full archive <<< "$meta"
    [[ $engine == php && $full == "${v:0:1}.${v:1:1}."* ]] || die 'PHP source branch mismatch'
    detect
    if [[ $pm == apt-get ]]; then
        apt_run update
        apt_run install build-essential autoconf pkg-config libpng-dev libjpeg-dev libfreetype6-dev zlib1g-dev libwebp-dev
    else
        "$pm" install -y gcc make autoconf pkgconfig libpng-devel libjpeg-turbo-devel freetype-devel zlib-devel
        if ! pkg-config --exists libwebp; then
            "$pm" install -y libwebp-devel || echo 'WebP headers unavailable, continuing without WebP' >&2
        fi
    fi
    mkdir "$d/src"
    tar --no-same-owner --no-same-permissions -xf "$d/$archive" -C "$d/src" --strip-components=1
    cd "$d/src/ext/gd"
    "$prefix/bin/phpize"
    args=(--with-php-config="$prefix/bin/php-config")
    if ((v >= 74)); then
        args+=(--enable-gd --with-jpeg --with-freetype)
        if pkg-config --exists libwebp; then args+=(--with-webp); fi
    else
        ft=/usr
        if [[ ! -x /usr/bin/freetype-config ]]; then
            ft=$d/freetype
            mkdir -p "$ft/bin"
            printf '%s\n' '#!/bin/sh' 'exec pkg-config "$@" freetype2' > "$ft/bin/freetype-config"
            chmod 755 "$ft/bin/freetype-config"
        fi
        args+=(--with-gd --with-jpeg-dir=/usr --with-png-dir=/usr --with-freetype-dir="$ft")
        if grep -q 'with-webp-dir' configure && pkg-config --exists libwebp; then args+=(--with-webp-dir=/usr); fi
    fi
    flags='-O2 -fcommon'
    if ((v <= 80)); then flags+=' -Wno-implicit-function-declaration -Wno-incompatible-pointer-types -Wno-implicit-int'; fi
    CFLAGS="$flags" ./configure "${args[@]}"
    make -j"$J"
    [[ -s modules/gd.so ]] && loaded -n -d "extension=$PWD/modules/gd.so" || die 'GD module load test failed'
    ext=$("$php" -r 'echo ini_get("extension_dir");')
    [[ $ext == "$prefix/"* && $ext != *'/../'* ]] || die "Unexpected extension_dir: $ext"
    mkdir -p "$ext"
    tmp=$(mktemp "$ext/.gd.XXXXXXXX")
    install -m755 modules/gd.so "$tmp"
    mv -fT "$tmp" "$ext/gd.so"
fi

# Change only active GD directives. Keep the previous ini for failed reloads.
cp -p "$ini" "$d/php.ini.old"
tmp=$(mktemp "$prefix/etc/.php.ini.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
cp -p "$ini" "$tmp"
"$PY" - "$tmp" "$1" <<'PYINI'
import re, sys
from pathlib import Path
path = Path(sys.argv[1])
body = path.read_bytes()
pattern = rb"""(?im)^[ \t]*extension[ \t]*=[ \t]*["']?(?:/[^\r\n;"']*/)?gd(?:\.so)?["']?[ \t]*(?:;[^\r\n]*)?\r?(?:\n|$)"""
body = re.sub(pattern, b'', body)
if sys.argv[2] == 'install':
    # Before any [PATH] or [HOST] scope.
    body = b'extension=gd.so\n' + body
path.write_bytes(body)
PYINI
mv -fT "$tmp" "$ini"
rollback() {
    cp -p "$d/php.ini.old" "$tmp"
    mv -fT "$tmp" "$ini"
    "$service" reload 9>&- || echo 'Please check PHP-FPM' >&2
    die 'GD operation failed, restored php.ini'
}
modules=$("$php" -m) || rollback
if grep -iqx gd <<< "$modules"; then
    [[ $1 == install ]] || { echo 'GD is still enabled by another ini file' >&2; rollback; }
else
    [[ $1 == uninstall ]] || rollback
fi
"$service" reload 9>&- || rollback
echo "GD $1 PHP $v OK"
