import Combine
import Foundation

// Owned by the App, not a tab. There is one store, notification delegate and
// connection for its entire lifetime; background delivery still belongs to iOS.
@MainActor
final class SleepPlanLinkRuntime: ObservableObject {
    let plans: SleepPlanLinkStore
    let notifications: SleepPlanLinkNotifications
    let connection: DemoTransport
    private var observation: Task<Void, Never>?

    init() {
        let plans = SleepPlanLinkStore()
        let notifications = SleepPlanLinkNotifications(store: plans)
        self.plans = plans
        self.notifications = notifications
        self.connection = DemoTransport(provider: SleepPlanLinkProvider(store: plans, notifications: notifications))
    }

    func setForeground(_ active: Bool) {
        observation?.cancel(); observation = nil
        if active {
            observation = Task { [weak self] in
                guard let self else { return }
                await self.notifications.reconcile()
                var wasActive = self.plans.document.agreement.map { !$0.cancelled && Date().timeIntervalSince1970 < $0.end } ?? false
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
                    guard !Task.isCancelled else { return }
                    let isActive = self.plans.document.agreement.map { !$0.cancelled && Date().timeIntervalSince1970 < $0.end } ?? false
                    if wasActive && !isActive { await self.notifications.reconcile() }
                    else { await self.notifications.observe() }
                    wasActive = isActive
                }
            }
        }
    }
}
