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
    /// Whether the listener was reached, and which sides got a secure connection. A refusal is not always reported
    /// to the client, so this also ends when the listening side fails, or after a while.
    private func connect(listenerCode: String, clientCode: String) throws -> (reached: Bool, server: Bool, client: Bool) {
        let queue = DispatchQueue(label: "pairing-test")
        let listener = try NWListener(using: PairingCode.parameters(code: listenerCode))
        let listening = expectation(description: "listening")
        listener.stateUpdateHandler = { if case .ready = $0 { listening.fulfill() } }
        let finished = XCTestExpectation(description: "finished")
        var accepted: [NWConnection] = []
        var serverReady = false, clientReady = false
        listener.newConnectionHandler = { connection in
            accepted.append(connection)
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    serverReady = true
                    if clientReady { finished.fulfill() }
                case .failed: finished.fulfill()
                default: break
                }
            }
            connection.start(queue: queue)
        }
        listener.start(queue: queue)
        wait(for: [listening], timeout: 10)

        let port = try XCTUnwrap(listener.port)
        let client = NWConnection(host: "127.0.0.1", port: port, using: PairingCode.parameters(code: clientCode))
        client.stateUpdateHandler = { state in
            switch state {
            case .ready:
                clientReady = true
                if serverReady { finished.fulfill() }
            case .waiting, .failed: finished.fulfill()
            default: break
            }
        }
        client.start(queue: queue)
        _ = XCTWaiter().wait(for: [finished], timeout: 10)
        return queue.sync {
            client.cancel()
            listener.cancel()
            accepted.forEach { $0.cancel() }
            return (!accepted.isEmpty, serverReady, clientReady)
        }
    }

    func testSameCodeConnects() throws {
        let result = try connect(listenerCode: "ABCDEFGHJKMN", clientCode: "abcd-efgh-jkmn")
        XCTAssertTrue(result.server)
        XCTAssertTrue(result.client)
    }

    func testAnotherCodeIsRefused() throws {
        let result = try connect(listenerCode: "ABCDEFGHJKMN", clientCode: "ABCDEFGHJKMP")
        XCTAssertTrue(result.reached, "The listener has to be what refuses it")
        XCTAssertFalse(result.server)
        XCTAssertFalse(result.client)
    }
}
#endif
