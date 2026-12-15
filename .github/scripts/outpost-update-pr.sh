#!/usr/bin/env bash
# Opens, updates or closes the Outpost T3 Code update pull request, after
# update-outpost.sh has run in the working tree on main.
#
# CHANGED=true: update-outpost.sh pinned T3_RELEASE and wrote its note. The
# pull request is an ordinary change: it adds that note and doesn't release
# anything, and it never merges itself, because a T3 Code release changes the
# whole server and its data. A person checks the release notes and merges it;
# the note then goes out with Outpost's next release pull request.
#
# CHANGED=false: main already pins that release or a newer one, so an open
# update pull request is stale and is closed.
#
# Environment: BRANCH, CHANGED, T3_RELEASE, PREVIOUS_T3_RELEASE,
# REQUESTED_RELEASE (a manual run's input), GH_TOKEN, and APP_SLUG to only
# adopt a pull request that App opened. The git identity must be set.
# shellcheck disable=SC2016 # backticks in strings are Markdown
set -euo pipefail

if ((BASH_VERSINFO[0] < 4)); then
    echo "outpost-update-pr.sh needs bash 4 or newer." >&2
    exit 1
fi

cd "$(git rev-parse --show-toplevel)"
branch="${BRANCH:?}"
remote="${REMOTE:-origin}"
addon=outpost

# Only same-repository pull requests, and if APP_SLUG is set only ones that App
# opened. Anyone can open a pull request from a fork branch with this name. A
# high limit, so those can't push ours out of the list (--author would filter
# on the server, but it uses search, which can lag behind a new pull request).
own_prs() {
    gh pr list --head "${branch}" --base main --limit 200 "$@" \
        --json number,title,body,mergedAt,isCrossRepository,author \
        | jq -c --arg author "${APP_SLUG:+app/${APP_SLUG}}" \
            '[.[] | select(.isCrossRepository == false and ($author == "" or .author.login == $author))]'
}
pr="$(own_prs --state open | jq -c '.[0] // empty')"
number=""
if [[ -n "${pr}" ]]; then
    number="$(jq -r .number <<< "${pr}")"
fi

if [[ "${CHANGED:?}" != true ]]; then
    if [[ -n "${number}" ]]; then
        pinned="$(awk -F= '/^ARG T3_VERSION=/ { print $2; exit }' "${addon}/Dockerfile")"
        gh pr close "${number}" --delete-branch \
            --comment "Closing: main already pins T3 Code ${pinned}, so this update is no longer needed."
    fi
    exit 0
fi

title="${addon}: update T3 Code to ${T3_RELEASE:?}"

# Closing a pull request for a T3 Code release without merging it skips that
# release; a scheduled run doesn't reopen it. A manual run that names the
# release does. Titles before change notes ended in " (<add-on version>)".
if [[ -z "${number}" && -z "${REQUESTED_RELEASE:-}" ]]; then
    skipped="$(own_prs --state closed --limit 50 | jq --arg t "${title}" \
        '[.[] | select(.mergedAt == null and (.title == $t or (.title | startswith($t + " ("))))] | length')"
    if [[ "${skipped}" != 0 ]]; then
        echo "A pull request for T3 Code ${T3_RELEASE} was closed without merging; skipping this release."
        exit 0
    fi
fi

body="$(
    printf 'Updates the T3 Code server that Outpost runs.\n\n'
    printf -- '- T3 Code: `%s` → `%s` ([release notes](https://github.com/pingdotgg/t3code/releases/tag/v%s))\n' \
        "${PREVIOUS_T3_RELEASE:?}" "${T3_RELEASE}" "${T3_RELEASE}"
    printf -- '- Checksums from the release'"'"'s `SHA256SUMS`.\n'
    printf -- '- Adds the change note `%s/changes/t3-code-%s.md`.\n\n' "${addon}" "${T3_RELEASE}"
    printf 'Check the release notes, then merge once CI passes. Merging releases nothing by itself: the update goes out with the next `%s: release` pull request, together with any other pending Outpost changes.\n\n' "${addon}"
    printf 'Kept up to date by the [Update Outpost'"'"'s T3 Code pin](%s/%s/actions/workflows/update-outpost.yml) workflow: it is rebuilt whenever main changes Outpost.\n' \
        "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-}"
)"

# The branch is current when it was built on a main with the same Outpost
# files (so it can't conflict with main) and makes the same change. Otherwise
# rebuild it from main so its CI runs against what would actually merge.
git add --all -- "${addon}"
current=false
if [[ -n "${number}" ]] \
    && git fetch --quiet --depth=2 "${remote}" "${branch}" \
    && git diff --quiet "FETCH_HEAD^" HEAD -- "${addon}" \
    && git diff --cached --quiet FETCH_HEAD -- "${addon}"; then
    current=true
fi

if ! ${current}; then
    git checkout --quiet -B "${branch}"
    git commit --quiet -m "${title}"
    git push --quiet --force "${remote}" "${branch}"
fi

if [[ -z "${number}" ]]; then
    gh pr create --base main --head "${branch}" --title "${title}" --body "${body}"
elif ${current} && [[ "$(jq -r .title <<< "${pr}")" == "${title}" && "$(jq -r .body <<< "${pr}")" == "${body}" ]]; then
    echo "#${number} already pins T3 Code ${T3_RELEASE} on the current main."
else
    # Also retries an edit that failed after an earlier push.
    gh pr edit "${number}" --title "${title}" --body "${body}"
fi
