import XCTest
@testable import PlanCore

final class SleepPlanStateTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testImmediateRestrictionAndExactPlanEnd() {
        let plan = SleepPlan(startedAt: start)
        XCTAssertEqual(plan.phase(at: start), .restricted)
        XCTAssertEqual(plan.phase(at: plan.planEnd.addingTimeInterval(-0.001)), .restricted)
        XCTAssertEqual(plan.phase(at: plan.planEnd), .ended)
    }

    func testAllowanceIsImmediateAndExpiresAtBoundary() throws {
        var plan = SleepPlan(startedAt: start)
        let grantedAt = start.addingTimeInterval(60)
        try plan.grant(at: grantedAt)
        let until = try XCTUnwrap(plan.grantUntil)
        XCTAssertEqual(until.timeIntervalSince(grantedAt), 20 * 60)
        XCTAssertEqual(plan.phase(at: grantedAt), .allowed)
        XCTAssertEqual(plan.phase(at: until.addingTimeInterval(-0.001)), .allowed)
        XCTAssertEqual(plan.phase(at: until), .restricted)
        XCTAssertEqual(plan.planEnd, start.addingTimeInterval(45 * 60))
    }

    func testSecondAllowanceRejectedEvenAfterFirstExpires() throws {
        var plan = SleepPlan(startedAt: start)
        try plan.grant(at: start)
        let previous = plan
        XCTAssertThrowsError(try plan.grant(at: start.addingTimeInterval(21 * 60)))
        XCTAssertEqual(plan, previous)
    }

    func testLateAllowanceMustNotRelockAfterPlanEnd() throws {
        var plan = SleepPlan(startedAt: start)
        try plan.grant(at: start.addingTimeInterval(40 * 60))
        let until = try XCTUnwrap(plan.grantUntil)
        XCTAssertGreaterThan(until, plan.planEnd)
        XCTAssertEqual(plan.phase(at: plan.planEnd), .ended)
        XCTAssertEqual(plan.phase(at: until), .ended)
        XCTAssertEqual(plan.phase(at: until.addingTimeInterval(60)), .ended)
    }

    func testExpiredPlanRejectsGrantWithoutChangingState() {
        var plan = SleepPlan(startedAt: start)
        let previous = plan
        let end = plan.planEnd
        XCTAssertThrowsError(try plan.grant(at: end))
        XCTAssertEqual(plan, previous)
    }

    func testOldCallbackCannotChangeNewActivePlan() {
        let plan = SleepPlan(startedAt: start)
        let oldID = UUID()
        XCTAssertFalse(plan.acceptsCallback(planID: oldID, at: start))
        XCTAssertTrue(plan.acceptsCallback(planID: plan.id, at: start))
        XCTAssertTrue(plan.acceptsCallback(planID: oldID, at: plan.planEnd))
    }

    func testFinishRemovesPlanAndDeadlinesButKeepsExecutionResult() throws {
        var plan = SleepPlan(startedAt: start)
        try plan.grant(at: start)
        var state = SleepPlanSnapshot()
        state.plan = plan
        state.lastAppliedPhase = .allowed
        state.finish(source: "monitor.intervalDidEnd", at: plan.planEnd)
        XCTAssertNil(state.plan)
        XCTAssertEqual(state.lastAppliedPhase, .idle)
        XCTAssertEqual(state.lastResult?.source, "monitor.intervalDidEnd")
        XCTAssertEqual(state.lastResult?.at, plan.planEnd)
    }
}
