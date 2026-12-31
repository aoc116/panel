#!/usr/bin/env bash
set -euo pipefail
exec bash "$PANEL_WORK/mysql.sh" "$@"
