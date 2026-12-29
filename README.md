# OpenWaggle Homebrew tap

The Homebrew cask for [OpenWaggle](https://openwaggle.ai/), a desktop coding agent.

## Install

```sh
brew install openwaggle/tap/openwaggle
```

The full name adds this tap and trusts the cask in one step. `brew tap openwaggle/tap` alone does
not trust it, so a later `brew install openwaggle` would refuse to load the cask. After the install,
the short name `openwaggle` works in other `brew` commands.

Needs Homebrew 6.0.13 or later (`brew update`), the first release with `generated_script`, which
the cask uses. Needs macOS 13 (Ventura) or later, on Apple silicon or Intel.

The cask installs `OpenWaggle.app` into `/Applications`. The app adds the `openwaggle` command at
`~/.local/bin/openwaggle` when it starts, so put `~/.local/bin` on your `PATH`.

## Updates

OpenWaggle updates itself, so the cask sets `auto_updates true`. Update from the app or with
`openwaggle update`.

The cask follows the release that OpenWaggle's `install.sh` installs by default: the newest beta or
release candidate until the first Stable release, then the newest Stable release. Alpha releases
and the npm package releases in the same GitHub repository are never used. A workflow in this repo
checks for a new release every hour and moves the cask only after CI passes. It never moves the cask
to an older version, and it waits until a release has both DMGs and `SHA256SUMS.txt`.

## What happens before Homebrew removes or replaces OpenWaggle

`brew uninstall`, `brew uninstall --zap`, `brew upgrade` and `brew reinstall` all run a check first.
It follows `install.sh`:

1. **No downgrades.** For `brew reinstall` and `brew upgrade`, if the installed app is newer than
   the version the cask would install, brew stops and changes nothing. The message names both
   versions and says to update from the app or with `openwaggle update`. An older OpenWaggle may not
   open data that a newer one has already migrated. Homebrew 7.0.17 and later already skip such an
   app in every `brew upgrade`, with "Not upgrading openwaggle, no newer app version was detected",
   so this check is what stops `brew reinstall`, and `brew upgrade` on older Homebrew. Plain
   `brew uninstall` works whatever the app's version.
2. **No active agent runs.** If `openwaggle status` lists runs, brew stops and names them.
3. **Not from inside OpenWaggle.** If brew runs in OpenWaggle's own terminal, brew stops: quitting
   OpenWaggle would stop brew halfway. Run brew from another terminal app.
4. **The window quits.** Only the window gets SIGTERM, which saves its state. If it is still running
   after 30 seconds, brew stops.
5. **The Session Host stops.** This uses `openwaggle host stop --update --if-idle`, or
   `host stop --update` for versions without `--if-idle`, or `host stop --wait` for versions before
   1.0.0-beta.10. What happens next depends on the exit status:

   | Exit status | What brew does |
   | --- | --- |
   | 0: stopped, or was not running | Goes on. |
   | 6: agent runs are active, the window is open, or another process keeps restarting the Host | Reopens the window if the check closed it, shows the CLI's message, and stops. |
   | 7: still stopping | Warns and goes on. The Host exits once its work ends. |
   | Any other failure | Warns and goes on, as `install.sh` does. |
   | No answer after 90 seconds | Reopens the window, and stops. |

Versions before 1.0.0-beta.1 have no `status` or `host` command, so for them only the window quits.
When brew stops, it has removed nothing, and it says "Homebrew left OpenWaggle as it was."

## Zap

`brew uninstall --zap openwaggle` also removes OpenWaggle's data and caches:

- `~/Library/Application Support/openwaggle`
- `~/Library/Logs/openwaggle`
- `~/Library/Caches/OpenWaggle`
- `~/Library/Caches/openwaggle-updater`
- `~/Library/Caches/com.openwaggle.app`
- `~/Library/Caches/com.openwaggle.app.ShipIt`
- `~/Library/Preferences/com.openwaggle.app.plist`
- `~/Library/Saved Application State/com.openwaggle.app.savedState`
- `~/Library/HTTPStorages/com.openwaggle.app`
- `~/.openwaggle/cache`

It removes `~/.local/bin/openwaggle` only if OpenWaggle made it. That is the case when it is a
regular file that starts with OpenWaggle's two header lines, or a symlink that older macOS installs
made to `OpenWaggle.app/Contents/MacOS/OpenWaggle`. Anything else at that path, such as your own
script, stays. OpenWaggle follows the same rule before it writes there.

## Maintaining the tap

- `Casks/openwaggle.rb`: the cask. The checks above are the `openwaggle-uninstall-check` script in
  it, and the zap rule for the command is `openwaggle-remove-command`.
- `scripts/update-cask.sh`: picks the release and rewrites the version and both SHA-256 hashes from
  the release's `SHA256SUMS.txt`. It needs `gh` and `jq`. Run it with no arguments to update the
  cask in place.
- `tests/`: tests for both cask scripts and the update script. They run offline. The cask script
  tests need macOS; the update script tests also run on Linux.
- `.github/workflows/ci.yml`: `brew style`, `brew audit --strict --online`, the tests, and a real
  install, upgrade, reinstall, uninstall and zap in one macOS job, plus the update script tests on
  Linux. It runs on pushes and pull requests, and the update workflow calls it.
- `.github/workflows/update.yml`: the hourly update, on a Linux runner. When the cask changes, it
  runs CI on the change and then pushes it as `openwaggle <version>`.
- `.github/workflows/rerun-unstarted-jobs.yml`: waits ten minutes and reruns an Update or CI job
  that GitHub cancelled because no hosted macOS runner picked it up, at most twice.
- `audit_exceptions/github_prerelease_allowlist.json`: lets `brew audit` accept a GitHub
  pre-release, which every OpenWaggle release is until the first Stable one.

## License

[MIT](LICENSE)
