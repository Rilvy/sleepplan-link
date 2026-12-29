import SwiftUI

@MainActor
struct SleepPlanLinkView: View {
    @ObservedObject private var plans: SleepPlanLinkStore
    @ObservedObject private var notifications: SleepPlanLinkNotifications
    @ObservedObject private var connection: DemoTransport
    @State private var duration = 480
    @State private var delay = 2
    @State private var confirmCancel = false

    init(runtime: SleepPlanLinkRuntime) {
        plans = runtime.plans
        notifications = runtime.notifications
        connection = runtime.connection
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Local simulation") {
                    Label("No account or device connection", systemImage: "moon.stars")
                    Text("Commands use a mock peer. Agreements are saved on this device. Local alerts are optional and real. This demo cannot block apps.")
                        .font(.footnote)
                    Stepper("Start in \(delay) min", value: $delay, in: 1...60)
                    Stepper("Window · \(duration) min", value: $duration, in: 15...720, step: 15)
                    TimelineView(.periodic(from: .now, by: 1)) { tick in
                        let plan = plans.document.agreement
                        let now = tick.date.timeIntervalSince1970
                        if let plan, !plan.cancelled, now < plan.end {
                            Button("Confirm new end · \(duration) min from start") {
                                Task { await connection.change(plan, minutes: duration) }
                            }.disabled(plan.start + Double(duration * 60) < now + 11)
                            Button("Cancel agreement", role: .destructive) { confirmCancel = true }
                                .confirmationDialog("Cancel the saved agreement?", isPresented: $confirmCancel) {
                                    Button("Confirm cancellation", role: .destructive) {
                                        Task { await connection.cancel(plan) }
                                    }
                                }
                        } else {
                            Button("Confirm sample plan") {
                                Task { await connection.create(delay: delay, minutes: duration) }
                            }
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(connection.busy || plans.storageError != nil)
                    Text(connection.message).font(.footnote)
                    Button("Retry last command") { Task { await connection.retry() } }
                        .disabled(!connection.canRetry || connection.busy)
                }
                Section("当前约定") {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        planDetails(at: timeline.date)
                    }
                    if let error = plans.commandError { Text(error).foregroundStyle(.red) }
                    else if let failure = plans.document.receipts.last?.failure { Text(failure.localizedDescription).foregroundStyle(.red) }
                }
                Section("提醒") {
                    LabeledContent("通知授权", value: notifications.authorization)
                    Button("允许本机真实通知") {
                        Task { await notifications.requestAuthorization() }
                    }.disabled(notifications.requestingAuthorization || notifications.reconciling)
                        .accessibilityLabel("允许本机真实通知")
                    Button("核对 / 修复") {
                        Task { await notifications.reconcile() }
                    }.disabled(notifications.reconciling || notifications.requestingAuthorization)
                        .accessibilityLabel("核对 / 修复未来提醒")
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        LabeledContent("开始前倒计时（10→1 秒）", value: notifications.countdownStatus(at: timeline.date, compact: true))
                        ForEach([LinkReminderTimeline.Event.start, .end], id: \.rawValue) { event in
                            LabeledContent(event.title, value: notifications.reminderStatus(event, at: timeline.date, compact: true))
                        }
                    }
                    if let error = notifications.lastError { Text(error).foregroundStyle(.red) }
                    Text("通知会在授权后发送到这台设备。已安排不等于送达。iOS 可能延迟或合并密集横幅。")
                        .font(.footnote)
                }
                Section {
                    DisclosureGroup("诊断与说明") {
                        if plans.storageError == nil, let plan = plans.document.agreement {
                            LabeledContent("显示时区", value: TimeZone.current.identifier)
                            LabeledContent("一次放行建议值", value: "\(Int(plan.allowanceSeconds)) 秒（本版不执行）")
                            Text("plan_id：\(plan.id.uuidString)\nrevision：\(plan.revision.uuidString)").font(.caption).textSelection(.enabled)
                        }
                        if let receipt = plans.document.receipts.last {
                            LabeledContent("最近命令", value: receipt.command.action)
                            Text(receipt.failure?.localizedDescription ?? "约定操作已保存并产生回执，不表示 Screen Time 已执行。")
                        }
                        LabeledContent("系统呈现设置", value: notifications.presentation)
                        Text(notifications.schedule)
                        TimelineView(.periodic(from: .now, by: 1)) { timeline in
                            Text(notifications.countdownStatus(at: timeline.date))
                            ForEach([LinkReminderTimeline.Event.start, .end], id: \.rawValue) { event in
                                LabeledContent(event.title, value: notifications.reminderStatus(event, at: timeline.date))
                            }
                        }
                        if let checked = notifications.checkedAt {
                            LabeledContent("最近核对", value: checked.formatted(date: .omitted, time: .standard))
                        }
                        Text("Retry reuses the last command ID. The receipt covers the local write only. Expired reminders are skipped.")
                    }
                }
            }.buttonStyle(.borderless).navigationTitle("SleepPlan Link")
        }
    }

    @ViewBuilder
    private func planDetails(at date: Date) -> some View {
        if let error = plans.storageError {
            Text("本地状态不可核实").font(.headline)
            Text(error).foregroundStyle(.red)
        } else if let plan = plans.document.agreement {
            let now = date.timeIntervalSince1970
            let phase = plan.phase(at: now)
            LabeledContent("约定状态", value: phase.title)
            if phase == .confirming {
                Text("接收后确认中。")
            } else if phase == .scheduled && now >= plan.start {
                Text("约定已到点。").font(.headline)
            }
            let reminder = plan.reminder
            // End/allowance edits must not replay a mounted zero line after start.
            LinkReminderCountdownView(reminder: reminder).id(plan.start)
            if !plan.cancelled && now < plan.start - 10 {
                LabeledContent("本次终句预览", value: reminder.closingMessage)
            }
            LabeledContent("开始（含确认窗口）", value: Date(timeIntervalSince1970: plan.start).formatted(date: .numeric, time: .standard))
            LabeledContent("结束", value: Date(timeIntervalSince1970: plan.end).formatted(date: .numeric, time: .standard))
        } else { Text("No saved agreement. Confirm a sample above.") }
    }
}

@MainActor
private struct LinkReminderCountdownView: View {
    let reminder: LinkReminderTimeline
    @Environment(\.scenePhase) private var scenePhase
    @State private var closing = LinkClosingPresentation()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tick in
            Group {
                if closing.visible {
                    line(seconds: 0, message: reminder.closingMessage)
                        .task {
                            // Begins when this zero view is mounted, not at the saved T0.
                            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                            closing.finish()
                        }
                } else if tick.date.timeIntervalSince1970 < reminder.start,
                          let seconds = reminder.countdown(at: tick.date.timeIntervalSince1970),
                          let message = reminder.foregroundMessage(at: tick.date.timeIntervalSince1970) {
                    line(seconds: seconds, message: message)
                }
            }
            .onChange(of: tick.date, initial: true) { _, date in
                closing.observe(reminder, at: date.timeIntervalSince1970, active: scenePhase == .active)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            closing.observe(reminder, at: Date().timeIntervalSince1970, active: phase == .active)
        }
        .onDisappear { closing.observe(reminder, at: Date().timeIntervalSince1970, active: false) }
    }

    private func line(seconds: Int, message: String) -> some View {
        VStack(alignment: .leading) {
            Text("\(seconds)").font(.largeTitle).monospacedDigit()
            Text(message).font(.headline)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(seconds == 0 ? "约定开始" : "约定开始倒数")
        .accessibilityValue(seconds == 0 ? message : "\(seconds) 秒。\(message)")
    }
}
