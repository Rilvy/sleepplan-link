import Foundation
#if canImport(Combine)
import Combine
typealias PlanObservable = ObservableObject
#else
protocol PlanObservable: AnyObject {}
#endif

// This is an agreement store, not a Screen Time executor. All wire times are Unix seconds.
enum LinkPlanPhase: String, Codable {
    case idle, confirming, scheduled, ended, cancelled
    var title: String {
        switch self {
        case .idle: return "没有活动约定"
        case .confirming: return "10 秒确认中"
        case .scheduled: return "已安排"
        case .ended: return "约定已结束"
        case .cancelled: return "约定已取消"
        }
    }
}

enum LinkPlanFailure: String, Codable, LocalizedError {
    case invalidCommand, stalePlan, activePlan, commandConflict, oldSequence, storage, unsupported
    var code: String {
        switch self {
        case .invalidCommand: return "invalid_command"
        case .stalePlan: return "stale_plan_query_phone"
        case .commandConflict: return "command_id_conflict"
        case .oldSequence: return "old_sequence_or_command_id_conflict_not_executed"
        case .activePlan, .storage, .unsupported:
            return "execution_failed_check_phone_authorization_selection_time_or_revision"
        }
    }
    var errorDescription: String? {
        switch self {
        case .invalidCommand: return "计划和放行建议须为 1 至 1439 分钟。已开始不能改开始时间，结束须至少晚于手机收到更新 10 秒；未开始保留 10 秒确认。"
        case .stalePlan: return "约定已结束、取消或修订不匹配；请先读取当前状态。"
        case .activePlan: return "已有活动约定；请用当前 plan_id/revision 修改，不能用提交覆盖。"
        case .commandConflict: return "相同 command_id 的参数不同，未修改约定。"
        case .oldSequence: return "拒绝旧命令序号，未修改约定；请先核对当前状态。"
        case .storage: return "本地约定无法读取或保存，结果不可确认；未报告保存成功，请重开 App 核实。"
        case .unsupported: return "本演示只支持提交、修改、取消约定；没有限制或临时放行执行器。"
        }
    }
}

struct LinkPlanCommand: Codable, Equatable {
    let command_id: UUID
    let action: String
    let plan_id: UUID?
    let revision: UUID?
    let start: Double?
    let end: Double?
    let allowance_seconds: Double?

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 4096, let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let action = fields["action"] as? String else { throw LinkPlanFailure.invalidCommand }
        var expected: Set<String> = ["command_id", "action"]
        switch action {
        case "commit_sleep_plan": expected.formUnion(["start", "end", "allowance_seconds"])
        case "update_sleep_plan": expected.formUnion(["plan_id", "revision", "start", "end", "allowance_seconds"])
        case "cancel_sleep_plan": expected.formUnion(["plan_id", "revision"])
        default: throw LinkPlanFailure.unsupported
        }
        // This flat UTF-8 grammar allows only ASCII action names, UUIDs and numbers.
        // No legal value contains a colon. A surplus separator means duplicate
        // fields or a nested payload, even if a decoder coalesced the keys.
        guard String(data: data, encoding: .utf8) != nil,
              !data.contains(0), Set(fields.keys) == expected,
              data.filter({ $0 == 0x3a }).count == expected.count
        else { throw LinkPlanFailure.invalidCommand }
        do {
            let command = try JSONDecoder().decode(Self.self, from: data)
            if action != "cancel_sleep_plan" && (command.start == nil || command.end == nil || command.allowance_seconds == nil) {
                throw LinkPlanFailure.invalidCommand
            }
            if action != "commit_sleep_plan" && (command.plan_id == nil || command.revision == nil) {
                throw LinkPlanFailure.invalidCommand
            }
            return command
        }
        catch { throw LinkPlanFailure.invalidCommand }
    }
}

struct LinkAgreement: Codable {
    let id: UUID
    let revision: UUID
    let confirmationEnd: Double
    let start: Double
    let end: Double
    let allowanceSeconds: Double
    var cancelled = false
    // Optional keeps schema-1 documents readable. Fixed when this revision is saved.
    var closingIndex: Int?
    // An in-progress update keeps countdown/start identity and delivered history.
    // Missing in older schema-1 documents means the current revision.
    var startReminderRevision: UUID?
    var reminder: LinkReminderTimeline {
        LinkReminderTimeline(planID: id, revision: revision, start: start, end: end, cancelled: cancelled,
            closingIndex: closingIndex ?? LinkReminderTimeline.legacyIndex(for: id))
    }

    static let confirmationSeconds: Double = 10
    static let minimumDuration: Double = 60
    static let minimumAllowance: Double = 60
    static let maximumDuration: Double = 86340
    // Reuse the existing ten-second window as scheduling headroom, not a delivery guarantee.
    static let minimumUpdateEndLead: Double = confirmationSeconds
    static func validTime(_ value: Double) -> Bool { value.isFinite && value >= 0 && value <= 4102444800 }

    init(command: LinkPlanCommand, at now: Double, replacing: LinkAgreement?) throws {
        guard let requestedStart = command.start, let end = command.end, let allowance = command.allowance_seconds,
              Self.validTime(now), Self.validTime(requestedStart), Self.validTime(end),
              end - requestedStart >= Self.minimumDuration, end - requestedStart <= Self.maximumDuration,
              allowance.isFinite, allowance >= Self.minimumAllowance, allowance <= Self.maximumDuration else { throw LinkPlanFailure.invalidCommand }
        let planID = replacing?.id ?? UUID()
        let nextRevision = UUID()
        let confirmationEnd: Double
        let start: Double
        let startReminderRevision: UUID?
        let closingIndex: Int
        if let previous = replacing, now >= previous.start {
            guard !previous.cancelled, now < previous.end, requestedStart == previous.start,
                  end - now >= Self.minimumUpdateEndLead else { throw LinkPlanFailure.invalidCommand }
            confirmationEnd = previous.confirmationEnd
            start = previous.start
            startReminderRevision = previous.startReminderRevision ?? previous.revision
            closingIndex = previous.reminder.closingIndex
        } else {
            confirmationEnd = now + Self.confirmationSeconds
            start = max(requestedStart, confirmationEnd)
            startReminderRevision = nil
            closingIndex = LinkReminderTimeline.stableIndex(planID: planID, revision: nextRevision)
        }
        guard Self.validTime(start), end - start >= Self.minimumDuration,
              end - start <= Self.maximumDuration else { throw LinkPlanFailure.invalidCommand }
        id = planID; revision = nextRevision
        self.confirmationEnd = confirmationEnd; self.start = start
        self.end = end; allowanceSeconds = allowance
        self.startReminderRevision = startReminderRevision
        self.closingIndex = closingIndex
    }
    func phase(at now: Double) -> LinkPlanPhase {
        if cancelled { return .cancelled }
        if now >= end { return .ended }
        return now < confirmationEnd ? .confirming : .scheduled
    }
    var valid: Bool {
        Self.validTime(confirmationEnd) && Self.validTime(start) && Self.validTime(end) &&
            start >= confirmationEnd && end - start >= Self.minimumDuration && end - start <= Self.maximumDuration &&
            allowanceSeconds.isFinite && allowanceSeconds >= Self.minimumAllowance && allowanceSeconds <= Self.maximumDuration &&
            (closingIndex.map(LinkReminderTimeline.validIndex) ?? true)
    }
}

struct LinkPlanReceipt: Codable {
    let command: LinkPlanCommand
    let at: Double
    let failure: LinkPlanFailure?
    var state: String { failure == nil ? "acknowledged" : "failed" }
}

struct LinkPlanDocument: Codable {
    var schema_version = 1
    var agreement: LinkAgreement?
    var receipts: [LinkPlanReceipt] = []
    var lastSession: String?
    var lastSequence = 0
}

struct LinkWireResult: Encodable {
    let command_id: UUID
    let state: String
    let at: Double
    let error: String?
    init(_ receipt: LinkPlanReceipt) {
        command_id = receipt.command.command_id; state = receipt.state
        at = receipt.at; error = receipt.failure?.code
    }
}

struct LinkWireStatus: Encodable {
    let phase: String
    let applied_phase = "idle" // No shield operation exists in this app.
    let observed_at: Double
    let selection_saved = false
    let plan_id: UUID?
    let revision: UUID?
    let start: Double?
    let end: Double?
    let confirmation_end: Double?
    let allowance_seconds: Double?
    let last_command: LinkWireResult?

    init(_ document: LinkPlanDocument, at now: Double) {
        let phase = document.agreement?.phase(at: now) ?? .idle
        let active = phase == .confirming || phase == .scheduled ? document.agreement : nil
        self.phase = phase.rawValue; observed_at = now
        plan_id = active?.id; revision = active?.revision; start = active?.start; end = active?.end
        confirmation_end = active?.confirmationEnd; allowance_seconds = active?.allowanceSeconds
        last_command = document.receipts.last.map(LinkWireResult.init)
        // Ended/cancelled keeps local display/history but exposes no active plan, like the PoC tombstone.
    }
}

@MainActor
final class SleepPlanLinkStore: PlanObservable {
    #if canImport(Combine)
    @Published
    #endif
    private(set) var document = LinkPlanDocument()
    #if canImport(Combine)
    @Published
    #endif
    private(set) var storageError: String?
    #if canImport(Combine)
    @Published
    #endif
    private(set) var commandError: String?
    private var file: URL?
    private let clock: () -> Date
    // Matches the server's per-session completed-command bound; not an unbounded history/queue.
    private static let receiptLimit = 128

    init(file testFile: URL? = nil, clock: @escaping () -> Date = Date.init) {
        self.clock = clock
        do {
            let file: URL
            if let testFile { file = testFile }
            else {
                let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
                let directory = support.appendingPathComponent("SleepPlanDemo", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                file = directory.appendingPathComponent("agreement-state.json")
            }
            if FileManager.default.fileExists(atPath: file.path) {
                let saved = try JSONDecoder().decode(LinkPlanDocument.self, from: Data(contentsOf: file))
                guard saved.schema_version == 1, saved.receipts.count <= Self.receiptLimit,
                      Set(saved.receipts.map { $0.command.command_id }).count == saved.receipts.count,
                      saved.lastSequence >= 0, saved.agreement?.valid != false,
                      saved.receipts.allSatisfy({ LinkAgreement.validTime($0.at) }) else { throw LinkPlanFailure.storage }
                document = saved
            }
            self.file = file
        } catch {
            // Fail closed: do not replace unreadable state with a fictitious empty plan.
            storageError = LinkPlanFailure.storage.localizedDescription
        }
    }

    func status() throws -> LinkWireStatus {
        guard file != nil, storageError == nil else { throw LinkPlanFailure.storage }
        let now = clock().timeIntervalSince1970
        guard LinkAgreement.validTime(now) else { throw LinkPlanFailure.invalidCommand }
        return LinkWireStatus(document, at: now)
    }
    func report(_ failure: LinkPlanFailure) { commandError = failure.localizedDescription }

    func receive(_ command: LinkPlanCommand, sequence: Int, sessionID: String) throws -> LinkPlanReceipt {
        guard let file, storageError == nil else { throw LinkPlanFailure.storage }
        guard !sessionID.isEmpty, sequence > 0, sequence <= 9007199254740991 else { throw LinkPlanFailure.invalidCommand }
        if let previous = document.receipts.first(where: { $0.command.command_id == command.command_id }) {
            guard previous.command == command else { throw LinkPlanFailure.commandConflict }
            commandError = previous.failure?.localizedDescription
            return previous // Result is retained; never re-apply or generate another revision.
        }
        guard document.lastSession != sessionID || sequence > document.lastSequence else { throw LinkPlanFailure.oldSequence }
        let now = clock().timeIntervalSince1970
        guard LinkAgreement.validTime(now) else { throw LinkPlanFailure.invalidCommand }
        var next = document
        var failure: LinkPlanFailure?
        do {
            switch command.action {
            case "commit_sleep_plan":
                if let plan = next.agreement, !plan.cancelled, now < plan.end { throw LinkPlanFailure.activePlan }
                next.agreement = try LinkAgreement(command: command, at: now, replacing: nil)
            case "update_sleep_plan", "cancel_sleep_plan":
                guard let plan = next.agreement, !plan.cancelled, now < plan.end,
                      plan.id == command.plan_id, plan.revision == command.revision else { throw LinkPlanFailure.stalePlan }
                if command.action == "update_sleep_plan" {
                    next.agreement = try LinkAgreement(command: command, at: now, replacing: plan)
                } else { next.agreement?.cancelled = true }
            default: throw LinkPlanFailure.unsupported
            }
        } catch let reason as LinkPlanFailure { failure = reason }
        let receipt = LinkPlanReceipt(command: command, at: now, failure: failure)
        next.receipts.append(receipt)
        if next.receipts.count > Self.receiptLimit { next.receipts.removeFirst(next.receipts.count - Self.receiptLimit) }
        next.lastSession = sessionID; next.lastSequence = sequence
        do {
            // Agreement and receipt commit together. No external execution needs a separate intent transaction.
            #if os(iOS)
            try JSONEncoder().encode(next).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try JSONEncoder().encode(next).write(to: file, options: [.atomic])
            #endif
        } catch {
            // A filesystem error can leave the outcome uncertain: no ack success, no further writes until reopen.
            storageError = LinkPlanFailure.storage.localizedDescription
            throw LinkPlanFailure.storage
        }
        document = next; commandError = failure?.localizedDescription
        return receipt
    }
}
