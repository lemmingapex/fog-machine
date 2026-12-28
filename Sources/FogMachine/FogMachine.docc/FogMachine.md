# ``FogMachine``

Share heavy computing work between nearby devices.

## Overview

Describe a job as a ``FogTool``: how to cut it into pieces, how to process a piece, and how to merge the results. Then
start a ``FogNode`` on every device, with the same tools and the same ``GroupCode``.

```swift
let transport = NetworkTransport(.init(groupCode: code))
let node = FogNode(name: "My Mac", transport: transport, tools: [MyTool()])
try await node.start()
let result = try await node.run(MyTool(), input: input)
```

Every connected device helps. If one is slow or disappears, others take over its pieces.

Apps must declare `NSLocalNetworkUsageDescription` and `NSBonjourServices` in their Info.plist. See
``NetworkTransport``.

## Topics

### Describing a job

- ``FogTool``
- ``ToolID``

### Running jobs

- ``FogNode``
- ``JobResult``
- ``JobProgress``
- ``JobStatistics``
- ``FogError``

### Forming a group

- ``GroupCode``
- ``NetworkTransport``
- ``PeerInfo``
- ``PeerID``
- ``FogEvent``

### Testing and custom connections

- ``LoopbackNetwork``
- ``LoopbackTransport``
- ``Transport``
- ``ConnectionID``
- ``TransportEvent``
- ``TransportError``
