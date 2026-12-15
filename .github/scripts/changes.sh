#!/usr/bin/env bash
# Change notes: how a pull request describes a change users will get, and how a
# release turns the pending notes into a version bump and a changelog section.
#
# A note is <add-on>/changes/<any-name>.md, for example
# claude-terminal/changes/keep-final-screen.md:
#
#   ---
#   bump: patch
#   type: fix
#   ---
#   - **Keep the final screen**: Exiting Claude now leaves its output visible.
#
# bump is patch, minor or major. type picks the changelog heading (see
# heading() below). The body is the changelog text, as one or more "- " items.
#
# Usage:
#   changes.sh addons            List the add-on directories.
#   changes.sh check [<add-on>]  Validate notes and release files, for every
#                                add-on or one; exit 1 with errors.
#   changes.sh pending <add-on>  List the add-on's notes.
#   changes.sh release <add-on>  Apply its notes: bump config.yaml (and
#                                Dockerfile BUILD_VERSION if present), add the
#                                changelog section, delete the notes. Prints
#                                the new version.
#   changes.sh section <add-on>  Print the newest changelog section.
#   changes.sh unpublished <add-on>
#                                Exit 1 if the add-on's current version already
#                                has an image (needs the registry).
#   changes.sh guard <base>      Fail if base..HEAD releases an add-on without a
#                                new, unpublished version and matching changelog
#                                section (needs the registry).
#   changes.sh review <base>     Warn about pull request changes (base..HEAD)
#                                that ship to users without a note. Never fails.
# shellcheck disable=SC2016 # backticks in strings are Markdown
set -euo pipefail

if ((BASH_VERSINFO[0] < 4)); then
    echo "changes.sh needs bash 4 or newer (on macOS: brew install bash)." >&2
    exit 1
fi

cd "$(git rev-parse --show-toplevel)"

bumps=(patch minor major)
# Changelog order within a release.
types=(security removed feature improvement fix docs maintenance)

heading() {
    local addon="$1" type="$2"
    # claude-terminal's changelog has always used emoji headings; keep it
    # consistent. Every other add-on uses plain headings.
    if [[ "${addon}" == claude-terminal ]]; then
        case "${type}" in
            security) echo "🔒 Security" ;;
            removed) echo "🗑️ Removed" ;;
            feature) echo "✨ New Features" ;;
            improvement) echo "🛠️ Improvements" ;;
            fix) echo "🐛 Bug Fixes" ;;
            docs) echo "📚 Documentation" ;;
            maintenance) echo "🧹 Maintenance" ;;
        esac
    else
        case "${type}" in
            security) echo "Security" ;;
            removed) echo "Removed" ;;
            feature) echo "New Features" ;;
            improvement) echo "Improvements" ;;
            fix) echo "Fixes" ;;
            docs) echo "Documentation" ;;
            maintenance) echo "Maintenance" ;;
        esac
    fi
}

example() {
    cat >&2 << 'EOF'

A change note is <add-on>/changes/<any-name>.md and looks like this:

---
bump: patch
type: fix
---
- **Short title**: What changed, written for Home Assistant users.

bump: patch, minor or major
type: security, removed, feature, improvement, fix, docs or maintenance
EOF
}

in_list() {
    local needle="$1" item
    shift
    for item in "$@"; do
        [[ "${item}" == "${needle}" ]] && return 0
    done
    return 1
}

errors=0
error() {
    errors=$((errors + 1))
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
        echo "::error file=$1::$2"
    else
        printf '%s: %s\n' "$1" "$2" >&2
    fi
}

warn() {
    if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
        echo "::warning file=$1::$2"
        if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
            printf -- '- ⚠️ `%s`: %s\n' "$1" "$2" >> "${GITHUB_STEP_SUMMARY}"
        fi
    else
        printf 'warning: %s: %s\n' "$1" "$2" >&2
    fi
}

# An add-on is a top-level directory with a config.yaml that has a slug and a
# Dockerfile next to it.
addons() {
    local config dir
    for config in */config.yaml; do
        dir="${config%/config.yaml}"
        if [[ -f "${dir}/Dockerfile" ]] && grep -q '^slug:' "${config}"; then
            echo "${dir}"
        fi
    done
}

pending() {
    local file
    # Hidden files too (".x.md", "..x.md"), and broken symlinks, so check
    # reports them rather than silently ignoring them.
    for file in "$1"/changes/* "$1"/changes/.[!.]* "$1"/changes/..?*; do
        [[ -e "${file}" || -L "${file}" ]] && echo "${file}"
    done
    return 0
}

version_of() {
    awk -F': *' '/^version:/ { gsub(/"/, "", $2); print $2; exit }'
}

read_version() {
    version_of < "$1/config.yaml"
}

version_gt() {
    awk -v a="$1" -v b="$2" 'BEGIN {
        split(a, av, "."); split(b, bv, ".")
        for (i = 1; i <= 3; i++) {
            if (av[i] + 0 > bv[i] + 0) exit 0
            if (av[i] + 0 < bv[i] + 0) exit 1
        }
        exit 1
    }'
}

# Release files every add-on needs before notes can be applied to it. Returns 1
# after reporting each problem.
check_release_files() {
    local addon="$1" before="${errors}" version workflow=.github/workflows/build.yml
    version="$(read_version "${addon}")"
    # Exactly the form release rewrites, so check and release agree.
    if [[ ! "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] \
        || [[ "$(grep -Ec '^version: "?[0-9]+\.[0-9]+\.[0-9]+"?$' "${addon}/config.yaml")" != 1 ]] \
        || [[ "$(grep -c '^version:' "${addon}/config.yaml")" != 1 ]]; then
        error "${addon}/config.yaml" "Needs exactly one 'version: \"x.y.z\"' line; found version '${version}'."
    fi
    if grep -q '^ARG BUILD_VERSION=' "${addon}/Dockerfile" \
        && ! grep -qx "ARG BUILD_VERSION=${version}" "${addon}/Dockerfile"; then
        error "${addon}/Dockerfile" "ARG BUILD_VERSION does not match config.yaml's version ${version}."
    fi
    if [[ ! -f "${addon}/CHANGELOG.md" ]] || ! perl -0ne 'exit(/\A# Changelog\n\n/ ? 0 : 1)' "${addon}/CHANGELOG.md"; then
        error "${addon}/CHANGELOG.md" "Must start with a '# Changelog' line and a blank line; releases insert their section after them."
    fi
    # build.yml lists add-ons by hand. One missing there would get release pull
    # requests whose merge publishes nothing.
    if ! grep -Eq "^ +for addon in (.* )?${addon}[ ;]" "${workflow}" \
        || ! grep -q "select(.addon == \"${addon}\")" "${workflow}" \
        || ! grep -Eq "^ +addon: ${addon}$" "${workflow}"; then
        error "${workflow}" "${addon} is not wired into build.yml (check's add-on loop and targets output, and a validate-addon.yml job), so releasing it would publish nothing."
    fi
    [[ "${errors}" -eq "${before}" ]]
}

# Parses one note into note_bump, note_type and note_body, reporting every
# problem it finds. Returns 1 if the note is invalid.
parse_note() {
    local file="$1" before="${errors}" lines=() i close=-1 line key value
    local seen_bump=false seen_type=false body=() start end
    note_bump="" note_type="" note_body=""

    if [[ -L "${file}" || ! -f "${file}" ]]; then
        error "${file}" "Change notes must be regular files, not symlinks or anything else."
        return 1
    fi
    if [[ "${file}" != *.md ]]; then
        error "${file}" "Change notes must be .md files."
        return 1
    fi
    if grep -q $'\r' "${file}"; then
        error "${file}" "Uses Windows (CRLF) line endings; use LF."
        return 1
    fi
    mapfile -t lines < "${file}"
    if [[ "${#lines[@]}" -eq 0 || "${lines[0]}" != "---" ]]; then
        error "${file}" "The first line must be '---', starting the bump/type header."
        return 1
    fi
    for ((i = 1; i < ${#lines[@]}; i++)); do
        if [[ "${lines[i]}" == "---" ]]; then
            close="${i}"
            break
        fi
    done
    if [[ "${close}" -lt 0 ]]; then
        error "${file}" "The header has no closing '---' line."
        return 1
    fi

    for ((i = 1; i < close; i++)); do
        line="${lines[i]}"
        [[ -z "${line//[[:space:]]/}" ]] && continue
        if [[ ! "${line}" =~ ^([A-Za-z_]+):[[:space:]]*(.*)$ ]]; then
            error "${file}" "Line $((i + 1)) of the header is not 'key: value': ${line}"
            continue
        fi
        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"
        value="${value%"${value##*[![:space:]]}"}"
        value="${value#\"}" value="${value%\"}"
        value="${value#\'}" value="${value%\'}"
        case "${key}" in
            bump)
                if ${seen_bump}; then error "${file}" "bump is set twice."; fi
                seen_bump=true
                if in_list "${value}" "${bumps[@]}"; then
                    note_bump="${value}"
                else
                    error "${file}" "bump is '${value}'; use one of: ${bumps[*]}."
                fi
                ;;
            type)
                if ${seen_type}; then error "${file}" "type is set twice."; fi
                seen_type=true
                if in_list "${value}" "${types[@]}"; then
                    note_type="${value}"
                else
                    error "${file}" "type is '${value}'; use one of: ${types[*]}."
                fi
                ;;
            addon)
                error "${file}" "Remove 'addon:'. The add-on is the directory the note is in."
                ;;
            *)
                error "${file}" "Unknown header key '${key}'; only bump and type are allowed."
                ;;
        esac
    done
    ${seen_bump} || error "${file}" "The header is missing 'bump:' (patch, minor or major)."
    ${seen_type} || error "${file}" "The header is missing 'type:' (${types[*]})."

    # Body: drop blank lines at either end; what remains is changelog list items.
    start=$((close + 1))
    end=$((${#lines[@]} - 1))
    while [[ "${start}" -le "${end}" && -z "${lines[start]//[[:space:]]/}" ]]; do start=$((start + 1)); done
    while [[ "${end}" -ge "${start}" && -z "${lines[end]//[[:space:]]/}" ]]; do end=$((end - 1)); done
    if [[ "${start}" -gt "${end}" ]]; then
        error "${file}" "There is no changelog text after the header. Add a '- ' list item."
    else
        if [[ ! "${lines[start]}" =~ ^-\ [^[:space:]] ]]; then
            error "${file}" "The changelog text must start with a '- ' list item, not: ${lines[start]}"
        fi
        body+=("${lines[start]}")
        for ((i = start + 1; i <= end; i++)); do
            line="${lines[i]}"
            if [[ ! "${line}" =~ ^-\ [^[:space:]] && ! "${line}" =~ ^\ \ +[^[:space:]] ]]; then
                error "${file}" "Line $((i + 1)) is not a '- ' list item or an indented continuation: ${line:-<blank>}"
            fi
            body+=("${line}")
        done
        note_body="$(printf '%s\n' "${body[@]}")"
    fi

    [[ "${errors}" -eq "${before}" ]]
}

check() {
    local addon file dir known=() only=("$@")
    mapfile -t known < <(addons)
    for addon in "${only[@]}"; do
        if ! in_list "${addon}" "${known[@]}"; then
            echo "Unknown add-on: ${addon}" >&2
            return 1
        fi
    done
    for addon in "${only[@]:-${known[@]}}"; do
        check_release_files "${addon}" || true
        if [[ -e "${addon}/changes" && ! -d "${addon}/changes" ]]; then
            error "${addon}/changes" "Must be a directory of change notes."
        fi
        while IFS= read -r file; do
            if [[ -d "${file}" && ! -L "${file}" ]]; then
                error "${file}" "Put change notes directly in ${addon}/changes/, not in subdirectories."
            else
                parse_note "${file}" || true
            fi
        done < <(pending "${addon}")
    done
    # A top-level <dir>/changes/ that isn't an add-on's holds notes that would
    # never be released, for example after renaming an add-on.
    for dir in */changes; do
        [[ "${#only[@]}" -eq 0 ]] || break
        [[ -d "${dir}" && "${dir}" != config/changes ]] || continue
        if ! in_list "${dir%/changes}" "${known[@]}"; then
            error "${dir}" "${dir%/changes} is not an add-on, so these notes would never be released. Add-ons: ${known[*]}."
        fi
    done

    if [[ "${errors}" -gt 0 ]]; then
        echo "Found ${errors} problem(s) in change notes." >&2
        example
        return 1
    fi
    echo "Change notes are valid."
}

next_version() {
    awk -v v="$1" -v bump="$2" 'BEGIN {
        split(v, p, ".")
        if (bump == "major") printf "%d.0.0\n", p[1] + 1
        else if (bump == "minor") printf "%d.%d.0\n", p[1], p[2] + 1
        else printf "%d.%d.%d\n", p[1], p[2], p[3] + 1
    }'
}

release() {
    local addon="$1" notes=() known=() file bump=patch type current next entry
    local -A bodies=()
    mapfile -t known < <(addons)
    if ! in_list "${addon}" "${known[@]}"; then
        echo "Unknown add-on: ${addon}" >&2
        return 1
    fi
    mapfile -t notes < <(pending "${addon}")
    if [[ "${#notes[@]}" -eq 0 ]]; then
        echo "${addon} has no pending change notes." >&2
        return 1
    fi
    # Callers capture stdout for the version, so report problems on stderr.
    for file in "${notes[@]}"; do
        if [[ -d "${file}" ]] || ! parse_note "${file}" >&2; then
            [[ -d "${file}" ]] && error "${file}" "Unexpected directory." >&2
            example
            return 1
        fi
        case "${note_bump}" in
            major) bump=major ;;
            minor) [[ "${bump}" == major ]] || bump=minor ;;
        esac
        bodies[${note_type}]+="${note_body}"$'\n'
    done

    # Check everything before changing any file.
    check_release_files "${addon}" >&2 || return 1
    current="$(read_version "${addon}")"
    next="$(next_version "${current}" "${bump}")"

    entry="## ${next}"$'\n'
    for type in "${types[@]}"; do
        [[ -n "${bodies[${type}]:-}" ]] || continue
        entry+=$'\n'"### $(heading "${addon}" "${type}")"$'\n'"${bodies[${type}]}"
    done
    entry+=$'\n'
    # Every edit must apply, or nothing is deleted: never bump the version
    # while losing changelog text.
    perl -pi -e "s/^ARG BUILD_VERSION=.*/ARG BUILD_VERSION=${next}/" "${addon}/Dockerfile"
    ENTRY="${entry}" perl -0pi -e 's/\A(# Changelog\n\n)/$1$ENV{ENTRY}/' "${addon}/CHANGELOG.md"
    perl -pi -e "s/^version: .*/version: \"${next}\"/" "${addon}/config.yaml"
    if [[ "$(read_version "${addon}")" != "${next}" || "$(section "${addon}" | sed -n 1p)" != "## ${next}" ]]; then
        error "${addon}" "Applying the release to config.yaml or CHANGELOG.md failed; the notes were left in place." >&2
        return 1
    fi
    rm -f "${notes[@]}"
    rmdir "${addon}/changes" 2> /dev/null || true

    printf 'Released %s %s -> %s from %d note(s)\n' "${addon}" "${current}" "${next}" "${#notes[@]}" >&2
    echo "${next}"
}

section() {
    # From the first "## " heading up to the next, without trailing blank lines.
    awk '
        /^## / { if (seen) exit; seen = 1 }
        !seen { next }
        /^[[:space:]]*$/ { blanks = blanks $0 "\n"; next }
        { printf "%s%s\n", blanks, $0; blanks = "" }
    ' "$1/CHANGELOG.md"
}

# Files Supervisor reads live from the repository checkout (README, DOCS,
# CHANGELOG, icon, logo), or that never reach users, need no release.
# Everything else in an add-on directory is shipped, including translations:
# Supervisor copies an installed add-on's translations at install or update.
unshipped() {
    case "$1" in
        */changes/* | */tests/* | */README.md | */DOCS.md | */CHANGELOG.md | */icon.png | */logo.png | */screenshot.png | */.dockerignore) return 0 ;;
    esac
    return 1
}

# Exit 0 if the add-on's current version has no image for any architecture CI
# builds, 1 if one exists or the registry can't say. Add-ons without a GHCR
# image: key are built by Supervisor and have nothing to check.
unpublished() {
    local addon="$1" version image arch repository state status=0
    version="$(read_version "${addon}")"
    image="$(awk -F': *' '/^image:/ { gsub(/"/, "", $2); print $2; exit }' "${addon}/config.yaml")"
    [[ "${image}" == ghcr.io/* ]] || return 0
    for arch in amd64 aarch64; do
        repository="${image#ghcr.io/}"
        repository="${repository//\{arch\}/${arch}}"
        if ! state="$(.github/scripts/ghcr-tag-state.sh "${repository}" "${version}")"; then
            error "${addon}/config.yaml" "Couldn't check whether ghcr.io/${repository}:${version} exists."
            status=1
        elif [[ "${state}" != missing ]]; then
            error "${addon}/config.yaml" "ghcr.io/${repository}:${version} is already published. A version is never reused; main has probably moved, and the release pull request is rebuilt on the next push to main."
            status=1
        fi
    done
    return "${status}"
}

# The merge of base..HEAD releases an add-on when it changes the version, or
# when it consumes notes the way a release does: on a release/ or automation/
# branch, or together with a CHANGELOG.md change. Then the version must be
# newer than base's, unpublished, and the changelog's newest section must be
# for it; this stops a stale release branch merging over a version main
# already has. A plain pull request that deletes or renames notes (reverting a
# change with its note, say) is not a release.
#
# A release must also take every note pending in the merge: their code ships
# in this image, so a note left behind would describe it in a later release.
# CI checks the merge with the current main, so this also fails an updater
# pull request that a held note has landed under (see AGENTS.md, Releases).
guard() {
    local base="$1" head_ref="${GITHUB_HEAD_REF:-}" addon known=() head_version base_version consumed
    local before="${errors}" top releasing_branch=false left
    if [[ "${head_ref}" == release/* || "${head_ref}" == automation/* ]]; then
        releasing_branch=true
    fi
    mapfile -t known < <(addons)
    for addon in "${known[@]}"; do
        head_version="$(read_version "${addon}")"
        base_version="$(git show "${base}:${addon}/config.yaml" 2> /dev/null | version_of || true)"
        consumed="$(git diff --no-renames --diff-filter=D --name-only "${base}" HEAD -- "${addon}/changes")"
        if [[ "${head_version}" == "${base_version}" ]]; then
            [[ -n "${consumed}" ]] || continue
            if ! ${releasing_branch} && git diff --quiet "${base}" HEAD -- "${addon}/CHANGELOG.md"; then
                echo "${addon}: removes or renames change notes without releasing; fine."
                continue
            fi
            error "${addon}/config.yaml" "This consumes change notes but leaves the version at main's ${base_version}, so the release would publish nothing. Main has moved since this release was built; it is rebuilt on the next push to main."
            continue
        fi
        if [[ -n "${base_version}" ]] && ! version_gt "${head_version}" "${base_version}"; then
            error "${addon}/config.yaml" "version ${head_version} is not newer than main's ${base_version}."
        fi
        top="$(section "${addon}" | sed -n 1p)"
        if [[ "${top}" != "## ${head_version}" ]]; then
            error "${addon}/CHANGELOG.md" "The newest section is '${top}', but the version is ${head_version}. Releasing needs a '## ${head_version}' section; use a change note and the release pull request."
        fi
        left="$(pending "${addon}")"
        if [[ -n "${left}" ]]; then
            error "${addon}/changes" "This releases ${addon} ${head_version} but leaves change notes pending, so their changes would ship without their changelog entries: $(tr '\n' ' ' <<< "${left}")Main has probably gained a note since this pull request was built; it is rebuilt on the next push to main."
        fi
        unpublished "${addon}" || true
        echo "${addon}: releases ${base_version:-nothing} -> ${head_version}"
    done
    if [[ "${errors}" -gt "${before}" ]]; then
        return 1
    fi
    echo "Release guard passed."
}

review() {
    local base="$1" head_ref="${GITHUB_HEAD_REF:-}" addon known=() files=() added=() file shipped noted
    # Release and automation branches make releases; they don't need notes.
    if [[ "${head_ref}" == release/* || "${head_ref}" == automation/* ]]; then
        echo "${head_ref} is a release branch; not checking for change notes."
        return 0
    fi
    mapfile -t known < <(addons)
    mapfile -t files < <(git diff --no-renames --name-only "${base}" HEAD)
    # Only a new note counts; editing or deleting an old one doesn't cover this change.
    mapfile -t added < <(git diff --no-renames --diff-filter=A --name-only "${base}" HEAD)
    for addon in "${known[@]}"; do
        shipped=""
        for file in "${files[@]}"; do
            if [[ "${file}" == "${addon}/"* ]] && ! unshipped "${file}"; then
                shipped="${file}"
                break
            fi
        done
        # A new add-on's first version is written by hand; that's expected.
        git cat-file -e "${base}:${addon}/config.yaml" 2> /dev/null || continue
        noted=false
        for file in "${added[@]}"; do
            [[ "${file}" == "${addon}/changes/"* ]] && noted=true
        done
        if [[ -n "${shipped}" ]] && ! ${noted}; then
            warn "${shipped}" "This changes what ${addon} users get, but adds no change note. If users should see it in a release, add ${addon}/changes/<name>.md (see AGENTS.md, Releases). Internal changes need none."
        fi
        if in_list "${addon}/CHANGELOG.md" "${files[@]}" \
            || git diff "${base}" HEAD -- "${addon}/config.yaml" | grep '^[-+]version:' > /dev/null; then
            warn "${addon}/config.yaml" "Edits ${addon}'s version or CHANGELOG.md by hand. Add a change note instead; the release pull request bumps the version and writes the changelog."
        fi
    done
    return 0
}

command="${1:-}"
case "${command}" in
    addons) addons ;;
    check) check "${@:2}" ;;
    pending) pending "${2:?add-on}" ;;
    release) release "${2:?add-on}" ;;
    section) section "${2:?add-on}" ;;
    unpublished) unpublished "${2:?add-on}" ;;
    guard) guard "${2:?base revision}" ;;
    review) review "${2:?base revision}" ;;
    *)
        sed -n '2,/^# shellcheck/p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
        exit 2
        ;;
esac
