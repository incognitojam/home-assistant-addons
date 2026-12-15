#!/bin/sh
# `t3` for shells and agents inside the add-on: always use the add-on's
# persistent home and T3 Code data directory, which hold the running server's
# state, unless the caller chose another data directory.
export HOME=/data/home
export T3CODE_HOME="${T3CODE_HOME:-/data/t3}"
exec /opt/t3/t3 "$@"
