#!/usr/bin/env bash
# Opens or updates the Codex update pull request from the release that
# update-codex-terminal.sh just made in the working tree.
#
# With no other pending codex-terminal notes, it enables auto-merge: a new Codex
# ships the same day. When other notes were pending (OTHER_NOTES, a JSON list
# from update-codex-terminal.sh), the owner may be holding those changes, so it
# turns auto-merge off and waits for a person, saying so in the title and body.
#
# With CHANGED=false, main already pins this Codex release or a newer one, so
# an open update pull request is stale and is closed.
#
# Environment: BRANCH, CHANGED, CODEX_RELEASE, PREVIOUS_CODEX_RELEASE,
# ADDON_VERSION, PREVIOUS_ADDON_VERSION, OTHER_NOTES, GH_TOKEN, and APP_SLUG to
# only adopt a pull request that App opened. The git identity must be set.
# shellcheck disable=SC2016 # backticks in strings are Markdown
set -euo pipefail

if ((BASH_VERSINFO[0] < 4)); then
    echo "codex-update-pr.sh needs bash 4 or newer." >&2
    exit 1
fi

cd "$(git rev-parse --show-toplevel)"
branch="${BRANCH:?}"
remote="${REMOTE:-origin}"

# Only a same-repository pull request, and if APP_SLUG is set only one that App
# opened. Anyone can open a pull request from a fork branch with this name. A
# high limit, so those can't push ours out of the list (--author would filter
# on the server, but it uses search, which can lag behind a new pull request).
pr="$(gh pr list --head "${branch}" --base main --state open --limit 200 \
    --json number,isCrossRepository,author,autoMergeRequest \
    | jq -c --arg author "${APP_SLUG:+app/${APP_SLUG}}" \
        '[.[] | select(.isCrossRepository == false and ($author == "" or .author.login == $author))][0] // empty')"
number=""
auto_merge=false
if [[ -n "${pr}" ]]; then
    number="$(jq -r .number <<< "${pr}")"
    if [[ "$(jq -r '.autoMergeRequest != null' <<< "${pr}")" == true ]]; then
        auto_merge=true
    fi
fi

if [[ "${CHANGED:-true}" != true ]]; then
    if [[ -n "${number}" ]]; then
        pinned="$(awk -F= '/^ARG CODEX_RELEASE=/ { print $2; exit }' codex-terminal/Dockerfile)"
        gh pr close "${number}" --delete-branch \
            --comment "Closing: main already pins Codex ${pinned}, so this update is no longer needed."
    fi
    exit 0
fi

mapfile -t others < <(jq -r '.[]' <<< "${OTHER_NOTES:-[]}")
held=false
if [[ "${#others[@]}" -gt 0 ]]; then
    held=true
fi

title="codex-terminal: update Codex CLI to ${CODEX_RELEASE} (${ADDON_VERSION})"
if ${held}; then
    title+=", waiting for pending changes"
fi
body="$(
    printf 'Updates the Codex CLI that codex-terminal installs and releases the add-on.\n\n'
    printf -- '- Codex: `%s` → `%s`\n- Add-on: `%s` → `%s`\n\n' \
        "${PREVIOUS_CODEX_RELEASE}" "${CODEX_RELEASE}" "${PREVIOUS_ADDON_VERSION}" "${ADDON_VERSION}"
    if ${held}; then
        printf '**Waiting for you, not stuck.** Other codex-terminal changes are pending on main. Their code ships in this image, so this pull request releases them too, and it will not merge itself. Merge it to release everything below now, or merge the codex-terminal release pull request first: this pull request is then rebuilt with only the Codex update and merges itself.\n\n'
        printf 'Pending changes released with it:\n\n'
        printf -- '- `%s`\n' "${others[@]}"
        printf '\n'
    fi
    printf '## Changelog\n\n%s\n\n' "$(.github/scripts/changes.sh section codex-terminal)"
    if ${held}; then
        printf 'Opened by the [Update Codex CLI](%s/%s/actions/runs/%s) workflow. Merging it publishes the release.\n' \
            "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-}" "${GITHUB_RUN_ID:-}"
    else
        printf 'Opened by the [Update Codex CLI](%s/%s/actions/runs/%s) workflow. GitHub merges it once CI passes, which publishes the release.\n' \
            "${GITHUB_SERVER_URL:-https://github.com}" "${GITHUB_REPOSITORY:-}" "${GITHUB_RUN_ID:-}"
    fi
)"

# Turn auto-merge off before anything else, so the pull request can't merge
# between here and the rebuild.
if ${held} && ${auto_merge}; then
    echo "Other notes are pending; turning off auto-merge on #${number}"
    gh pr merge "${number}" --disable-auto
fi

# GitHub refuses to enable auto-merge on a pull request whose checks have
# already passed; merge that one now, still only at the tested commit.
enable_auto_merge() {
    gh pr merge "${number}" --auto --squash --match-head-commit "$1" \
        --subject "${title} (#${number})" --body "" \
        || gh pr merge "${number}" --squash --match-head-commit "$1" \
            --subject "${title} (#${number})" --body ""
}

# The open pull request is current when it was built on a main with the same
# codex-terminal files (so it can't conflict) and makes exactly this release.
# If main has moved on (another codex-terminal release, or new notes to take
# along), rebuild the branch instead.
if [[ -n "${number}" ]] \
    && git fetch --quiet --depth=2 "${remote}" "${branch}" \
    && git diff --quiet "FETCH_HEAD^" HEAD -- codex-terminal \
    && git diff --quiet FETCH_HEAD -- codex-terminal; then
    sha="$(git rev-parse FETCH_HEAD)"
    gh pr edit "${number}" --title "${title}" --body "${body}"
    if ${held}; then
        echo "#${number} is current and waiting for the owner."
        exit 0
    fi
    # A failed check is holding it. Retry: auto-merge finishes it if the retry
    # passes. A real failure just fails again.
    if ! ${auto_merge}; then
        enable_auto_merge "${sha}" || echo "Couldn't enable auto-merge on #${number} yet."
    fi
    run_id="$(gh run list --workflow build.yml --event pull_request --commit "${sha}" --status failure \
        --json databaseId --jq '.[0].databaseId // empty')"
    if [[ -n "${run_id}" ]]; then
        echo "Retrying failed jobs in Build run ${run_id} for #${number}"
        gh run rerun "${run_id}" --failed
    else
        echo "#${number} has no failed Build run to retry."
    fi
    exit 0
fi

git checkout --quiet -B "${branch}"
git add --all -- codex-terminal
git commit --quiet -m "${title}"
git push --quiet --force "${remote}" "${branch}"

if [[ -n "${number}" ]]; then
    gh pr edit "${number}" --title "${title}" --body "${body}"
else
    url="$(gh pr create --base main --head "${branch}" --title "${title}" --body "${body}")"
    number="${url##*/}"
fi
if ${held}; then
    echo "#${number} waits for the owner: other codex-terminal notes are pending."
else
    enable_auto_merge "$(git rev-parse HEAD)"
fi
