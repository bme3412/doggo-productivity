// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Doggo",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "DoggoCore",
            path: "Sources/Pip",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "Doggo",
            dependencies: ["DoggoCore"],
            path: "Sources/DoggoMain"
        ),
        .executableTarget(
            name: "DoggoSelfTest",
            dependencies: ["DoggoCore"],
            path: "Tests/DoggoSelfTest"
        )
    ]
)
