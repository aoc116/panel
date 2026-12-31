#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
v=${2//./}
if [[ $2 =~ ^([578])\.([0-9])\.[0-9]+$ ]]; then v=${BASH_REMATCH[1]}${BASH_REMATCH[2]}; fi
[[ $v =~ ^(5[2-6]|7[0-4]|8[0-6])$ ]] || die 'invalid PHP version'
pkg=php svc=php-fpm-$v prefix=$S/php/$v
prepare "$@"
args=(--prefix="$prefix" --with-config-file-path="$prefix/etc" --with-config-file-scan-dir="$prefix/etc/conf.d"
    --enable-mbstring --enable-bcmath --enable-sockets --with-zlib --with-curl --with-openssl --with-mysqli=mysqlnd --with-pdo-mysql=mysqlnd)
if (( v >= 53 )); then args+=(--enable-fpm --with-fpm-user=www --with-fpm-group=www); fi
if (( v >= 74 )); then
    args+=(--enable-gd --with-jpeg --with-freetype)
    if pkg-config --atleast-version=0.11 libzip; then args+=(--with-zip); fi
else
    args+=(--with-gd --with-jpeg-dir=/usr --with-freetype-dir=/usr --enable-zip)
fi
if (( v < 70 )); then args+=(--with-mysql=mysqlnd); fi
if (( v == 52 )); then
    args=(--prefix="$prefix" --with-config-file-path="$prefix/etc" --enable-fastcgi --enable-mbstring --with-zlib --disable-libxml --disable-dom --disable-simplexml --disable-xml --disable-xmlreader --disable-xmlwriter --without-pear)
fi
CFLAGS="-O2 -fcommon" ./configure "${args[@]}"
make -j"$J"
make INSTALL_ROOT="$d/image" install
mkdir -p "$stage"/{etc/conf.d,var/run,var/log}
if [[ -f php.ini-production ]]; then cp php.ini-production "$stage/etc/php.ini"; else cp php.ini-recommended "$stage/etc/php.ini"; fi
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
pm = dynamic
pm.max_children = 16
pm.start_servers = 2
pm.min_spare_servers = 1
pm.max_spare_servers = 4
EOF
if ((v != 52)); then
    "$stage/sbin/php-fpm" -v
    "$stage/bin/php" -n -v
fi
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
if [[ -d $S/nginx/conf && ! -e $S/nginx/conf/enable-php-$v.conf ]]; then
    cat > "$S/nginx/conf/enable-php-$v.conf" <<EOF
location ~ [^/]\.php(/|$) {
    try_files \$uri =404;
    fastcgi_pass unix:$sock;
    fastcgi_index index.php;
    include fastcgi.conf;
}
EOF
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
