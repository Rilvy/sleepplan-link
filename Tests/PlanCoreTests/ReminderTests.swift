import Foundation

// Normal offline countdown smoke; no phone or notification delivery.
import XCTest
@testable import PlanCore
final class ReminderTests: XCTestCase {
    func testTimelineAndClosing() {
        let id = UUID(), revision = UUID()
        let plan = LinkReminderTimeline(planID: id, revision: revision, start: 1000, end: 1900, cancelled: false)
        var lines: [String] = []
        for seconds in stride(from: 10, through: 0, by: -1) {
            let now = 1000 - Double(seconds)
            precondition(plan.countdown(at: now) == seconds)
            let message = plan.foregroundMessage(at: now)!
            precondition(!message.isEmpty)
            if seconds > 0 { lines.append(message) }
        }
        precondition(Set(lines).count == 10)
        precondition(LinkReminderTimeline.Event.allCases.count == 12)
        let events = LinkReminderTimeline.Event.countdownEvents
        precondition(events.compactMap(\.countdownSeconds) == Array(stride(from: 10, through: 1, by: -1)))
        var notificationLines: [String] = []
        for event in events {
            let seconds = event.countdownSeconds!
            precondition(plan.time(for: event) == 1000 - Double(seconds))
            let message = plan.countdownNotificationMessage(seconds: seconds)
            XCTAssertEqual(message, LinkReminderTimeline.prestartMessages[10 - seconds])
            XCTAssertFalse(LinkReminderTimeline.messages.contains(message))
            notificationLines.append(message)
        }
        precondition(Set(notificationLines).count == 10)
        // At T-4.5, T-5 is already past: four countdowns plus start/end remain.
        let remaining: [LinkReminderTimeline.Event] = [.countdown4, .countdown3, .countdown2, .countdown1, .start, .end]
        precondition(plan.futureEvents(at: 995.5) == remaining)
        precondition(plan.futureEvents(at: 995) == remaining) // Equal deadlines are not future.
        precondition(plan.futureEvents(at: 1000) == [.end])
        precondition(plan.futureEvents(at: 1900).isEmpty)
        let fractional = LinkReminderTimeline(planID: id, revision: revision, start: 1000.25, end: 1900.25, cancelled: false)
        for event in events {
            precondition(ceil(fractional.time(for: event)) == 1001 - Double(event.countdownSeconds!))
        }
        let restored = LinkReminderTimeline(planID: id, revision: revision, start: 1000, end: 1900, cancelled: false)
        precondition(restored.closingMessage == plan.closingMessage)
        for seconds in 1...10 {
            precondition(restored.countdownNotificationMessage(seconds: seconds) == plan.countdownNotificationMessage(seconds: seconds))
        }
        precondition(plan.foregroundMessage(at: 1000) == plan.closingMessage)
        var presentation = LinkClosingPresentation()
        presentation.observe(plan, at: 990, active: true)
        presentation.observe(plan, at: 1000, active: true)
        precondition(presentation.visible)
        presentation.finish() // View calls this after its mounted one-second display task.
        precondition(!presentation.visible)
        precondition(plan.countdown(at: 1001) == nil)
        for duration in [60.0, 120.0] {
            let short = LinkReminderTimeline(planID: id, revision: revision, start: 1000, end: 1000 + duration, cancelled: false)
            precondition(short.futureEvents(at: 989).count == 12)
            precondition(short.futureEvents(at: 1000) == [.end])
            precondition(short.futureEvents(at: 1000 + duration).isEmpty)
            presentation.observe(short, at: 1000.5, active: true)
            precondition(!presentation.visible) // A consumed zero never replays for an end edit.
        }
        print("PASS countdown smoke: accepted 10-to-0 display, 12 event times, ten stable offline notification lines, future-only projection, fractional seconds")
    }
}
