# Architecture

```
your app or the fog command
        │ run(tool, input)
     FogNode ──────────── Job + JobScheduler      who does which piece
        │                 ComputeExecutor         where tool code runs
     Transport            LoopbackTransport       within one process, for tests
                          NetworkTransport        Bonjour, TLS, framing
```

`FogTerrain` knows nothing about distribution. `FogTools` combines it with `FogMachine`, and is shared by the app and
the command-line tool.

## The life of a job

1. `split` cuts the job into pieces. Fog Machine suggests four for every piece the group can process at once.
2. Every device receives the input once, and then as many pieces as it can process at once, plus one so that it never
   waits for the network.
3. When a device returns a result, it gets the next piece. Fast devices therefore do more.
4. `merge` combines the results, in the order that `split` returned the pieces.

The device that started the job works on it too. A job finishes even if all others leave.

### When something goes wrong

| What happens | Reaction |
|---|---|
| A device leaves | Its pieces go to others |
| A device can't process a piece | The piece goes to someone else, and not to that device again |
| A piece or its result is too large to send | The same. The connection stays open |
| A device is slow | When no new pieces are left, idle devices repeat pieces that take more than twice as long as average. The first result counts. |
| The tool fails on the device that started the job | The job fails with that error |
| The job is cancelled | All devices stop working on it |
| Tool versions differ | Those devices don't work together, because a `ToolID` includes a version |

A piece can be processed more than once, so `process` must not have side effects.

### Results don't depend on the group

The demo tools return exactly the same output for one device and for many. The site planner merges sets, which gives
the same result in any order. The search area simulation gives every walker its own random numbers, derived from the
seed and the walker's number, so it doesn't matter who simulates it.

## Threads

`FogNode` is an actor. Tool code runs on `ComputeExecutor`, a separate task executor: on Swift's shared thread pool,
long computations would occupy all threads, and the node could no longer answer its peers.

A node processes as many pieces at once as it has cores, for all jobs together. A tool can set a lower limit with
`maximumConcurrency`. Text recognition does, because it gains nothing from more than about four pages at a time.

## The network protocol

- **Discovery.** Devices advertise the Bonjour service `_fogmachine._tcp`. Its name is a random identifier that is new
  each time, and its TXT record has a tag derived from the group code. Devices ignore other groups.
- **Connection.** The device with the lower identifier connects to the other. If two connections come up anyway, for
  example because of a direct address, both sides keep the one that the lower identifier opened, or the latest of
  several from the same device.
- **Encryption.** TLS 1.2 with a pre-shared key and ephemeral keys. Apple recommends certificates for new protocols
  ([TN3213](https://developer.apple.com/documentation/technotes/tn3213-moving-from-multipeer-connectivity-to-network-framework)).
  A shared code suits groups that form on the spot better, because there is nobody to issue certificates. The choice
  only affects `NetworkTransport`. See [SECURITY.md](../SECURITY.md) for its limits.
- **Messages.** Each is a binary property list after a four-byte length. The first one contains the version of the
  protocol. Messages above 64 MB are refused by default.

To use another kind of connection, implement `Transport`. It has to deliver messages completely and in order.
