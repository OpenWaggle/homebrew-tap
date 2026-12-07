#!/usr/bin/env bash
# Tests scripts/update-cask.sh: release selection, SHA256SUMS.txt parsing and the cask rewrite,
# from fixtures, without the network. Needs jq.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FIXTURES="${ROOT}/tests/fixtures"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/update-cask-test.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT
# shellcheck source=scripts/update-cask.sh
source "${ROOT}/scripts/update-cask.sh"
set +e

FAILURES=0
check()
{ # check <name> <actual> <expected>
  if [[ "$2" == "$3" ]]
  then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$3" "$2"
    FAILURES=$((FAILURES + 1))
  fi
}

# One release as the GitHub API lists it. Flags: draft, no-arm, no-x64, no-sums, uploading
# (the x64 DMG is still being uploaded), package (a package release without DMGs).
release_json()
{
  local tag="$1" draft=false arm=uploaded x64=uploaded sums=uploaded package=false flag
  shift
  for flag in "$@"
  do
    case "${flag}" in
      draft) draft=true ;;
      no-arm) arm="" ;;
      no-x64) x64="" ;;
      no-sums) sums="" ;;
      uploading) x64=starter ;;
      package) package=true ;;
      *)
        echo "Unknown release flag: ${flag}" >&2
        exit 1
        ;;
    esac
  done
  jq -n --arg tag "${tag}" --argjson draft "${draft}" --argjson package "${package}" \
    --arg v "${tag#v}" --arg arm "${arm}" --arg x64 "${x64}" --arg sums "${sums}" '
    {tag_name: $tag, draft: $draft, assets: (if $package then [{name: "package.tgz", state: "uploaded"}] else [
      (if $arm != "" then {name: "openwaggle-\($v)-arm64.dmg", state: $arm} else empty end),
      {name: "openwaggle-\($v)-arm64.dmg.blockmap", state: "uploaded"},
      (if $x64 != "" then {name: "openwaggle-\($v)-x64.dmg", state: $x64} else empty end),
      {name: "openwaggle-\($v)-x64.dmg.blockmap", state: "uploaded"},
      {name: "openwaggle-\($v)-x86_64.AppImage", state: "uploaded"},
      (if $sums != "" then {name: "SHA256SUMS.txt", state: $sums} else empty end)
    ] end)}'
}

# Reads "tag [flags]" lines, newest first as GitHub lists them, and prints the release list.
releases()
{
  local line
  while read -r line
  do
    [[ -n "${line}" ]] || continue
    # shellcheck disable=SC2086 # the flags are separate words
    release_json ${line}
  done | jq -s .
}

selects()
{ # selects <name> <expected tag or empty>, with the releases on stdin
  local file
  file="$(mktemp "${WORK}/releases.XXXXXX")"
  releases >"${file}"
  check "$1" "$(select_release "${file}")" "$2"
}

# --- Selection: install.sh's default rule --------------------------------------------------------
selects "betas: the newest" "v1.0.0-beta.52" <<'EOF'
v1.0.0-beta.51
v1.0.0-beta.52
v1.0.0-beta.50
EOF
selects "betas compare by number, not text" "v1.0.0-beta.10" <<'EOF'
v1.0.0-beta.9
v1.0.0-beta.10
EOF
selects "a release candidate is newer than a beta of the same version" "v1.0.0-rc.1" <<'EOF'
v1.0.0-rc.1
v1.0.0-beta.60
EOF
selects "once a Stable release exists, the newest Stable, over newer betas" "v1.0.0" <<'EOF'
v1.1.0-rc.1
v1.0.1-beta.3
v1.0.0
v1.0.0-rc.2
EOF
selects "the newest Stable compares by number" "v1.0.10" <<'EOF'
v1.0.2
v1.0.10
v1.0.9
EOF
selects "drafts never count, not even to pick the channel" "v1.0.0-beta.52" <<'EOF'
v1.0.0 draft
v1.0.0-beta.60 draft
v1.0.0-beta.52
EOF
selects "alpha and package releases are ignored" "v1.0.0-beta.52" <<'EOF'
v1.0.1-alpha.3
pi-waggle-v0.2.3 package
extension-sdk-v9.9.9 package
v1.0.0-beta.52
v0.4.0-alpha.10
EOF
selects "a tag without the leading v is ignored" "v1.0.0-beta.52" <<'EOF'
1.0.0-beta.70
v1.0.0-beta.52
EOF
selects "a release still uploading its DMG is skipped" "v1.0.0-beta.52" <<'EOF'
v1.0.0-beta.53 uploading
v1.0.0-beta.52
EOF
selects "a release with only the x64 blockmap is incomplete" "v1.0.0-beta.52" <<'EOF'
v1.0.0-beta.53 no-x64
v1.0.0-beta.52
EOF
selects "a release without the arm64 DMG is incomplete" "v1.0.0-beta.52" <<'EOF'
v1.0.0-beta.53 no-arm
v1.0.0-beta.52
EOF
selects "a release without SHA256SUMS.txt is incomplete" "v1.0.0-beta.52" <<'EOF'
v1.0.0-beta.53 no-sums
v1.0.0-beta.52
EOF
selects "a first Stable still uploading: nothing yet, not a beta" "" <<'EOF'
v1.0.0 uploading
v1.0.0-beta.52
EOF
selects "no app release at all" "" <<'EOF'
pi-waggle-v0.2.3 package
EOF

# --- SHA256SUMS.txt: whole file names only -------------------------------------------------------
SUMS="${FIXTURES}/SHA256SUMS-v1.0.0-beta.52.txt"
check "checksum of the arm64 DMG" "$(expected_checksum "${SUMS}" openwaggle-1.0.0-beta.52-arm64.dmg)" \
  68073973f5f547cfb1ef98d521cef88eb76177d7de7a295b6469c34e8853c77b
check "checksum of the x64 DMG" "$(expected_checksum "${SUMS}" openwaggle-1.0.0-beta.52-x64.dmg)" \
  8df5a1545811c4706e2a649d29e0bd7d0b5d96a5b137e166a08d9ba571f228f0
check "the blockmap is a different file" "$(expected_checksum "${SUMS}" openwaggle-1.0.0-beta.52-arm64.dmg.blockmap)" \
  33bab1cd12eaa2cf9c4ff3901f9d82b8ec0add8e121bf53f2f1b68ee3a4e6c92
check "a prefix of a listed name matches nothing" "$(expected_checksum "${SUMS}" openwaggle-1.0.0-beta.5-arm64.dmg)" ""
check "a suffix of a listed name matches nothing" "$(expected_checksum "${SUMS}" arm64.dmg)" ""
printf '%s *openwaggle-2.0.0-x64.dmg\n%s  openwaggle-2.0.0-x64.dmg.blockmap\n' \
  "$(printf 'a%.0s' {1..64})" "$(printf 'b%.0s' {1..64})" >"${WORK}/binary-sums.txt"
check "a binary-mode entry (*name) matches" "$(expected_checksum "${WORK}/binary-sums.txt" openwaggle-2.0.0-x64.dmg)" \
  "$(printf 'a%.0s' {1..64})"

# --- The whole run, on a copy of the cask --------------------------------------------------------
SUMS_DIR="${WORK}/sums"
mkdir -p "${SUMS_DIR}/v1.0.0-beta.52"
cp "${SUMS}" "${SUMS_DIR}/v1.0.0-beta.52/SHA256SUMS.txt"
TODAY="${WORK}/today.json"
releases >"${TODAY}" <<'EOF'
v1.0.0-beta.53 uploading
v1.0.0-beta.52
pi-waggle-v0.2.3 package
v1.0.0-beta.51
v0.3.0-alpha.69 draft
EOF
OLD_ARM="$(printf '1%.0s' {1..64})"
OLD_INTEL="$(printf '2%.0s' {1..64})"

cask_at()
{ # cask_at <version> <arm hash> <intel hash>: a copy of the real cask at that version
  local cask
  cask="$(mktemp "${WORK}/openwaggle.XXXXXX")"
  sed -E -e "s/^  version \"[^\"]*\"$/  version \"$1\"/" \
    -e "s/^(  sha256 arm: +)\"[0-9a-f]{64}\",$/\\1\"$2\",/" \
    -e "s/^( +intel: +)\"[0-9a-f]{64}\"$/\\1\"$3\"/" "${ROOT}/Casks/openwaggle.rb" >"${cask}"
  printf '%s\n' "${cask}"
}

run_update()
{ # run_update <cask>: sets OUT, STATUS and GH_OUT
  GH_OUT="$(mktemp "${WORK}/github-output.XXXXXX")"
  OUT="$(GITHUB_OUTPUT="${GH_OUT}" bash "${ROOT}/scripts/update-cask.sh" --cask "$1" \
    --releases-json "${TODAY}" --sums-dir "${SUMS_DIR}" 2>&1)"
  STATUS=$?
}

CASK="$(cask_at 1.0.0-beta.51 "${OLD_ARM}" "${OLD_INTEL}")"
BEFORE="$(mktemp "${WORK}/before.XXXXXX")"
cp "${CASK}" "${BEFORE}"
run_update "${CASK}"
check "bump: exit status" "${STATUS}" 0
check "bump: says what changed" "${OUT}" "Changed: 1.0.0-beta.51 -> 1.0.0-beta.52."
check "bump: version" "$(cask_version "${CASK}")" "1.0.0-beta.52"
check "bump: arm64 hash" "$(grep -c '^  sha256 arm:   "68073973f5f547cfb1ef98d521cef88eb76177d7de7a295b6469c34e8853c77b",$' "${CASK}")" 1
check "bump: x64 hash" "$(grep -c '^         intel: "8df5a1545811c4706e2a649d29e0bd7d0b5d96a5b137e166a08d9ba571f228f0"$' "${CASK}")" 1
check "bump: only those three lines changed" "$(diff "${BEFORE}" "${CASK}" | grep -c '^>')" 3
check "bump: GitHub output" "$(tr '\n' ' ' <"${GH_OUT}")" "changed=true version=1.0.0-beta.52 "

run_update "${CASK}"
check "again: nothing changes" "${STATUS} ${OUT}" \
  "0 Unchanged: the cask is at 1.0.0-beta.52 with the hashes SHA256SUMS.txt lists."
check "again: GitHub output" "$(tr '\n' ' ' <"${GH_OUT}")" "changed=false version=1.0.0-beta.52 "

COMMITTED="$(mktemp "${WORK}/committed.XXXXXX")"
cp "${ROOT}/Casks/openwaggle.rb" "${COMMITTED}"
run_update "${COMMITTED}"
check "the committed cask matches these fixtures" "${STATUS} $(cmp -s "${COMMITTED}" "${ROOT}/Casks/openwaggle.rb" && echo same)" "0 same"

CASK="$(cask_at 1.0.0-beta.60 "${OLD_ARM}" "${OLD_INTEL}")"
cp "${CASK}" "${BEFORE}"
run_update "${CASK}"
check "never older: says so" "${OUT}" \
  "The newest complete release, 1.0.0-beta.52, is older than the cask's 1.0.0-beta.60, so the cask stays."
check "never older: the cask is untouched" "$(cmp -s "${BEFORE}" "${CASK}" && echo same)" same
check "never older: GitHub output" "$(tr '\n' ' ' <"${GH_OUT}")" "changed=false version=1.0.0-beta.60 "

CASK="$(cask_at 1.0.0-beta.52 "${OLD_ARM}" "${OLD_INTEL}")"
run_update "${CASK}"
check "same version, other hashes: they are corrected" "${STATUS} ${OUT}" \
  "0 Changed: the hashes of 1.0.0-beta.52 now match its SHA256SUMS.txt."

CASK="$(cask_at 1.0.0-beta.51 "${OLD_ARM}" "${OLD_INTEL}")"
cp "${CASK}" "${BEFORE}"
grep -v 'x64.dmg$' "${SUMS}" >"${SUMS_DIR}/v1.0.0-beta.52/SHA256SUMS.txt"
run_update "${CASK}"
check "a DMG missing from SHA256SUMS.txt fails" "${STATUS}" 1
check "a DMG missing from SHA256SUMS.txt: the message" "${OUT}" \
  "error: SHA256SUMS.txt of v1.0.0-beta.52 lists no SHA-256 for openwaggle-1.0.0-beta.52-x64.dmg."
check "a DMG missing from SHA256SUMS.txt: the cask is untouched" "$(cmp -s "${BEFORE}" "${CASK}" && echo same)" same
cp "${SUMS}" "${SUMS_DIR}/v1.0.0-beta.52/SHA256SUMS.txt"

CASK="$(mktemp "${WORK}/odd.XXXXXX")"
printf 'cask "openwaggle" do\n  version "1.0.0-beta.51"\n  sha256 "%s"\nend\n' "${OLD_ARM}" >"${CASK}"
cp "${CASK}" "${BEFORE}"
run_update "${CASK}"
check "a cask without both sha256 lines is refused" "${STATUS} $(cmp -s "${BEFORE}" "${CASK}" && echo same)" "1 same"

if [[ "${FAILURES}" -gt 0 ]]
then
  printf '%s failed\n' "${FAILURES}"
  exit 1
fi
echo "All update script tests passed."
