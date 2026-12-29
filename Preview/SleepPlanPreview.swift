// SleepPlan Link · Rilvy
// Standalone SwiftUI interaction fixture. In-memory only. No permissions or services.
// This small model is intentionally separate from the native agreement store.
import SwiftUI

@main
struct SleepPlanPreviewApp: App {
    var body: some Scene {
        WindowGroup { SleepPlanPreview() }
    }
}

struct SleepPlanPreview: View {
    @State private var draft = 8
    @State private var saved = 0
    @State private var revision = 0
    @State private var queued = false
    @State private var reminders = false
    @State private var receipt = "No agreement saved."
    @State private var pendingHours = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("SLEEPPLAN LINK     /     SANDBOX")
                    .font(.caption).bold().foregroundColor(.secondary)
                Text("Tonight").font(.largeTitle).bold()
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Image(systemName: "moon.stars.fill")
                        Text(queued ? "Awaiting receipt" : (saved == 0 ? "Proposed window" : "Saved window"))
                        Spacer()
                        Text("R\(revision)").monospacedDigit()
                    }
                    Text("23:00 – 0\((saved == 0 ? draft : saved) - 1):00")
                        .font(.largeTitle).bold().monospacedDigit()
                    Text("Fictional example · next morning").font(.footnote)
                }
                .padding(22).foregroundColor(.white)
                .background(Color.indigo).cornerRadius(22)
                HStack {
                    Text("Draft duration")
                    Spacer()
                    Button("−") { if draft > 6 { draft -= 1 } }
                        .buttonStyle(.bordered).disabled(queued || draft == 6)
                    Text("\(draft) h").bold().monospacedDigit()
                    Button("+") { if draft < 10 { draft += 1 } }
                        .buttonStyle(.bordered).disabled(queued || draft == 10)
                }
                Toggle("Simulate reminder permission", isOn: $reminders)
                Text(reminders ? "Mock alerts only. No system notification." : "Reminders unavailable. You can still save an agreement.")
                    .font(.footnote).foregroundColor(.secondary)
                Button(queued ? "Deliver mock receipt" : (saved == 0 ? "Confirm draft" : "Confirm edit")) {
                    if queued {
                        saved = pendingHours
                        revision += 1
                        queued = false
                        receipt = "Saved once. Receipt for revision \(revision)."
                    } else {
                        queued = true
                        pendingHours = draft
                        receipt = "Queued. The previous saved state still applies."
                    }
                }
                .buttonStyle(.borderedProminent).tint(.indigo)
                .disabled(!queued && saved == draft)
                HStack {
                    Button("Retry") {
                        receipt = queued ? "Retry queued under the same ID." : "Receipt replayed. Revision \(revision) unchanged."
                    }.disabled(!queued && saved == 0)
                    Spacer()
                    Button("Cancel plan", role: .destructive) {
                        saved = 0
                        receipt = "Cancelled locally. No active agreement."
                    }.disabled(queued || saved == 0)
                }
                Text(receipt).font(.callout).accessibilityLabel(receipt)
                Divider()
                Text("In memory only · No app restrictions").font(.caption).foregroundColor(.secondary)
            }
            .padding(24)
        }
    }
}
