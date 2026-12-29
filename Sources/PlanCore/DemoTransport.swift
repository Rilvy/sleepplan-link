import Foundation
#if canImport(Combine)
import Combine
#endif

/// Local-only peer. Every retry uses identical bytes, sequence and session.
@MainActor
final class DemoTransport: PlanObservable {
    private let provider: SleepPlanTransportProvider
    private let sessionID = UUID().uuidString
    private let clock: () -> Date
    private var sequence = 0
    private var previous: Data?
    #if canImport(Combine)
    @Published
    #endif
    private(set) var busy = false
    #if canImport(Combine)
    @Published
    #endif
    private(set) var message = "Ready to try a fictional agreement."
    var canRetry: Bool { previous != nil }

    init(provider: SleepPlanTransportProvider, clock: @escaping () -> Date = Date.init) {
        self.provider = provider
        self.clock = clock
    }

    func create(delay: Int, minutes: Int) async {
        let start = clock().timeIntervalSince1970 + Double(delay) * 60
        await send(LinkPlanCommand(command_id: UUID(), action: "commit_sleep_plan", plan_id: nil,
            revision: nil, start: start, end: start + Double(minutes) * 60, allowance_seconds: 180))
    }

    func change(_ plan: LinkAgreement, minutes: Int) async {
        await send(LinkPlanCommand(command_id: UUID(), action: "update_sleep_plan", plan_id: plan.id,
            revision: plan.revision, start: plan.start, end: plan.start + Double(minutes) * 60,
            allowance_seconds: plan.allowanceSeconds))
    }

    func cancel(_ plan: LinkAgreement) async {
        await send(LinkPlanCommand(command_id: UUID(), action: "cancel_sleep_plan", plan_id: plan.id,
            revision: plan.revision, start: nil, end: nil, allowance_seconds: nil))
    }

    func retry() async { await send(nil) }

    private func send(_ command: LinkPlanCommand?) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            if let command {
                previous = try JSONEncoder().encode(command)
                sequence += 1
            }
            guard let data = previous else { return }
            let reply = try await provider.reply(commandData: data, sequence: sequence,
                sessionID: sessionID) { [weak self] error in self?.message = error }
            if reply.acknowledged {
                message = command == nil ? "Receipt replayed. No new revision." : "Saved locally. Receipt received."
            }
        } catch {
            message = "No receipt. Check the saved state before retrying."
        }
    }
}
