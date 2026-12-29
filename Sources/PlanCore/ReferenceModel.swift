import Foundation

// Historical model for tests only. No entitlement, selection or executor.
enum SleepPlanPhase: String, Codable {
    case idle, confirming, scheduled, restricted, allowed, ended, cancelled

    var title: String {
        switch self {
        case .idle: return "没有活动计划"
        case .confirming: return "10 秒确认中"
        case .scheduled: return "已确认，等待计划开始"
        case .restricted: return "模拟限制阶段"
        case .allowed: return "模拟放行阶段"
        case .ended: return "计划已结束"
        case .cancelled: return "计划已取消"
        }
    }
}

struct SleepPlanDraft: Codable, Equatable {
    var start: Date
    var end: Date
    var allowanceDuration: TimeInterval

    static func initial(at now: Date) -> Self {
        Self(start: now, end: now.addingTimeInterval(45 * 60), allowanceDuration: 20 * 60)
    }

    func validate(effectiveStart: Date) throws {
        guard start.timeIntervalSince1970.isFinite, end.timeIntervalSince1970.isFinite,
              allowanceDuration.isFinite else { throw SleepPlanError.invalidTiming }
        // The PoC keeps each registration below a day; monitoring requires
        // at least fifteen minutes. Reject rather than silently change input.
        let interval = end.timeIntervalSince(effectiveStart)
        guard interval >= 15 * 60, interval <= 23 * 3600 + 59 * 60,
              allowanceDuration >= 15 * 60, allowanceDuration <= 23 * 3600 + 59 * 60 else {
            throw SleepPlanError.invalidTiming
        }
    }
}

struct SleepPlan: Codable, Equatable {
    static let confirmationDuration: TimeInterval = 10

    let id: UUID
    let revision: UUID
    let requestedStart: Date
    let confirmationEnd: Date
    let startedAt: Date
    let planEnd: Date
    let allowanceDuration: TimeInterval
    private(set) var grantUntil: Date?
    private(set) var grantUsed: Bool

    init(startedAt: Date, id: UUID = UUID()) {
        self.id = id
        revision = id
        requestedStart = startedAt
        confirmationEnd = startedAt
        self.startedAt = startedAt
        let defaults = SleepPlanDraft.initial(at: startedAt)
        planEnd = defaults.end
        allowanceDuration = defaults.allowanceDuration
        grantUntil = nil
        grantUsed = false
    }

    init(draft: SleepPlanDraft, submittedAt now: Date, replacing previous: SleepPlan? = nil) throws {
        let confirmationEnd = now.addingTimeInterval(Self.confirmationDuration)
        let effectiveStart = max(draft.start, confirmationEnd)
        try draft.validate(effectiveStart: effectiveStart)
        id = previous?.id ?? UUID()
        revision = UUID()
        requestedStart = draft.start
        self.confirmationEnd = confirmationEnd
        startedAt = effectiveStart
        planEnd = draft.end
        allowanceDuration = draft.allowanceDuration
        // Compatibility projection only. Formal grants are revision-bound and
        // cannot survive this new revision; no nightly allowance budget exists.
        grantUsed = false
        grantUntil = nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, revision, requestedStart, confirmationEnd, startedAt, planEnd
        case allowanceDuration, grantUntil, grantUsed
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        planEnd = try values.decode(Date.self, forKey: .planEnd)
        grantUntil = try values.decodeIfPresent(Date.self, forKey: .grantUntil)
        grantUsed = try values.decode(Bool.self, forKey: .grantUsed)
        // Phase 1 persisted states had immediate starts and no revision.
        revision = try values.decodeIfPresent(UUID.self, forKey: .revision) ?? id
        requestedStart = try values.decodeIfPresent(Date.self, forKey: .requestedStart) ?? startedAt
        confirmationEnd = try values.decodeIfPresent(Date.self, forKey: .confirmationEnd) ?? startedAt
        allowanceDuration = try values.decodeIfPresent(TimeInterval.self, forKey: .allowanceDuration) ?? 20 * 60
    }

    func phase(at now: Date) -> SleepPlanPhase {
        // The plan deadline always wins, including an allowance crossing it.
        guard now < planEnd else { return .ended }
        if now < confirmationEnd { return .confirming }
        if now < startedAt { return .scheduled }
        if let grantUntil, now < grantUntil { return .allowed }
        return .restricted
    }

    mutating func grant(at now: Date) throws {
        guard now < planEnd else { throw SleepPlanError.planEnded }
        guard !grantUsed else { throw SleepPlanError.allowanceAlreadyUsed }
        guard phase(at: now) == .restricted else { throw SleepPlanError.notRestricted }
        grantUntil = now.addingTimeInterval(allowanceDuration)
        grantUsed = true
    }

    func acceptsCallback(planID: UUID, at now: Date) -> Bool {
        // Even an old event can safely clean an expired current plan. It must
        // never mutate a newer, still-active plan.
        now >= planEnd || planID == revision
    }

    mutating func projectGrant(until: Date?) {
        grantUntil = until
        grantUsed = until != nil
    }
}

enum TemporaryAccessStatus: String, Codable {
    case pending_device, active, expired, revoked, invalidated, failed
}

enum TemporaryAccessPurpose: String, Codable, CaseIterable {
    case music, video, other
}

// One latest grant, not a history or another scheduler. UUID revisions follow
// the existing plan protocol.
struct TemporaryAccessGrant: Codable, Equatable {
    let id: UUID
    let revision: UUID
    let planID: UUID
    let planRevision: UUID
    let scope: String
    let purpose: TemporaryAccessPurpose
    let duration: TimeInterval
    let createdAt: Date
    let approvedAt: Date
    let activateBefore: Date
    var activatedAt: Date?
    var expiresAt: Date?
    var endedAt: Date?
    var status: TemporaryAccessStatus = .pending_device
    var endReason: String?
    var error: String?
    var lastCommandID: UUID

    mutating func end(_ status: TemporaryAccessStatus, reason: String, at now: Date) {
        self.status = status; endReason = reason; endedAt = now
        if status == .failed { error = reason }
    }

    func matches(_ plan: SleepPlan) -> Bool { plan.id == planID && plan.revision == planRevision }
    func remaining(at now: Date) -> TimeInterval {
        status == .active ? max(0, (expiresAt ?? now).timeIntervalSince(now)) : 0
    }
}

struct SleepPlanCommandResult: Codable {
    let commandID: UUID
    let state: String
    let at: Date
    let error: String?
}

struct SleepPlanExecutionResult: Codable {
    let at: Date
    let source: String
    let message: String
    let isError: Bool
}

struct SleepPlanSnapshot: Codable {
    var schemaVersion = 3
    var plan: SleepPlan?
    var lastAppliedPhase: SleepPlanPhase = .idle
    var lastResult: SleepPlanExecutionResult?
    var terminalPhase: SleepPlanPhase?
    var grant: TemporaryAccessGrant?
    var lastCommand: SleepPlanCommandResult?

    func phase(at now: Date) -> SleepPlanPhase {
        plan?.phase(at: now) ?? terminalPhase ?? .idle
    }

    mutating func record(_ message: String, source: String, at now: Date, isError: Bool = false) {
        lastResult = SleepPlanExecutionResult(at: now, source: source, message: message, isError: isError)
    }

    mutating func finish(source: String, at now: Date) {
        if grant != nil {
            grant?.end(.invalidated, reason: "plan_ended", at: now)
        }
        plan = nil
        lastAppliedPhase = .idle
        terminalPhase = .ended
        record("The simulated plan has ended.", source: source, at: now)
    }
}


enum SleepPlanError: Error {
    case invalidTiming, planEnded, allowanceAlreadyUsed, notRestricted
}
