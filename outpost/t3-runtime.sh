# shellcheck shell=sh
# Which T3 Code the add-on runs, shared by run.sh and the t3 wrapper (POSIX
# sh). T3 Code's own launcher keeps its versions in
# /data/t3/runtime/versions/<version>/ and records the one it runs in
# runtime/service-state.json; the T3 Code app's server update adds versions
# there and moves activeVersion.

T3_RUNTIME_DIR="${T3CODE_HOME:-/data/t3}/runtime"

# A version directory is complete when it has an executable t3 and the
# .install-complete marker holding exactly its version, as the launcher
# requires.
t3_version_complete() {
    [ -x "${T3_RUNTIME_DIR}/versions/$1/t3" ] \
        && [ "$(cat "${T3_RUNTIME_DIR}/versions/$1/.install-complete" 2>/dev/null)" = "$1" ]
}

# Print the active version's directory, if service-state.json names one that
# is complete; print nothing otherwise.
t3_active_dir() {
    _t3_version=$(jq -r '.activeVersion // empty | strings' "${T3_RUNTIME_DIR}/service-state.json" 2>/dev/null) || _t3_version=""
    case "$_t3_version" in
        "" | */* | .*) return 0 ;;
    esac
    if t3_version_complete "$_t3_version"; then
        printf '%s\n' "${T3_RUNTIME_DIR}/versions/${_t3_version}"
    fi
}
