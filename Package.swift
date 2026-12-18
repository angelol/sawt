// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Sawt",
    platforms: [.macOS(.v14)],
    targets: [
        // Platform-independent logic: Realtime protocol, turn ordering and
        // correction, prompt building, pause detection. Unit-tested.
        .target(name: "SawtCore"),
        // The menu bar app. Build the .app bundle with scripts/build-app.sh.
        .target(name: "SawtAudio"),
        .executableTarget(name: "Sawt", dependencies: ["SawtCore", "SawtAudio"]),
        // Command-line tool that streams synthesized speech to the Realtime API
        // and logs every event. Used to learn protocol behaviour the docs don't state.
        .executableTarget(name: "realtime-harness", dependencies: ["SawtCore"]),
        .testTarget(name: "SawtAudioTests", dependencies: ["Sawt", "SawtAudio"]),
        .testTarget(name: "SawtCoreTests", dependencies: ["SawtCore"]),
    ],
    swiftLanguageModes: [.v5]
)
