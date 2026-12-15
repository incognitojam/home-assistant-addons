#!/bin/sh
# `t3` for shells and agents inside the add-on: always use the add-on's
# persistent home and T3 Code data directory, which hold the running server's
# state, unless the caller chose another data directory.
export HOME=/data/home
export T3CODE_HOME="${T3CODE_HOME:-/data/t3}"

# The add-on image pins T3 Code, and the server always runs the copy in
# /opt/t3. Updating or installing T3 Code here would only download an unused
# copy into /data, and there is no background service to manage.
case "${1:-}" in
    update | install | uninstall | service)
        echo "t3 $1 is not available in the T3 Code add-on: the add-on's own updates bring new T3 Code versions." >&2
        exit 1
        ;;
esac

exec /opt/t3/t3 "$@"
