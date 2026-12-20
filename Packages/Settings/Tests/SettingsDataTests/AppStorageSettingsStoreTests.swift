import SettingsData
import SettingsDomain
import SettingsTestSupport
import VirtualMachineDomain
import XCTest

final class AppStorageSettingsStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = TestWorkspace.suiteName("AppStorageSettingsStoreTests")
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testHighestStartPressureDefaultsToNormalAndKeepsWarningButNeverCritical() {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        XCTAssertEqual(store.highestStartPressure, .normal)
        store.highestStartPressure = .warning
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults).highestStartPressure, .warning)
        store.highestStartPressure = .critical
        XCTAssertEqual(store.highestStartPressure, .warning, "critical always holds a start, so it is never a choice")
        defaults.set("critical", forKey: "highestStartPressure")
        XCTAssertEqual(store.highestStartPressure, .normal)
        defaults.set("loud", forKey: "highestStartPressure")
        XCTAssertEqual(store.highestStartPressure, .normal)
        store.highestStartPressure = .normal
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults).highestStartPressure, .normal)
    }

    func testRunnersServedElsewhereIsOffUntilTheOperatorSetsItAndSurvivesARelaunch() {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        XCTAssertFalse(store.runnersServedElsewhere)
        store.runnersServedElsewhere = true
        XCTAssertTrue(AppStorageSettingsStore(userDefaults: defaults).runnersServedElsewhere)
        store.runnersServedElsewhere = false
        XCTAssertFalse(AppStorageSettingsStore(userDefaults: defaults).runnersServedElsewhere)
    }

    func testCPUOvercommitDefaultsToOneAndStaysBetweenOneAndFour() {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        XCTAssertEqual(store.cpuOvercommit, 1)
        store.cpuOvercommit = 3
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults).cpuOvercommit, 3)
        store.cpuOvercommit = 9
        XCTAssertEqual(store.cpuOvercommit, 4)
        store.cpuOvercommit = -2
        XCTAssertEqual(store.cpuOvercommit, 1)
        defaults.set(12, forKey: "cpuOvercommit")
        XCTAssertEqual(store.cpuOvercommit, 4)
        defaults.set(0, forKey: "cpuOvercommit")
        XCTAssertEqual(store.cpuOvercommit, 1)
    }

    func testUsingSuggestedCountsChangesOnlyBothCountsForTheNextStart() {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        store[pool: .macOS, \.virtualMachine] = .virtualMachine("mac-template")
        store[pool: .linux, \.virtualMachine] = .virtualMachine("linux-template")
        store[pool: .macOS, \.numberOfVirtualMachines] = 2
        store[pool: .linux, \.numberOfVirtualMachines] = 4
        store[pool: .linux, \.runnerLabels] = "tartelet-linux,arm64"

        store.useCounts([.macOS: 2, .linux: 1])

        // A fresh store reads what the next start reads.
        let reloaded = AppStorageSettingsStore(userDefaults: defaults)
        XCTAssertEqual(reloaded[pool: .macOS, \.numberOfVirtualMachines], 2)
        XCTAssertEqual(reloaded[pool: .linux, \.numberOfVirtualMachines], 1)
        XCTAssertEqual(reloaded[pool: .macOS, \.virtualMachine], .virtualMachine("mac-template"))
        XCTAssertEqual(reloaded[pool: .linux, \.virtualMachine], .virtualMachine("linux-template"))
        XCTAssertEqual(reloaded[pool: .linux, \.runnerLabels], "tartelet-linux,arm64")
    }

    func testUsingASuggestionWithoutMacsKeepsTheCountThePreviousReleaseReads() {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        store[pool: .macOS, \.numberOfVirtualMachines] = 2

        store.useCounts([.macOS: 0, .linux: 3])

        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults)[pool: .macOS, \.numberOfVirtualMachines], 0)
        XCTAssertEqual(defaults.integer(forKey: "numberOfVirtualMachines"), 2, "a downgrade must find one or two Macs")
        store.useCounts([.macOS: 1, .linux: 3])
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults)[pool: .macOS, \.numberOfVirtualMachines], 1)
    }

    func testUpgradeKeepsTheMacSetupAndStartsLinuxAtZero() {
        let legacy = legacyMacSettings()
        legacy.forEach { defaults.set($0.value, forKey: $0.key) }

        let store = AppStorageSettingsStore(userDefaults: defaults)

        XCTAssertEqual(store[pool: .macOS, \.virtualMachine], .virtualMachine("github-actions"))
        XCTAssertEqual(store[pool: .macOS, \.numberOfVirtualMachines], 2)
        XCTAssertEqual(store[pool: .macOS, \.runnerLabels], "tartelet,gpu")
        XCTAssertEqual(store[pool: .macOS, \.runnerGroup], "Mac Group")
        XCTAssertEqual(store[pool: .macOS, \.runnerName], "Mac Runner")
        XCTAssertTrue(store[pool: .macOS, \.runnerDisableUpdates])
        XCTAssertTrue(store[pool: .macOS, \.runnerDisableDefaultLabels])
        XCTAssertEqual(store[pool: .linux, \.virtualMachine], .unknown)
        XCTAssertEqual(store[pool: .linux, \.numberOfVirtualMachines], 0)
        XCTAssertNotEqual(store[pool: .linux, \.runnerLabels], store[pool: .macOS, \.runnerLabels])
        XCTAssertEqual(store[pool: .linux, \.runnerGroup], "")
        XCTAssertEqual(store[pool: .linux, \.runnerName], "")
    }

    func testRepeatedLaunchesNeitherRepeatNorOverwriteTheUpgrade() {
        legacyMacSettings().forEach { defaults.set($0.value, forKey: $0.key) }
        let before = persisted()

        _ = AppStorageSettingsStore(userDefaults: defaults)[pool: .linux, \.numberOfVirtualMachines]
        let second = AppStorageSettingsStore(userDefaults: defaults)
        _ = second[pool: .macOS, \.virtualMachine]
        XCTAssertEqual(persisted(), before, "Reading settings must not write any key")

        second[pool: .linux, \.numberOfVirtualMachines] = 3
        let third = AppStorageSettingsStore(userDefaults: defaults)
        XCTAssertEqual(third[pool: .linux, \.numberOfVirtualMachines], 3)
        XCTAssertEqual(third[pool: .macOS, \.numberOfVirtualMachines], 2)
    }

    func testPoolsSaveIndependentlyAndTheMacPoolKeepsTheOriginalKeys() {
        let store = AppStorageSettingsStore(userDefaults: defaults)
        store[pool: .linux, \.virtualMachine] = .virtualMachine("ubuntu")
        store[pool: .linux, \.runnerLabels] = "linux-trial"
        store[pool: .linux, \.runnerName] = "Linux Runner"
        store[pool: .macOS, \.numberOfVirtualMachines] = 0

        XCTAssertEqual(store[pool: .macOS, \.virtualMachine], .unknown)
        XCTAssertEqual(store[pool: .macOS, \.runnerLabels], "tartelet")
        XCTAssertEqual(store[pool: .macOS, \.numberOfVirtualMachines], 0)
        XCTAssertNil(defaults.object(forKey: "virtualMachine"), "A Linux change must not touch the original Mac keys")
        XCTAssertEqual(store[pool: .linux, \.virtualMachine], .virtualMachine("ubuntu"))
    }

    // The previous release reads only "numberOfVirtualMachines" and offers one or two Macs, so zero must never be written there.
    func testDisablingTheMacPoolKeepsTheCountThePreviousReleaseReads() {
        legacyMacSettings().forEach { defaults.set($0.value, forKey: $0.key) }
        let store = AppStorageSettingsStore(userDefaults: defaults)

        store[pool: .macOS, \.numberOfVirtualMachines] = 0
        XCTAssertEqual(defaults.object(forKey: "numberOfVirtualMachines") as? Int, 2)
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults)[pool: .macOS, \.numberOfVirtualMachines], 0)

        store[pool: .macOS, \.numberOfVirtualMachines] = 1
        XCTAssertEqual(defaults.object(forKey: "numberOfVirtualMachines") as? Int, 1)
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults)[pool: .macOS, \.numberOfVirtualMachines], 1)
    }

    func testAZeroWrittenByAnEarlierBuildStillReadsAsDisabled() {
        defaults.set(0, forKey: "numberOfVirtualMachines")
        XCTAssertEqual(AppStorageSettingsStore(userDefaults: defaults)[pool: .macOS, \.numberOfVirtualMachines], 0)
    }
}

private extension AppStorageSettingsStoreTests {
    func legacyMacSettings() -> [String: Any] {
        [
            "virtualMachine": "virtualMachine=github-actions",
            "numberOfVirtualMachines": 2,
            "gitHubRunnerLabels": "tartelet,gpu",
            "gitHubRunnerGroup": "Mac Group",
            "gitHubRunnerName": "Mac Runner",
            "gitHubRunnerDisableUpdates": true,
            "gitHubRunnerDisableDefaultLabels": true,
            "startVirtualMachinesOnLaunch": true
        ]
    }

    func persisted() -> [String: String] {
        (defaults.persistentDomain(forName: suiteName) ?? [:]).mapValues { "\($0)" }
    }
}
