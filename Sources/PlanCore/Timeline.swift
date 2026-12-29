import Foundation

// Pure offline projection; optional saved indices remain compatible with older documents.
struct LinkReminderTimeline {
    enum Event: String, CaseIterable {
        case countdown10, countdown9, countdown8, countdown7, countdown6
        case countdown5, countdown4, countdown3, countdown2, countdown1, start, end
        var countdownSeconds: Int? {
            guard rawValue.hasPrefix("countdown") else { return nil }
            return Int(rawValue.dropFirst("countdown".count))
        }
        static var countdownEvents: [Event] { allCases.filter { $0.countdownSeconds != nil } }
        var title: String {
            if let seconds = countdownSeconds { return "开始前 \(seconds) 秒" }
            return self == .start ? "开始" : "结束"
        }
    }
    let planID: UUID
    let revision: UUID
    let start: Double
    let end: Double
    let cancelled: Bool
    let closingIndex: Int

    init(planID: UUID, revision: UUID, start: Double, end: Double, cancelled: Bool, closingIndex: Int? = nil) {
        self.planID = planID
        self.revision = revision
        // Keep the saved absolute deadlines for UI; system triggers round upward to seconds.
        self.start = start; self.end = end; self.cancelled = cancelled
        self.closingIndex = closingIndex ?? Self.stableIndex(planID: planID, revision: revision)
    }

    func time(for event: Event) -> Double {
        if let seconds = event.countdownSeconds { return start - Double(seconds) }
        return event == .start ? start : end
    }
    func futureEvents(at now: Double) -> [Event] {
        guard !cancelled, now < end else { return [] }
        // Each missed countdown second/start/end is skipped, never caught up.
        return Event.allCases.filter { time(for: $0) > now }
    }
    func countdown(at now: Double) -> Int? {
        guard !cancelled, now < end, now >= start - 10, now < start + 1 else { return nil }
        // One second at zero lets a periodic foreground render show the final line, then removes it.
        return now >= start ? 0 : Int(ceil(start - now))
    }
    var closingMessage: String { Self.messages[closingIndex] }
    func countdownNotificationMessage(seconds: Int) -> String {
        precondition((1...10).contains(seconds))
        // Reserve closing lines for the start event, never an earlier tick.
        return Self.prestartMessages[10 - seconds]
    }
    func foregroundMessage(at now: Double) -> String? {
        guard let seconds = countdown(at: now) else { return nil }
        return seconds == 0 ? closingMessage : Self.prestartMessages[10 - seconds]
    }
    static let prestartMessages = [
        "Ten seconds left.", "Nine seconds.", "Eight seconds.", "Seven seconds.",
        "Six seconds.", "Five seconds.", "Four seconds.", "Three seconds.", "Two seconds.", "One second."
    ]
    static func validIndex(_ index: Int) -> Bool { messages.indices.contains(index) }
    // Neutral example copy. Keep 16 positions for the deterministic selection test.
    static let messages = [
        "Time to pause.", "Your rest window has started.", "Done for the day.", "Time to rest.",
        "Tomorrow is another day.", "A good place to pause.", "The day is over.", "Your break starts now.",
        "See you tomorrow.", "Good night.", "Time for a break.", "Rest starts now.",
        "Save your place for tomorrow.", "The timer is complete.", "Pause until morning.", "Rest window open."
    ]

    static func closingMessage(planID: UUID, revision: UUID) -> String {
        messages[stableIndex(planID: planID, revision: revision)]
    }
    static func stableIndex(planID: UUID, revision: UUID) -> Int {
        // FNV-1a64 over lowercase plan UUID + separator + revision UUID; no random hash seed.
        // A new revision may select another entry; collisions are allowed, never promise no repeats.
        var hash: UInt64 = 14695981039346656037
        let identity = planID.uuidString.lowercased() + "|" + revision.uuidString.lowercased()
        for byte in identity.utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return Int(hash % UInt64(messages.count))
    }

    // Documents predating the saved optional index used only plan UUID and an eight-entry pool.
    // Keep that fallback for reading old revisions; only newly saved revisions use stableIndex.
    static func legacyIndex(for planID: UUID) -> Int {
        var hash: UInt64 = 14695981039346656037
        for byte in planID.uuidString.lowercased().utf8 {
            hash = (hash ^ UInt64(byte)) &* 1099511628211
        }
        return Int(hash % 8)
    }
}

// View-local eligibility, separate from the real plan clock and persisted closing choice.
// A delayed foreground tick may still show zero once; a late reopen/background return cannot.
struct LinkClosingPresentation {
    private(set) var visible = false
    private(set) var consumed = false
    private var armed = false

    mutating func observe(_ timeline: LinkReminderTimeline, at now: Double, active: Bool) {
        guard active, !timeline.cancelled, now < timeline.end else {
            armed = false; visible = false
            return
        }
        if now < timeline.start { armed = true; return }
        guard !consumed else { return }
        if armed || now < timeline.start + 1 {
            visible = true
        }
        consumed = true; armed = false
    }
    mutating func finish() { visible = false }
}
