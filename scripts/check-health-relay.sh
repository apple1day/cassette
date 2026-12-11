#!/usr/bin/env bash
# Exercise the production network client and request-scoped status with synthetic data.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v swift >/dev/null || { echo 'Swift 6.2+ is required (Xcode 26+ on Mac).' >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/cassette-health-relay.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Sources/CassetteHealthRelayCore" "$work/Tests/CassetteHealthRelayCoreTests"
for path in \
  Core/HealthSnapshot.swift Core/RelaySyncState.swift Core/RecentBackfillCheckpoint.swift \
  Services/RelayClient.swift Services/RelayStatusStore.swift; do
  cp "$root/Cassette/Features/Health/$path" "$work/Sources/CassetteHealthRelayCore/"
done
cp "$root/CassetteTests/RelaySnapshotProtocolTests.swift" "$work/Tests/CassetteHealthRelayCoreTests/"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "CassetteHealthRelayCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "CassetteHealthRelayCore", targets: ["CassetteHealthRelayCore"])],
    targets: [
        .target(name: "CassetteHealthRelayCore"),
        .testTarget(name: "CassetteHealthRelayCoreTests", dependencies: ["CassetteHealthRelayCore"])
    ],
    swiftLanguageModes: [.v5]
)
SWIFT
swift --version
swift test --package-path "$work" -Xswiftc -warnings-as-errors
swiftc -swift-version 5 -default-isolation MainActor -strict-concurrency=complete \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances \
    -enable-upcoming-feature MemberImportVisibility \
    -warnings-as-errors -typecheck "$work"/Sources/CassetteHealthRelayCore/*.swift
echo 'PASS: snapshot protocol and exact upload/readback acknowledgement tests.'
