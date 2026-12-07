#!/bin/bash
# Tests the uninstall check that Casks/openwaggle.rb writes with `generated_script`. The script is
# taken from the cask, then run against a fake OpenWaggle.app whose CLI answers as each case needs,
# with the stubs in tests/stubs/bin on PATH. macOS only: it uses plutil and PlistBuddy.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=tests/lib.sh
source "${ROOT}/tests/lib.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/uninstall-check-test.XXXXXX")"
DUMMIES=()
cleanup()
{
  local pid
  for pid in "${DUMMIES[@]+"${DUMMIES[@]}"}"; do kill -KILL "${pid}" 2>/dev/null || true; done
  rm -rf "${WORK}"
}
trap cleanup EXIT

SCRIPT="${WORK}/openwaggle-uninstall-check"
generated_script openwaggle-uninstall-check >"${SCRIPT}" || exit 1
if command -v shellcheck >/dev/null 2>&1
then
  shellcheck --shell=bash "${SCRIPT}" "${ROOT}"/tests/stubs/bin/* "${ROOT}/tests/stubs/fake-openwaggle" || exit 1
fi

FAILURES=0
CASE=""
pass() { printf 'ok   %s\n' "${CASE}"; }
fail()
{
  printf 'FAIL %s: %s\n' "${CASE}" "$1"
  printf '  stdout: %s\n' "$(cat "${STATE}/stdout")"
  printf '  stderr: %s\n' "$(cat "${STATE}/stderr")"
  printf '  calls:  %s\n' "$(tr '\n' '|' <"${STATE}/calls.log" 2>/dev/null)"
  FAILURES=$((FAILURES + 1))
}

# --- Stubs: tests/stubs/bin goes first on PATH -------------------------------------------------
BIN="${ROOT}/tests/stubs/bin"
FAKE_CLI="${ROOT}/tests/stubs/fake-openwaggle"

# --- Case setup ----------------------------------------------------------------------------------
# new_case <name> <installed version> [tap version]
new_case()
{
  CASE="$1"
  STATE="${WORK}/cases/$(printf '%s' "$1" | tr -c 'a-zA-Z0-9' '-')"
  BUNDLE="${STATE}/Applications/OpenWaggle.app"
  mkdir -p "${BUNDLE}/Contents/MacOS" "${STATE}/lib/Taps/openwaggle/homebrew-tap/Casks" "${STATE}/tmp"
  plutil -create xml1 "${BUNDLE}/Contents/Info.plist"
  plutil -insert CFBundleShortVersionString -string "$2" "${BUNDLE}/Contents/Info.plist"
  cp "${FAKE_CLI}" "${BUNDLE}/Contents/MacOS/OpenWaggle"
  chmod +x "${BUNDLE}/Contents/MacOS/OpenWaggle"
  printf 'cask "openwaggle" do\n  version "%s"\nend\n' "${3:-1.0.0-beta.52}" \
    >"${STATE}/lib/Taps/openwaggle/homebrew-tap/Casks/openwaggle.rb"
  : >"${STATE}/calls.log"
  BREW_ARGS="/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby -W1 /opt/homebrew/Library/Homebrew/brew.rb uninstall --cask openwaggle"
  status_json not-running
}

brew_command_is()
{
  BREW_ARGS="/opt/homebrew/Library/Homebrew/vendor/portable-ruby/current/bin/ruby -W1 /opt/homebrew/Library/Homebrew/brew.rb $1 --cask openwaggle"
}

# status_json <host state> [runs JSON array] [blocking runs]
status_json()
{
  local host="{\"state\": \"$1\"}" runs="${2:-[]}"
  [[ "$1" == running ]] && host='{"state": "running", "hostInstanceId": "h", "protocolRevision": 3}'
  [[ "$1" == upgrade-pending ]] && host="{\"state\": \"upgrade-pending\", \"hostInstanceId\": \"h\", \"blockingRuns\": ${3:-0}}"
  if [[ "$1" == not-running ]]
  then
    printf '{"schemaVersion": 1, "type": "response", "command": "status", "result": {"version": "x", "host": %s}}\n' \
      "${host}" >"${STATE}/status.out"
  else
    printf '{"schemaVersion": 1, "type": "response", "command": "status", "result": {"version": "x", "host": %s, "activeRuns": %s}}\n' \
      "${host}" "${runs}" >"${STATE}/status.out"
  fi
}

answer()
{ # answer <key> <exit status> [stdout]
  printf '%s\n' "$2" >"${STATE}/$1.exit"
  [[ $# -ge 3 ]] && printf '%s\n' "$3" >"${STATE}/$1.out"
  return 0
}

# window [Foreground|UIElement] [ignore-term]: a live process LaunchServices lists for the bundle.
window()
{
  local pid
  if [[ "${2:-}" == ignore-term ]]
  then
    /bin/bash -c 'trap "" TERM; exec /bin/sleep 300' &
  else
    /bin/sleep 300 &
  fi
  pid=$!
  disown "${pid}"
  DUMMIES+=("${pid}")
  printf '%s %s %s\n' "${pid}" "${1:-Foreground}" "${BUNDLE}" >>"${STATE}/apps"
  LAST_PID="${pid}"
}

run_check()
{
  (cd / && env -i HOME="${STATE}" PATH="${BIN}:/usr/bin:/bin:/usr/sbin:/sbin" TMPDIR="${STATE}/tmp" \
    HOMEBREW_LIBRARY="${STATE}/lib" STATE="${STATE}" BREW_ARGS="${BREW_ARGS}" \
    /bin/bash "${SCRIPT}" "${BUNDLE}") <<<"input the CLI must not see" >"${STATE}/stdout" 2>"${STATE}/stderr"
  EXIT=$?
}

calls() { tr '\n' '|' <"${STATE}/calls.log"; }
expect_exit() { [[ "${EXIT}" == "$1" ]] || {
  fail "exit ${EXIT}, expected $1"
  return 1
}; }
expect_calls() { [[ "$(calls)" == "$1" ]] || {
  fail "calls '$(calls)', expected '$1'"
  return 1
}; }
expect_stderr() { grep -Fq -- "$1" "${STATE}/stderr" || {
  fail "stderr lacks: $1"
  return 1
}; }
expect_stdout() { grep -Fq -- "$1" "${STATE}/stdout" || {
  fail "stdout lacks: $1"
  return 1
}; }
expect_alive() { kill -0 "$1" 2>/dev/null || {
  fail "process $1 was stopped"
  return 1
}; }
expect_dead()
{
  local tries
  for ((tries = 0; tries < 50; tries++))
  do
    kill -0 "$1" 2>/dev/null || return 0
    /bin/sleep 0.05
  done
  fail "process $1 still runs"
  return 1
}

STOP_IF_IDLE="host stop --update --if-idle"

# --- Cases ---------------------------------------------------------------------------------------
new_case "no app: nothing runs" 1.0.0-beta.52
rm -f "${BUNDLE}/Contents/MacOS/OpenWaggle"
run_check
expect_exit 0 && expect_calls "" && pass

new_case "uninstall, idle, no window: status then --if-idle stop" 1.0.0-beta.52
run_check
expect_exit 0 && expect_calls "status --json|${STOP_IF_IDLE}|" && expect_stdout "Stopping the OpenWaggle Session Host" && pass

new_case "uninstall keeps working when the app is newer than the tap" 1.0.0-beta.60 1.0.0-beta.52
run_check
expect_exit 0 && expect_calls "status --json|${STOP_IF_IDLE}|" && pass

for command in reinstall upgrade install
do
  new_case "${command} refuses a downgrade before anything runs" 1.0.0-beta.60 1.0.0-beta.52
  brew_command_is "${command}"
  window Foreground
  run_check
  expect_exit 1 && expect_calls "" && expect_alive "${LAST_PID}" &&
    expect_stderr "OpenWaggle 1.0.0-beta.60 is installed, which is newer than 1.0.0-beta.52, the version Homebrew would install." &&
    expect_stderr "\`openwaggle update\`" && expect_stderr "Homebrew left OpenWaggle as it was." && pass
done

# install.sh's order: x.y.z, then stable > rc > beta > alpha, then the number (not the text).
while read -r installed target expected
do
  new_case "upgrade from ${installed} to ${target}: exit ${expected}" "${installed}" "${target}"
  brew_command_is upgrade
  run_check
  expect_exit "${expected}" && pass
done <<'PAIRS'
1.0.0-beta.10 1.0.0-beta.9 1
1.0.0-beta.9 1.0.0-beta.10 0
1.0.0-beta.52 1.0.0-beta.52 0
1.0.0-rc.1 1.0.0-beta.60 1
1.0.0 1.0.0-rc.3 1
1.0.0-rc.3 1.0.0 0
1.0.0-alpha.90 1.0.0-beta.1 0
1.0.0-beta.1 1.0.0-alpha.90 1
1.0.1-alpha.1 1.0.0 1
2.0.0-beta.1 1.9.9 1
1.10.0 1.9.0 1
PAIRS

new_case "upgrade warns and goes on when it cannot read the tap's version" 1.0.0-beta.60
brew_command_is upgrade
rm -f "${STATE}/lib/Taps/openwaggle/homebrew-tap/Casks/openwaggle.rb"
run_check
expect_exit 0 && expect_stdout "the downgrade check was skipped" && pass

new_case "active runs: refuse, name them, quit and stop nothing" 1.0.0-beta.52
status_json running '[{"sessionId": "s-1", "runId": "r-1", "title": "Fix the login bug", "model": "m", "startedAt": 1}, {"sessionId": "s-2", "runId": null, "title": null, "model": "m", "startedAt": 2}]'
window Foreground
run_check
expect_exit 1 && expect_calls "status --json|" && expect_alive "${LAST_PID}" &&
  expect_stderr "OpenWaggle has 2 agent runs active:" && expect_stderr "  Fix the login bug (session s-1)" &&
  expect_stderr "  Untitled session (session s-2)" && expect_stderr "Finish or stop them in OpenWaggle, then run brew again." && pass

new_case "one active run reads in the singular" 1.0.0-beta.52
status_json running '[{"sessionId": "s-1", "title": "Only one", "model": "m", "startedAt": 1}]'
run_check
expect_exit 1 && expect_stderr "OpenWaggle has 1 agent run active:" && pass

new_case "running Host without runs goes on" 1.0.0-beta.52
status_json running '[]'
run_check
expect_exit 0 && expect_calls "status --json|${STOP_IF_IDLE}|" && pass

new_case "an older Host finishing runs: refuse" 1.0.0-beta.52
status_json upgrade-pending '[]' 2
run_check
expect_exit 1 && expect_calls "status --json|" && expect_stderr "An older OpenWaggle Session Host is still finishing 2 agent runs." && pass

new_case "status fails: warn, the --if-idle stop still guards" 1.0.0-beta.52
answer status 8 '{"schemaVersion":1,"type":"error"}'
run_check
expect_exit 0 && expect_calls "status --json|${STOP_IF_IDLE}|" && expect_stdout "Could not check OpenWaggle for active agent runs (status 8)" && pass

new_case "status hangs: it is stopped, brew is not held" 1.0.0-beta.52
touch "${STATE}/status.hang"
run_check
expect_exit 0 && expect_stdout "did not answer in 60 seconds" && expect_calls "status --json|${STOP_IF_IDLE}|" && pass

new_case "window open: SIGTERM, then the Host stops" 1.0.0-beta.52
window Foreground
WINDOW="${LAST_PID}"
window UIElement
HOST="${LAST_PID}"
run_check
expect_exit 0 && expect_dead "${WINDOW}" && expect_alive "${HOST}" && expect_stdout "Quitting OpenWaggle" &&
  expect_calls "status --json|${STOP_IF_IDLE}|" && pass

new_case "a window from another bundle path is left alone" 1.0.0-beta.52
/bin/sleep 300 &
OTHER=$!
disown "${OTHER}"
DUMMIES+=("${OTHER}")
mkdir -p "${STATE}/Elsewhere/OpenWaggle.app"
printf '%s Foreground %s\n' "${OTHER}" "${STATE}/Elsewhere/OpenWaggle.app" >>"${STATE}/apps"
run_check
expect_exit 0 && expect_alive "${OTHER}" && pass

new_case "window ignores SIGTERM: refuse before the Host stop" 1.0.0-beta.52
window Foreground ignore-term
run_check
expect_exit 1 && expect_calls "status --json|" && expect_stderr "OpenWaggle is still running. Quit it, then run brew again." && pass

new_case "brew inside OpenWaggle, by executable path: refuse" 1.0.0-beta.52
window Foreground
WINDOW="${LAST_PID}"
printf '7001\n' >"${STATE}/ps_parent"
printf '7001 7002 /bin/zsh\n7002 1 %s/Contents/MacOS/OpenWaggle\n' "${BUNDLE}" >"${STATE}/ps_table"
run_check
expect_exit 1 && expect_alive "${WINDOW}" && expect_calls "status --json|" &&
  expect_stderr "brew is running inside OpenWaggle" && expect_stderr "Run brew from another terminal app." && pass

new_case "brew inside OpenWaggle, by LaunchServices pid with another argv[0]: refuse" 1.0.0-beta.52
window Foreground
WINDOW="${LAST_PID}"
printf '7001\n' >"${STATE}/ps_parent"
printf '7001 %s /bin/zsh\n%s 1 renamed\n' "${WINDOW}" "${WINDOW}" >"${STATE}/ps_table"
run_check
expect_exit 1 && expect_alive "${WINDOW}" && expect_stderr "brew is running inside OpenWaggle" && pass

new_case "brew in another terminal: go on" 1.0.0-beta.52
printf '7001\n' >"${STATE}/ps_parent"
printf '7001 7002 /bin/zsh\n7002 1 /System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal\n' >"${STATE}/ps_table"
run_check
expect_exit 0 && pass

new_case "--if-idle unknown (exit 2): falls back to host stop --update" 1.0.0-beta.52
answer if-idle 2
run_check
expect_exit 0 && expect_calls "status --json|${STOP_IF_IDLE}|host stop --update|" && pass

new_case "--update unknown too (before beta.10): plain stop that waits 20 s" 1.0.0-beta.9
answer if-idle 2
answer update 2
run_check
expect_exit 0 && expect_calls "status --json|${STOP_IF_IDLE}|host stop --update|host stop --wait --timeout-ms 20000|" && pass

new_case "stop exit 6: refuse with the CLI's message, reopen the window" 1.0.0-beta.52
window Foreground
answer if-idle 6 "2 agent runs are still working, so the Session Host keeps running."
run_check
expect_exit 1 && expect_calls "status --json|${STOP_IF_IDLE}|open ${BUNDLE}|" &&
  expect_stderr "2 agent runs are still working, so the Session Host keeps running." &&
  expect_stderr "Run brew again once that is resolved." && pass

new_case "stop exit 6 with no window to reopen" 1.0.0-beta.52
answer if-idle 6 "OpenWaggle is open, so it keeps its Session Host."
run_check
expect_exit 1 && expect_calls "status --json|${STOP_IF_IDLE}|" && pass

new_case "stop exit 7: warn and go on" 1.0.0-beta.52
answer if-idle 7 "Session Host is still stopping; restart OpenWaggle after the update."
run_check
expect_exit 0 && expect_stdout "still stopping" && pass

new_case "stop exit 1: warn and go on" 1.0.0-beta.52
answer if-idle 1 "The Session Host did not accept the update stop; it keeps running."
run_check
expect_exit 0 && expect_stdout "Could not stop the OpenWaggle Session Host (status 1)" &&
  expect_stdout "did not accept the update stop" && pass

new_case "older CLI hangs asking about runs: stopped, refuse, reopen" 1.0.0-beta.52
window Foreground
answer if-idle 2
touch "${STATE}/update.hang"
run_check
expect_exit 1 && expect_calls "status --json|${STOP_IF_IDLE}|host stop --update|open ${BUNDLE}|" &&
  expect_stderr "did not stop its Session Host within 90 seconds" && pass

new_case "0.x app: no CLI call, the window still quits" 0.4.0-alpha.10
window Foreground
WINDOW="${LAST_PID}"
run_check
expect_exit 0 && expect_calls "" && expect_dead "${WINDOW}" && expect_stdout "cannot stop its Session Host" && pass

new_case "unknown version: no CLI call" ""
run_check
expect_exit 0 && expect_calls "" && expect_stdout "of an unknown version" && pass

if [[ "${FAILURES}" -gt 0 ]]
then
  printf '%s failed\n' "${FAILURES}"
  exit 1
fi
echo "All uninstall check tests passed."
