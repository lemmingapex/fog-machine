# Contributing

If you'd like to contribute to this project, please make a pull request. We'll review the pull request and discuss
the changes. All pull request contributions to this project will be released under the MIT license.

Software source code previously released under an open source license and then modified by NGA staff is considered a
"joint work" (see 17 USC § 101); it is partially copyrighted, partially public domain, and as a whole is protected
by the copyrights of the non-government authors and must be released according to the terms of the original open
source license.

## Before you open a pull request

```bash
swift test
swift test --sanitize=thread
swift format --in-place --recursive Sources Tests Examples App Package.swift
```

If you changed the app, also run its UI tests. They go through every tab in the simulator:

```bash
xcodebuild -project App/FogMachine.xcodeproj -scheme FogMachineApp \
    -destination 'platform=iOS Simulator,name=iPhone 18 Pro' SWIFT_OPTIMIZATION_LEVEL=-O test
```

GitHub only builds the app for each pull request, because it often has no Mac available that is fast enough for the UI
tests. To run them there, start the "UI tests" workflow by hand.

To include the test that shares work with another device, start `fog worker --name "fog worker"` on the same Mac with
`FOG_GROUP` set, and put `TEST_RUNNER_FOG_GROUP=$FOG_GROUP` in front of `xcodebuild`.

## Guidelines

- Add a test with every fix. Tests for the core use `LoopbackNetwork`, so they need no network and run in
  milliseconds.
- Keep results independent of the number of devices. The tests compare the output of one node with that of several.
- Increase the `version` in a tool's `ToolID` when you change what it sends or computes, so that old and new versions
  don't mix their results.
- Don't commit a signing team, a group code that is in use, or additional elevation tiles.
