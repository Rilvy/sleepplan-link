import Foundation

struct SleepPlanCommandReply {
    let payload: Data
    let acknowledged: Bool
}
@MainActor
protocol SleepPlanTransportProvider: AnyObject {
    func statusMessage() async throws -> Data
    func reply(commandData: Data, sequence: Int, sessionID: String,
               onFailure: @escaping (String) -> Void) async throws -> SleepPlanCommandReply
    func drain() async throws
}



@MainActor
protocol ReminderReconciler: AnyObject {
    func reconcile() async
}

// The existing transport envelope, backed by a local agreement store, never Screen Time.
@MainActor
final class SleepPlanLinkProvider: SleepPlanTransportProvider {
    private let store: SleepPlanLinkStore
    private let notifications: ReminderReconciler
    init(store: SleepPlanLinkStore, notifications: ReminderReconciler) {
        self.store = store; self.notifications = notifications
    }
    private struct StatusMessage: Encodable {
        let type = "sleepplan_status"
        let status: LinkWireStatus
    }
    private struct CommandIdentity: Decodable { let command_id: UUID }
    private struct Ack: Encodable {
        let type = "sleepplan_ack"
        let command_id: UUID
        let sequence: Int
        let state: String
        let status: LinkWireStatus?
        let error: String?
    }

    func statusMessage() async throws -> Data {
        try JSONEncoder().encode(StatusMessage(status: store.status()))
    }
    func reply(commandData: Data, sequence: Int, sessionID: String,
               onFailure: @escaping (String) -> Void) async throws -> SleepPlanCommandReply {
        guard commandData.count <= 4096 else { throw LinkPlanFailure.invalidCommand }
        let identity = try JSONDecoder().decode(CommandIdentity.self, from: commandData)
        let ack: Ack
        do {
            let command = try LinkPlanCommand.decode(commandData)
            let result = try store.receive(command, sequence: sequence, sessionID: sessionID)
            // File/receipt success is independent of system notification permission or scheduling.
            // Finish the UI's scheduling check before replying; retry reconciles without re-applying the plan.
            await notifications.reconcile()
            if let failure = result.failure { onFailure(failure.localizedDescription) }
            ack = Ack(command_id: identity.command_id, sequence: sequence, state: result.state,
                      status: try store.status(), error: result.failure?.code)
        } catch {
            let failure = (error as? LinkPlanFailure) ?? .invalidCommand
            store.report(failure); onFailure(failure.localizedDescription)
            ack = Ack(command_id: identity.command_id, sequence: sequence, state: "failed",
                      status: try? store.status(), error: failure.code)
        }
        return SleepPlanCommandReply(payload: try JSONEncoder().encode(ack), acknowledged: ack.state == "acknowledged")
    }
    func drain() async throws { /* Main-actor atomic writes finish before reply; no queued work. */ }
}
