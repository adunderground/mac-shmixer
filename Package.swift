// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacShmixer",
    platforms: [.macOS("14.4")],
    targets: [
        .target(name: "RenderCore", cSettings: [.unsafeFlags(["-O2"])]),
        .executableTarget(name: "MacShmixer", dependencies: ["RenderCore"]),
    ]
)
