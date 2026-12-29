import Foundation
import XCTest
@testable import PlanCore

@MainActor
private final class DisabledReminders: ReminderReconciler {
    var calls = 0
    func reconcile() async { calls += 1 }
}

final class AgreementTests: XCTestCase {
    @MainActor
    private func withStore(_ run: @MainActor (SleepPlanLinkStore, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("fixture.json")
        let store = SleepPlanLinkStore(file: url, clock: { Date(timeIntervalSince1970: 1000) })
        try await run(store, url)
    }

    private func draft(id: UUID = UUID(), start: Double = 1000, end: Double = 1200) -> LinkPlanCommand {
        LinkPlanCommand(command_id: id, action: "commit_sleep_plan", plan_id: nil, revision: nil,
                        start: start, end: end, allowance_seconds: 60)
    }

    func testStrictKeysAndUnsupportedCommand() throws {
        let json = try JSONEncoder().encode(draft())
        let duplicate = #"{"command_id":"00000000-0000-4000-8000-000000000001","action":"commit_sleep_plan","start":1000,"end":1200,"end":1300,"allowance_seconds":180}"#
        XCTAssertThrowsError(try LinkPlanCommand.decode(Data(duplicate.utf8)))
        XCTAssertThrowsError(try LinkPlanCommand.decode(Data(repeating: 32, count: 4097)))
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        obj["extra"] = "unexpected"
        XCTAssertThrowsError(try LinkPlanCommand.decode(JSONSerialization.data(withJSONObject: obj)))
        obj.removeValue(forKey: "extra")
        obj["start"] = NSNull()
        XCTAssertThrowsError(try LinkPlanCommand.decode(JSONSerialization.data(withJSONObject: obj)))
        obj["action"] = "grant_temporary_access"
        XCTAssertThrowsError(try LinkPlanCommand.decode(JSONSerialization.data(withJSONObject: obj)))
    }

    func testReceiptRestoredAfterRestart() async throws {
        try await withStore { store, file in
            let original = self.draft()
            _ = try store.receive(original, sequence: 1, sessionID: "A")
            let first = try XCTUnwrap(store.document.agreement)
            let restored = SleepPlanLinkStore(file: file, clock: { Date(timeIntervalSince1970: 1020) })
            let replay = try restored.receive(original, sequence: 1, sessionID: "B")
            XCTAssertNil(replay.failure)
            XCTAssertEqual(restored.document.receipts.count, 1)
            XCTAssertEqual(restored.document.agreement?.revision, first.revision)
            XCTAssertThrowsError(try restored.receive(self.draft(id: original.command_id, end: 2000), sequence: 2, sessionID: "A"))
            XCTAssertThrowsError(try restored.receive(self.draft(), sequence: 1, sessionID: "A"))
            XCTAssertEqual(try restored.receive(self.draft(), sequence: 2, sessionID: "A").failure, .activePlan)
        }
    }

    func testTimingBoundaryAndStaleEdits() async throws {
        try await withStore { store, _ in
            XCTAssertEqual(try store.receive(self.draft(end: 1069), sequence: 1, sessionID: "s").failure, .invalidCommand)
            _ = try store.receive(self.draft(end: 1070), sequence: 2, sessionID: "s")
            let p = try XCTUnwrap(store.document.agreement)
            XCTAssertEqual(p.start, 1010)
            XCTAssertEqual(p.phase(at: 1009), .confirming)
            XCTAssertEqual(p.phase(at: 1010), .scheduled)
            XCTAssertEqual(p.phase(at: 1070), .ended)
            let stale = LinkPlanCommand(command_id: UUID(), action: "cancel_sleep_plan", plan_id: p.id,
                revision: UUID(), start: nil, end: nil, allowance_seconds: nil)
            XCTAssertEqual(try store.receive(stale, sequence: 3, sessionID: "s").failure, .stalePlan)
            XCTAssertFalse(try XCTUnwrap(store.document.agreement).cancelled)
        }
    }

    func testCorruptStoreFailsClosed() async throws {
        try await withStore { _, file in
            let broken = Data("incomplete".utf8)
            try broken.write(to: file)
            let bad = SleepPlanLinkStore(file: file)
            XCTAssertThrowsError(try bad.status())
            XCTAssertThrowsError(try bad.receive(self.draft(), sequence: 1, sessionID: "s"))
            XCTAssertEqual(try Data(contentsOf: file), broken)
        }
    }

    func testMockLifecycleWhenAlertsUnavailable() async throws {
        try await withStore { store, _ in
            let reminders = DisabledReminders()
            let peer = DemoTransport(provider: SleepPlanLinkProvider(store: store, notifications: reminders),
                                     clock: { Date(timeIntervalSince1970: 1000) })
            await peer.create(delay: 1, minutes: 480)
            let first = try XCTUnwrap(store.document.agreement)
            await peer.retry()
            XCTAssertEqual(store.document.receipts.count, 1)
            await peer.change(first, minutes: 495)
            let second = try XCTUnwrap(store.document.agreement)
            XCTAssertEqual(second.id, first.id)
            XCTAssertNotEqual(second.revision, first.revision)
            await peer.cancel(second)
            let final = try store.status()
            XCTAssertEqual(final.phase, "cancelled")
            XCTAssertEqual(final.applied_phase, "idle")
            XCTAssertFalse(final.selection_saved)
            XCTAssertNil(final.plan_id)
            XCTAssertEqual(reminders.calls, 4)
        }
    }

    func testRunningWindowCannotBeMoved() throws {
        let p = try LinkAgreement(command: draft(start: 1010), at: 1000, replacing: nil)
        let valid = try LinkAgreement(command: draft(start: 1010, end: 1100), at: 1090, replacing: p)
        XCTAssertEqual(valid.reminder.closingMessage, p.reminder.closingMessage)
        XCTAssertEqual(valid.startReminderRevision, p.revision)
        XCTAssertThrowsError(try LinkAgreement(command: draft(start: 1011), at: 1090, replacing: p))
        XCTAssertThrowsError(try LinkAgreement(command: draft(start: 1010, end: 1099), at: 1090, replacing: p))
    }
}
