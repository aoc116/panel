#!/usr/bin/env bash
source "$PANEL_WORK/lib.sh"
pkg=pureftpd svc=pure-ftpd prefix=$S/pure-ftpd
prepare "$@"
./configure --prefix="$prefix" --with-puredb --with-tls --with-virtualchroot --with-quotas --with-throttling
compile
mkdir -p "$stage/etc"
cat > "$stage/etc/pure-ftpd.conf" <<EOF
ChrootEveryone yes
NoAnonymous yes
Bind 0.0.0.0,21
Daemonize yes
PureDB $prefix/etc/pureftpd.pdb
PIDFile $prefix/pure-ftpd.pid
MinUID 1
PassivePortRange 39000 40000
EOF
publish etc
touch "$prefix/etc/pureftpd.passwd"
chmod 600 "$prefix/etc/pureftpd.passwd"
"$prefix/bin/pure-pw" mkdb "$prefix/etc/pureftpd.pdb" -f "$prefix/etc/pureftpd.passwd"
service_file "$prefix/pure-ftpd.pid" "$prefix/sbin/pure-ftpd" HUP "$prefix/etc/pure-ftpd.conf"
finish
