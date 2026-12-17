#!/bin/sh
# T3 Code holds a sleep lock with `systemd-inhibit --opts... sh -c ...` while
# agents work. There is no logind in the add-on, so run the command without it.
while [ "${1#--}" != "$1" ]; do shift; done
exec "$@"
