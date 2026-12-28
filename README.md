# Fog Machine

Fog Machine is a Swift package that shares heavy computing work between nearby Apple devices. You describe how to
cut a job into pieces, how to process one piece, and how to put the results together. Fog Machine finds the other
devices, hands out the pieces, and copes with devices that are slow or disappear.

It works over the local network, without servers or an internet connection.

![Planning radio sites, simulating walks and reading documents on an iPhone, helped by a Mac](docs/images/app.png)

## Is it for you?

It helps when a job needs **a lot of computing and little data**, and there is a reason to **stay on nearby
devices**, such as no signal or data that must not leave the group. It doesn't help when

- one device is fast enough already. Most jobs are in this group.
- the data takes longer to send than to process.
- you have a good connection and may use a server, which is simpler.

iOS suspends apps in the background, so every iPhone and iPad has to keep the app open while it helps.

## Example

This counts prime numbers on every device in the group:

```swift
import FogMachine

struct PrimeCounter: FogTool {
    static let id = ToolID("prime-counter")

    func split(_ limit: Int, into pieces: Int) -> [Range<Int>] {
        let size = max(1, limit / pieces)
        return stride(from: 0, to: limit, by: size).map { $0..<min($0 + size, limit) }
    }

    func process(_ range: Range<Int>, input: Int) -> Int {
        range.count { isPrime($0) }
    }

    func merge(_ counts: [Int], input: Int) -> Int { counts.reduce(0, +) }
}

let transport = NetworkTransport(.init(groupCode: code))
let node = FogNode(name: "My Mac", transport: transport, tools: [PrimeCounter()])
try await node.start()

let result = try await node.run(PrimeCounter(), input: 5_000_000)
print(result.output)
```

The other devices create and start a node with the same tool and group code, and need nothing else. The complete
program is in [Examples/HelloFog](Examples/HelloFog/main.swift). Try it with `swift run HelloFog`.

## Installation

Requires iOS 18 or macOS 15, and Swift 6. Add the package to your `Package.swift`, or in Xcode with
**File › Add Package Dependencies**:

```swift
.package(url: "https://github.com/lemmingapex/fog-machine", from: "5.0.0")
```

| Library | Contents |
|---|---|
| `FogMachine` | The framework: tools, nodes, and the network transport. No dependencies. |
| `FogTerrain` | Elevation tiles, line of sight, and a walking model |
| `FogTools` | The three demo tools below |

Apps must also declare two keys in their Info.plist, or iOS and macOS block the local network:

```xml
<key>NSLocalNetworkUsageDescription</key>
<string>Finds other devices to share work with.</string>
<key>NSBonjourServices</key>
<array><string>_fogmachine._tcp</string></array>
```

## Demos

- **Plan Sites** finds the best places for a number of radios or lookouts, by computing what can be seen from
  about a thousand candidates.
- **Search Area** simulates many thousands of walks from a last known position. It is a demonstration only. It has
  not been validated, and must not be used to decide where to look for someone.
- **Documents** turns photos of pages into text you can search, with Apple's on-device text recognition.

All three run in the app and on the command line. Elevation data for the area around Denver and Boulder, Colorado
is included. See [Elevation data](docs/elevation-data.md) for other areas.

### App

Open `App/FogMachine.xcodeproj` and run it on a Mac or in a simulator. To run it on an iPhone or iPad, first
choose your team and a bundle identifier of your own under **Signing & Capabilities**. Then create a group on the
**Group** tab, and scan its QR code with the other devices.

### Command line

```bash
swift build -c release
alias fog=.build/release/fog

export FOG_GROUP=$(fog group new)   # use the same code on every Mac
fog worker                          # on every Mac that should help

# In another terminal, or on another Mac
fog plan --center 39.8,-105.3 --radius 8 --tiles SampleData --output plan.png
fog scan ~/Pictures/Receipts --find "total"
```

Without `FOG_GROUP`, everything runs on one Mac. `fog help` lists all commands.

![Coverage of three sites, drawn by fog plan](docs/images/plan.png)

## How much faster is it?

These are medians of three runs of `fog bench` on one Mac with an M4 Max. Four processes, each limited to three
pieces at a time, played the part of four devices, and communicated over encrypted connections.

| Job | One process | Four processes | Speedup |
|---|--:|--:|--:|
| Site plan, 20 candidates | 0.018 s | 0.008 s | 2.4× |
| Site plan, 2,000 candidates | 0.90 s | 0.25 s | 3.7× |
| Site plan, 10,000 candidates | 3.93 s | 1.16 s | 3.4× |
| Search area, 10,000 walks | 0.086 s | 0.029 s | 3.0× |
| Search area, 1,000,000 walks | 8.52 s | 2.86 s | 3.0× |

**Expect less from real devices.** Here, data never travels over the air, and all "devices" are equally fast. Wi-Fi
adds delays that will cancel the gain for the shortest jobs. Nobody has measured version 5 on several physical
devices yet. [Testing on real devices](docs/device-testing.md) describes how to; results are welcome.

## Documentation

- [Architecture](docs/architecture.md): how work is shared and how devices communicate
- [Security](SECURITY.md): what the group code protects against, and what it doesn't
- [Elevation data](docs/elevation-data.md): sources, terms, and limits
- [Changelog](CHANGELOG.md), including how to move from version 4
- API reference: **Product › Build Documentation** in Xcode

## Origin and license

Fog Machine was developed at the National Geospatial-Intelligence Agency (NGA) in collaboration with BIT Systems.
The government has "unlimited rights" and is releasing this software to increase the impact of government
investments by providing developers with the opportunity to take things in new directions. The software use,
modification, and distribution rights are stipulated within the [MIT license](LICENSE).

Contributions are welcome. See [CONTRIBUTING](CONTRIBUTING.md).
