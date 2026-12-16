#!/usr/bin/env bash
# Fails if a pull request changes what an add-on ships without releasing it.
# Usage: version-bump-check.sh <base> [<head>]
#
# An add-on is any top-level directory with a config.yaml, as Supervisor sees
# them. For each one whose shipped files differ between <base> and <head>,
# <head> must have a valid `version` higher than <base>'s, a CHANGELOG.md whose
# newest `## ` section is that version, and a Dockerfile `ARG BUILD_VERSION=`
# equal to it if it has one (codex-terminal does). Not shipped: tests/ and the
# README.md, DOCS.md, CHANGELOG.md, icon.png and logo.png that Supervisor reads
# from the repository. With NO_RELEASE=true (the pull request's `no-release`
# label), the check is skipped.
set -euo pipefail

base="$1"
head="${2:-HEAD}"

if [[ "${NO_RELEASE:-false}" == true ]]; then
    echo "Skipped: the pull request has the no-release label."
    exit 0
fi

git rev-parse --verify -q "${base}^{commit}" > /dev/null
git rev-parse --verify -q "${head}^{commit}" > /dev/null

semver='^[0-9]+\.[0-9]+\.[0-9]+$'

read_version() {
    git show "$1:$2/config.yaml" 2> /dev/null \
        | awk -F': *' '/^version:/ && !n++ { gsub(/["'\'' ]/, "", $2); print $2 }' || true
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

mapfile -t addons < <(git ls-tree --name-only "${head}" | while read -r dir; do
    if git cat-file -e "${head}:${dir}/config.yaml" 2> /dev/null; then echo "${dir}"; fi
done)

for addon in "${addons[@]}"; do
    shipped="$(git diff --no-renames --name-only "${base}" "${head}" -- "${addon}" \
        | grep -Ev "^${addon}/(tests/.*|README\.md|DOCS\.md|CHANGELOG\.md|icon\.png|logo\.png)$" || true)"
    if [[ -z "${shipped}" ]]; then
        echo "${addon}: no shipped files changed."
        continue
    fi
    echo "${addon}: shipped files changed:"
    echo "${shipped}"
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
    top="$(git show "${head}:${addon}/CHANGELOG.md" 2> /dev/null | awk '/^## / { print; exit }' || true)"
    if [[ "${top}" != "## ${new}" ]]; then
        fail "${addon}" "CHANGELOG.md's newest section must be '## ${new}', found '${top:-none}'."
    fi
    build="$(git show "${head}:${addon}/Dockerfile" 2> /dev/null | awk -F= '/^ARG BUILD_VERSION=/ { print $2; exit }' || true)"
    if [[ -n "${build}" && "${build}" != "${new}" ]]; then
        fail "${addon}" "Dockerfile's BUILD_VERSION ${build} doesn't match version ${new}."
    fi
    if [[ "${failed}" == "${before}" ]]; then echo "${addon}: releases ${old:-nothing} -> ${new}."; fi
done

exit $((failed > 0))
