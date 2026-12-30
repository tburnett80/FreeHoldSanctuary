#!/usr/bin/env bash
# Tests everything that does not need a Mac, in the official Swift container. See docs/TESTING.md.
#
#   ./scripts/test.sh          all tests, and the coverage gate
#   ./scripts/test.sh --unit   without the tests that need a FreeHold server
#
# Start the services for the integration tests first (see compose.test.yaml). Without them, those tests are skipped.
# CI   when set, missing services fail the run
set -euo pipefail
cd "$(dirname "$0")/.."

case "${1:-}" in
    "") mode=all ;;
    --unit) mode=unit ;;
    *) echo "Usage: ./scripts/test.sh [--unit]" >&2; exit 2 ;;
esac

services=(--network none)
if [ "$mode" = all ]; then
    if [ -n "$(docker compose -f compose.test.yaml ps -q --status running freehold 2>/dev/null)" ]; then
        services=(--network freehold-test -e SANCTUARY_TEST_SERVER=http://freehold:8080)
    elif [ -n "${CI:-}" ]; then
        echo "The test services are not running (see compose.test.yaml)." >&2
        exit 1
    else
        echo "The test services are not running, so the integration tests are skipped."
    fi
fi

# A volume left from an earlier version of the code can crash the tests, so each run starts with a new one.
docker volume rm -f sanctuary-build >/dev/null
# The repository is read-only. The build goes in a volume, apart from it.
exec docker run --rm --init "${services[@]}" \
    -v "$PWD":/repo:ro \
    -v sanctuary-build:/build \
    -w /repo/SanctuaryCore \
    swift:6.2-noble bash /repo/scripts/run-tests.sh
