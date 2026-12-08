#!/usr/bin/env bash
# Exercise the exact app queue/persistence core without HealthKit or a live server.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
command -v swift >/dev/null || { echo 'Swift 6.2+ is required (Xcode 26+ on Mac).' >&2; exit 1; }
work="$(mktemp -d "${TMPDIR:-/tmp}/cassette-health-backfill.XXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Sources/CassetteHealthBackfillCore" "$work/Tests/CassetteHealthBackfillCoreTests"
cp "$root/Cassette/Features/Health/Core/RecentBackfillCheckpoint.swift" "$work/Sources/CassetteHealthBackfillCore/"
cp "$root/CassetteTests/RecentBackfillTests.swift" "$work/Tests/CassetteHealthBackfillCoreTests/"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.2
import PackageDescription
let package = Package(
    name: "CassetteHealthBackfillCore",
    platforms: [.macOS(.v15)],
    products: [.library(name: "CassetteHealthBackfillCore", targets: ["CassetteHealthBackfillCore"])],
    targets: [
        .target(name: "CassetteHealthBackfillCore"),
        .testTarget(name: "CassetteHealthBackfillCoreTests", dependencies: ["CassetteHealthBackfillCore"])
    ],
    swiftLanguageModes: [.v5]
)
SWIFT
swift --version
swift test --package-path "$work" -Xswiftc -warnings-as-errors
# Match Cassette's isolation and concurrency settings, beyond a portable build.
swiftc -swift-version 5 -default-isolation MainActor -strict-concurrency=complete \
    -enable-upcoming-feature NonisolatedNonsendingByDefault \
    -enable-upcoming-feature InferIsolatedConformances \
    -enable-upcoming-feature MemberImportVisibility \
    -warnings-as-errors -typecheck "$work"/Sources/CassetteHealthBackfillCore/*.swift
echo 'PASS: backfill core typechecks with Cassette MainActor / approachable-concurrency settings.'
