#!/bin/sh
# `t3` for shells and agents inside Outpost: always use the add-on's
# persistent home and T3 Code data directory, which hold the running server's
# state, unless the caller chose another data directory.
export HOME=/data/home
export T3CODE_HOME="${T3CODE_HOME:-/data/t3}"

# The server's version is updated from the T3 Code app, through T3 Code's
# launcher. `t3 update` here only downloads a copy the launcher never
# switches to, and the add-on runs the server itself, so there is no service
# to install. Find the subcommand past any global flags (some take a value)
# and refuse those.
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
        echo "t3 ${subcommand} is not available in Outpost: update T3 Code from the T3 Code app, which updates this server, and Outpost runs the server itself." >&2
        exit 1
        ;;
esac

# The version the server runs (see t3-runtime.sh), else the image's own.
# shellcheck source=t3-runtime.sh
. /opt/outpost/t3-runtime.sh
dir=$(t3_active_dir)
exec "${dir:-/opt/t3}/t3" "$@"
