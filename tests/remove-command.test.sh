#!/bin/bash
# Tests the zap script that Casks/openwaggle.rb writes with `generated_script`: it removes
# ~/.local/bin/openwaggle only when OpenWaggle made it, and leaves anything else there alone.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "${ROOT}/tests/lib.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/remove-command-test.XXXXXX")"
cleanup() {
  chmod -R u+w "${WORK}" 2>/dev/null
  rm -rf "${WORK}"
}
trap cleanup EXIT

SCRIPT="${WORK}/openwaggle-remove-command"
generated_script openwaggle-remove-command >"${SCRIPT}" || exit 1
if command -v shellcheck >/dev/null 2>&1
then
  shellcheck --shell=bash "${SCRIPT}" || exit 1
fi

MARKER="# Managed by OpenWaggle. Bundled CLI command."
LEGACY_MARKER="# Managed by OpenWaggle. Configure from Settings > Agent access."
FAILURES=0
CASE=""
COUNT=0

# new_case <name>: a home folder, with a space in its path, and an app whose executable is there.
new_case() {
  CASE="$1"
  COUNT=$((COUNT + 1))
  HOME_DIR="${WORK}/case ${COUNT}/home"
  COMMAND="${HOME_DIR}/.local/bin/openwaggle"
  APP_EXECUTABLE="${WORK}/case ${COUNT}/Applications/OpenWaggle.app/Contents/MacOS/OpenWaggle"
  mkdir -p "$(dirname "${COMMAND}")" "$(dirname "${APP_EXECUTABLE}")"
  printf '#!/bin/sh\n' >"${APP_EXECUTABLE}"
  chmod +x "${APP_EXECUTABLE}"
}

run_zap() {
  OUTPUT="$(cd / && env -i HOME="${HOME_DIR}" PATH="/usr/bin:/bin" /bin/bash "${SCRIPT}" 2>&1)"
  EXIT=$?
}

pass() { printf 'ok   %s\n' "${CASE}"; }
fail() {
  printf 'FAIL %s: %s\n  output: %s\n' "${CASE}" "$1" "${OUTPUT}"
  FAILURES=$((FAILURES + 1))
}

expect_removed() {
  if [[ "${EXIT}" != 0 ]]
  then
    fail "exit ${EXIT}"
  elif [[ -e "${COMMAND}" ]] || [[ -L "${COMMAND}" ]]
  then
    fail "the command is still there"
  elif [[ "${OUTPUT}" != "Removed the openwaggle command at ${COMMAND}." ]]
  then
    fail "unexpected output"
  else
    pass
  fi
}

# expect_kept [content]: the path is unchanged, and the script said nothing.
expect_kept() {
  if [[ "${EXIT}" != 0 ]]
  then
    fail "exit ${EXIT}"
  elif [[ -n "${OUTPUT}" ]]
  then
    fail "it printed something"
  elif [[ $# -gt 0 ]] && [[ "$(
       cat "${COMMAND}"
       printf x
          )" != "$1x" ]]
  then
    fail "the content changed"
  else
    pass
  fi
}

# --- What OpenWaggle made ------------------------------------------------------------------------
new_case "the command OpenWaggle writes on macOS"
printf '#!/bin/sh\n%s\nexec %s "$@"\n' "${MARKER}" "'${APP_EXECUTABLE}'" >"${COMMAND}"
chmod +x "${COMMAND}"
run_zap
expect_removed

new_case "the command with the older header"
printf '#!/bin/sh\n%s\nexec %s "$@"\n' "${LEGACY_MARKER}" "'${APP_EXECUTABLE}'" >"${COMMAND}"
run_zap
expect_removed

new_case "just the two header lines"
printf '#!/bin/sh\n%s\n' "${MARKER}" >"${COMMAND}"
run_zap
expect_removed

new_case "the older macOS symlink to the app's executable"
ln -s "${APP_EXECUTABLE}" "${COMMAND}"
run_zap
expect_removed
[[ -x "${APP_EXECUTABLE}" ]] || fail "the app's executable was removed"

new_case "the older symlink, written relative"
ln -s "../../../Applications/OpenWaggle.app/Contents/MacOS/OpenWaggle" "${COMMAND}"
[[ -x "${COMMAND}" ]] || fail "the test's relative link is wrong"
run_zap
expect_removed

# --- Anything else stays -------------------------------------------------------------------------
new_case "nothing there"
run_zap
expect_kept

new_case "the user's own program"
printf '#!/bin/sh\necho mine\n' >"${COMMAND}"
run_zap
expect_kept $'#!/bin/sh\necho mine\n'

new_case "an empty file"
: >"${COMMAND}"
run_zap
expect_kept ""

new_case "the header without the newline after it"
printf '#!/bin/sh\n%s' "${MARKER}" >"${COMMAND}"
run_zap
expect_kept "#!/bin/sh"$'\n'"${MARKER}"

new_case "the marker on a later line"
printf '#!/bin/sh\n# mine\n%s\n' "${MARKER}" >"${COMMAND}"
run_zap
expect_kept "#!/bin/sh"$'\n'"# mine"$'\n'"${MARKER}"$'\n'

new_case "the marker under another interpreter"
printf '#!/bin/bash\n%s\n' "${MARKER}" >"${COMMAND}"
run_zap
expect_kept "#!/bin/bash"$'\n'"${MARKER}"$'\n'

new_case "a longer marker"
printf '#!/bin/sh\n%s Not really.\n' "${MARKER}" >"${COMMAND}"
run_zap
expect_kept "#!/bin/sh"$'\n'"${MARKER} Not really."$'\n'

new_case "a symlink to a command file OpenWaggle wrote elsewhere"
printf '#!/bin/sh\n%s\n' "${MARKER}" >"${HOME_DIR}/elsewhere"
ln -s "${HOME_DIR}/elsewhere" "${COMMAND}"
run_zap
expect_kept && { [[ -L "${COMMAND}" ]] || fail "the link was removed"; }

new_case "a symlink to another program"
ln -s /bin/echo "${COMMAND}"
run_zap
expect_kept && { [[ -L "${COMMAND}" ]] || fail "the link was removed"; }

new_case "a symlink to an OpenWaggle.app executable that is gone"
ln -s "${WORK}/gone/OpenWaggle.app/Contents/MacOS/OpenWaggle" "${COMMAND}"
run_zap
expect_kept && { [[ -L "${COMMAND}" ]] || fail "the link was removed"; }

new_case "a symlink to a folder where the executable would be"
rm "${APP_EXECUTABLE}"
mkdir "${APP_EXECUTABLE}"
ln -s "${APP_EXECUTABLE}" "${COMMAND}"
run_zap
expect_kept && { [[ -L "${COMMAND}" ]] || fail "the link was removed"; }

new_case "a folder at the path"
mkdir "${COMMAND}"
run_zap
expect_kept && { [[ -d "${COMMAND}" ]] || fail "the folder was removed"; }

# --- Failure ---------------------------------------------------------------------------------------
new_case "a command that cannot be removed: warn, zap goes on"
printf '#!/bin/sh\n%s\n' "${MARKER}" >"${COMMAND}"
chmod a-w "$(dirname "${COMMAND}")"
run_zap
if [[ "${EXIT}" = 0 ]] && [[ -f "${COMMAND}" ]] &&
   [[ "${OUTPUT##*$'\n'}" = "Warning: Could not remove the openwaggle command at ${COMMAND}." ]]
then
  pass
else
  fail "exit ${EXIT}, expected a warning and exit 0"
fi
chmod u+w "$(dirname "${COMMAND}")"

if [[ "${FAILURES}" -gt 0 ]]
then
  printf '%s failed\n' "${FAILURES}"
  exit 1
fi
echo "All zap command tests passed."
