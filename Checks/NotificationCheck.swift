import Foundation
import UserNotifications

@MainActor
private final class FakeCenter: LinkNotificationCenter {
    var requests: [UNNotificationRequest] = []
    var deliveredRequests: [UNNotificationRequest] = []
    var addCount = 0
    func permission() async -> LinkNotificationPermission {
        LinkNotificationPermission(authorization: "allowed", permitted: true, presentation: "smoke")
    }
    func authorize() async throws { }
    func pending() async -> [UNNotificationRequest] { requests }
    func delivered() async -> [UNNotificationRequest] { deliveredRequests }
    func removePending(_ ids: [String]) { requests.removeAll { ids.contains($0.identifier) } }
    func removeDelivered(_ ids: [String]) { deliveredRequests.removeAll { ids.contains($0.identifier) } }
    func add(_ request: UNNotificationRequest) async throws {
        requests.removeAll { $0.identifier == request.identifier }
        requests.append(request); addCount += 1
    }
}

@main
struct NotificationCheck {
    @MainActor
    static func main() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var now = 4_000_000_000.0 // Isolated virtual time, never a real plan.
        let clock = { Date(timeIntervalSince1970: now) }
        let store = SleepPlanLinkStore(file: directory.appendingPathComponent("smoke.json"), clock: clock)
        let center = FakeCenter()
        let notifications = SleepPlanLinkNotifications(store: store, center: center, clock: clock)
        // Real Store validation and persisted reloads, with isolated virtual clocks/files.
        for duration in [60.0, 120.0] {
            let file = directory.appendingPathComponent("short-\(Int(duration)).json")
            let shortStore = SleepPlanLinkStore(file: file, clock: clock)
            let command = LinkPlanCommand(command_id: UUID(), action: "commit_sleep_plan", plan_id: nil, revision: nil,
                start: now + 60, end: now + 60 + duration, allowance_seconds: 180)
            let shortReceipt = try shortStore.receive(command, sequence: 1, sessionID: "short")
            precondition(shortReceipt.failure == nil)
            let restored = SleepPlanLinkStore(file: file, clock: clock)
            precondition(restored.storageError == nil && restored.document.agreement!.valid)
            precondition(restored.document.agreement!.end - restored.document.agreement!.start == duration)
            precondition(restored.document.agreement!.allowanceSeconds == 180)
        }
        func rejected(start: Double, end: Double, allowance: Double, previous: LinkAgreement? = nil) {
            let command = LinkPlanCommand(command_id: UUID(), action: previous == nil ? "commit_sleep_plan" : "update_sleep_plan",
                plan_id: previous?.id, revision: previous?.revision, start: start, end: end, allowance_seconds: allowance)
            do { _ = try LinkAgreement(command: command, at: now, replacing: previous); preconditionFailure("Invalid timing accepted") }
            catch { precondition((error as? LinkPlanFailure) == .invalidCommand) }
        }
        rejected(start: now + 60, end: now + 119, allowance: 180) // 59-second plan.
        rejected(start: now + 60, end: now + 120, allowance: 59)
        rejected(start: now, end: now + 60, allowance: 180) // Confirmation shift leaves only 50 seconds.
        let prefix = "sleepplan-link.agreement."
        let unrelated = UNNotificationRequest(identifier: "other.feature.keep", content: UNMutableNotificationContent(), trigger: nil)
        center.requests = [unrelated]; center.deliveredRequests = [unrelated]
        func ownedPending() -> [UNNotificationRequest] { center.requests.filter { $0.identifier.hasPrefix(prefix) } }
        func ownedDelivered() -> [UNNotificationRequest] { center.deliveredRequests.filter { $0.identifier.hasPrefix(prefix) } }
        func deliverDue() {
            let due = ownedPending().filter {
                ($0.trigger as! UNCalendarNotificationTrigger).nextTriggerDate()!.timeIntervalSince1970 <= now
            }
            center.removePending(due.map(\.identifier))
            center.deliveredRequests.append(contentsOf: due)
        }
        var sequence = 0
        func save(_ action: String, delay: Double = 60) throws {
            let previous = store.document.agreement
            let command = LinkPlanCommand(command_id: UUID(), action: action,
                plan_id: action == "commit_sleep_plan" ? nil : previous?.id,
                revision: action == "commit_sleep_plan" ? nil : previous?.revision,
                start: action == "cancel_sleep_plan" ? nil : now + delay,
                end: action == "cancel_sleep_plan" ? nil : now + delay + 900,
                allowance_seconds: action == "cancel_sleep_plan" ? nil : 900)
            sequence += 1
            let receipt = try store.receive(command, sequence: sequence, sessionID: "smoke")
            precondition(receipt.failure == nil)
        }
        try save("commit_sleep_plan", delay: 60.25)
        let firstPlan = store.document.agreement!
        // Upgrade from the previous one-T-10 release, in both system lists.
        let legacy = UNNotificationRequest(identifier: prefix + firstPlan.id.uuidString.lowercased() + "." + firstPlan.revision.uuidString.lowercased() + ".prestart",
            content: UNMutableNotificationContent(), trigger: nil)
        center.requests.append(legacy); center.deliveredRequests.append(legacy)
        await notifications.reconcile()
        precondition(ownedPending().count == 12 && Set(ownedPending().map(\.identifier)).count == 12 && notifications.lastError == nil)
        precondition(ownedDelivered().isEmpty)
        for request in ownedPending() {
            let event = LinkReminderTimeline.Event(rawValue: String(request.identifier.split(separator: ".").last!))!
            let fire = (request.trigger as! UNCalendarNotificationTrigger).nextTriggerDate()!
            precondition(fire.timeIntervalSince1970 == ceil(firstPlan.reminder.time(for: event)))
            precondition(request.content.sound?.isEqual(UNNotificationSound.default) == true)
            precondition(notifications.reminderStatus(event, at: clock()).contains("待发"))
            if let seconds = event.countdownSeconds {
                precondition(request.content.title == "作息倒计时：\(seconds) 秒")
                precondition(request.content.body == firstPlan.reminder.countdownNotificationMessage(seconds: seconds))
                precondition(request.content.interruptionLevel != .timeSensitive)
            } else if event == .start {
                precondition(request.content.title == "作息约定开始了" && request.content.body == firstPlan.reminder.closingMessage)
            } else {
                precondition(request.content.title == "作息约定结束了" && !request.content.body.isEmpty)
            }
        }
        precondition(notifications.countdownStatus(at: clock()).contains("系统待发 10/10"))
        precondition(notifications.countdownStatus(at: clock(), compact: true) == "待发 10/10 · 记录 0/10")
        precondition(notifications.reminderStatus(.start, at: clock(), compact: true) == "系统待发")
        await notifications.observe()
        precondition(notifications.pendingCount == 12)
        let adds = center.addCount
        await notifications.reconcile()
        precondition(center.addCount == adds)
        let oldIDs = Set(ownedPending().map(\.identifier))
        now = firstPlan.start + 1
        deliverDue()
        await notifications.reconcile()
        precondition(ownedPending().count == 1 && ownedDelivered().count == 11 && center.addCount == adds)
        precondition(notifications.countdownStatus(at: clock()).contains("系统待发 0/10"))
        precondition(notifications.countdownStatus(at: clock()).contains("通知中心记录 10/10"))
        precondition(notifications.countdownStatus(at: clock(), compact: true) == "待发 0/10 · 记录 10/10")
        let running = store.document.agreement!
        let oldEndID = ownedPending().first!.identifier
        rejected(start: running.start + 1, end: now + 60, allowance: 180, previous: running)
        rejected(start: running.start, end: now + LinkAgreement.minimumUpdateEndLead - 0.01, allowance: 180, previous: running)
        rejected(start: running.start, end: now, allowance: 180, previous: running)
        let edit = LinkPlanCommand(command_id: UUID(), action: "update_sleep_plan", plan_id: running.id,
            revision: running.revision, start: running.start, end: running.start + 60, allowance_seconds: 180)
        sequence += 1
        let editedReceipt = try store.receive(edit, sequence: sequence, sessionID: "smoke")
        precondition(editedReceipt.failure == nil)
        let edited = store.document.agreement!
        precondition(edited.start == running.start && edited.confirmationEnd == running.confirmationEnd)
        precondition(edited.id == running.id && edited.revision != running.revision && edited.reminder.closingMessage == running.reminder.closingMessage)
        await notifications.reconcile()
        precondition(ownedPending().count == 1 && ownedPending().first!.identifier.hasSuffix(".end"))
        precondition(ownedPending().first!.identifier != oldEndID && ownedDelivered().count == 11)
        precondition(center.addCount == adds + 1 && notifications.lastError == nil)
        await notifications.reconcile()
        precondition(center.addCount == adds + 1) // Running end edit does not duplicate requests.
        let reopened = SleepPlanLinkStore(file: directory.appendingPathComponent("smoke.json"), clock: clock)
        precondition(reopened.storageError == nil && reopened.document.agreement!.startReminderRevision == running.revision)
        // Ten-second boundary is inclusive, remains future, and never restarts start/confirmation.
        now = running.start + 50
        let boundary = LinkPlanCommand(command_id: UUID(), action: "update_sleep_plan", plan_id: edited.id,
            revision: edited.revision, start: edited.start, end: now + LinkAgreement.minimumUpdateEndLead, allowance_seconds: 60)
        sequence += 1
        let boundaryReceipt = try store.receive(boundary, sequence: sequence, sessionID: "smoke")
        precondition(boundaryReceipt.failure == nil && store.document.agreement!.start == running.start)
        await notifications.reconcile()
        precondition(ownedPending().count == 1 && ownedDelivered().count == 11)
        now = store.document.agreement!.end + 1
        deliverDue()
        await notifications.reconcile()
        precondition(ownedPending().isEmpty && ownedDelivered().contains { $0.identifier.hasSuffix(".end") })
        // Keep the original before-start full reschedule and cancellation coverage.
        try save("commit_sleep_plan", delay: 60)
        await notifications.reconcile()
        let beforeIDs = Set(ownedPending().map(\.identifier))
        now += 1
        try save("update_sleep_plan", delay: 120)
        await notifications.reconcile()
        precondition(ownedPending().count == 12 && notifications.pendingCount == 12 && notifications.lastError == nil)
        precondition(Set(ownedPending().map(\.identifier)).isDisjoint(with: oldIDs) && ownedDelivered().isEmpty)
        precondition(Set(ownedPending().map(\.identifier)).isDisjoint(with: beforeIDs))
        let updatedAdds = center.addCount
        await notifications.reconcile()
        precondition(center.addCount == updatedAdds)
        let updatedPlan = store.document.agreement!
        now = updatedPlan.start - 9
        deliverDue()
        await notifications.reconcile()
        precondition(ownedPending().count == 11 && ownedDelivered().count == 1 && center.addCount == updatedAdds)
        try save("cancel_sleep_plan")
        await notifications.reconcile()
        precondition(ownedPending().isEmpty && ownedDelivered().isEmpty && notifications.pendingCount == 0 && notifications.lastError == nil)
        precondition(notifications.countdownStatus(at: clock()) == "无活动约定")
        // Reopening during the countdown removes elapsed requests, never adds catch-up banners.
        try save("commit_sleep_plan", delay: 60.75)
        await notifications.reconcile()
        let finalPlan = store.document.agreement!
        let finalAdds = center.addCount
        now = finalPlan.start - 5.5
        await notifications.reconcile()
        precondition(ownedPending().count == 7 && center.addCount == finalAdds && notifications.lastError == nil)
        precondition(notifications.countdownStatus(at: clock()).contains("系统待发 5/10"))
        now = finalPlan.end + 1
        deliverDue()
        await notifications.reconcile()
        precondition(ownedPending().isEmpty && ownedDelivered().count == 7 && center.addCount == finalAdds && notifications.lastError == nil)
        precondition(center.requests.map(\.identifier) == [unrelated.identifier])
        precondition(center.deliveredRequests.contains { $0.identifier == unrelated.identifier })
        try save("commit_sleep_plan", delay: 60)
        await notifications.reconcile()
        now = store.document.agreement!.start + 1
        deliverDue()
        try save("cancel_sleep_plan")
        await notifications.reconcile()
        precondition(ownedPending().isEmpty && ownedDelivered().isEmpty && notifications.lastError == nil)
        print("PASS notification smoke: twelve timed requests, ten offline lines with ordinary sound, 10/10 status, legacy migration, update/cancel cleanup, no duplicates/catch-up, retained completion history")
    }
}
