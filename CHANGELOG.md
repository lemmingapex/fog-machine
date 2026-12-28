# Changelog

## 5.0.0 (unreleased)

A complete rewrite in Swift 6. It keeps the idea of version 4, but none of its code or API, and the two can't
communicate with each other.

### Changed

- The package is distributed with Swift Package Manager instead of CocoaPods. It requires iOS 18 or macOS 15, and now
  runs on the Mac.
- Tools are types that conform to `FogTool`, with `Codable` input and results, instead of subclasses of `FMTool`.
- Devices communicate with the Network framework, because Apple has deprecated Multipeer Connectivity.
- Devices need the same group code to connect. Version 4 accepted any device nearby.
- Work is cut into more pieces than there are devices, and each device takes the next piece when it is ready. One slow
  device no longer holds up the others.
- The pieces of a device that disappears or is slow are given to others.

### Added

- The `fog` command-line tool
- New demos: Plan Sites, Search Area and Documents
- Direct connections by address, for networks where devices can't discover each other
- Tests, continuous integration, and documentation

### Removed

- The FogStringSearch and FogViewshed apps, and the 3D terrain view
- Support for Bluetooth. Devices use Wi-Fi, peer-to-peer Wi-Fi, or a cable.

### Fixed

- Viewsheds depended on the order in which rays were computed.
- Overlays were shifted north or south, because rows of elevation data were stretched over a Mercator map.
- Areas across the 180th meridian failed.
- A tile imported a second time could not be read.

### Moving from version 4

| Version 4 | Version 5 |
|---|---|
| `FMTool.createWork` | `FogTool.split`, which returns all pieces at once |
| `FMTool.processWork` | `FogTool.process` |
| `FMTool.mergeResults` | `FogTool.merge`, which returns the output |
| `FMWork`, `FMResult` with `NSCoding` | Any `Codable` type |
| `FogMachine.fogMachineInstance` | Your own `FogNode` |
| `startSearchForPeers()` | `FogNode.start()` |
| `execute()` | `FogNode.run(_:input:)` |

## 4.0.4 and earlier

See the [history of the repository](https://github.com/ngageoint/fog-machine).
