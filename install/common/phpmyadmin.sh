#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=phpmyadmin svc='' prefix=$S/phpmyadmin
prepare "$@"
case "$full" in 5.2.*) min=72;; 4.9.*) min=55;; 4.4.*) min=53;; *) min=52;; esac
v=0
for php in "$S"/php/[0-9][0-9]; do
    n=${php##*/}
    if [[ -S /tmp/php-cgi-$n.sock ]] && ((n>=min)); then v=$n; fi
done
((v)) || die "Start compatible PHP-FPM first"
[[ -f index.php ]] || die "Missing phpMyAdmin index"
dir=phpmyadmin_$("$PY" -c 'import secrets;print(secrets.token_hex(10))')
for old in "$prefix"/phpmyadmin_*; do
    if [[ -d $old && ${old##*/} =~ ^phpmyadmin_[a-zA-Z0-9]+$ ]]; then dir=${old##*/}; break; fi
done
mkdir -p "$stage/$dir"
cp -a . "$stage/$dir/"
if [[ -f $prefix/$dir/config.inc.php ]]; then
    cp -p "$prefix/$dir/config.inc.php" "$stage/$dir/"
else
    cat > "$stage/$dir/config.inc.php" <<EOF
<?php
\$cfg['blowfish_secret'] = '$("$PY" -c 'import secrets;print(secrets.token_hex(16))')';
\$cfg['Servers'][1]['auth_type'] = 'cookie';
\$cfg['Servers'][1]['host'] = 'localhost';
\$cfg['Servers'][1]['socket'] = '/tmp/mysql.sock';
\$cfg['Servers'][1]['AllowNoPassword'] = false;
EOF
fi
chown root:www "$stage/$dir/config.inc.php"
chmod 640 "$stage/$dir/config.inc.php"
rm -rf "$stage/$dir/setup"
if [[ -x $S/nginx/sbin/nginx ]]; then
    web=nginx
    if [[ ! -s $S/nginx/conf/enable-php-$v.conf ]]; then
        cat > "$S/nginx/conf/enable-php-$v.conf" <<EOF
location ~ \.php$ {
    try_files \$uri =404;
    fastcgi_pass unix:/tmp/php-cgi-$v.sock;
    include fastcgi.conf;
}
EOF
    fi
    cp "$S/nginx/conf/enable-php-$v.conf" "$S/nginx/conf/enable-php.conf"
    cat > "$d/vhost" <<EOF
# panel-runtime
server {
    listen 888;
    server_name localhost;
    root $prefix;
    index index.php;
    location = / { return 404; }
    location ~ ^/[^/]+/(libraries|templates|vendor)/ { deny all; }
    include $S/nginx/conf/enable-php.conf;
}
EOF
elif [[ -x $S/apache/bin/httpd ]]; then
    web=apache
    [[ $(cat "$S/apache/version.pl") == 2.4* ]] || die "Apache 2.4 required for proxy_fcgi"
    cat > "$d/vhost" <<EOF
# panel-runtime
Listen 888
<VirtualHost *:888>
    DocumentRoot "$prefix"
    <Directory "$prefix">
        Options -Indexes
        DirectoryIndex index.php
        Require all granted
        <FilesMatch "\.php$">
            SetHandler "proxy:unix:/tmp/php-cgi-$v.sock|fcgi://localhost/"
        </FilesMatch>
    </Directory>
</VirtualHost>
EOF
else die 'Install a web server first'; fi
publish
config=$P/vhost/$web/phpmyadmin.conf
if [[ ! -s $config ]]; then install -m644 "$d/vhost" "$config"; fi
if [[ $web == nginx ]]; then
    "$S/nginx/sbin/nginx" -t
    /etc/init.d/nginx reload
else
    "$S/apache/bin/httpd" -t
    /etc/init.d/httpd reload
fi
finish
