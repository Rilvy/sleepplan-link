# Codex Cloud handoff

Choose a private default cloud task with the project attached, or a dedicated environment containing only this repository. Do not attach other repositories, secrets, devices or MCP servers. No network access is needed by the example. Use a workspace with Swift 6.1 and Node 24 for portable tests. The official iPhone preview tool has its own SwiftUI runtime.

## First task

> Use the official iPhone app preview on Preview/SleepPlanPreview.swift only. Preserve the source, use the local mock and give me the private preview link. Confirm a draft, retry before delivery, deliver once, change 8 h to 9 h and deliver, cancel, then confirm another draft with the simulated permission off. Record what actually changed. Do not publish, sign or connect devices. Run sh Checks/verify.sh separately if this environment has native Swift and Node.

This file has its own app entry point. Never add it to the native target. The preview deliberately uses a small supported SwiftUI surface. Its retry text is a simulation. Test actual command identity with the Swift and Node checks. The app project needs Xcode and a simulator. Cloud environments can sleep, so a private URL may need to be restarted from the same task. Keep private URLs out of Git.

[Official Codex Cloud instructions](https://help.openai.com/en/articles/20001545-using-codex-cloud)
