#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
v=${2//./}
if [[ $2 =~ ^([578])\.([0-9])\.[0-9]+$ ]]; then v=${BASH_REMATCH[1]}${BASH_REMATCH[2]}; fi
[[ $v =~ ^(5[2-6]|7[0-4]|8[0-6])$ ]] || die 'invalid PHP version'
pkg=php svc=php-fpm-$v prefix=$S/php/$v
ssl11=$S/php/openssl11
private_ssl=0
verify_ssl11() {
    local binary linked so
    for binary in "$stage/bin/php" "$stage/sbin/php-fpm"; do
        linked=$(env -u LD_LIBRARY_PATH ldd "$binary") || return 1
        for so in libssl.so.1.1 libcrypto.so.1.1; do
            [[ $linked == *"$so => $ssl11/lib/$so "* ]] || return 1
        done
    done
    env -u LD_LIBRARY_PATH "$stage/bin/php" -n -r '
        exit(strpos(OPENSSL_VERSION_TEXT, "OpenSSL 1.1.1w ") === 0 ? 0 : 1);
    '
}

prepare "$@"
if (( ! prebuilt )); then
# Keep compatibility sources in PANEL_ASSETS[/runtimes] for offline installs.
compat_source() {
    local file=$1 sum=$2 url=$3 base
    shift 3
    if [[ -n ${PANEL_ASSETS:-} ]]; then
        for base in "$PANEL_ASSETS" "$PANEL_ASSETS/runtimes" "$PANEL_ASSETS/runtimes-2026.12"; do
            if [[ -f $base/$file ]]; then
                cp -- "$base/$file" "$d/$file"
                break
            fi
        done
        [[ -s $d/$file ]] || die "Missing offline asset: $file"
    else
        local -a opts=(--proto '=https' --proto-redir '=https' --connect-timeout 15 --max-time 300 -fsSL --retry 2)
        if ! curl "${opts[@]}" "$url" -o "$d/$file"; then
            [[ $# == 1 ]] || die "Download failed: $file"
            curl "${opts[@]}" "$1" -o "$d/$file"
        fi
    fi
    printf '%s  %s\n' "$sum" "$d/$file" | sha256sum -c - || die "SHA256 mismatch: $file"
}

build_ssl11() (
    mkdir -p "$S/php"
    exec 8>"$S/php/.openssl11.lock"
    flock -w 900 8 || die 'Timed out waiting for OpenSSL 1.1 build'
    if [[ -f $ssl11/lib/libssl.so.1.1 ]]; then
        echo "Reusing $ssl11"
        exit 0
    fi
    local file=openssl-1.1.1w.tar.gz src=$d/openssl-src image=$d/openssl-image
    compat_source "$file" cf3098950cb4d853ad95c0841f1f9c6d3dc102dccfcacd521d93925208b76ac8 \
        "https://www.openssl.org/source/$file" \
        "https://github.com/openssl/openssl/releases/download/OpenSSL_1_1_1w/$file"
    mkdir "$src" "$image"
    tar --no-same-owner --no-same-permissions -xf "$d/$file" --strip-components=1 -C "$src"
    cd "$src"
    ./config --prefix="$ssl11" --openssldir="$ssl11/ssl" --libdir=lib shared no-tests
    make -j"$J"
    make DESTDIR="$image" install_sw
    local tree=$image$ssl11 ca
    [[ -s $tree/lib/libssl.so.1.1 && -s $tree/lib/libcrypto.so.1.1 && -s $tree/lib/pkgconfig/openssl.pc ]] ||
        die 'Incomplete OpenSSL build'
    mkdir -p "$tree/ssl"
    install -m644 apps/openssl.cnf "$tree/ssl/openssl.cnf"
    for ca in /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/certs/ca-certificates.crt /etc/ssl/cert.pem; do
        if [[ -s $ca ]]; then ln -s "$ca" "$tree/ssl/cert.pem"; break; fi
    done
    if [[ -e $ssl11 ]]; then die "Incomplete existing OpenSSL tree: $ssl11"; fi
    mv -T "$tree" "$ssl11"
)

openssl_arg=--with-openssl
cflags="-O2 -fcommon"
if ((v <= 80)); then
    # Probe the positive option: GCC silently ignores unknown -Wno-* options.
    for warning in incompatible-pointer-types implicit-function-declaration implicit-int; do
        if "${CC:-cc}" -Werror "-W$warning" -x c -c /dev/null -o /dev/null >/dev/null 2>&1; then
            cflags+=" -Wno-$warning"
        fi
    done
    openssl_version=$(pkg-config --modversion openssl 2>/dev/null || openssl version | awk '{print $2}')
    if [[ $openssl_version =~ ^([0-9]+)\. ]] && (( BASH_REMATCH[1] >= 3 )); then
        build_ssl11
        private_ssl=1
        export PKG_CONFIG_PATH="$ssl11/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
        export OPENSSL_CFLAGS="-I$ssl11/include"
        export OPENSSL_LIBS="-L$ssl11/lib -lssl -lcrypto"
        export CPPFLAGS="$OPENSSL_CFLAGS ${CPPFLAGS:-}"
        export LDFLAGS="-L$ssl11/lib -Wl,-rpath,$ssl11/lib ${LDFLAGS:-}"
        openssl_arg=--with-openssl=$ssl11
        openssl_version=$(pkg-config --modversion openssl)
        [[ $openssl_version == 1.1.1w ]] || die 'Incorrect private OpenSSL metadata'
    fi
    if [[ $v == 56 && $openssl_version == 1.1.* ]]; then
        # Upstream PHP 5.6 still uses pre-1.1, non-opaque OpenSSL structures.
        file=php-5.6-support-openssl-1.1.0.patch
        compat_source "$file" 507bb74b2612328cdf5e59b964645a49d0f9367add001ecd698e0fd0d4445421 \
            "https://raw.githubusercontent.com/php-build/php-build/cb5619326f7de596ff9884305f3ed7a873053fa6/share/php-build/patches/$file"
        patch -p1 --batch --forward --fuzz=0 < "$d/$file"
    fi
    if pkg-config --atleast-version=2.12 libxml-2.0; then
        # libxml2 2.12 made structured errors read-only and split header dependencies.
        "$PY" - <<'PYXML'
from pathlib import Path
p = Path('ext/libxml/libxml.c')
s = p.read_bytes()
s = s.replace(b'#include <libxml/parser.h>',
              b'#include <libxml/parser.h>\n#include <libxml/xmlIO.h>\n#include <libxml/globals.h>', 1)
for prefix in (b'_php_list_set_error_structure(', b'php_libxml_structured_error_handler(void *userData, '):
    s = s.replace(prefix+b'xmlErrorPtr error', prefix+b'const xmlError *error')
i = s.find(b'error = xmlGetLastError();')
if i >= 0:
    j = s.rfind(b'xmlErrorPtr error;', 0, i)
    if j >= 0:
        s = s[:j] + s[j:].replace(b'xmlErrorPtr error;', b'const xmlError *error;', 1)
p.write_bytes(s)
PYXML
    fi
fi

curl_arg=--with-curl
if ((v >= 53 && v < 74)) && [[ ! -f /usr/include/curl/easy.h ]]; then
    curl_inc=$(pkg-config --variable=includedir libcurl 2>/dev/null || :)
    if [[ -n $curl_inc && -f $curl_inc/curl/easy.h ]]; then
        mkdir -p "$d/curl/include"
        ln -s "$curl_inc/curl" "$d/curl/include/curl"
        curl_arg=--with-curl=$d/curl
    fi
fi
args=(--prefix="$prefix" --with-config-file-path="$prefix/etc" --with-config-file-scan-dir="$prefix/etc/conf.d"
    --enable-mbstring --enable-bcmath --enable-sockets --with-zlib "$curl_arg" "$openssl_arg"
    --with-mysqli=mysqlnd --with-pdo-mysql=mysqlnd)
if ((v <= 80)); then args+=(--without-pear --disable-phpdbg); fi
if (( v >= 53 )); then args+=(--enable-fpm --with-fpm-user=www --with-fpm-group=www); fi
# The bundled GD is not replaceable by a second shared module.
if ((v >= 70)) && ! pkg-config --exists libwebp; then
    if [[ $pm == apt-get ]]; then
        apt_run install libwebp-dev || echo 'WebP headers unavailable' >&2
    else
        "$pm" install -y libwebp-devel || echo 'WebP headers unavailable' >&2
    fi
fi
if (( v >= 74 )); then
    args+=(--enable-gd --with-jpeg --with-freetype)
    if pkg-config --exists libwebp; then args+=(--with-webp); fi
    if pkg-config --atleast-version=0.11 libzip && ! pkg-config --exact-version=1.3.1 libzip && ! pkg-config --exact-version=1.7.0 libzip; then
        args+=(--with-zip)
    else
        echo 'No compatible libzip development files, skipping ZIP extension' >&2
    fi
    if ! pkg-config --exists oniguruma; then
        echo 'oniguruma-devel unavailable, keeping mbstring without mbregex' >&2
        args+=(--disable-mbregex)
    fi
else
    args+=(--with-gd --with-jpeg-dir=/usr --enable-zip --without-libzip)
    if ((v >= 70)) && pkg-config --exists libwebp; then args+=(--with-webp-dir=/usr); fi
    if [[ ! -x /usr/bin/xml2-config ]] && pkg-config --exists libxml-2.0; then
        mkdir -p "$d/xml2/bin"
        cat > "$d/xml2/bin/xml2-config" <<'XMLCONFIG'
#!/bin/sh
if [ "$1" = --version ]; then set -- --modversion; fi
exec pkg-config "$@" libxml-2.0
XMLCONFIG
        chmod 755 "$d/xml2/bin/xml2-config"
        args+=(--with-libxml-dir="$d/xml2")
    fi
    if command -v freetype-config >/dev/null; then
        args+=(--with-freetype-dir="$(dirname "$(dirname "$(command -v freetype-config)")")")
    elif pkg-config --exists freetype2; then
        mkdir -p "$d/freetype/bin"
        cat > "$d/freetype/bin/freetype-config" <<'FREETYPE'
#!/bin/sh
exec pkg-config "$@" freetype2
FREETYPE
        chmod 755 "$d/freetype/bin/freetype-config"
        args+=(--with-freetype-dir="$d/freetype")
    fi
fi
if (( v < 70 )); then args+=(--with-mysql=mysqlnd); fi
if (( v == 52 )); then
    args=(--prefix="$prefix" --with-config-file-path="$prefix/etc" --enable-fastcgi --enable-mbstring --with-zlib --disable-libxml --disable-dom --disable-simplexml --disable-xml --disable-xmlreader --disable-xmlwriter --without-pear)
fi
if (( v >= 84 )); then
    # The attribute probe compiles but does not test IFUNC pointer equality
    # when linking a non-PIE CLI/FPM. Use Zend's portable dispatch instead.
    ax_cv_have_func_attribute_ifunc=no CFLAGS="$cflags" ./configure "${args[@]}"
    if grep -Eq '^#define[[:space:]]+HAVE_FUNC_ATTRIBUTE_IFUNC[[:space:]]+1' main/php_config.h; then
        die 'PHP configure ignored the IFUNC override'
    fi
else
    CFLAGS="$cflags" ./configure "${args[@]}"
fi
# GD may add a system include directory ahead of bundled Oniguruma.
if ((v < 74)) && [[ -f ext/mbstring/oniguruma/oniguruma.h ]]; then
    sed -i 's|^INCLUDES = |INCLUDES = -I$(top_srcdir)/ext/mbstring/oniguruma |' Makefile
fi
make -j"$J"
make INSTALL_ROOT="$d/image" install
mkdir -p "$stage/etc"
if [[ -f php.ini-production ]]; then
    cp php.ini-production "$stage/etc/php.ini-production"
else
    cp php.ini-recommended "$stage/etc/php.ini-production"
fi
elif [[ $v == 74 && $(detect_os_key) != el8 ]]; then
    private_ssl=1
fi
mkdir -p "$stage"/{etc/conf.d,var/run,var/log}
# Validate staged binaries without inheriting a loader workaround from the build.
# The system libcurl can load libssl.so.3 alongside PHP's libssl.so.1.1.
env -u LD_LIBRARY_PATH "$stage/bin/php" -n -m
if ((v != 52)); then
    env -u LD_LIBRARY_PATH "$stage/sbin/php-fpm" -n -v
    env -u LD_LIBRARY_PATH "$stage/bin/php" -n -r '
        echo PHP_VERSION, " ", OPENSSL_VERSION_TEXT, "\n";
        if (!extension_loaded("openssl") || !extension_loaded("curl")) exit(1);
        $handle = curl_init();
        if (!$handle || !openssl_get_md_methods()) exit(1);
        $curl = curl_version();
        echo "libcurl TLS: ", $curl["ssl_version"], "\n";
        if (PHP_VERSION_ID < 80000) curl_close($handle);
    '
    if ((private_ssl)); then
        verify_ssl11 || die "PHP did not load private OpenSSL"
    fi
fi
stage_done
cp "$stage/etc/php.ini-production" "$stage/etc/php.ini"
sock=/tmp/php-cgi-$v.sock
pid=$prefix/var/run/php-fpm.pid
cat > "$stage/etc/php-fpm.conf" <<EOF
[global]
pid = $pid
error_log = $prefix/var/log/php-fpm.log
daemonize = yes
[www]
user = www
group = www
listen = $sock
listen.owner = www
listen.group = www
listen.mode = 0660
listen.allowed_clients = 127.0.0.1
pm.status_path = /phpfpm_${v}_status
pm = dynamic
pm.max_children = 16
pm.start_servers = 2
pm.min_spare_servers = 1
pm.max_spare_servers = 4
EOF
# A failed first start must not leave an empty PHP root suppressing recommendations.
cleanup_php() {
    local rc=$?
    if ((rc != 0)) && [[ ! -e $prefix/version.pl ]]; then
        if [[ -x /etc/init.d/$svc ]]; then "/etc/init.d/$svc" stop || :; rm -f "/etc/init.d/$svc"; fi
        if [[ -d $prefix ]]; then mv "$prefix" "$(mktemp -d "$S/.failed-php.XXXXXXXX")/" || :; fi
        rmdir "$S/php" 2>/dev/null || :
    fi
    return "$rc"
}
if [[ ! -d $prefix && ! -e /etc/init.d/$svc ]]; then trap cleanup_php EXIT; fi
publish etc
nginx_php_files "$S/nginx/conf" "$v"
# publish preserves existing etc/. Update only the www pool.
if ((v != 52)); then
    "$PY" - "$prefix/etc/php-fpm.conf" "$v" <<'PYFPM'
from pathlib import Path
import re, sys
file = Path(sys.argv[1])
for path in [file] + sorted(file.parent.glob('php-fpm.d/*.conf')):
    body = path.read_text()
    pool = re.search(r'(?ms)^\s*\[www\][^\n]*\n.*?(?=^[ \t]*\[|\Z)', body)
    if not pool:
        continue
    text = pool.group()
    status = 'pm.status_path = /phpfpm_' + sys.argv[2] + '_status'
    text, hits = re.subn(r'(?m)^[ \t]*pm\.status_path[ \t]*=.*$', status, text)
    if not hits:
        text = text.rstrip() + '\n' + status + '\n'
    updated = body[:pool.start()] + text + body[pool.end():]
    if updated != body:
        path.write_text(updated)
    break
PYFPM
fi
if ((v == 52)); then
    command -v spawn-fcgi >/dev/null || die "PHP 5.2 requires spawn-fcgi"
    service_file "$pid" "$(command -v spawn-fcgi)" restart -s "$sock" -u www -g www -P "$pid" -f "$prefix/bin/php-cgi"
else
    "$prefix/sbin/php-fpm" -t -y "$prefix/etc/php-fpm.conf"
    service_file "$pid" "$prefix/sbin/php-fpm" USR2 -y "$prefix/etc/php-fpm.conf"
fi
[[ -S $sock ]] || die "missing PHP socket"
finish
