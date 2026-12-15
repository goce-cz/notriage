// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Notriage",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NotriageCore", targets: ["NotriageCore"]),
        .executable(name: "notriage", targets: ["notriage"]),
    ],
    targets: [
        .target(name: "NotriageCore"),
        .executableTarget(name: "notriage", dependencies: ["NotriageCore"]),
        // Swift Testing. With Command Line Tools only (no Xcode) SwiftPM needs the framework paths on the command line:
        //   D=/Library/Developer/CommandLineTools/Library/Developer
        //   swift test -Xswiftc -F -Xswiftc $D/Frameworks -Xlinker -rpath -Xlinker $D/Frameworks -Xlinker -rpath -Xlinker $D/usr/lib
        .testTarget(name: "NotriageCoreTests", dependencies: ["NotriageCore"]),
    ]
)
