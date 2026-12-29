#!/bin/sh
# Run from the project root. All generated files stay under .build.
set -eu
command -v swift >/dev/null
command -v node >/dev/null
mkdir -p .build
work=$(mktemp -d .build/check.XXXXXXXX)
swift test --scratch-path "$work/build" -j 2
node --test Protocol/*.test.mjs
swiftc -parse-as-library Sources/PlanCore/*.swift Checks/Probe.swift -o "$work/probe"
"$work/probe" > "$work/events"
node Checks/verify-interop.mjs < "$work/events"
swiftc -frontend -parse iOS/*.swift Sources/PlanCore/*.swift
swiftc -frontend -parse Preview/SleepPlanPreview.swift
swiftc -frontend -parse Checks/NotificationCheck.swift
node Protocol/demo.mjs
