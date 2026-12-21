import Foundation

struct GitHubActionsRunnerStartScript {
    static let launchAcknowledgement = "TARTELET_RUNNER_LAUNCHED"
    static let maximumLaunchOutputSize = 4_096

    let guest: GitHubActionsRunnerGuest
    let downloadURL: URL
    let runnerURL: URL
    let runnerName: String
    let labels: String
    let group: String
    let registrationToken: String
    let disableUpdates: Bool
    let disableDefaultLabels: Bool
    let analyticsHooksEnabled: Bool

    // The launcher can return before the guest reads the script. Cleanup passes to the script on success.
    var installAndLaunchCommand: String {
        let path = "\"$runner_script\""
        let delimiter = "TARTELET_START_RUNNER_\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
        return """
        fail_launch() {
          echo "Tartelet: could not $1" >&2
          exit 1
        }
        umask 077 || fail_launch "set private permissions"
        runner_dir=$(mktemp -d "$HOME/.tartelet-runner.XXXXXXXXXX") || fail_launch "create the private runner directory"
        runner_script="$runner_dir/start-runner.sh"
        trap 'rm -f -- "$runner_script"; rmdir -- "$runner_dir"' EXIT
        cat > \(path) << '\(delimiter)' || fail_launch "write the runner start script"
        \(script)
        \(delimiter)
        chmod 700 \(path) || fail_launch "make the runner start script executable"
        \(guest.launchCommand(forScriptAt: path)) || fail_launch "launch the runner"
        trap - EXIT
        echo \(Self.launchAcknowledgement)
        """
    }

    var script: String {
        """
        #!\(guest.shell)
        set -e -o pipefail
        rm -f -- "$0"
        rmdir -- "${0%/*}"

        shutdown_guest() {
          sudo -n shutdown -h now
        }
        trap shutdown_guest EXIT

        fail() {
          echo "Tartelet: $1" >&2
          exit 1
        }

        ACTIONS_RUNNER_DIRECTORY="$HOME/actions-runner"
        ACTIONS_RUNNER_ARCHIVE="$HOME/actions-runner.tar.gz"
        RUNNER_DOWNLOAD_URL=\(downloadURL.absoluteString.shellQuoted)
        RUNNER_URL=\(runnerURL.absoluteString.shellQuoted)
        RUNNER_NAME=\(runnerName.shellQuoted)
        RUNNER_LABELS=\(labels.shellQuoted)
        RUNNER_GROUP=\(group.shellQuoted)
        RUNNER_TOKEN=\(registrationToken.shellQuoted)

        attempt=1
        until curl --silent --head --max-time 10 https://github.com > /dev/null 2>&1; do
          [ "$attempt" -lt 60 ] || fail "GitHub was unreachable from the guest after $attempt attempts"
          attempt=$((attempt + 1))
          sleep 5
        done

        runner_is_complete() {
          [ -x "$ACTIONS_RUNNER_DIRECTORY/config.sh" ] && [ -x "$ACTIONS_RUNNER_DIRECTORY/run.sh" ]
        }

        if ! runner_is_complete; then
          if [ -n "$(ls -A "$ACTIONS_RUNNER_DIRECTORY" 2>/dev/null)" ]; then
            fail "The runner in $ACTIONS_RUNNER_DIRECTORY is incomplete"
          fi
          if [ ! -f "$ACTIONS_RUNNER_ARCHIVE" ]; then
            curl --fail --silent --show-error --location --retry 3 --connect-timeout 30 --max-time 900 \\
              --output "$ACTIONS_RUNNER_ARCHIVE.partial" "$RUNNER_DOWNLOAD_URL" \\
              || fail "Could not download the runner"
            mv "$ACTIONS_RUNNER_ARCHIVE.partial" "$ACTIONS_RUNNER_ARCHIVE"
          fi
          mkdir -p "$ACTIONS_RUNNER_DIRECTORY"
          tar -xzf "$ACTIONS_RUNNER_ARCHIVE" -C "$ACTIONS_RUNNER_DIRECTORY" || fail "Could not extract the runner"
          runner_is_complete || fail "The extracted runner in $ACTIONS_RUNNER_DIRECTORY is incomplete"
        fi

        ENV_FILE="$ACTIONS_RUNNER_DIRECTORY/.env"
        if [ -s "$ENV_FILE" ] && [ -n "$(tail -c 1 "$ENV_FILE")" ]; then
          printf '\\n' >> "$ENV_FILE"
        fi
        PRE_RUN_SCRIPT_PATH="$HOME/.tartelet/pre-run.sh"
        if [ -f "$PRE_RUN_SCRIPT_PATH" ]; then
          printf '%s\\n' "ACTIONS_RUNNER_HOOK_JOB_STARTED=$PRE_RUN_SCRIPT_PATH" >> "$ENV_FILE"
        fi
        POST_RUN_SCRIPT_PATH="$HOME/.tartelet/post-run.sh"
        if [ -f "$POST_RUN_SCRIPT_PATH" ]; then
          printf '%s\\n' "ACTIONS_RUNNER_HOOK_JOB_COMPLETED=$POST_RUN_SCRIPT_PATH" >> "$ENV_FILE"
        fi
        \(analyticsHooksEnabled ? hookEnvironment : "")

        cd "$ACTIONS_RUNNER_DIRECTORY"
        set -- --url "$RUNNER_URL" --unattended --ephemeral --replace \\
          --labels "$RUNNER_LABELS" --name "$RUNNER_NAME" --runnergroup "$RUNNER_GROUP" \\
          --work _work --token "$RUNNER_TOKEN"
        \(disableUpdates ? "set -- \"$@\" --disableupdate" : "")
        \(disableDefaultLabels ? "set -- \"$@\" --no-default-labels" : "")
        ./config.sh "$@"
        set --
        RUNNER_TOKEN=""
        ./run.sh
        """
    }

    /// Tells the job where to drop hook reports on the cache share. Only a folder on the host's shared filesystem counts,
    /// because the host never reads a plain `cache` folder inside the guest, in the job user's home or anywhere else.
    /// A blocked inbox is skipped so the runner still starts. A Linux guest names the shared file system
    /// `com.apple.virtio-fs.automount`; a macOS guest shows a disk name and the type `AppleVirtIOFS` in `mount`.
    var hookEnvironment: String {
        """
        tartelet_is_shared_folder() {
          share_filesystem=$(df -P "$1" 2>/dev/null | awk 'NR==2 {print $1}')
          if [ "$share_filesystem" = "com.apple.virtio-fs.automount" ]; then
            return 0
          fi
          share_mount_point=$(df -P "$1" 2>/dev/null | awk 'NR==2 { for (i = 6; i <= NF; i++) printf "%s%s", $i, (i < NF ? " " : "") }')
          [ -n "$share_mount_point" ] && mount 2>/dev/null | grep -F "on $share_mount_point (AppleVirtIOFS" > /dev/null
        }
        guest_root="${TARTELET_GUEST_ROOT:-}"
        for candidate in "$guest_root/Volumes/My Shared Files/cache" "$guest_root/mnt/shared/cache" "$guest_root/mnt/cache" \\
          "$guest_root/Volumes/cache"; do
          if [ -d "$candidate" ] && tartelet_is_shared_folder "$candidate"; then
            if [ ! -L "$candidate/tartelet-hooks" ] && mkdir -p "$candidate/tartelet-hooks" 2>/dev/null; then
              printf '%s\\n' "TARTELET_ANALYTICS_HOOKS=1" >> "$ENV_FILE"
              printf '%s\\n' "TARTELET_HOOKS_INBOX=$candidate/tartelet-hooks" >> "$ENV_FILE"
            fi
            break
          fi
        done
        """
    }
}

private extension String {
    var shellQuoted: String {
        "'" + replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
