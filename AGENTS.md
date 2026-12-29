# Development notes

Use synthetic fixtures. Keep the preview entry point separate from the native target. The client works offline. Keep device controls, signing identities, private endpoints and real sleep records outside this repository.

Use `sh Checks/verify.sh` from the root with Swift and Node. For a SwiftUI preview, select only `Preview/SleepPlanPreview.swift`. Report native build, preview, portable checks and device checks separately. A queued command is pending until its matching receipt arrives.
