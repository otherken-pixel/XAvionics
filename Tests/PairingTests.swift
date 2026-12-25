import XCTest
@testable import XAvionics

final class PairingTests: XCTestCase {
    func testCodeIsReadAsTyped() {
        let code = PairingCode.generate()
        XCTAssertTrue(PairingCode.isComplete(code))
        XCTAssertNotEqual(code, PairingCode.generate())
        XCTAssertEqual(PairingCode.normalize(" " + PairingCode.formatted(code).lowercased()), code)
        XCTAssertEqual(PairingCode.formatted("ABCDEFGHJKMN"), "ABCD-EFGH-JKMN")
        XCTAssertFalse(PairingCode.isComplete("ABCD-EFGH"))
    }

    func testWebRequestsNeedTheCode() {
        let code = "ABCDEFGHJKMN"
        XCTAssertTrue(PairingCode.allows(target: "/fpl?k=ABCDEFGHJKMN", code: code))
        XCTAssertFalse(PairingCode.allows(target: "/fpl", code: code))
        XCTAssertFalse(PairingCode.allows(target: "/fpl?k=", code: code))
        XCTAssertFalse(PairingCode.allows(target: "/active?k=ABCDEFGHJKMP", code: code))
        XCTAssertFalse(PairingCode.allows(target: "/fpl?k=", code: ""))
    }

    @MainActor
    func testOnlyTheXPlaneComputerMayChangeThePlan() {
        let link = XPlaneLink()
        UserDefaults.standard.set(false, forKey: "bench")
        link.start(host: "192.168.1.20:49000")
        XCTAssertTrue(link.isXPlaneHost("127.0.0.1"))
        XCTAssertTrue(link.isXPlaneHost("192.168.1.20"))
        XCTAssertFalse(link.isXPlaneHost("192.168.1.66"))
        link.stop()
    }
}

#if os(iOS)
import Network

/// The real handshake, over loopback.
final class PairedConnectionTests: XCTestCase {
    private func connect(listenerCode: String, clientCode: String) throws -> Bool {
        let queue = DispatchQueue(label: "pairing-test")
        let listener = try NWListener(using: PairingCode.parameters(code: listenerCode))
        let listening = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        var accepted: [NWConnection] = []
        listener.newConnectionHandler = { accepted.append($0); $0.start(queue: queue) }
        listener.start(queue: queue)
        wait(for: [listening], timeout: 10)

        let port = try XCTUnwrap(listener.port)
        let client = NWConnection(host: "127.0.0.1", port: port, using: PairingCode.parameters(code: clientCode))
        let finished = expectation(description: "finished")
        finished.assertForOverFulfill = false
        var connected = false
        client.stateUpdateHandler = { state in
            switch state {
            case .ready: connected = true; finished.fulfill()
            case .waiting, .failed: finished.fulfill()
            default: break
            }
        }
        client.start(queue: queue)
        wait(for: [finished], timeout: 10)
        client.cancel()
        listener.cancel()
        return queue.sync { accepted.forEach { $0.cancel() }; return connected }
    }

    func testSameCodeConnects() throws {
        XCTAssertTrue(try connect(listenerCode: "ABCDEFGHJKMN", clientCode: "abcd-efgh-jkmn"))
    }

    func testAnotherCodeIsRefused() throws {
        XCTAssertFalse(try connect(listenerCode: "ABCDEFGHJKMN", clientCode: "ABCDEFGHJKMP"))
    }
}
#endif
