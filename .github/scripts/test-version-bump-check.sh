#!/usr/bin/env bash
# Tests version-bump-check.sh against throwaway repositories with two add-ons:
# `plain`, and `pinned`, whose Dockerfile has ARG BUILD_VERSION.
# The cases are snippets that case_ evaluates later, so they are single-quoted.
# shellcheck disable=SC2016
set -euo pipefail
unset NO_RELEASE

check="$(cd "$(dirname "$0")" && pwd)/version-bump-check.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
failures=0

# In-place edit that works with both GNU and BSD tools.
edit() {
    perl -pi -e "$1" "$2"
}

# Writes an add-on at version $2, with matching BUILD_VERSION $3 if given.
addon() {
    mkdir -p "$1/tests" "$1/translations"
    printf 'name: %s\nversion: "%s"\nslug: %s\n' "$1" "$2" "$1" > "$1/config.yaml"
    printf '# Changelog\n\n## %s\n\n- Change.\n' "$2" > "$1/CHANGELOG.md"
    printf 'FROM scratch\n' > "$1/Dockerfile"
    if [[ -n "${3:-}" ]]; then printf 'ARG BUILD_VERSION=%s\n' "$3" >> "$1/Dockerfile"; fi
    for file in run.sh README.md DOCS.md icon.png logo.png screenshot.png tests/test.sh; do
        echo "${file}" > "$1/${file}"
    done
    echo "configuration: {}" > "$1/translations/en.yaml"
}

# Releases add-on $1 as $2: version, changelog section and BUILD_VERSION.
release() {
    edit "s/^version: .*/version: \"$2\"/" "$1/config.yaml"
    edit "s/^ARG BUILD_VERSION=.*/ARG BUILD_VERSION=$2/" "$1/Dockerfile"
    edit "s/^# Changelog\$/# Changelog\n\n## $2\n\n- Change./" "$1/CHANGELOG.md"
}

# Runs one case: $1 name, $2 expected exit status, $3 text the output must
# contain, $4 a shell snippet that edits the repository, and $5 an optional
# snippet run after both commits.
case_() {
    local name="$1" want="$2" text="$3" repo="${work}/${1// /-}" out status=0
    git init -q "${repo}"
    (
        cd "${repo}"
        addon plain 1.2.3
        addon pinned 0.2.9 0.2.9
        git add -A && git -c user.name=t -c user.email=t@t commit -qm base
        eval "$4"
        git add -A && git -c user.name=t -c user.email=t@t commit -qm change --allow-empty
        eval "${5:-}"
    )
    out="$(cd "${repo}" && "${check}" HEAD^ HEAD 2>&1)" || status=$?
    if [[ "${status}" == "${want}" ]] && grep -qF -- "${text}" <<< "${out}"; then
        echo "ok: ${name}"
    else
        echo "FAIL: ${name} (exit ${status}, wanted ${want} and '${text}')"
        echo "${out}"
        failures=$((failures + 1))
    fi
}

case_ "bump present and valid" 0 "plain: releases 1.2.3 -> 1.2.4." \
    'echo change >> plain/run.sh; release plain 1.2.4'
case_ "pinned bump with matching BUILD_VERSION" 0 "pinned: releases 0.2.9 -> 0.3.0." \
    'echo change >> pinned/run.sh; release pinned 0.3.0'
case_ "0.2.9 to 0.2.10" 0 "pinned: releases 0.2.9 -> 0.2.10." \
    'echo change >> pinned/run.sh; release pinned 0.2.10'
case_ "missing bump" 1 "plain: bump version in config.yaml above 1.2.3" \
    'echo change >> plain/run.sh'
case_ "version not higher" 1 "plain: bump version in config.yaml above 1.2.3" \
    'echo change >> plain/run.sh; release plain 1.2.2'
case_ "version compared numerically" 0 "plain: releases 1.2.3 -> 1.10.0." \
    'echo change >> plain/run.sh; release plain 1.10.0'
case_ "leading zero rejected" 1 "plain: version '1.2.04' is not x.y.z." \
    'echo change >> plain/run.sh; release plain 1.2.04'
case_ "trailing comment and CRLF accepted" 0 "plain: releases 1.2.3 -> 1.2.4." \
    'echo change >> plain/run.sh; release plain 1.2.4; edit "s/^(version: .*)\$/\$1 # bumped\r/" plain/config.yaml'
case_ "missing changelog section" 1 "CHANGELOG.md's newest section must be '## 1.2.4', found '## 1.2.3'" \
    'echo change >> plain/run.sh; edit "s/^version: .*/version: \"1.2.4\"/" plain/config.yaml'
case_ "old changelog section renamed" 1 "plain: CHANGELOG.md no longer has the '## 1.2.3' section." \
    'echo change >> plain/run.sh; release plain 1.2.4; edit "s/^## 1.2.3\$/## 1.2.3-old/" plain/CHANGELOG.md'
case_ "BUILD_VERSION mismatch" 1 "pinned: Dockerfile needs exactly one 'ARG BUILD_VERSION=0.2.10', found: 0.2.9." \
    'echo change >> pinned/run.sh; release pinned 0.2.10; edit "s/^ARG BUILD_VERSION=.*/ARG BUILD_VERSION=0.2.9/" pinned/Dockerfile'
case_ "BUILD_VERSION removed" 1 "pinned: Dockerfile needs exactly one 'ARG BUILD_VERSION=0.2.10', found: none." \
    'echo change >> pinned/run.sh; release pinned 0.2.10; edit "s/^ARG BUILD_VERSION=.*\n//" pinned/Dockerfile'
case_ "stale second BUILD_VERSION" 1 "pinned: Dockerfile needs exactly one 'ARG BUILD_VERSION=0.2.10'" \
    'echo change >> pinned/run.sh; release pinned 0.2.10; echo "ARG BUILD_VERSION=0.2.9" >> pinned/Dockerfile'
case_ "docs and images only" 0 "plain: no shipped files changed." \
    'for f in README.md DOCS.md CHANGELOG.md icon.png logo.png screenshot.png; do echo more >> "plain/${f}"; done'
case_ "logo.png exempt" 0 "plain: no shipped files changed." \
    'echo more >> plain/logo.png'
case_ "screenshot.png exempt" 0 "plain: no shipped files changed." \
    'echo more >> plain/screenshot.png'
case_ "tests only" 0 "pinned: no shipped files changed." \
    'echo more >> pinned/tests/test.sh; echo new > pinned/tests/new.sh'
case_ "non-ASCII test file name" 0 "pinned: no shipped files changed." \
    'echo new > "pinned/tests/tëst ü.sh"'
case_ "translations are shipped" 1 "plain: bump version" \
    'echo "# more" >> plain/translations/en.yaml'
case_ "renamed shipped file" 1 "plain: bump version" \
    'git mv plain/run.sh plain/start.sh'
case_ "two add-ons, one missing a bump" 1 "pinned: bump version in config.yaml above 0.2.9" \
    'echo change >> plain/run.sh; release plain 1.2.4; echo change >> pinned/run.sh'
case_ "two add-ons, the bumped one still passes" 1 "plain: releases 1.2.3 -> 1.2.4." \
    'echo change >> plain/run.sh; release plain 1.2.4; echo change >> pinned/run.sh'
case_ "files outside add-ons" 0 "plain: no shipped files changed." \
    'mkdir -p .github; echo x > .github/x.yml; echo x > repository.yaml'
case_ "brand-new add-on" 0 "fresh: releases nothing -> 0.1.0." \
    'addon fresh 0.1.0'
# A git diff that can't read the base tree must fail, not pass as "no changes".
case_ "failing git diff" 128 "fatal" \
    'echo change >> plain/run.sh' \
    'rm -f ".git/objects/$(git rev-parse HEAD^:plain | sed "s|^..|&/|")"'
NO_RELEASE=true case_ "label skip" 0 "Skipped: the pull request has the no-release label." \
    'echo change >> plain/run.sh'

if [[ "${failures}" != 0 ]]; then
    echo "${failures} case(s) failed."
    exit 1
fi
echo "All cases passed."
