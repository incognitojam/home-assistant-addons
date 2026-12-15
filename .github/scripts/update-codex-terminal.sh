#!/usr/bin/env bash
# Pins codex-terminal to a newer Codex CLI and releases the add-on: it adds a
# patch change note for the new pin, then applies every pending codex-terminal
# note with changes.sh, exactly as a release pull request would.
# Uses CODEX_RELEASE_OVERRIDE if set, otherwise npm's latest @openai/codex.
set -euo pipefail

if ((BASH_VERSINFO[0] < 4)); then
    echo "update-codex-terminal.sh needs bash 4 or newer." >&2
    exit 1
fi

cd "$(git rev-parse --show-toplevel)"
addon_dir="codex-terminal"
dockerfile="${addon_dir}/Dockerfile"
config="${addon_dir}/config.yaml"

write_output() {
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
        printf '%s=%s\n' "$1" "$2" >> "${GITHUB_OUTPUT}"
    fi
}

validate_version() {
    if [[ ! "$2" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        printf 'Invalid %s version: %s\n' "$1" "$2" >&2
        exit 1
    fi
}

version_gt() {
    awk -v a="$1" -v b="$2" '
        BEGIN {
            split(a, av, "."); split(b, bv, ".")
            for (i = 1; i <= 3; i++) {
                if (av[i] + 0 > bv[i] + 0) exit 0
                if (av[i] + 0 < bv[i] + 0) exit 1
            }
            exit 1
        }
    '
}

codex_release="${CODEX_RELEASE_OVERRIDE:-}"
if [[ -z "${codex_release}" ]]; then
    # The Dockerfile installs from npm, so npm's latest tag is the source of truth.
    codex_release="$(curl -fsSL https://registry.npmjs.org/@openai/codex | jq -r '."dist-tags".latest')"
fi
codex_release="${codex_release#rust-v}"
codex_release="${codex_release#v}"
validate_version "Codex release" "${codex_release}"

# An open update pull request may pin a newer release than npm's latest (a
# manual run asked for it). Keep that release, so the pull request is rebuilt
# with the same hold rules rather than left as it was. With GH_TOKEN and
# BRANCH set, as in the workflow; APP_SLUG limits it to the App's own.
if [[ -z "${CODEX_RELEASE_OVERRIDE:-}" && -n "${GH_TOKEN:-}" && -n "${BRANCH:-}" ]]; then
    open_pr="$(gh pr list --head "${BRANCH}" --base main --state open --limit 200 \
        --json number,isCrossRepository,author \
        | jq -r --arg author "${APP_SLUG:+app/${APP_SLUG}}" \
            '[.[] | select(.isCrossRepository == false and ($author == "" or .author.login == $author))][0].number // empty')"
    if [[ -n "${open_pr}" ]] && git fetch --quiet --depth=1 origin "${BRANCH}"; then
        pr_release="$(git show "FETCH_HEAD:${dockerfile}" | awk -F= '/^ARG CODEX_RELEASE=/ { print $2; exit }')"
        if [[ "${pr_release}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && version_gt "${pr_release}" "${codex_release}"; then
            printf 'Keeping #%s'"'"'s Codex %s, newer than npm'"'"'s latest %s\n' "${open_pr}" "${pr_release}" "${codex_release}"
            codex_release="${pr_release}"
        fi
    fi
fi

current_codex_release="$(awk -F= '/^ARG CODEX_RELEASE=/ { print $2; exit }' "${dockerfile}")"
current_build_version="$(awk -F= '/^ARG BUILD_VERSION=/ { print $2; exit }' "${dockerfile}")"
current_addon_version="$(awk -F': *' '/^version:/ { gsub(/"/, "", $2); print $2; exit }' "${config}")"
validate_version "current Codex release" "${current_codex_release}"
validate_version "Docker build" "${current_build_version}"
validate_version "add-on" "${current_addon_version}"

if [[ "${current_addon_version}" != "${current_build_version}" ]]; then
    printf 'config.yaml version (%s) does not match Dockerfile BUILD_VERSION (%s)\n' \
        "${current_addon_version}" "${current_build_version}" >&2
    exit 1
fi

if ! version_gt "${codex_release}" "${current_codex_release}"; then
    write_output changed false
    write_output codex_release "${codex_release}"
    printf 'Codex %s is not newer than the pinned %s\n' "${codex_release}" "${current_codex_release}"
    exit 0
fi

perl -pi -e "s/^ARG CODEX_RELEASE=.*/ARG CODEX_RELEASE=${codex_release}/" "${dockerfile}"

# The image is built from main, so changes already merged there ship with this
# release too: changes.sh releases every pending codex-terminal note with it.
# Those other notes, everything pending before this run adds its own, mean the
# owner may be holding a release, so the workflow then waits for a person
# instead of auto-merging. The updater's own note is a patch, so a bigger bump
# can only come from them.
mapfile -t other_notes < <(.github/scripts/changes.sh pending "${addon_dir}")
mkdir -p "${addon_dir}/changes"
printf -- '---\nbump: patch\ntype: maintenance\n---\n- Update the pinned Codex CLI fallback to %s.\n' \
    "${codex_release}" > "${addon_dir}/changes/codex-cli-${codex_release}.md"
addon_version="$(.github/scripts/changes.sh release "${addon_dir}")"

write_output changed true
write_output codex_release "${codex_release}"
write_output previous_codex_release "${current_codex_release}"
write_output addon_version "${addon_version}"
write_output previous_addon_version "${current_addon_version}"
write_output other_notes "$(printf '%s\n' "${other_notes[@]}" | jq -R . | jq -sc 'map(select(. != ""))')"
printf 'Updated Codex %s -> %s, add-on %s -> %s, taking %d other pending note(s)\n' \
    "${current_codex_release}" "${codex_release}" "${current_addon_version}" "${addon_version}" "${#other_notes[@]}"
