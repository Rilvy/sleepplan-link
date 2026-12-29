// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SleepPlanLink", platforms: [.macOS(.v13), .iOS(.v17)],
    targets: [
        .target(name: "PlanCore"),
        .testTarget(name: "PlanCoreTests", dependencies: ["PlanCore"])
    ]
)
