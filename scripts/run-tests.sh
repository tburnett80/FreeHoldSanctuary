#!/usr/bin/env bash
# Runs inside the container that scripts/test.sh starts.
set -euo pipefail
minimum=80

# The app itself needs Apple's frameworks, so only its syntax can be checked here.
find /repo/Sanctuary -name '*.swift' -print0 | xargs -0 swiftc -frontend -parse -swift-version 5
echo "App sources: syntax is valid (not compiled)."

swift test --scratch-path /build --enable-code-coverage -Xswiftc -warnings-as-errors

bin=$(swift build --scratch-path /build --show-bin-path)
report=$(llvm-cov report "$bin/SanctuaryCorePackageTests.xctest" \
    -instr-profile "$bin/codecov/default.profdata" -ignore-filename-regex '/Tests/|/build/|/swift-generated-sources/')
echo "$report" | awk '/\.swift/ { printf "%8s  %s\n", $10, $1 }'
echo "$report" | awk -v minimum="$minimum" '
    $1 == "TOTAL" { found = 1; printf "Line coverage: %s, minimum %d%%\n", $10, minimum; exit ($10 + 0 < minimum) }
    END { if (!found) { print "No coverage found." ; exit 1 } }'
