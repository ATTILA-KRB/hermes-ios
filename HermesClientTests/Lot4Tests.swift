import Security
import XCTest
@testable import HermesClient

@MainActor
final class Lot4Tests: XCTestCase {
    private func defaults() -> UserDefaults {
        let suite = "lot4-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        addTeardownBlock { d.removePersistentDomain(forName: suite) }
        return d
    }

    // MARK: Widgets

    func testSnapshotRoundTripAndTruncation() {
        let long = String(repeating: "a", count: 200) + "\nsecond"
        let items = (0..<6).map { WidgetSnapshot.Item(id: UUID(), number: $0, title: long, state: .running, updatedAt: .now) }
        let snapshot = WidgetSnapshot.make(running: 6, items: items)
        XCTAssertEqual(snapshot.items.count, WidgetSnapshot.maxItems)
        XCTAssertEqual(snapshot.items[0].title.count, WidgetSnapshot.maxTitle + 1)
        let d = defaults()
        snapshot.write(to: d)
        XCTAssertEqual(WidgetSnapshot.read(from: d), snapshot)
        XCTAssertEqual(WidgetSnapshot.read(from: defaults()), .empty)
    }

    func testBridgeCountsRunningAndSkipsBotChat() {
        var running = Conversation(title: "En cours")
        var message = ChatMessage(role: .assistant, text: "")
        message.isStreaming = true
        message.runID = "run_1"
        running.messages = [message]
        var pinned = Conversation(title: Bot.botChatTitle)
        pinned.profile = "qa"; pinned.source = "desktop"
        let done = Conversation(title: "Finie")
        let snapshot = WidgetBridge.snapshot(for: [running, pinned, done])
        XCTAssertEqual(snapshot.running, 1)
        XCTAssertEqual(Set(snapshot.items.map(\.title)), ["En cours", "Finie"])
        XCTAssertEqual(snapshot.items.first { $0.title == "En cours" }?.state, .running)
    }

    // MARK: Keychain

    func testMigrationAlignsAccessibilityClasses() {
        let d = defaults()
        let botAccount = AppSettings.apiKeyAccount(for: "lot4test")
        let accounts = [AppSettings.apiKeyAccount, AppSettings.mgmtTokenAccount, botAccount]
        let saved = accounts.map { KeychainStore.read(account: $0) }
        addTeardownBlock {
            for (a, v) in zip(accounts, saved) { if let v { try? KeychainStore.save(v, account: a) } else { KeychainStore.delete(account: a) } }
        }
        // Etat « ancien » : jeton en AfterFirstUnlock, cle de bot en WhenUnlocked.
        XCTAssertNoThrow(try KeychainStore.save("hmc_old", account: AppSettings.mgmtTokenAccount,
                                                accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly))
        XCTAssertNoThrow(try KeychainStore.save("k", account: botAccount,
                                                accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly))
        let migrated = KeychainMigration.run(defaults: d, bots: [Bot(profile: "lot4test", name: "T")])
        XCTAssertTrue(migrated.contains(AppSettings.mgmtTokenAccount))
        XCTAssertTrue(migrated.contains(botAccount))
        XCTAssertEqual(KeychainStore.accessibility(account: AppSettings.mgmtTokenAccount),
                       kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
        XCTAssertEqual(KeychainStore.accessibility(account: botAccount),
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(KeychainStore.read(account: AppSettings.mgmtTokenAccount), "hmc_old")
        XCTAssertEqual(KeychainStore.read(account: botAccount), "k")
        XCTAssertEqual(d.integer(forKey: KeychainMigration.versionKey), KeychainMigration.currentVersion)
        // Idempotente : rien a refaire.
        XCTAssertEqual(KeychainMigration.run(defaults: d, bots: []), [])
    }

    func testSaveFailureKeepsValueReadable() {
        let account = "lot4fix.fail"
        addTeardownBlock { KeychainStore.delete(account: account) }
        XCTAssertNoThrow(try KeychainStore.save("hmc_keep", account: account,
                                                accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly))
        let (add, update) = (KeychainStore.itemAdd, KeychainStore.itemUpdate)
        addTeardownBlock { KeychainStore.itemAdd = add; KeychainStore.itemUpdate = update }
        KeychainStore.itemAdd = { _ in errSecInteractionNotAllowed }
        KeychainStore.itemUpdate = { _, _ in errSecInteractionNotAllowed }
        XCTAssertThrowsError(try KeychainStore.save("hmc_new", account: account,
                                                    accessibility: kSecAttrAccessibleWhenUnlockedThisDeviceOnly))
        XCTAssertEqual(KeychainStore.read(account: account), "hmc_keep")
        XCTAssertEqual(KeychainStore.accessibility(account: account),
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    func testMigrationFailureKeepsTokenAndVersionUnwritten() {
        let d = defaults()
        let account = AppSettings.mgmtTokenAccount
        let saved = KeychainStore.read(account: account)
        let (add, update) = (KeychainStore.itemAdd, KeychainStore.itemUpdate)
        addTeardownBlock {
            KeychainStore.itemAdd = add; KeychainStore.itemUpdate = update
            if let saved { try? KeychainStore.save(saved, account: account) } else { KeychainStore.delete(account: account) }
        }
        XCTAssertNoThrow(try KeychainStore.save("hmc_keep", account: account,
                                                accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly))
        KeychainStore.itemAdd = { _ in errSecInteractionNotAllowed }
        KeychainStore.itemUpdate = { _, _ in errSecInteractionNotAllowed }
        let migrated = KeychainMigration.run(defaults: d, bots: [], protectedDataAvailable: true)
        XCTAssertFalse(migrated.contains(account))
        XCTAssertEqual(KeychainStore.read(account: account), "hmc_keep")
        XCTAssertEqual(d.integer(forKey: KeychainMigration.versionKey), 0)
    }

    func testMigrationDeferredWithoutProtectedData() {
        let d = defaults()
        let account = AppSettings.mgmtTokenAccount
        let saved = KeychainStore.read(account: account)
        addTeardownBlock { if let saved { try? KeychainStore.save(saved, account: account) } else { KeychainStore.delete(account: account) } }
        XCTAssertNoThrow(try KeychainStore.save("hmc_keep", account: account,
                                                accessibility: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly))
        XCTAssertEqual(KeychainMigration.run(defaults: d, bots: [], protectedDataAvailable: false), [])
        XCTAssertEqual(KeychainStore.accessibility(account: account),
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(d.integer(forKey: KeychainMigration.versionKey), 0)
    }

    func testMigrationNeverDowngradesAccessibility() {
        let d = defaults()
        let account = AppSettings.mgmtTokenAccount
        let saved = KeychainStore.read(account: account)
        addTeardownBlock { if let saved { try? KeychainStore.save(saved, account: account) } else { KeychainStore.delete(account: account) } }
        XCTAssertNoThrow(try KeychainStore.save("hmc_x", account: account,
                                                accessibility: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly))
        _ = KeychainMigration.run(defaults: d, bots: [], protectedDataAvailable: true)
        XCTAssertEqual(KeychainStore.accessibility(account: account),
                       kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String)
    }

    func testAPIKeysNeverHardenedBeyondAfterFirstUnlock() {
        let map = KeychainMigration.expectedAccessibility(bots: [Bot(profile: "qa", name: "QA")])
        XCTAssertEqual(map[AppSettings.apiKeyAccount] as String?, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(map[AppSettings.apiKeyAccount(for: "qa")] as String?, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
        XCTAssertEqual(map[AppSettings.mgmtTokenAccount] as String?, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)
    }

    func testBiometricAccessControlIsBuildable() throws {
        XCTAssertNoThrow(try BiometricKeychain.accessControl())
    }
}
