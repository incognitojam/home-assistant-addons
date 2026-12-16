#!/usr/bin/env bash
# Tests version-bump-check.sh against throwaway repositories with two add-ons:
# `plain`, and `pinned`, whose Dockerfile has ARG BUILD_VERSION.
set -euo pipefail

check="$(cd "$(dirname "$0")" && pwd)/version-bump-check.sh"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
failures=0

# Writes an add-on at version $2, with matching BUILD_VERSION $3 if given.
addon() {
    mkdir -p "$1/tests" "$1/translations"
    printf 'name: %s\nversion: "%s"\nslug: %s\n' "$1" "$2" "$1" > "$1/config.yaml"
    printf '# Changelog\n\n## %s\n\n- Change.\n' "$2" > "$1/CHANGELOG.md"
    printf 'FROM scratch\n' > "$1/Dockerfile"
    if [[ -n "${3:-}" ]]; then printf 'ARG BUILD_VERSION=%s\n' "$3" >> "$1/Dockerfile"; fi
    echo "echo run" > "$1/run.sh"
    echo "readme" > "$1/README.md"
    echo "docs" > "$1/DOCS.md"
    echo "icon" > "$1/icon.png"
    echo "test" > "$1/tests/test.sh"
    echo "configuration: {}" > "$1/translations/en.yaml"
}

# Releases add-on $1 as $2: version, changelog section and BUILD_VERSION.
release() {
    sed -i "s/^version: .*/version: \"$2\"/" "$1/config.yaml"
    sed -i "s/^ARG BUILD_VERSION=.*/ARG BUILD_VERSION=$2/" "$1/Dockerfile"
    sed -i "s/^# Changelog$/# Changelog\n\n## $2\n\n- Change./" "$1/CHANGELOG.md"
}

# Runs one case: $1 name, $2 expected exit status (0 or 1), $3 text the output
# must contain, then a shell snippet that edits the repository.
case_() {
    local name="$1" want="$2" text="$3" edit="$4" repo="${work}/${1// /-}" out status=0
    git init -q "${repo}"
    (
        cd "${repo}"
        addon plain 1.2.3
        addon pinned 0.2.9 0.2.9
        git add -A && git -c user.name=t -c user.email=t@t commit -qm base
        eval "${edit}"
        git add -A && git -c user.name=t -c user.email=t@t commit -qm change --allow-empty
    )
    out="$(cd "${repo}" && NO_RELEASE="${NO_RELEASE:-false}" "${check}" HEAD^ HEAD 2>&1)" || status=$?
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
case_ "missing bump" 1 "plain: bump version in config.yaml above 1.2.3" \
    'echo change >> plain/run.sh'
case_ "version not higher" 1 "plain: bump version in config.yaml above 1.2.3" \
    'echo change >> plain/run.sh; release plain 1.2.2'
case_ "version compared numerically" 0 "plain: releases 1.2.3 -> 1.10.0." \
    'echo change >> plain/run.sh; release plain 1.10.0'
case_ "missing changelog section" 1 "CHANGELOG.md's newest section must be '## 1.2.4', found '## 1.2.3'" \
    'echo change >> plain/run.sh; sed -i "s/^version: .*/version: \"1.2.4\"/" plain/config.yaml'
case_ "BUILD_VERSION mismatch" 1 "pinned: Dockerfile's BUILD_VERSION 0.2.9 doesn't match version 0.2.10" \
    'echo change >> pinned/run.sh; release pinned 0.2.10; sed -i "s/^ARG BUILD_VERSION=.*/ARG BUILD_VERSION=0.2.9/" pinned/Dockerfile'
case_ "docs-only change" 0 "plain: no shipped files changed." \
    'echo more >> plain/README.md; echo more >> plain/DOCS.md; echo more >> plain/icon.png; echo more >> plain/CHANGELOG.md'
case_ "tests-only change" 0 "pinned: no shipped files changed." \
    'echo more >> pinned/tests/test.sh; echo new > pinned/tests/new.sh'
case_ "translations are shipped" 1 "plain: bump version" \
    'echo "# more" >> plain/translations/en.yaml'
case_ "two add-ons, one missing a bump" 1 "pinned: bump version in config.yaml above 0.2.9" \
    'echo change >> plain/run.sh; release plain 1.2.4; echo change >> pinned/run.sh'
case_ "two add-ons, the bumped one still passes" 1 "plain: releases 1.2.3 -> 1.2.4." \
    'echo change >> plain/run.sh; release plain 1.2.4; echo change >> pinned/run.sh'
case_ "files outside add-ons" 0 "plain: no shipped files changed." \
    'mkdir -p .github; echo x > .github/x.yml; echo x > repository.yaml'
case_ "brand-new add-on" 0 "fresh: releases nothing -> 0.1.0." \
    'addon fresh 0.1.0'
NO_RELEASE=true case_ "label skip" 0 "Skipped: the pull request has the no-release label." \
    'echo change >> plain/run.sh'

if [[ "${failures}" != 0 ]]; then
    echo "${failures} case(s) failed."
    exit 1
fi
echo "All cases passed."
