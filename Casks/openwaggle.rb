cask "openwaggle" do
  arch arm: "arm64", intel: "x64"

  version "1.0.0-beta.52"
  sha256 arm:   "68073973f5f547cfb1ef98d521cef88eb76177d7de7a295b6469c34e8853c77b",
         intel: "8df5a1545811c4706e2a649d29e0bd7d0b5d96a5b137e166a08d9ba571f228f0"

  url "https://github.com/OpenWaggle/OpenWaggle/releases/download/v#{version}/openwaggle-#{version}-#{arch}.dmg"
  name "OpenWaggle"
  desc "Desktop coding agent with multi-model support"
  homepage "https://openwaggle.ai/"

  # scripts/update-cask.sh is the only place that picks the version. It applies install.sh's
  # rule, skips releases still uploading, and never moves the cask back (ADR 0078).
  livecheck do
    skip "Updated hourly by this tap's update workflow"
  end

  auto_updates true
  depends_on macos: :ventura

  app "OpenWaggle.app"
  # OpenWaggle's checks before Homebrew removes the app, as a script run by `uninstall early_script:`.
  # Not an `uninstall_preflight` block: Homebrew 7.0 deprecated those, `brew style` rejects them,
  # and its next minor release makes them an error that stops the cask loading at all. Not
  # `uninstall_preflight_steps` either: steps run in a sandbox that hides the home folder, where the
  # Session Host's socket is, and `terminate_process` matches by name, which the window and the
  # Session Host share.
  generated_script "openwaggle-uninstall-check", content: <<~'SH'
    #!/bin/bash
    # Runs before Homebrew removes OpenWaggle.app: for `brew uninstall` (with or without --zap),
    # `brew reinstall` and `brew upgrade`. It follows install.sh, in this order: refuse a
    # downgrade, refuse while agent runs are active, quit the window, then stop the Session Host
    # (ADR 0078). To refuse, it prints why and exits 1, and brew stops before it removes anything.
    set -u

    BUNDLE_PATH="$1"
    EXECUTABLE="${BUNDLE_PATH}/Contents/MacOS/OpenWaggle"
    [ -x "${EXECUTABLE}" ] || exit 0
    PHYSICAL_BUNDLE_PATH="$(cd "${BUNDLE_PATH}" && pwd -P)"
    MAC_APP_ID="com.openwaggle.app"
    APP_QUIT_WAIT_SECONDS=30
    STATUS_TIMEOUT_SECONDS=60
    HOST_STOP_TIMEOUT_SECONDS=90
    CLI_STOP_GRACE_SECONDS=3
    LEFT_AS_IT_WAS="Homebrew left OpenWaggle as it was."
    QUIT_MAC_APP=""
    CLI_EXIT=""
    SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/openwaggle-uninstall.XXXXXX")" || exit 1
    trap 'rm -rf "${SCRATCH}"' EXIT

    info() { printf '==> %s\n' "$*"; }
    warn() { printf 'Warning: %s\n' "$*"; }

    # Stops brew with the reason, after reopening the window if this script quit it.
    refuse() {
      if [ -n "${QUIT_MAC_APP}" ]; then open "${BUNDLE_PATH}" >/dev/null 2>&1 || true; fi
      printf '%s\n' "$@" "${LEFT_AS_IT_WAS}" >&2
      exit 1
    }

    release_tag_is_supported() {
      printf '%s\n' "$1" | grep -Eq '^v?[0-9]+\.[0-9]+\.[0-9]+(-(alpha|beta|rc)\.[0-9]+)?$'
    }

    # install.sh's release_is_newer: x.y.z, then stable > rc > beta > alpha, then the number.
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

      [ "${candidate_major}" -gt "${current_major}" ] && return 0
      [ "${candidate_major}" -lt "${current_major}" ] && return 1
      [ "${candidate_minor}" -gt "${current_minor}" ] && return 0
      [ "${candidate_minor}" -lt "${current_minor}" ] && return 1
      [ "${candidate_patch}" -gt "${current_patch}" ] && return 0
      [ "${candidate_patch}" -lt "${current_patch}" ] && return 1

      local candidate_rank current_rank
      case "${candidate_channel}" in stable) candidate_rank=3 ;; rc) candidate_rank=2 ;; beta) candidate_rank=1 ;; *) candidate_rank=0 ;; esac
      case "${current_channel}" in stable) current_rank=3 ;; rc) current_rank=2 ;; beta) current_rank=1 ;; *) current_rank=0 ;; esac
      [ "${candidate_rank}" -gt "${current_rank}" ] && return 0
      [ "${candidate_rank}" -lt "${current_rank}" ] && return 1
      [ "${candidate_sequence}" -gt "${current_sequence}" ]
    }

    # The brew command this script runs under. Homebrew starts it from brew.rb's process, whose
    # first argument after brew.rb is the command, with brew.sh's aliases resolved.
    brew_command() {
      ps -ww -o args= -p "${PPID}" 2>/dev/null | sed -n 's|.*/Homebrew/brew\.rb \([^ ]*\).*|\1|p'
    }

    # The version this tap's cask installs now: what `brew upgrade` and `brew reinstall` install.
    tap_cask_version() {
      sed -n 's/^  version "\(.*\)"$/\1/p' \
        "${HOMEBREW_LIBRARY:-}/Taps/openwaggle/homebrew-tap/Casks/openwaggle.rb" 2>/dev/null | head -1
    }

    # Runs the installed CLI with stdin closed, its output in files and a deadline. Homebrew starts
    # this script in its own process group, so a command that reads the terminal is suspended and
    # would hang brew with no message. Sets CLI_EXIT to the status, or to "timeout".
    run_cli() {
      local seconds="$1" name="$2" pid ticks
      shift 2
      "${EXECUTABLE}" "$@" </dev/null >"${SCRATCH}/${name}.out" 2>"${SCRATCH}/${name}.err" &
      pid=$!
      for ((ticks = 0; ticks < seconds * 5; ticks++)); do
        kill -0 "${pid}" 2>/dev/null || break
        sleep 0.2
      done
      if kill -0 "${pid}" 2>/dev/null; then
        # A suspended command acts on SIGTERM only once it is continued.
        kill -TERM "${pid}" 2>/dev/null
        kill -CONT "${pid}" 2>/dev/null
        for ((ticks = 0; ticks < CLI_STOP_GRACE_SECONDS * 5; ticks++)); do
          kill -0 "${pid}" 2>/dev/null || break
          sleep 0.2
        done
        kill -KILL "${pid}" 2>/dev/null
        wait "${pid}" 2>/dev/null
        CLI_EXIT="timeout"
        return 0
      fi
      wait "${pid}"
      CLI_EXIT=$?
    }

    json_value() {
      plutil -extract "$2" raw -o - "$1" 2>/dev/null
    }

    runs_noun() {
      if [ "$1" = 1 ]; then printf '1 agent run'; else printf '%s agent runs' "$1"; fi
    }

    # install.sh's running_mac_gui_pids, for every process LaunchServices lists for this bundle, or
    # only those of one ApplicationType. Paths are compared physically.
    running_mac_app_pids() {
      local wanted_type="${1:-}" asn record pid type running_path physical_path
      for asn in $(lsappinfo find "bundleid=${MAC_APP_ID}" 2>/dev/null); do
        record="$(lsappinfo info -only pid,applicationtype,bundlepath "${asn}" 2>/dev/null)" || continue
        pid="$(printf '%s\n' "${record}" | sed -n 's/^"pid"=\([0-9][0-9]*\)$/\1/p')"
        type="$(printf '%s\n' "${record}" | sed -n 's/^"ApplicationType"="\(.*\)"$/\1/p')"
        running_path="$(printf '%s\n' "${record}" | sed -n 's/^"LSBundlePath"="\(.*\)"$/\1/p')"
        [ -n "${pid}" ] && [ -n "${running_path}" ] || continue
        [ -z "${wanted_type}" ] || [ "${type}" = "${wanted_type}" ] || continue
        physical_path="$(cd "${running_path}" 2>/dev/null && pwd -P)" || physical_path="${running_path}"
        [ "${physical_path}" = "${PHYSICAL_BUNDLE_PATH}" ] && printf '%s\n' "${pid}"
      done
      return 0
    }

    # Whether brew runs inside this OpenWaggle, for example in its terminal. Environment variables
    # cannot tell: brew starts with `env -i` and an allowlist. An ancestor counts when
    # LaunchServices lists its pid for this bundle, or when its executable is inside the bundle.
    # `ps` takes that path from argv[0], so neither check is enough alone.
    brew_runs_inside_openwaggle() {
      local app_pids
      app_pids=" $(running_mac_app_pids | tr '\n' ' ')"
      ps -A -o pid=,ppid=,comm= 2>/dev/null | awk -v start="$$" -v app_pids="${app_pids}" \
        -v bundle="${BUNDLE_PATH}/" -v physical="${PHYSICAL_BUNDLE_PATH}/" '
        {
          pid = $1
          ppid = $2
          sub(/^[[:space:]]*[0-9]+[[:space:]]+[0-9]+[[:space:]]+/, "")
          parent[pid] = ppid
          command[pid] = $0
        }
        END {
          for (pid = start; pid > 1 && (pid in parent) && !(pid in seen); pid = parent[pid]) {
            seen[pid] = 1
            if (index(app_pids, " " pid " ") || index(command[pid], bundle) == 1 ||
              index(command[pid], physical) == 1) exit 0
          }
          exit 1
        }'
    }

    INSTALLED_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' \
      "${BUNDLE_PATH}/Contents/Info.plist" 2>/dev/null || true)"

    # 1. Never replace the app with an older version, as install.sh's refuse_downgrade: an older
    # Session Host may not open a database a newer one has migrated. The app updates itself, so it
    # can be ahead of this tap. Homebrew 7.0.17 and later skip such an app for every `brew upgrade`,
    # but `brew reinstall` never looks at the app's version, and neither do `brew upgrade --greedy`
    # or `brew upgrade <cask>` in older Homebrew. The command and the version it would install are
    # read here because this script cannot reach Homebrew's Ruby objects. Plain `brew uninstall`
    # installs nothing afterwards, so it works with any version.
    case "$(brew_command)" in
      install | reinstall | upgrade)
        TARGET_VERSION="$(tap_cask_version)"
        if [ -z "${TARGET_VERSION}" ]; then
          warn "Could not read the OpenWaggle version Homebrew would install, so the downgrade check was skipped."
        elif release_tag_is_supported "${INSTALLED_VERSION}" && ! release_tag_is_supported "${TARGET_VERSION}"; then
          refuse "OpenWaggle cannot compare ${TARGET_VERSION} with the installed version ${INSTALLED_VERSION}."
        elif release_tag_is_supported "${INSTALLED_VERSION}" && release_is_newer "${INSTALLED_VERSION}" "${TARGET_VERSION}"; then
          refuse "OpenWaggle ${INSTALLED_VERSION} is installed, which is newer than ${TARGET_VERSION}, the version Homebrew would install." \
            "Homebrew does not downgrade OpenWaggle: an older version may not open data a newer one has already migrated." \
            "Update OpenWaggle from the app or with \`openwaggle update\` instead."
        fi
        ;;
    esac

    # Versions before 1.0.0-beta.1 have no `status` or `host` command and open their window for a
    # command they do not know, so they are never run (install.sh's installed_host_help).
    HAS_CLI=""
    case "${INSTALLED_VERSION}" in [1-9]*.*) HAS_CLI="1" ;; esac

    # 2. Refuse while agent runs are active. `status --json` never starts a Session Host.
    if [ -n "${HAS_CLI}" ]; then
      run_cli "${STATUS_TIMEOUT_SECONDS}" status status --json
      STATUS_JSON="${SCRATCH}/status.out"
      HOST_STATE=""
      if [ "${CLI_EXIT}" = 0 ] && [ "$(json_value "${STATUS_JSON}" type)" = response ]; then
        HOST_STATE="$(json_value "${STATUS_JSON}" result.host.state)"
      fi
      case "${HOST_STATE}" in
        running)
          ACTIVE_RUNS="$(json_value "${STATUS_JSON}" result.activeRuns)"
          if [ "${ACTIVE_RUNS:-0}" -gt 0 ]; then
            RUN_LINES=()
            for ((index = 0; index < ACTIVE_RUNS; index++)); do
              title="$(json_value "${STATUS_JSON}" "result.activeRuns.${index}.title")"
              session="$(json_value "${STATUS_JSON}" "result.activeRuns.${index}.sessionId")"
              RUN_LINES+=("  ${title:-Untitled session} (session ${session:-unknown})")
            done
            refuse "OpenWaggle has $(runs_noun "${ACTIVE_RUNS}") active:" "${RUN_LINES[@]}" \
              "Finish or stop them in OpenWaggle, then run brew again."
          fi
          ;;
        upgrade-pending)
          BLOCKING_RUNS="$(json_value "${STATUS_JSON}" result.host.blockingRuns)"
          if [ "${BLOCKING_RUNS:-0}" -gt 0 ]; then
            refuse "An older OpenWaggle Session Host is still finishing $(runs_noun "${BLOCKING_RUNS}")." \
              "Finish or stop them in OpenWaggle, then run brew again."
          fi
          ;;
        not-running) ;;
        *)
          # Not a refusal: the Session Host stop below refuses on its own while runs are active.
          if [ "${CLI_EXIT}" = timeout ]; then
            warn "Could not check OpenWaggle for active agent runs: \`openwaggle status\` did not answer in ${STATUS_TIMEOUT_SECONDS} seconds."
          else
            warn "Could not check OpenWaggle for active agent runs (status ${CLI_EXIT}): $(cat "${SCRATCH}/status.err")"
          fi
          ;;
      esac
    fi

    # 3. Quit only the window, as install.sh's quit_running_mac_app does. Its process is the
    # bundle's only Foreground one; the Session Host and CLI runs share the bundle ID as UIElement.
    if brew_runs_inside_openwaggle; then
      refuse "brew is running inside OpenWaggle, for example in its terminal, and quitting OpenWaggle would stop brew halfway." \
        "Run brew from another terminal app."
    fi
    WINDOW_PIDS="$(running_mac_app_pids Foreground)"
    if [ -n "${WINDOW_PIDS}" ]; then
      QUIT_MAC_APP="1"
      info "Quitting OpenWaggle"
      # SIGTERM takes Electron's normal quit path, so the window saves its state.
      for pid in ${WINDOW_PIDS}; do kill -TERM "${pid}" 2>/dev/null || true; done
      for ((waited = 0; waited < APP_QUIT_WAIT_SECONDS; waited++)); do
        [ -n "$(running_mac_app_pids Foreground)" ] || break
        sleep 1
      done
      if [ -n "$(running_mac_app_pids Foreground)" ]; then
        QUIT_MAC_APP=""
        refuse "OpenWaggle is still running. Quit it, then run brew again."
      fi
    fi

    # 4. Stop the Session Host after the window, as install.sh does: stopping it under an open
    # window only makes the window start another. `--if-idle` never asks, and exits 6 while runs are
    # active. A version without it exits 2 (usage) and gets `host stop --update`; one without that
    # (before 1.0.0-beta.10) gets install.sh's fallback, a plain stop that waits 20 seconds.
    if [ -z "${HAS_CLI}" ]; then
      warn "OpenWaggle ${INSTALLED_VERSION:-of an unknown version} cannot stop its Session Host. It exits on its own once its work ends."
      exit 0
    fi
    info "Stopping the OpenWaggle Session Host"
    run_cli "${HOST_STOP_TIMEOUT_SECONDS}" stop host stop --update --if-idle
    [ "${CLI_EXIT}" = 2 ] && run_cli "${HOST_STOP_TIMEOUT_SECONDS}" stop host stop --update
    [ "${CLI_EXIT}" = 2 ] && run_cli "${HOST_STOP_TIMEOUT_SECONDS}" stop host stop --wait --timeout-ms 20000
    STOP_MESSAGE="$(cat "${SCRATCH}/stop.out" "${SCRATCH}/stop.err" 2>/dev/null)"

    # As install.sh's stop_session_host_for_update. 0 is stopped or not running. 6 is a cancel: with
    # --if-idle, runs are active; or the window is open; or something keeps restarting the Host.
    # install.sh refuses all three on macOS, and so does this, after reopening the window it quit.
    # For 7 (still stopping) and any other failure install.sh warns and goes on, because the Host
    # exits by itself once its work ends; this does too. A stop that has not ended after 90 seconds
    # is an older CLI waiting for runs that started after the check, so it refuses.
    case "${CLI_EXIT}" in
      0) ;;
      6) refuse "${STOP_MESSAGE}" "Run brew again once that is resolved." ;;
      timeout)
        refuse "OpenWaggle did not stop its Session Host within ${HOST_STOP_TIMEOUT_SECONDS} seconds; agent runs may have started since the check." \
          "Finish or stop them in OpenWaggle, then run brew again."
        ;;
      7) warn "The OpenWaggle Session Host is still stopping. Open OpenWaggle again only once its work ends." ;;
      *)
        warn "Could not stop the OpenWaggle Session Host (status ${CLI_EXIT}): ${STOP_MESSAGE}"
        warn "It exits on its own once its work ends. Run \`openwaggle host stop --wait\` before you open OpenWaggle again."
        ;;
    esac
  SH
  # `zap trash:` would delete whatever is at ~/.local/bin/openwaggle, and that can be the user's
  # own program. OpenWaggle never replaces a file there it did not write, so zap does not either.
  generated_script "openwaggle-remove-command", content: <<~'SH'
    #!/bin/bash
    # Runs for `brew uninstall --zap`, before Homebrew removes OpenWaggle.app. Removes the
    # `openwaggle` command only when OpenWaggle made it, by the rules OpenWaggle and install.sh use
    # before they replace it: a regular file that starts with one of the two headers below
    # (isManagedShim), or the symlink older macOS installs made to OpenWaggle.app's executable
    # (legacyMacCliLinkStatus). Anything else at that path is the user's and stays, without a word.
    set -u

    COMMAND_PATH="${1:-${HOME}/.local/bin/openwaggle}"
    SHIM_HEADERS=(
      $'#!/bin/sh\n# Managed by OpenWaggle. Bundled CLI command.\n'
      $'#!/bin/sh\n# Managed by OpenWaggle. Configure from Settings > Agent access.\n'
    )

    # Whether a file's first bytes are exactly this text, its final newline included.
    starts_with() {
      [ "$(LC_ALL=C head -c "${#2}" "$1" 2>/dev/null; printf x)" = "$2x" ]
    }

    is_managed_shim() {
      local header
      if [ ! -f "$1" ] || [ -L "$1" ]; then return 1; fi
      for header in "${SHIM_HEADERS[@]}"; do
        starts_with "$1" "${header}" && return 0
      done
      return 1
    }

    # A symlink to the executable of an OpenWaggle.app, and that executable is there.
    is_legacy_app_link() {
      local destination
      [ -L "$1" ] || return 1
      destination="$(readlink "$1")" || return 1
      case "${destination}" in
        /*) ;;
        *) destination="$(dirname "$1")/${destination}" ;;
      esac
      case "${destination}" in
        */OpenWaggle.app/Contents/MacOS/OpenWaggle) [ -f "$1" ] && [ -x "$1" ] ;;
        *) return 1 ;;
      esac
    }

    if is_managed_shim "${COMMAND_PATH}" || is_legacy_app_link "${COMMAND_PATH}"; then
      if rm -f -- "${COMMAND_PATH}"; then
        printf 'Removed the openwaggle command at %s.\n' "${COMMAND_PATH}"
      else
        printf 'Warning: Could not remove the openwaggle command at %s.\n' "${COMMAND_PATH}"
      fi
    fi
    exit 0
  SH

  # Not `uninstall quit:`. It quits through Apple Events by bundle ID and waits while any process
  # with that ID runs, and the Session Host registers with LaunchServices under the same ID.
  uninstall early_script: {
    executable:   "openwaggle-uninstall-check",
    args:         ["#{appdir}/OpenWaggle.app"],
    print_stderr: false,
  }

  zap script: {
        executable: "openwaggle-remove-command",
      },
      trash:  [
        "~/.openwaggle/cache",
        "~/Library/Application Support/openwaggle",
        "~/Library/Caches/com.openwaggle.app",
        "~/Library/Caches/com.openwaggle.app.ShipIt",
        "~/Library/Caches/OpenWaggle",
        "~/Library/Caches/openwaggle-updater",
        "~/Library/HTTPStorages/com.openwaggle.app",
        "~/Library/Logs/openwaggle",
        "~/Library/Preferences/com.openwaggle.app.plist",
        "~/Library/Saved Application State/com.openwaggle.app.savedState",
      ]
end
