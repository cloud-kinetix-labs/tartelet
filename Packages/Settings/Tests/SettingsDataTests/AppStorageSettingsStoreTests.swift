import SettingsData
import SettingsDomain
import VirtualMachineDomain
import XCTest

final class AppStorageSettingsStoreTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "AppStorageSettingsStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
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
