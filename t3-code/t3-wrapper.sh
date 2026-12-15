#!/bin/sh
# `t3` for shells and agents inside the add-on: always use the add-on's
# persistent home and T3 Code data directory, which hold the running server's
# state, unless the caller chose another data directory.
export HOME=/data/home
export T3CODE_HOME="${T3CODE_HOME:-/data/t3}"

# The add-on image pins T3 Code, and the server always runs the copy in
# /opt/t3. Updating or installing T3 Code here would only download an unused
# copy into /data, and the add-on has no background service to set up. Find
# the subcommand past any global flags (some take a value) and refuse those.
subcommand=""
skip_value=false
for arg in "$@"; do
    if [ "$skip_value" = true ]; then
        skip_value=false
        continue
    fi
    case "$arg" in
        --mode | --port | --host | --base-dir | --dev-url | --bootstrap-fd \
            | --tailscale-serve-port | --log-level | --completions)
            skip_value=true
            ;;
        -*) ;;
        *)
            subcommand="$arg"
            break
            ;;
    esac
done
case "$subcommand" in
    update | install | uninstall | service | up)
        echo "t3 ${subcommand} is not available in the T3 Code add-on: the add-on's own updates bring new T3 Code versions, and the add-on runs the server itself." >&2
        exit 1
        ;;
esac

exec /opt/t3/t3 "$@"
