#!/bin/bash
set -euo pipefail
umask 077
panel=/www/server/panel
if [[ $EUID != 0 || $# != 2 ]]; then
    echo '用法：以 root 执行 bash update.sh version.json LinuxPanel-X.Y.Z.zip' >&2
    exit 2
fi
python="$panel/pyenv/bin/python"
[[ -x "$python" ]] || python=/usr/bin/python3
[[ -r "$1" && -r "$2" && -x /etc/init.d/bt ]] || exit 3
unset PYTHONPATH PYTHONHOME
exec "$python" -EsB "$panel/class/panel_upgrade.py" "$1" "$2"
