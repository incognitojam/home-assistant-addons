#!/usr/bin/env bash
# Fails if a pull request changes what an add-on ships without releasing it.
# Usage: version-bump-check.sh <base> [<head>]. NO_RELEASE=true skips it.
#
# Add-ons are top-level directories with a config.yaml. Each one whose shipped
# files changed (anything but tests/ and the docs and images below) needs a
# higher version, that version as CHANGELOG.md's newest section with the old
# one kept, and that version as its only ARG BUILD_VERSION if it has or had one.
set -euo pipefail

base="$1"
head="${2:-HEAD}"

if [[ "${NO_RELEASE:-false}" == true ]]; then
    echo "Skipped: the pull request has the no-release label."
    exit 0
fi

git rev-parse --verify -q "${base}^{commit}" > /dev/null
git rev-parse --verify -q "${head}^{commit}" > /dev/null

changed="$(mktemp)"
trap 'rm -f "${changed}"' EXIT
git -c core.quotePath=false diff -z --no-renames --name-only "${base}" "${head}" > "${changed}"

# Prints the lines of an add-on file at a commit, without CRs; nothing if absent.
lines() {
    git show "$1:$2" 2> /dev/null | tr -d '\r' || true
}

read_version() {
    lines "$1" "$2/config.yaml" | awk '/^version:/ && !n++ {
        sub(/^version:[ \t]*/, ""); sub(/[ \t]+#.*$/, ""); gsub(/["'\'' \t]/, ""); print
    }'
}

version_gt() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        split(a, x, "."); split(b, y, ".")
        for (i = 1; i <= 3; i++) if (x[i] != y[i]) exit !(x[i] + 0 > y[i] + 0)
        exit 1
    }'
}

failed=0
fail() {
    echo "::error file=$1/config.yaml::$1: $2"
    failed=$((failed + 1))
}

semver='^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'
exempt='^(tests/.*|README\.md|DOCS\.md|CHANGELOG\.md|icon\.png|logo\.png|screenshot\.png)$'

for addon in $(git ls-tree --name-only "${head}"); do
    git cat-file -e "${head}:${addon}/config.yaml" 2> /dev/null || continue
    shipped=""
    while IFS= read -r -d '' file; do
        if [[ "${file}" == "${addon}/"* && ! "${file#"${addon}"/}" =~ ${exempt} ]]; then
            shipped+="  ${file}"$'\n'
        fi
    done < "${changed}"
    if [[ -z "${shipped}" ]]; then
        echo "${addon}: no shipped files changed."
        continue
    fi
    printf '%s: shipped files changed:\n%s' "${addon}" "${shipped}"
    before="${failed}"

    new="$(read_version "${head}" "${addon}")"
    old="$(read_version "${base}" "${addon}")"
    if [[ ! "${new}" =~ ${semver} ]]; then
        fail "${addon}" "version '${new}' is not x.y.z."
        continue
    fi
    # A brand-new add-on has no base version to compare with.
    if [[ -n "${old}" ]] && ! version_gt "${new}" "${old}"; then
        fail "${addon}" "bump version in config.yaml above ${old} to release these changes (or add the no-release label)."
    fi
    headings="$(lines "${head}" "${addon}/CHANGELOG.md" | awk '/^## / { print }')"
    if [[ "${headings%%$'\n'*}" != "## ${new}" ]]; then
        fail "${addon}" "CHANGELOG.md's newest section must be '## ${new}', found '${headings%%$'\n'*}'."
    fi
    if [[ -n "${old}" && $'\n'"${headings}"$'\n' != *$'\n'"## ${old}"$'\n'* ]]; then
        fail "${addon}" "CHANGELOG.md no longer has the '## ${old}' section."
    fi
    builds="$(lines "${head}" "${addon}/Dockerfile" | awk -F= '/^ARG BUILD_VERSION=/ { print $2 }')"
    had_build="$(lines "${base}" "${addon}/Dockerfile" | awk '/^ARG BUILD_VERSION=/ { print "yes" }')"
    if [[ -n "${builds}${had_build}" && "${builds}" != "${new}" ]]; then
        fail "${addon}" "Dockerfile needs exactly one 'ARG BUILD_VERSION=${new}', found: ${builds:-none}."
    fi
    if [[ "${failed}" == "${before}" ]]; then echo "${addon}: releases ${old:-nothing} -> ${new}."; fi
done

exit $((failed > 0))
