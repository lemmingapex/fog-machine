#!/bin/bash
# Runs the UI tests in a simulator. Usage: .github/scripts/ui-tests.sh ["iPhone 18 Pro"]
set -euo pipefail
cd "$(dirname "$0")/../.."

device=${1:-iPhone 18 Pro}
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# The same name can exist for several versions of iOS. Use the latest.
id=$(xcrun simctl list devices available --json | jq -r --arg name "$device" \
    '[.devices | to_entries | sort_by(.key)[].value[] | select(.name == $name)] | last | .udid // empty')
if [ -z "$id" ]; then
    echo "There is no simulator called $device" >&2
    exit 1
fi

# Optimized, because the demos do a lot of computing.
run() {
    xcodebuild -project App/FogMachine.xcodeproj -scheme FogMachineApp -destination "id=$id" \
        SWIFT_OPTIMIZATION_LEVEL=-O CODE_SIGN_IDENTITY=- "$@"
}

run build-for-testing

# Starts the simulator if necessary, and waits until it is ready.
xcrun simctl bootstatus "$id" -b

if run test-without-building 2>&1 | tee "$log"; then exit 0; fi
# On a slow machine, the simulator may not be ready even now. Only that is worth another attempt: a test that fails
# must stay visible.
if ! grep -q "failed to initialize for UI testing" "$log"; then exit 1; fi
echo "The simulator was not ready. Trying once more."
run test-without-building
