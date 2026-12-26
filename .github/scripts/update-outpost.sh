#!/usr/bin/env bash
# Moves the T3 Code release Outpost's image seeds new installs with to a newer
# one, with the Linux archive checksums from that release's SHA256SUMS, and
# bumps the add-on patch version. Installed servers update themselves from the
# T3 Code app, so the seed only needs to keep up loosely: the latest stable
# GitHub release is taken only once the seed is 3 or more stable releases
# behind it, or on another major or minor version. T3_RELEASE_OVERRIDE, if
# set, is taken whenever it is newer than the seed.
set -euo pipefail

addon_dir="${ADDON_DIR:-outpost}"
dockerfile="${addon_dir}/Dockerfile"
config="${addon_dir}/config.yaml"
changelog="${addon_dir}/CHANGELOG.md"
repo="pingdotgg/t3code"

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

# UPSTREAM_TOKEN is the workflow's read-only GITHUB_TOKEN, never the App
# token: it only avoids the anonymous rate limit, which GitHub-hosted runners
# share by IP address.
auth=()
if [[ -n "${UPSTREAM_TOKEN:-}" ]]; then
    auth=(-H "Authorization: Bearer ${UPSTREAM_TOKEN}")
fi
t3_release="${T3_RELEASE_OVERRIDE:-}"
if [[ -z "${t3_release}" ]]; then
    # GitHub's latest release is the stable channel; nightlies are prereleases.
    t3_release="$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/${repo}/releases/latest" | jq -r .tag_name)"
fi
t3_release="${t3_release#v}"
validate_version "T3 Code release" "${t3_release}"

current_t3_release="$(awk -F= '/^ARG T3_VERSION=/ { print $2; exit }' "${dockerfile}")"
current_addon_version="$(awk -F': *' '/^version:/ { gsub(/"/, "", $2); print $2; exit }' "${config}")"
validate_version "current T3 Code release" "${current_t3_release}"
validate_version "add-on" "${current_addon_version}"

if ! version_gt "${t3_release}" "${current_t3_release}"; then
    write_output changed false
    write_output stale true
    printf 'T3 Code %s is not newer than the seed %s\n' "${t3_release}" "${current_t3_release}"
    exit 0
fi

# How many stable releases the seed is behind, unless the release was chosen
# by hand. RELEASES_JSON (a JSON array like GitHub's list) replaces the lookup
# in tests.
if [[ -z "${T3_RELEASE_OVERRIDE:-}" ]]; then
    releases="${RELEASES_JSON:-$(curl -fsSL "${auth[@]}" "https://api.github.com/repos/${repo}/releases?per_page=100")}"
    behind=0
    # The list holds the newest 100 releases, nightlies included; a seed that
    # isn't among them is far behind.
    if ! jq -e --arg tag "v${current_t3_release}" 'any(.[]; .tag_name == $tag)' <<< "${releases}" >/dev/null; then
        behind=100
    fi
    while IFS= read -r tag; do
        tag="${tag#v}"
        [[ "${tag}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || continue
        if version_gt "${tag}" "${current_t3_release}" && ! version_gt "${tag}" "${t3_release}"; then
            behind=$((behind + 1))
        fi
    done < <(jq -r '.[] | select(.draft == false and .prerelease == false) | .tag_name' <<< "${releases}")
    if (( behind < 3 )) && [[ "${t3_release%.*}" == "${current_t3_release%.*}" ]]; then
        write_output changed false
        write_output stale false
        printf 'The seed %s is %d stable release(s) behind %s; it is bumped at 3, or on a new minor version\n' \
            "${current_t3_release}" "${behind}" "${t3_release}"
        exit 0
    fi
fi

sums="$(curl -fsSL "https://github.com/${repo}/releases/download/v${t3_release}/SHA256SUMS")"
checksum() {
    local archive="t3-${t3_release}-linux-$1.tar.gz" sum
    sum="$(awk -v f="${archive}" '$2 == f || $2 == "*" f { print $1; exit }' <<< "${sums}")"
    if [[ ! "${sum}" =~ ^[0-9a-f]{64}$ ]]; then
        printf 'No checksum for %s in the release SHA256SUMS\n' "${archive}" >&2
        exit 1
    fi
    echo "${sum}"
}
sha_arm64="$(checksum arm64)"
sha_x64="$(checksum x64)"

addon_version="$(awk -v v="${current_addon_version}" 'BEGIN { split(v, p, "."); printf "%d.%d.%d\n", p[1], p[2], p[3] + 1 }')"

perl -pi -e "s/^ARG T3_VERSION=.*/ARG T3_VERSION=${t3_release}/" "${dockerfile}"
perl -pi -e "s/^ARG T3_SHA256_ARM64=.*/ARG T3_SHA256_ARM64=${sha_arm64}/" "${dockerfile}"
perl -pi -e "s/^ARG T3_SHA256_X64=.*/ARG T3_SHA256_X64=${sha_x64}/" "${dockerfile}"
perl -pi -e "s/^version: .*/version: \"${addon_version}\"/" "${config}"

ENTRY="## ${addon_version}

### Maintenance
- New installs now start with T3 Code ${t3_release}. Installed servers keep updating from the T3 Code app as before.

" perl -0pi -e 's/\A(# Changelog\n\n)/$1$ENV{ENTRY}/' "${changelog}"

write_output changed true
write_output t3_release "${t3_release}"
write_output previous_t3_release "${current_t3_release}"
write_output addon_version "${addon_version}"
write_output previous_addon_version "${current_addon_version}"
printf 'Updated the T3 Code seed %s -> %s, add-on %s -> %s\n' \
    "${current_t3_release}" "${t3_release}" "${current_addon_version}" "${addon_version}"
