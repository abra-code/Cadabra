// swift-tools-version:5.9
// gguf-info: what Cadabra needs to know about a GGUF model, read from its header without loading
// it. Built by update-cadabra.sh into Cadabra.app/Contents/Support/gguf-info (see main.swift).
import PackageDescription

let package = Package(
    name: "gguf-info",
    platforms: [.macOS("14.6")],
    targets: [
        // Built -O, never -Ounchecked: the reader parses files downloaded from the internet, and
        // Swift's bounds and overflow checks are why it is not written in C.
        .executableTarget(
            name: "gguf-info",
            path: "Sources/gguf-info"
        ),
    ]
)
