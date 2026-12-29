import Foundation
import Combine
import UserNotifications

// Foreground presentation only. Delivery in the background belongs to iOS, not this delegate.
private final class LinkNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
}

struct LinkNotificationPermission {
    let authorization: String
    let permitted: Bool
    let presentation: String
}

// Injectable system boundary for isolated scheduling/race checks; production uses only iOS.
@MainActor
protocol LinkNotificationCenter {
    func permission() async -> LinkNotificationPermission
    func authorize() async throws
    func pending() async -> [UNNotificationRequest]
    func delivered() async -> [UNNotificationRequest]
    func removePending(_ ids: [String])
    func removeDelivered(_ ids: [String])
    func add(_ request: UNNotificationRequest) async throws
}

@MainActor
private final class LinkSystemNotificationCenter: LinkNotificationCenter {
    private let center = UNUserNotificationCenter.current()
    private let delegate = LinkNotificationDelegate()
    init() { center.delegate = delegate }
    func permission() async -> LinkNotificationPermission {
        let settings = await center.notificationSettings()
        let authorization: String
        let permitted: Bool
        switch settings.authorizationStatus {
        case .notDetermined: authorization = "尚未请求授权"; permitted = false
        case .denied: authorization = "未获准，请在系统设置允许通知"; permitted = false
        case .authorized: authorization = "已获准"; permitted = true
        case .provisional: authorization = "临时授权（可能仅静默显示）"; permitted = true
        #if os(iOS)
        case .ephemeral: authorization = "临时有效授权"; permitted = true
        #endif
        @unknown default: authorization = "未知，需核实"; permitted = false
        }
        func label(_ setting: UNNotificationSetting) -> String {
            switch setting {
            case .enabled: return "允许"
            case .disabled: return "未允许"
            case .notSupported: return "不可用"
            @unknown default: return "未知"
            }
        }
        let sensitive = "不申请时效性权限，仅使用普通提醒"
        return LinkNotificationPermission(authorization: authorization, permitted: permitted,
            presentation: "横幅/alert：\(label(settings.alertSetting))；声音：\(label(settings.soundSetting))；时效性：\(sensitive)")
    }
    func authorize() async throws { _ = try await center.requestAuthorization(options: [.alert, .sound]) }
    func pending() async -> [UNNotificationRequest] { await center.pendingNotificationRequests() }
    func delivered() async -> [UNNotificationRequest] { await center.deliveredNotifications().map(\.request) }
    func removePending(_ ids: [String]) { center.removePendingNotificationRequests(withIdentifiers: ids) }
    func removeDelivered(_ ids: [String]) { center.removeDeliveredNotifications(withIdentifiers: ids) }
    func add(_ request: UNNotificationRequest) async throws { try await center.add(request) }
}

@MainActor
final class SleepPlanLinkNotifications: ObservableObject {
    @Published private(set) var authorization = "尚未读取"
    @Published private(set) var presentation = "尚未读取"
    @Published private(set) var schedule = "尚未核对本地提醒"
    @Published private(set) var pendingCount = 0
    @Published private(set) var checkedAt: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var requestingAuthorization = false
    @Published private(set) var reconciling = false

    private let store: SleepPlanLinkStore
    private let center: LinkNotificationCenter
    private let clock: () -> Date
    private static let prefix = "sleepplan-link.agreement."
    private var generation = 0
    private var worker: Task<Void, Never>?
    private var verifiedRequests: [UNNotificationRequest] = []
    private var deliveredRequests: [UNNotificationRequest] = []
    private var notificationsPermitted = false
    private var observing = false

    init(store: SleepPlanLinkStore, center: LinkNotificationCenter? = nil, clock: @escaping () -> Date = Date.init) {
        self.store = store
        self.center = center ?? LinkSystemNotificationCenter()
        self.clock = clock
    }

    // Called only by the user's button. Refresh/reconcile never asks for permission implicitly.
    func requestAuthorization() async {
        guard !requestingAuthorization else { return }
        requestingAuthorization = true
        defer { requestingAuthorization = false }
        var failure: String?
        do { try await center.authorize() }
        catch {
            failure = "通知授权请求失败（notification_authorization_failed）；请重试或在系统设置中核对。"
        }
        await reconcile()
        if let failure {
            // Keep the concrete scheduling failure first; authorization may fail independently.
            if let reconcileError = lastError { lastError = reconcileError + "\n" + failure }
            else { lastError = failure }
        }
    }

    // One worker coalesces reopen, authorization and command events. A newer saved revision wins.
    func reconcile() async {
        generation += 1
        reconciling = true; schedule = "正在核对，请等结果后再锁屏"
        if worker == nil {
            worker = Task { [weak self] in
                guard let self else { return }
                while true {
                    let generation = self.generation
                    await self.reconcileCurrent(generation: generation)
                    if generation == self.generation {
                        self.reconciling = false; self.worker = nil
                        return
                    }
                }
            }
        }
        let work = worker
        await work?.value
    }

    private func reconcileCurrent(generation: Int) async {
        let settings = await center.permission()
        guard generation == self.generation else { return }
        let permitted = settings.permitted
        authorization = settings.authorization; presentation = settings.presentation
        guard store.storageError == nil else {
            schedule = "本地约定不可读；提醒状态未知，未覆盖现有提醒"
            lastError = "约定存储不可核实（notification_plan_unavailable）"; checkedAt = nil
            return
        }

        let plan = store.document.agreement
        // One snapshot for the pass's desired set and rounding/obsolete decisions.
        let passNow = clock()
        let desired = permitted ? requests(for: plan, at: passNow) : []
        let allCurrent = requests(for: plan, at: passNow, includePast: true)
        let existing = await center.pending()
        guard generation == self.generation else { return }
        let owned = existing.filter { $0.identifier.hasPrefix(Self.prefix) }
        // Preserve a correctly scheduled current event through its <1s calendar rounding window.
        // Do not recreate an event whose saved absolute deadline has already passed.
        let roundingInFlight = permitted ? owned.filter { old in
            allCurrent.contains { wanted in
                matches(old, wanted) &&
                (deadline(for: old, in: plan) ?? .infinity) <= passNow.timeIntervalSince1970 &&
                ((old.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantPast) > passNow
            }
        } : []
        let expected = desired + roundingInFlight
        let obsolete = owned.filter { old in !expected.contains(where: { matches(old, $0) }) }.map(\.identifier)
        // Remove only this feature's requests; never clear another source's notifications.
        center.removePending(obsolete)
        let delivered = await center.delivered()
        guard generation == self.generation else { return }
        let keepDelivered = retainedIdentifiers(for: plan)
        let oldDelivered = delivered.filter { $0.identifier.hasPrefix(Self.prefix) && !keepDelivered.contains($0.identifier) }.map(\.identifier)
        center.removeDelivered(oldDelivered)
        let afterDeliveredRemoval = await center.delivered()
        guard generation == self.generation else { return }
        guard !afterDeliveredRemoval.contains(where: { oldDelivered.contains($0.identifier) }) else {
            fail("旧已送达提醒尚未清除（notification_delivered_removal_unconfirmed）；请重新核对。")
            return
        }
        if !obsolete.isEmpty {
            let afterRemoval = await center.pending()
            guard generation == self.generation else { return }
            guard !afterRemoval.contains(where: { obsolete.contains($0.identifier) }) else {
                fail("旧提醒尚未移除（notification_removal_unconfirmed）；未安排新提醒，请重新核对。")
                return
            }
        }
        do {
            for request in desired where !owned.contains(where: { matches($0, request) }) {
                guard generation == self.generation else { return }
                // Do not re-create an event that became past while waiting for the system.
                let addNow = clock()
                guard let deadline = deadline(for: request, in: plan), deadline > addNow.timeIntervalSince1970,
                      let fire = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate(), fire > addNow else { continue }
                try await center.add(request)
                // The one worker has not started its next pass yet: no newer add can be removed here.
                guard generation == self.generation else {
                    if !retainedIdentifiers(for: store.document.agreement).contains(request.identifier) {
                        center.removePending([request.identifier]); center.removeDelivered([request.identifier])
                    }
                    return
                }
                // An async add can finish after its absolute deadline; do not leave a late catch-up pending.
                if deadline <= clock().timeIntervalSince1970 { center.removePending([request.identifier]) }
            }
        } catch {
            guard generation == self.generation else { return }
            center.removePending(desired.map(\.identifier))
            fail("提醒安排未完成（notification_add_failed）；约定仍已保存，请重开或重新核对修复。")
            return
        }
        let verified = await center.pending().filter { $0.identifier.hasPrefix(Self.prefix) }
        var verifiedDelivered = await center.delivered().filter { $0.identifier.hasPrefix(Self.prefix) }
        guard generation == self.generation else { return }
        // A removed pending request may appear as delivered after the earlier cleanup snapshot.
        let lateDelivered = verifiedDelivered.filter { !keepDelivered.contains($0.identifier) }.map(\.identifier)
        if !lateDelivered.isEmpty {
            center.removeDelivered(lateDelivered)
            verifiedDelivered = await center.delivered().filter { $0.identifier.hasPrefix(Self.prefix) }
            guard generation == self.generation else { return }
        }
        // Check the entire latest owned set, including different old IDs arriving during cleanup.
        guard verifiedDelivered.allSatisfy({ keepDelivered.contains($0.identifier) }) else {
            fail("旧已送达提醒尚未清除（notification_delivered_removal_unconfirmed）；请重新核对。")
            return
        }
        let now = clock()
        let future = requests(for: plan, at: now)
        guard (!permitted || future.allSatisfy({ wanted in verified.contains(where: { matches($0, wanted) }) })),
              verified.allSatisfy({ actual in expected.contains(where: { matches(actual, $0) }) }) else {
            fail("系统待发提醒与本修订不一致（notification_verification_failed）；约定已保存，请重新核对。")
            return
        }
        pendingCount = verified.filter { (($0.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantPast) > now }.count
        verifiedRequests = verified
        deliveredRequests = verifiedDelivered
        notificationsPermitted = permitted
        checkedAt = now; lastError = nil
        if !permitted {
            schedule = "未安排：通知未获准；约定保存不受影响"
        } else if let plan, !plan.cancelled, now.timeIntervalSince1970 < plan.end {
            schedule = "本修订未来提醒已核对：\(pendingCount) 条；不表示已经送达或执行限制"
        } else {
            schedule = "没有活动约定；本功能待发提醒已清空"
        }
    }

    private func fail(_ message: String) {
        lastError = message; checkedAt = nil
        schedule = "本地提醒未核实完成；不要视为已安排"
    }

    // Read-only foreground polling. No re-scheduling, permission prompt or delivery inference.
    func observe() async {
        guard !reconciling, !observing, store.storageError == nil else { return }
        observing = true
        defer { observing = false }
        let token = generation
        let settings = await center.permission()
        let pending = await center.pending()
        let delivered = await center.delivered()
        guard token == generation, !reconciling else { return }
        authorization = settings.authorization; presentation = settings.presentation
        notificationsPermitted = settings.permitted
        verifiedRequests = pending.filter { $0.identifier.hasPrefix(Self.prefix) }
        deliveredRequests = delivered.filter { $0.identifier.hasPrefix(Self.prefix) }
        pendingCount = verifiedRequests.count; checkedAt = clock()
        // A read cannot erase an earlier scheduling error.
        if lastError == nil {
            schedule = "系统核对：本功能待发 \(pendingCount) 条，通知中心记录 \(deliveredRequests.count) 条。"
        }
    }

    private func identifier(for plan: LinkAgreement, event: LinkReminderTimeline.Event) -> String {
        let revision = event == .end ? plan.revision : (plan.startReminderRevision ?? plan.revision)
        return Self.prefix + plan.id.uuidString.lowercased() + "." + revision.uuidString.lowercased() + "." + event.rawValue
    }
    private func retainedIdentifiers(for plan: LinkAgreement?) -> Set<String> {
        // Normal completion keeps this revision's delivered history, including the end banner.
        guard let plan, !plan.cancelled else { return [] }
        return Set(LinkReminderTimeline.Event.allCases.map { identifier(for: plan, event: $0) })
    }

    func countdownStatus(at date: Date, compact: Bool = false) -> String {
        guard store.storageError == nil else { return "状态未知：约定不可读" }
        guard !reconciling else { return "正在核对" }
        guard checkedAt != nil else { return lastError == nil ? "尚未核实" : "错误：核对失败" }
        guard let plan = store.document.agreement, !plan.cancelled else { return "无活动约定" }
        if let error = lastError { return "错误：\(error)" }
        let events = LinkReminderTimeline.Event.countdownEvents
        let ids = Set(events.map { identifier(for: plan, event: $0) })
        let wanted = requests(for: plan, at: date, includePast: true).filter { ids.contains($0.identifier) }
        let pending = wanted.filter { request in
            verifiedRequests.contains(where: { matches($0, request) }) &&
            ((request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantPast) > date
        }.count
        let delivered = Set(deliveredRequests.filter { ids.contains($0.identifier) }.map(\.identifier)).count
        guard notificationsPermitted else {
            if compact { return "未获准 · 待发 \(pending)/10" }
            return "通知未获准：系统待发 \(pending)/10 条倒计时，不保证呈现"
        }
        let future = plan.reminder.futureEvents(at: date.timeIntervalSince1970).filter { $0.countdownSeconds != nil }.count
        if compact { return "\(pending < future ? "缺项 · " : "")待发 \(pending)/10 · 记录 \(delivered)/10" }
        let state = pending < future ? "未完整提交，请核对 / 修复；" : ""
        return "\(state)系统待发 \(pending)/10 条倒计时，未来应有 \(future) 条；通知中心记录 \(delivered)/10 条。已提交≠逐秒呈现，已过秒不补发。"
    }

    // A pending check is evidence of scheduling only, never of delivery.
    func reminderStatus(_ event: LinkReminderTimeline.Event, at date: Date, compact: Bool = false) -> String {
        guard store.storageError == nil else { return "状态未知：约定不可读" }
        guard !reconciling else { return "正在核对" }
        guard checkedAt != nil else { return lastError == nil ? "尚未核实" : "错误：核对失败" }
        guard let plan = store.document.agreement, !plan.cancelled else { return "无活动约定" }
        let timeline = plan.reminder
        let id = identifier(for: plan, event: event)
        if deliveredRequests.contains(where: { $0.identifier == id }) {
            return compact ? "通知中心有记录" : "通知中心有记录（核对时）；声音/横幅仍需本人确认"
        }
        if let error = lastError { return "错误：\(error)" }
        if let wanted = requests(for: plan, at: date, includePast: true).first(where: { $0.identifier == id }),
           verifiedRequests.contains(where: { matches($0, wanted) }),
           ((wanted.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantPast) > date {
            if compact { return notificationsPermitted ? "系统待发" : "未获准 · 系统仍有待发项" }
            return notificationsPermitted ? "已安排待发（系统核对时）≠已送达" : "系统仍有待发项；通知未获准，不保证呈现"
        }
        guard timeline.time(for: event) > date.timeIntervalSince1970 else {
            if compact { return "已过时点 · 送达未核实" }
            return "已过时点；核对时无通知中心记录，送达未核实，不补发"
        }
        guard notificationsPermitted else {
            return "未安排：通知未获准"
        }
        guard let wanted = requests(for: plan, at: date).first(where: { $0.identifier.hasSuffix("." + event.rawValue) }) else {
            return "未安排，请核对 / 修复"
        }
        return verifiedRequests.contains(where: { matches($0, wanted) })
            ? (compact ? "系统待发" : "已安排待发（系统核对时）≠已送达") : "未安排，请核对 / 修复"
    }

    private func deadline(for request: UNNotificationRequest, in plan: LinkAgreement?) -> Double? {
        guard let plan, let event = LinkReminderTimeline.Event.allCases.first(where: {
            identifier(for: plan, event: $0) == request.identifier
        }) else { return nil }
        return plan.reminder.time(for: event)
    }

    private func requests(for plan: LinkAgreement?, at now: Date, includePast: Bool = false) -> [UNNotificationRequest] {
        guard let plan, !plan.cancelled else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let timeline = plan.reminder
        let events = includePast ? LinkReminderTimeline.Event.allCases : timeline.futureEvents(at: now.timeIntervalSince1970)
        return events.map { event in
            // Calendar triggers have whole-second precision. UTC preserves the saved absolute instant.
            let fire = Date(timeIntervalSince1970: ceil(timeline.time(for: event)))
            var components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            components.calendar = calendar; components.timeZone = calendar.timeZone
            let content = UNMutableNotificationContent()
            if let seconds = event.countdownSeconds {
                content.title = "作息倒计时：\(seconds) 秒"
                content.body = timeline.countdownNotificationMessage(seconds: seconds)
                // Use ordinary alerts only. No time-sensitive entitlement.
            } else if event == .start {
                content.title = "作息约定开始了"
                content.body = timeline.closingMessage
            } else {
                content.title = "作息约定结束了"
                content.body = "这是双方确认的本地作息提醒。本演示不会限制 App。"
            }
            content.sound = .default
            let identifier = identifier(for: plan, event: event)
            return UNNotificationRequest(identifier: identifier, content: content,
                trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        }
    }

    private func matches(_ actual: UNNotificationRequest, _ wanted: UNNotificationRequest) -> Bool {
        guard actual.identifier == wanted.identifier, actual.content.title == wanted.content.title,
              actual.content.body == wanted.content.body,
              let actualSound = actual.content.sound, let wantedSound = wanted.content.sound,
              actualSound.isEqual(wantedSound),
              let left = actual.trigger as? UNCalendarNotificationTrigger,
              let right = wanted.trigger as? UNCalendarNotificationTrigger else { return false }
        if #available(iOS 15.0, macOS 12.0, *), actual.content.interruptionLevel != wanted.content.interruptionLevel { return false }
        return !left.repeats && left.dateComponents == right.dateComponents
    }
}

extension SleepPlanLinkNotifications: ReminderReconciler {}
