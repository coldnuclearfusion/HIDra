// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HIDra",
    platforms: [.macOS(.v15)],
    targets: [
        // 시스템 호출이 없는 순수 로직. 전부 단위 테스트 대상.
        .target(name: "HIDraCore"),
        .executableTarget(name: "HIDra", dependencies: ["HIDraCore"]),
        .testTarget(name: "HIDraCoreTests", dependencies: ["HIDraCore"]),
    ],
    swiftLanguageModes: [.v5]
)
