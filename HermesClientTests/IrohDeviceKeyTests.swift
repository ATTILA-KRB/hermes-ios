import XCTest
@testable import HermesClient

final class IrohDeviceKeyTests: XCTestCase {
    private let account = "hermes.iroh.deviceKey.test"

    override func setUp() { KeychainStore.delete(account: account) }
    override func tearDown() { KeychainStore.delete(account: account) }

    func testKeyIsCreatedOnceAndStable() throws {
        let first = try IrohDeviceKey.loadOrCreate(account: account)
        let second = try IrohDeviceKey.loadOrCreate(account: account)
        XCTAssertEqual(first.count, 32)
        XCTAssertEqual(first, second)
        XCTAssertNotEqual(first, Data(count: 32))
    }

    func testKeyIsStoredAfterFirstUnlock() throws {
        _ = try IrohDeviceKey.loadOrCreate(account: account)
        XCTAssertEqual(KeychainStore.accessibility(account: account),
                       kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
    }

    func testTwoCreationsGiveDifferentKeys() throws {
        let first = try IrohDeviceKey.loadOrCreate(account: account)
        KeychainStore.delete(account: account)
        XCTAssertNotEqual(first, try IrohDeviceKey.loadOrCreate(account: account))
    }

    func testHexRoundTrip() {
        let data = Data((0..<32).map { UInt8($0 * 7) })
        XCTAssertEqual(IrohDeviceKey.decode(IrohDeviceKey.encode(data)), data)
        XCTAssertNil(IrohDeviceKey.decode("abc"))
        XCTAssertNil(IrohDeviceKey.decode(String(repeating: "zz", count: 32)))
    }

    func testEndpointIDIsStableAndHex() throws {
        let key = try IrohDeviceKey.loadOrCreate() // cle reelle de l'appareil de test (simulateur)
        XCTAssertEqual(key.count, 32)
        let first = try IrohTransport.deviceEndpointID()
        let second = try IrohTransport.deviceEndpointID()
        XCTAssertEqual(first, second)
        XCTAssertTrue(IrohAddress.isEndpointID(first), first)
    }
}
