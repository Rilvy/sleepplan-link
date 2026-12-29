import Foundation
@MainActor
private final class Offline: ReminderReconciler { func reconcile() async {} }
@main
private struct Probe {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = { Date(timeIntervalSince1970: 1000) }
        let store = SleepPlanLinkStore(file: root.appendingPathComponent("mock.json"),clock: clock)
        let peer = SleepPlanLinkProvider(store: store, notifications: Offline())
        func send(_ c: LinkPlanCommand,_ sequence: Int) async throws {
            let data = try JSONEncoder().encode(c)
            let reply = try await peer.reply(commandData: data, sequence: sequence, sessionID: "peer") { _ in }
            print(String(decoding: data, as: UTF8.self))
            print(String(decoding: reply.payload, as: UTF8.self))
        }
        let create = LinkPlanCommand(command_id: UUID(), action: "commit_sleep_plan", plan_id: nil, revision: nil, start: 1060, end: 1480, allowance_seconds: 60)
        try await send(create,1)
        try await send(create,1)
        let p = store.document.agreement!
        let update = LinkPlanCommand(command_id: UUID(), action:"update_sleep_plan", plan_id:p.id, revision:p.revision,start:1060, end:1540,allowance_seconds:60)
        try await send(update,2)
        let q = store.document.agreement!
        let stale = LinkPlanCommand(command_id: UUID(), action:"cancel_sleep_plan", plan_id:p.id, revision:p.revision,start:nil, end:nil,allowance_seconds:nil)
        try await send(stale,3)
        let cancel = LinkPlanCommand(command_id: UUID(), action:"cancel_sleep_plan", plan_id:q.id, revision:q.revision,start:nil, end:nil,allowance_seconds:nil)
        try await send(cancel,4)
    }
}
