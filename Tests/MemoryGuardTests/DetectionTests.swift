import XCTest
@testable import MemoryGuardKit

final class DetectionTests: XCTestCase {
    func policy() -> AppPolicy {
        AppPolicy(identity: AppIdentity(name: "Fixture", bundleID: "test.fixture", path: "/Fixture.app", teamID: "TEST", requirement: "test", trusted: true), codexPreset: true)
    }
    func testCodexDefaultsAndGlobalDefaults() {
        let p = policy()
        XCTAssertEqual(p.mode, .protect); XCTAssertEqual(p.timeoutSeconds, 0)
        XCTAssertFalse(Settings().showInMenuBar); XCTAssertTrue(Settings().showPercentage); XCTAssertFalse(Settings().startAtLogin)
        XCTAssertEqual(Settings().retentionDays, 3); XCTAssertEqual(Settings().language, .system)
        XCTAssertEqual(Settings().samplingSeconds, 2); XCTAssertTrue(Settings().apps.isEmpty)
    }
    func testRecommendationsCeilThrough32GiBAndRoundAboveIt() {
        for (memory, expected) in [(8.0, 3.0), (12, 4), (16, 6), (24, 8), (31, 11), (32, 11), (33, 11), (34, 11), (34.5, 12), (48, 16), (64, 21), (96, 32), (128, 43), (192, 64)] {
            let t = Thresholds(memory: memory * GiB)
            XCTAssertEqual(t.emergency, expected * GiB, "\(memory) GiB")
            XCTAssertTrue(t.valid)
            XCTAssertEqual(t.level(t.emergency), .emergency)
            XCTAssertLessThan(t.level(t.emergency - 1), .emergency)
        }
        for value in [0.0, -.infinity, .infinity, .nan, 256 * MiB] {
            XCTAssertFalse(Thresholds(emergency: value).valid)
        }
    }
    func testLegacyCustomThresholdsPreserveEmergencyAndEncodeOnlyOneValue() throws {
        let legacy = Data(#"{"warning":17179869184,"high":25769803776,"critical":34359738368,"emergency":42949672960}"#.utf8)
        let t = try JSONDecoder().decode(Thresholds.self, from: legacy)
        XCTAssertEqual(t.emergency, 40 * GiB); XCTAssertTrue(t.valid)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(t)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["emergency"])
    }
    func testStableLargeProcessNeverKilledEvenWithCriticalPressure() {
        var d = Detector()
        for time in 0...180 {
            XCTAssertEqual(d.evaluate(bytes: 45 * GiB, time: Double(time), thresholds: Thresholds(memory: 64 * GiB), pressure: .critical,
                policy: policy(), eligible: true, cooldown: false), .none)
        }
    }
    func testUnrelatedSystemPressureCannotEndStableSmallCodex() {
        var d = Detector()
        for time in 0...90 {
            XCTAssertEqual(d.evaluate(bytes: 5 * GiB, time: Double(time), thresholds: Thresholds(memory: 64 * GiB), pressure: .critical,
                policy: policy(), eligible: true, cooldown: false), .none)
        }
    }
    func testGrowingProcessEndsAtSingleThresholdWithoutPauseOrTimeout() {
        var d = Detector()
        for time in 0...10 {
            let action = d.evaluate(bytes: (18 + Double(time) * 0.3) * GiB, time: Double(time), thresholds: Thresholds(memory: 64 * GiB), pressure: .normal,
                policy: policy(), eligible: true, cooldown: false)
            XCTAssertEqual(action, time == 10 ? .kill : .none)
        }
    }
    func testCustomThresholdControlsIntervention() {
        var d = Detector()
        for time in 0...20 {
            XCTAssertEqual(d.evaluate(bytes: (10 + Double(time) * 0.5) * GiB, time: Double(time), thresholds: Thresholds(emergency: 25 * GiB), pressure: .critical,
                policy: policy(), eligible: true, cooldown: false), .none)
        }
    }
    func testModesWhitelistIdentityAndCooldownBlockAllSignals() {
        for variant in 0...5 {
            var p = policy(); var eligible = true; var cooldown = false
            switch variant { case 0: p.mode = .monitor; case 1: p.mode = .alert; case 2: p.enabled = false
            case 3: p.identity.trusted = false; case 4: eligible = false; default: cooldown = true }
            var d = Detector()
            for time in 0...20 {
                XCTAssertEqual(d.evaluate(bytes: (20 + Double(time)) * GiB, time: Double(time), thresholds: Thresholds(memory: 64 * GiB), pressure: .critical,
                    policy: p, eligible: eligible, cooldown: cooldown), .none)
            }
        }
    }
    func testSlowLeakIsDetected() {
        var d = Detector(); var actions: [Decision] = []
        for time in 0...70 {
            actions.append(d.evaluate(bytes: (20 + Double(time) * 0.04) * GiB, time: Double(time), thresholds: Thresholds(memory: 64 * GiB), pressure: .normal,
                policy: policy(), eligible: true, cooldown: false))
        }
        XCTAssertTrue(actions.contains(.kill))
    }
    func testSamplingGapInvalidatesGrowthEvidence() {
        var h = History(); h.append(Sample(time: 0, bytes: 1)); h.append(Sample(time: 120, bytes: 900))
        XCTAssertNil(h.delta(seconds: 10)); XCTAssertEqual(h.samples.count, 1)
        var d = Detector()
        _ = d.evaluate(bytes: 10 * GiB, time: 0, thresholds: Thresholds(memory: 64 * GiB), pressure: .normal, policy: policy(), eligible: true, cooldown: false)
        XCTAssertEqual(d.evaluate(bytes: 40 * GiB, time: 120, thresholds: Thresholds(memory: 64 * GiB), pressure: .critical, policy: policy(), eligible: true, cooldown: false), .none)
    }
    func testHistoryBoundedAcrossLongSimulatedRun() {
        var h = History()
        for time in 0...259200 { h.append(Sample(time: Double(time), bytes: Double(time))) }
        XCTAssertLessThanOrEqual(h.samples.count, 301); XCTAssertEqual(h.delta(seconds: 30), 30)
    }
    func testHysteresisRequiresSustainedDrop() {
        var d = Detector(); let t = Thresholds(memory: 64 * GiB)
        for time in 0...4 { _ = d.evaluate(bytes: 17 * GiB, time: Double(time), thresholds: t, pressure: .normal, policy: policy(), eligible: false, cooldown: false) }
        XCTAssertEqual(d.level, .high)
        for time in 5...14 { _ = d.evaluate(bytes: 11 * GiB, time: Double(time), thresholds: t, pressure: .normal, policy: policy(), eligible: false, cooldown: false) }
        XCTAssertEqual(d.level, .high)
        _ = d.evaluate(bytes: 11 * GiB, time: 15, thresholds: t, pressure: .normal, policy: policy(), eligible: false, cooldown: false)
        XCTAssertEqual(d.level, .warning)
    }
}
