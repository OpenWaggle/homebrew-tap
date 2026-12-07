#!/usr/bin/env bash
# Moves Casks/openwaggle.rb to the release that OpenWaggle's install.sh installs by default
# (ADR 0078), and prints whether it changed anything.
#
# The rule is install.sh's: Stable once any Stable release is published, before that the newest
# beta or release candidate. Alpha, draft and package releases (pi-waggle-v0.2.3 and the like)
# never count, and neither does GitHub's "Latest" badge, which a package release can hold. This
# script also skips a release that has not finished uploading both DMGs and SHA256SUMS.txt, never
# moves the cask to an older version, and takes both hashes from the release's SHA256SUMS.txt.
#
# Usage: scripts/update-cask.sh [--cask <file>] [--releases-json <file>] [--sums-dir <dir>]
#   --releases-json  read the release list from a file instead of the GitHub API
#   --sums-dir       read <dir>/<tag>/SHA256SUMS.txt instead of downloading it
# Needs gh (authenticated, for example with GH_TOKEN) and jq. With GITHUB_OUTPUT set, it writes
# changed=true|false and version=<version> there.
set -euo pipefail

REPO="${OPENWAGGLE_REPO:-OpenWaggle/OpenWaggle}"
# install.sh accepts tags without the leading v; the cask's URL needs it, and every app tag has it.
STABLE_TAG='^v[0-9]+\.[0-9]+\.[0-9]+$'
PRERELEASE_TAG='^v[0-9]+\.[0-9]+\.[0-9]+-(beta|rc)\.[0-9]+$'

die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

# Copied from install.sh: x.y.z, then stable > rc > beta > alpha, then the number.
release_is_newer() {
  local candidate="$1"
  local current="$2"
  local pattern='^v?([0-9]+)\.([0-9]+)\.([0-9]+)(-(alpha|beta|rc)\.([0-9]+))?$'
  local candidate_major candidate_minor candidate_patch candidate_channel candidate_sequence
  local current_major current_minor current_patch current_channel current_sequence
  [[ "${candidate}" =~ ${pattern} ]] || return 1
  candidate_major="${BASH_REMATCH[1]}"
  candidate_minor="${BASH_REMATCH[2]}"
  candidate_patch="${BASH_REMATCH[3]}"
  candidate_channel="${BASH_REMATCH[5]:-stable}"
  candidate_sequence="${BASH_REMATCH[6]:-0}"
  [[ "${current}" =~ ${pattern} ]] || return 0
  current_major="${BASH_REMATCH[1]}"
  current_minor="${BASH_REMATCH[2]}"
  current_patch="${BASH_REMATCH[3]}"
  current_channel="${BASH_REMATCH[5]:-stable}"
  current_sequence="${BASH_REMATCH[6]:-0}"

  [[ "${candidate_major}" -gt "${current_major}" ]] && return 0
  [[ "${candidate_major}" -lt "${current_major}" ]] && return 1
  [[ "${candidate_minor}" -gt "${current_minor}" ]] && return 0
  [[ "${candidate_minor}" -lt "${current_minor}" ]] && return 1
  [[ "${candidate_patch}" -gt "${current_patch}" ]] && return 0
  [[ "${candidate_patch}" -lt "${current_patch}" ]] && return 1

  local candidate_rank current_rank
  case "${candidate_channel}" in stable) candidate_rank=3 ;; rc) candidate_rank=2 ;; beta) candidate_rank=1 ;; *) candidate_rank=0 ;; esac
  case "${current_channel}" in stable) current_rank=3 ;; rc) current_rank=2 ;; beta) current_rank=1 ;; *) current_rank=0 ;; esac
  [[ "${candidate_rank}" -gt "${current_rank}" ]] && return 0
  [[ "${candidate_rank}" -lt "${current_rank}" ]] && return 1
  [[ "${candidate_sequence}" -gt "${current_sequence}" ]]
}

# The tags of published releases, drafts left out. GitHub only shows drafts to maintainers.
published_tags() {
  jq -r '.[] | select(.draft | not) | .tag_name' "$1"
}

# install.sh's resolve_default_channel: stable once a Stable release is published, before that beta.
default_channel() {
  if grep -Eq "${STABLE_TAG}" < <(published_tags "$1")
  then
    printf '%s\n' stable
  else
    printf '%s\n' beta
  fi
}

# install.sh's release_matches_channel for the two channels a default install can get.
tag_matches_channel() {
  case "$2" in
    stable) grep -Eq "${STABLE_TAG}" <<<"$1" ;;
    beta) grep -Eq "${STABLE_TAG}|${PRERELEASE_TAG}" <<<"$1" ;;
    *) return 1 ;;
  esac
}

# Whether a release has finished uploading both DMGs and SHA256SUMS.txt. Names match whole: each
# DMG has a .blockmap whose name extends it.
release_is_complete() {
  local version="${2#v}"
  jq -e --arg tag "$2" \
    --arg arm "openwaggle-${version}-arm64.dmg" \
    --arg intel "openwaggle-${version}-x64.dmg" '
      [.[] | select(.tag_name == $tag and (.draft | not)) | .assets[] | select(.state == "uploaded") | .name]
      | . as $names | [$arm, $intel, "SHA256SUMS.txt"] | all(. as $name | $names | any(. == $name))
    ' "$1" >/dev/null
}

# The tag the cask should follow: the newest complete release on the default channel, or nothing.
select_release() {
  local releases="$1" channel tag selected=""
  channel="$(default_channel "${releases}")"
  while IFS= read -r tag
  do
    tag_matches_channel "${tag}" "${channel}" || continue
    release_is_complete "${releases}" "${tag}" || continue
    if [[ -z "${selected}" ]] || release_is_newer "${tag}" "${selected}"
    then
      selected="${tag}"
    fi
  done < <(published_tags "${releases}")
  if [[ -n "${selected}" ]]; then printf '%s\n' "${selected}"; fi
}

# Copied from install.sh: the SHA-256 that a sha256sum-format file lists for exactly this file name.
expected_checksum() {
  awk -v name="$2" '{ entry = $2; sub(/^\*/, "", entry) } entry == name { print $1; exit }' "$1"
}

cask_version() {
  sed -n 's/^  version "\(.*\)"$/\1/p' "$1"
}

# Rewrites the version and both hashes, and checks that exactly those three lines changed.
rewrite_cask() {
  local cask="$1" version="$2" arm="$3" intel="$4" updated
  updated="$(mktemp "${cask}.XXXXXX")"
  sed -E \
    -e "s/^  version \"[^\"]*\"$/  version \"${version}\"/" \
    -e "s/^(  sha256 arm: +)\"[0-9a-f]{64}\",$/\\1\"${arm}\",/" \
    -e "s/^( +intel: +)\"[0-9a-f]{64}\"$/\\1\"${intel}\"/" \
    "${cask}" >"${updated}"
  if [[ "$(cask_version "${updated}")" != "${version}" ]] ||
     [[ "$(grep -c "^  sha256 arm: *\"${arm}\",$" "${updated}")" != 1 ]] ||
     [[ "$(grep -c "^ *intel: *\"${intel}\"$" "${updated}")" != 1 ]] ||
     [[ "$(diff "${cask}" "${updated}" | grep -c '^>' || true)" -gt 3 ]]
  then
    rm -f "${updated}"
    die "${cask} does not have the version and sha256 lines this script rewrites."
  fi
  mv "${updated}" "${cask}"
}

fetch_releases() {
  gh api --paginate "repos/${REPO}/releases?per_page=100" \
    --jq '.[] | {tag_name, draft, assets: [.assets[] | {name, state}]}' | jq -s . >"$1"
}

fetch_sums() {
  gh release download "$1" --repo "${REPO}" --pattern SHA256SUMS.txt --output "$2" --clobber
}

write_output() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]
  then
    printf 'changed=%s\nversion=%s\n' "$1" "$2" >>"${GITHUB_OUTPUT}"
  fi
}

main() {
  local root cask releases="" sums_dir="" current tag version sums arm intel
  root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
  cask="${root}/Casks/openwaggle.rb"
  while [[ $# -gt 0 ]]
  do
    case "$1" in
      --cask)
        cask="$2"
        shift 2
        ;;
      --releases-json)
        releases="$2"
        shift 2
        ;;
      --sums-dir)
        sums_dir="$2"
        shift 2
        ;;
      *) die "Unknown option: $1" ;;
    esac
  done

  current="$(cask_version "${cask}")"
  [[ -n "${current}" ]] || die "${cask} has no version line."
  SCRATCH="$(mktemp -d)"
  trap 'rm -rf "${SCRATCH}"' EXIT
  if [[ -z "${releases}" ]]
  then
    releases="${SCRATCH}/releases.json"
    fetch_releases "${releases}"
  fi

  tag="$(select_release "${releases}")"
  if [[ -z "${tag}" ]]
  then
    printf 'No complete release on the %s channel yet; the cask stays at %s.\n' \
      "$(default_channel "${releases}")" "${current}"
    write_output false "${current}"
    return 0
  fi
  version="${tag#v}"
  if release_is_newer "${current}" "${version}"
  then
    printf 'The newest complete release, %s, is older than the cask'"'"'s %s, so the cask stays.\n' \
      "${version}" "${current}"
    write_output false "${current}"
    return 0
  fi

  if [[ -n "${sums_dir}" ]]
  then
    sums="${sums_dir}/${tag}/SHA256SUMS.txt"
  else
    sums="${SCRATCH}/SHA256SUMS.txt"
    fetch_sums "${tag}" "${sums}"
  fi
  arm="$(expected_checksum "${sums}" "openwaggle-${version}-arm64.dmg")"
  intel="$(expected_checksum "${sums}" "openwaggle-${version}-x64.dmg")"
  [[ "${arm}" =~ ^[0-9a-f]{64}$ ]] || die "SHA256SUMS.txt of ${tag} lists no SHA-256 for openwaggle-${version}-arm64.dmg."
  [[ "${intel}" =~ ^[0-9a-f]{64}$ ]] || die "SHA256SUMS.txt of ${tag} lists no SHA-256 for openwaggle-${version}-x64.dmg."

  cp "${cask}" "${SCRATCH}/before.rb"
  rewrite_cask "${cask}" "${version}" "${arm}" "${intel}"
  if cmp -s "${SCRATCH}/before.rb" "${cask}"
  then
    printf 'Unchanged: the cask is at %s with the hashes SHA256SUMS.txt lists.\n' "${version}"
    write_output false "${version}"
  elif [[ "${current}" = "${version}" ]]
  then
    printf 'Changed: the hashes of %s now match its SHA256SUMS.txt.\n' "${version}"
    write_output true "${version}"
  else
    printf 'Changed: %s -> %s.\n' "${current}" "${version}"
    write_output true "${version}"
  fi
}

if [[ "${BASH_SOURCE[0]}" = "$0" ]]
then
  main "$@"
fi
