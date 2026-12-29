# Agreement and delivery

## A command in transit

1. The user confirms a draft. The in-process peer encodes a command with an ID. A queued command is still pending.
2. Swift checks a flat UTF-8 command of at most 4 KiB and rejects duplicate keys. JavaScript consumes trusted, already constructed objects and cannot detect duplicates after parsing. The provider accepts exactly the expected keys and rechecks the timing against the receiving clock. An existing plan requires a matching plan ID and revision for edits or cancellation.
3. The store writes the agreement and its receipt together. A replay with matching arguments returns the stored result. Conflicting arguments fail. A storage failure blocks further writes until reload.
4. The native notification adapter reconciles future events and will not backfill missed events. Its result cannot turn the local receipt into proof of delivery. The Link status always advertises idle enforcement.
5. The offline JavaScript harness models transport separately. It checks the active session at the callback boundary. A duplicate timestamp cannot renew cache freshness. A newly matched receipt can still advance a revision in the same clock tick.

## Boundaries

Wire time is Unix seconds. The receiver reserves ten seconds after receipt for confirmation. A Link interval and its unused allowance suggestion each span 60 to 86,340 seconds. An in-progress edit keeps the start and allows the new end at least ten seconds after the edit. The historical test model has a different minimum and simulated restrictions. It is excluded from the app target.

The Swift store retains 128 receipts and only the latest session's sequence high-water mark. Once evicted, an ID is not protected forever. The JS queue retains at most 128 completed IDs per binding, allows one pending command and retries at intervals of at least three seconds. Status becomes stale after 15 seconds. The session identifier is a routing label in the mock. An authenticated transport, durable controller outbox, migration and multi-writer coordination would require separate designs.

## Reproduce failures

Run `sh Checks/verify.sh`. The cross-language fixture fixes the entire sequence at one timestamp. Expect create, replay, edit, rejected stale cancellation, accepted current cancellation. The test is sensitive to mistakenly dropping all same-second status changes.

On a Mac with a Swift toolchain supporting macOS 13 or newer, the notification check uses a fake center. From the project root run the following in a disposable directory checkout.

```sh
scratch=$(mktemp -d)
swiftc -parse-as-library Sources/PlanCore/*.swift iOS/Notifications.swift Checks/NotificationCheck.swift -o "$scratch/check"
"$scratch/check"
```

That check is provided for Apple-side follow-up. The Linux run did not execute UserNotifications.

## Privacy when adapting the demo

Use the filtered context for display. The in-process status snapshot may retain synthetic fields after a session expires. Keep it private to the mock. Before sharing any screenshots of the native client, close diagnostic sections that can reveal local time zone or runtime identifiers.
