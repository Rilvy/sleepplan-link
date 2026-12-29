# SleepPlan Link

> **Not yet reviewed by a human · 暂未经过人工审阅**
> Use fictional data. The native app can request permission to schedule local notifications. The standalone preview only simulates reminders.

A SwiftUI experiment in making a negotiated rest window survive retries. A saved agreement, a scheduled alert and an actual device restriction are three different claims. This client can confirm local storage and inspect pending reminders. It has no app-blocking capability.

## Start with one lost acknowledgement

With Swift 5.9+ and Node.js 20+ on PATH, run from this folder. No account, service, phone or package install is needed for the portable checks.

```sh
node Protocol/demo.mjs
sh Checks/verify.sh
```

The synthetic demo goes from offline to queued, retries after three virtual seconds, then receives a receipt. The applied state stays idle. Two of three 24-hour buckets contain a fictional record. The missing bucket stays unknown. To see the input, open [mock.mjs](Protocol/mock.mjs).

| Component | Actual behavior | Limits |
|---|---|---|
| [Native SwiftUI app](iOS/SleepPlanLinkView.swift) | Confirm, edit, cancel, retry, reload local agreements and reconcile ordinary local notifications | Mock peer only. A tap on the permission button requests real local alerts. No permission is needed to save a plan. |
| [PlanCore](Sources/PlanCore) | Flat command validation, revision checks, atomic document and bounded receipts, countdown projection | Single-writer demo. The old restriction model is included for tests only. |
| [Protocol](Protocol) | In-process queue, freshness checks and three synthetic nights | No socket or production pairing. The included receipt generator handles creation only. Swift exercises edits and cancellation. |
| [Cloud preview](Preview/SleepPlanPreview.swift) | Interactive, standalone SwiftUI flow with a virtual receipt and an alert toggle | Separate in-memory fixture. It has no real IDs, persistence, notifications or permission requests. |

## Run the app

Open `SleepPlanLink.xcodeproj` with Xcode 16 or newer, select the shared SleepPlanLink scheme and an iOS 17+ simulator. Confirm a fictional plan. Retry and check that the revision does not change. Edit the duration, confirm and cancel. You can leave notifications off. If enabled, this experimental client may schedule ten countdown alerts, one start alert and one end alert. iOS can coalesce or delay them. Cancel the agreement to remove future alerts.

```sh
xcodebuild -project SleepPlanLink.xcodeproj -scheme SleepPlanLink -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

The example bundle identifier is isolated. No signing team, Family Controls, Screen Time executor, keychain pairing or private service is included. Signing, App Store eligibility, system delivery and device behavior have not been verified. This is a software demo without medical advice or health measurements.

## Evidence and next steps

On Linux x86-64 with Swift 6.1.2 and Node.js 24.24.0, 14 Swift tests (six agreement, one timeline and seven historical model tests) and 10 Node tests passed. The cross-language probe sent five synthetic command/receipt pairs through Swift and JavaScript. It produced four distinct sends including an expected stale-revision rejection. The compiler parsed the native app sources, which still require an Apple SDK for type checking and execution. The standalone SwiftUI view was launched separately in Codex Cloud. A preview result does not validate the native app.

See [Design and failures](docs/Design.md), [Cloud setup](docs/Cloud.md), [Provenance](THIRD_PARTY.md), [Contributing](CONTRIBUTING.md), [Security](SECURITY.md) and [MIT license](LICENSE). Next, test the iOS target with alerts denied and confirm that cancelling or changing an active interval leaves no obsolete requests.
