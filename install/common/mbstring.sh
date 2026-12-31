#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
[[ $# == 2 && $1 =~ ^(install|uninstall)$ && $2 =~ ^(5\.?[2-6]|7\.?[0-4]|8\.?[0-6])$ ]] || die 'Usage: mbstring.sh install|uninstall 84|8.4'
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
    grep -iqx mbstring <<< "$modules"
}
if loaded -n; then
    echo "PHP $v 已静态内置 mbstring，无需安装，不能单独卸载。"
    exit 0
fi
if [[ $1 == install ]] && loaded; then
    echo "PHP $v 已加载 mbstring。"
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
        apt_run install build-essential autoconf pkg-config
        if ((v >= 74)) && ! pkg-config --exists oniguruma; then
            apt_run install libonig-dev || echo 'libonig-dev unavailable' >&2
        fi
    else
        "$pm" install -y gcc make autoconf pkgconfig
        if ((v >= 74)) && ! pkg-config --exists oniguruma; then
            "$pm" install -y oniguruma-devel || echo 'oniguruma-devel unavailable' >&2
        fi
    fi
    mkdir "$d/src"
    tar --no-same-owner --no-same-permissions -xf "$d/$archive" -C "$d/src" --strip-components=1
    cd "$d/src/ext/mbstring"
    "$prefix/bin/phpize"
    args=(--with-php-config="$prefix/bin/php-config" --enable-mbstring)
    if ((v >= 74)) && ! pkg-config --exists oniguruma; then
        echo '缺少 Oniguruma，将编译不含 mbregex 的 mbstring' >&2
        args+=(--disable-mbregex)
    fi
    flags='-O2 -fcommon'
    if ((v <= 80)); then flags+=' -Wno-implicit-function-declaration -Wno-incompatible-pointer-types -Wno-implicit-int'; fi
    CFLAGS="$flags" ./configure "${args[@]}"
    if ((v < 74)) && [[ -f oniguruma/oniguruma.h ]]; then
        sed -i 's|^INCLUDES = |INCLUDES = -I$(top_srcdir)/oniguruma |' Makefile
    fi
    make -j"$J"
    [[ -s modules/mbstring.so ]] && loaded -n -d "extension_dir=$PWD/modules" -d extension=mbstring.so || die 'mbstring module load test failed'
    ext=$("$php" -r 'echo ini_get("extension_dir");')
    [[ $ext == "$prefix/"* && $ext != *'/../'* ]] || die "Unexpected extension_dir: $ext"
    mkdir -p "$ext"
    tmp=$(mktemp "$ext/.mbstring.XXXXXXXX")
    install -m755 modules/mbstring.so "$tmp"
    mv -fT "$tmp" "$ext/mbstring.so"
fi

# Change only active mbstring directives. Keep the previous ini for failed reloads.
cp -p "$ini" "$d/php.ini.old"
tmp=$(mktemp "$prefix/etc/.php.ini.XXXXXXXX")
trap 'rm -f -- "$tmp"' EXIT
cp -p "$ini" "$tmp"
"$PY" - "$tmp" "$1" <<'PYINI'
import re, sys
from pathlib import Path
path = Path(sys.argv[1])
body = path.read_bytes()
pattern = rb"""(?im)^[ \t]*extension[ \t]*=[ \t]*["']?(?:/[^\r\n;"']*/)?mbstring(?:\.so)?["']?[ \t]*(?:;[^\r\n]*)?\r?(?:\n|$)"""
body = re.sub(pattern, b'', body)
if sys.argv[2] == 'install':
    # Before any [PATH] or [HOST] scope.
    body = b'extension=mbstring.so\n' + body
path.write_bytes(body)
PYINI
mv -fT "$tmp" "$ini"
rollback() {
    cp -p "$d/php.ini.old" "$tmp"
    mv -fT "$tmp" "$ini"
    "$service" reload 9>&- || echo 'Please check PHP-FPM' >&2
    die 'mbstring operation failed, restored php.ini'
}
modules=$("$php" -m) || rollback
if grep -iqx mbstring <<< "$modules"; then
    [[ $1 == install ]] || { echo 'mbstring is still enabled by another ini file' >&2; rollback; }
else
    [[ $1 == uninstall ]] || rollback
fi
"$service" reload 9>&- || rollback
echo "mbstring $1 PHP $v OK"
