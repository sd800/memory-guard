import XCTest
@testable import MemoryGuardKit

final class InterventionTests: XCTestCase {
    private func withStore(_ body: (Store) throws -> Void) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try body(Store(root: dir))
    }
    func testLegacyKillOptOutIsNotPromotedAndModernPolicyRoundtrips() throws {
        let policy = DetectionTests().policy()
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(policy)) as? [String: Any])
        legacy["emergencyKill"] = false; legacy["timeoutSeconds"] = 120
        var migrated = try JSONDecoder().decode(AppPolicy.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(migrated.mode, .alert); XCTAssertEqual(migrated.timeoutSeconds, 120)
        legacy["emergencyKill"] = true
        migrated = try JSONDecoder().decode(AppPolicy.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertEqual(migrated.mode, .protect)
        XCTAssertEqual(try JSONDecoder().decode(AppPolicy.self, from: JSONEncoder().encode(policy)), policy)
    }
    func testAttemptIsRecordedBeforeActionAndOutcomeAppearsOnceAfterReopen() throws {
        try withStore { store in
            var event = GuardEvent(appID: "fixture", kind: "emergencyKilled", pid: 123, bytes: 22 * GiB)
            event.thresholdBytes = 21 * GiB; event.groupBytes = 23 * GiB
            try store.intervention(event, action: "forceEnd", reason: "emergencyThreshold") {
                let pending = try XCTUnwrap(store.events().last)
                XCTAssertEqual(pending.result, "started"); XCTAssertEqual(pending.pid, 123)
            }
            let saved = try XCTUnwrap(store.events().last)
            XCTAssertEqual(store.eventRevision, 2)
            XCTAssertEqual(try store.events().count, 1)
            XCTAssertEqual(saved.id, event.id); XCTAssertEqual(saved.result, "succeeded")
            XCTAssertEqual(saved.kind, "emergencyKilled"); XCTAssertEqual(saved.thresholdBytes, 21 * GiB)
            XCTAssertEqual(saved.reason, "emergencyThreshold")
            let reopened = try Store(root: store.root)
            XCTAssertEqual(try reopened.events().map(\.id), [event.id])
            XCTAssertEqual(try reopened.events().last?.result, "succeeded")
        }
    }
    func testFailedAttemptRetainsIdentityActionReasonAndFailure() throws {
        try withStore { store in
            let event = GuardEvent(appID: "fixture", kind: "terminated", pid: 456, detail: "456:1:2")
            XCTAssertThrowsError(try store.intervention(event, action: "forceEnd", reason: "userRequest") {
                throw GuardError.failure("identityChanged")
            })
            let saved = try XCTUnwrap(store.events().last)
            XCTAssertEqual(try store.events().count, 1)
            XCTAssertEqual(saved.pid, 456); XCTAssertEqual(saved.detail, "456:1:2")
            XCTAssertEqual(saved.action, "forceEnd"); XCTAssertEqual(saved.reason, "userRequest")
            XCTAssertEqual(saved.result, "failed"); XCTAssertEqual(saved.failure, "identityChanged")
        }
    }
    func testUnavailableDiskDoesNotBlockProtectionAndRecordsAreRetried() throws {
        try withStore { store in
            try FileManager.default.createDirectory(at: store.url("events.jsonl"), withIntermediateDirectories: false)
            var performed = false
            let event = GuardEvent(appID: "fixture", kind: "emergencyKilled", pid: 123)
            try store.intervention(event, action: "forceEnd", reason: "emergencyThreshold") { performed = true }
            XCTAssertTrue(performed)
            XCTAssertEqual(try store.events().last?.result, "succeeded")
            try FileManager.default.removeItem(at: store.url("events.jsonl"))
            store.event(GuardEvent(appID: "fixture", kind: "warning"))
            let reopened = try Store(root: store.root)
            XCTAssertEqual(try reopened.events().count, 2)
            XCTAssertEqual(try reopened.events().first?.id, event.id)
        }
    }
    func testFallbackMemoryIsBounded() throws {
        try withStore { store in
            try FileManager.default.createDirectory(at: store.url("events.jsonl"), withIntermediateDirectories: false)
            for _ in 0..<160 { store.event(GuardEvent(appID: "fixture", kind: "warning")) }
            XCTAssertEqual(try store.events().count, 128)
        }
    }
}
