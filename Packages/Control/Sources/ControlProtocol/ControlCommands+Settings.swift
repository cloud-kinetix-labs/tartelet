import Foundation

/// `tartelet settings`: the same settings the Settings window edits, without opening the GUI.
public extension ControlCommands {
    enum SettingsErrors {
        public static let notFound = ControlErrorCode(
            "notFound", .usage, "No setting has that key. `tartelet settings get` lists every key."
        )
        public static let invalidValue = ControlErrorCode(
            "invalidValue", .usage, "The value is the wrong type or outside the range the Settings window allows."
        )
        public static let conflict = ControlErrorCode(
            "conflict", .refused, "The change conflicts with another setting, such as a GitHub scope field that does not apply."
        )
        public static let refused = ControlErrorCode(
            "refused", .refused,
            "A pool or the template editor is running, a template does not match its pool, settings changed during validation, or the key is a secret."
        )
        public static let writeFailed = ControlErrorCode(
            "writeFailed", .internalError, "The write did not finish; the previous settings were restored."
        )

        public static let reads = [notFound]
        public static let writes = [notFound, invalidValue, conflict, refused, writeFailed]
    }

    internal static let settingsGetResult = "{settings:{KEY:value}}"
    internal static let settingsSetResult = "{dryRun, changed, diff:[{key, old, new}], settings:{KEY:value}}"

    internal static let settings: [ControlCommand] = [
        ControlCommand(
            ["settings", "get"],
            optionalArguments: ["KEY"],
            summary: "All non-secret settings, or one named setting.",
            details: "Reads the same store the Settings window edits. A secret is reported only as set or unset. "
                + "An unknown key is refused. `keepAwake` is true when Tartelet keeps the Mac awake while a runner pool "
                + "or slots role VM is running. `launchAtLogin` is true when the headless daemon starts at login. "
                + "`control.readOnlyUsers` is the comma-separated list of local users granted "
                + "read-only access to the control socket. `analytics.hooks.repositories` and "
                + "`analytics.hooks.templates` opt repositories or runner templates in to cache and "
                + "selective-execution hook reports; both default to empty, which collects nothing. "
                + "`autotune.*` are the auto-tuning controller's switch and guardrails (see `analytics autotune run`); "
                + "`autotune.enabled` defaults to false and an unset limit is null.",
            result: settingsGetResult, errors: SettingsErrors.reads
        ),
        ControlCommand(
            ["settings", "set"],
            repeatingArguments: ["KEY", "VALUE"],
            flags: [
                ControlFlag.bool("--dry-run", summary: "Validate and show the before/after diff, and save nothing.")
            ],
            summary: "Change one or more settings, after the same checks the Settings window uses.",
            details: "Each KEY VALUE pair is one setting. The write is atomic: a refused or failed write leaves the previous "
                + "settings intact. `--dry-run` runs the same validation and returns the diff without saving. "
                + "Setting a value to what it already is succeeds and reports no change. Secrets are never written here. "
                + "A new macOS.template or linux.template must have a readable OS matching the pool. See `tartelet images list`. "
                + "`keepAwake` takes true or false and may change while a pool is running. "
                + "`launchAtLogin` takes true or false. `--dry-run` does not install or remove the login item. "
                + "`control.readOnlyUsers` takes comma-separated local user names; an empty value grants nobody. "
                + "A granted caller may read and every write is refused with exit 77. "
                + "`analytics.hooks.repositories` takes comma-separated owner/name values; "
                + "`analytics.hooks.templates` takes comma-separated template names. Empty values disable collection. "
                + "`autotune.enabled` takes true or false. `autotune.macOS.count`, `autotune.linux.count`, `autotune.vcpus` and "
                + "`autotune.memoryGiB` take MIN-MAX, or an empty value for no limits, which the controller never changes; "
                + "counts stay within each pool's maximum, vCPUs within 1-\(autotuneMaximumVCPUs), memory within "
                + "1-\(autotuneMaximumMemoryGiB) GiB. `autotune.templates` takes comma-separated template names a VM size "
                + "change may switch to. `autotune.cooldown` and `autotune.holdout` take a duration such as 30m, 6h or 2d "
                + "(default 24h each). `autotune.regressionPercent` takes 1-1000 (default 50); "
                + "`autotune.minimumConfidence` takes 0-100 (default 50).",
            writes: true, result: settingsSetResult, errors: SettingsErrors.writes
        )
    ]
}
