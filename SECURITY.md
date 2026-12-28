# Security

## Reporting a vulnerability

Please use **Report a vulnerability** on the repository's Security tab if it is available. Otherwise, open an issue
that asks for a private contact, without describing the problem.

## What protects a group

- **Group code.** Devices join with a random 128-bit code. A connection is only established if both sides have it.
- **Encryption.** All traffic uses TLS 1.2 with a key derived from the code (pre-shared key) and an ephemeral key
  exchange (ECDHE). Someone who records traffic and learns the code later can't decrypt the recording. The tests
  verify which cipher suite is in use.
- **Restricted input.** Messages are decoded into fixed types with `Codable`, and have a maximum size. A device that
  sends something malformed is disconnected.

The app keeps the code in the keychain. The command-line tool reads it from the `FOG_GROUP` environment variable,
because other users of a Mac can see command-line arguments.

## What it doesn't protect against

- **Members of the group.** Anyone with the code can see the work that is shared with them, send work to others, and
  return wrong results without being noticed. Results are not verified. Only share the code with people you trust.
- **Removing a member.** There is no way to exclude a single device. Create a new group instead.
- **Being noticed.** Devices advertise themselves with Bonjour. Others on the network can see that Fog Machine is in
  use, and which devices belong to the same group, because the advertised tag is derived from the code. They can't
  learn the code from it. Device names are only sent over encrypted connections.
- **Denial of service.** Someone on the same network can disrupt it, and a member can keep others busy.
- **A leaked invitation.** The QR code contains the group code. Treat pictures of it like a password. Another app on
  the same device could register the `fogmachine:` link type and receive the code when an invitation is opened.

Downloading maps or elevation data tells the servers of Apple or Amazon Web Services which area you are looking at.
See [Elevation data](docs/elevation-data.md) for how to avoid that.

This software has not been through an independent security review.
