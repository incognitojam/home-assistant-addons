#!/usr/bin/env bash
# Keeps one release pull request per add-on in step with main: for every add-on
# with change notes, rebuilds release/<add-on> from main with the notes applied
# and opens or updates its pull request. Closes the pull request of an add-on
# with no notes left. Merging a release pull request is the release.
#
# Usage: release-prs.sh            all add-ons, each in its own process, so one
#                                  failing doesn't stop the others; exits 1 at
#                                  the end if any failed.
#        release-prs.sh <add-on>   one add-on (BASE must name main's commit).
#
# Run from a clean checkout of main with full history, a token that can push
# branches and edit pull requests (GH_TOKEN), and a git identity. Set APP_SLUG
# to only adopt pull requests that App opened. Each add-on resets the checkout.
# shellcheck disable=SC2016 # backticks in strings are Markdown
set -euo pipefail

if ((BASH_VERSINFO[0] < 4)); then
    echo "release-prs.sh needs bash 4 or newer." >&2
    exit 1
fi

cd "$(git rev-parse --show-toplevel)"
changes=.github/scripts/changes.sh
remote="${REMOTE:-origin}"

if [[ $# -eq 0 ]]; then
    if [[ -n "$(git status --porcelain)" ]]; then
        echo "The checkout has uncommitted changes; this script resets it, so refusing." >&2
        exit 1
    fi
    base="$(git rev-parse HEAD)"
    failed=()
    mapfile -t addons < <("${changes}" addons)
    for addon in "${addons[@]}"; do
        echo "::group::${addon}"
        if ! BASE="${base}" "$0" "${addon}"; then
            failed+=("${addon}")
            echo "::error::${addon}: updating its release pull request failed; see the log above."
        fi
        echo "::endgroup::"
    done
    git checkout --quiet --force --detach "${base}"
    if [[ "${#failed[@]}" -gt 0 ]]; then
        echo "Failed for: ${failed[*]}" >&2
        exit 1
    fi
    exit 0
fi

addon="$1"
base="${BASE:?set BASE to main\'s commit}"
branch="release/${addon}"
git checkout --quiet --force --detach "${base}"
git clean --quiet --force -d -- "${addon}"

# Only a same-repository pull request, and if APP_SLUG is set only one that App
# opened. Anyone can open a pull request from a fork branch with this name.
# A high limit, so other pull requests from branches with this name can't push
# ours out of the list. (--author would filter on the server, but it uses
# search, which can lag behind a pull request that was just opened.)
pr="$(gh pr list --head "${branch}" --base main --state open --limit 200 \
    --json number,title,body,isCrossRepository,author \
    | jq -c --arg author "${APP_SLUG:+app/${APP_SLUG}}" \
        '[.[] | select(.isCrossRepository == false and ($author == "" or .author.login == $author))][0] // empty')"
number=""
if [[ -n "${pr}" ]]; then
    number="$(jq -r .number <<< "${pr}")"
fi

if [[ -z "$("${changes}" pending "${addon}")" ]]; then
    if [[ -n "${number}" ]]; then
        echo "${addon}: no pending notes; closing #${number}"
        gh pr close "${number}" --delete-branch \
            --comment "There are no pending change notes for ${addon} on main any more, so there is nothing to release."
    else
        echo "${addon}: no pending notes"
    fi
    exit 0
fi

# Validate this add-on's notes and release files; another add-on's problems
# don't hold this one up.
"${changes}" check "${addon}"
previous="$(awk -F': *' '/^version:/ { gsub(/"/, "", $2); print $2; exit }' "${addon}/config.yaml")"
notes="$("${changes}" pending "${addon}")"
version="$("${changes}" release "${addon}")"
title="${addon}: release ${version}"
git add --all -- "${addon}"
git commit --quiet --message "${title}"

# Commits since the last version bump: the code this release ships. One
# without a note is worth a look before merging. Subjects go in code spans so
# @names and #numbers don't notify anyone or link back.
last_release="$(git log -1 --format=%H -G '^version:' "${base}" -- "${addon}/config.yaml")"
commits="$(git log -n 50 --format='%h %s' "${last_release:+${last_release}..}${base}" -- "${addon}" \
    | sed 's/`//g; s/^\([0-9a-f]*\) \(.*\)$/- \1 `\2`/')"
body="$(
    printf 'Releases %s `%s` → `%s` from the pending change notes. **Merging this pull request publishes the release.**\n\n' \
        "${addon}" "${previous}" "${version}"
    printf '## Changelog\n\n%s\n\n' "$("${changes}" section "${addon}")"
    printf '## Notes released\n\n%s\n\n' "$(sed 's/^/- `/; s/$/`/' <<< "${notes}")"
    printf '## Commits to `%s/` since %s (up to 50)\n\n%s\n\n' "${addon}" "${previous}" "${commits:-None}"
    printf 'Kept up to date by the [Release pull requests](%s/%s/actions/workflows/release.yml) workflow: it is rebuilt from `main` whenever main changes this add-on. To hold this release, leave it open; closing it does not hold it, it is reopened on the next push while notes remain. To add to it, merge more change notes to main.\n' \
        "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-}"
)"

# The branch is current when it was built from a main with the same add-on
# files and makes the same release. Otherwise rebuild it, so a release branch
# never sits on an older version line (see changes.sh guard).
current=false
if [[ -n "${number}" ]] && git fetch --quiet "${remote}" "${branch}" 2> /dev/null \
    && git diff --quiet "FETCH_HEAD^" "${base}" -- "${addon}" \
    && git diff --quiet FETCH_HEAD HEAD -- "${addon}"; then
    current=true
fi

if ! ${current}; then
    # Never offer a version that already has an image.
    "${changes}" unpublished "${addon}"
    git push --quiet --force "${remote}" "HEAD:refs/heads/${branch}"
fi

if [[ -z "${number}" ]]; then
    echo "${addon}: opening a release pull request for ${version}"
    gh pr create --base main --head "${branch}" --title "${title}" --body "${body}"
elif ${current} && [[ "$(jq -r .title <<< "${pr}")" == "${title}" && "$(jq -r .body <<< "${pr}")" == "${body}" ]]; then
    echo "${addon}: #${number} is already up to date for ${version}"
else
    # Also retries an edit that failed after an earlier push.
    echo "${addon}: updating #${number} for ${version}"
    gh pr edit "${number}" --title "${title}" --body "${body}"
fi
