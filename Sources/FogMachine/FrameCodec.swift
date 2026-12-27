import Foundation

/// Splits a stream of bytes into messages. Each message is preceded by its length as four big-endian bytes.
struct FrameDecoder {
    let maximumFrameSize: Int
    private var buffer = Data()
    /// Bytes at the start of the buffer that have been returned already.
    private var consumed = 0

    init(maximumFrameSize: Int) { self.maximumFrameSize = maximumFrameSize }

    mutating func append(_ data: Data) {
        // Discard old bytes once per read rather than once per message, so that many small messages stay cheap.
        if consumed > 0 {
            buffer = Data(buffer.dropFirst(consumed))
            consumed = 0
        }
        buffer.append(data)
    }

    /// Returns the next complete message, or `nil` if more bytes are needed.
    mutating func next() throws -> Data? {
        let available = buffer.dropFirst(consumed)
        guard available.count >= 4 else { return nil }
        let length = Int(available.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard length <= maximumFrameSize else {
            throw TransportError.messageTooLarge(bytes: length, limit: maximumFrameSize)
        }
        guard available.count >= 4 + length else { return nil }
        consumed += 4 + length
        return Data(available.dropFirst(4).prefix(length))
    }
}

enum FrameEncoder {
    static func encode(_ message: Data, maximumFrameSize: Int) throws -> Data {
        guard message.count <= maximumFrameSize else {
            throw TransportError.messageTooLarge(bytes: message.count, limit: maximumFrameSize)
        }
        var frame = Data(capacity: 4 + message.count)
        withUnsafeBytes(of: UInt32(message.count).bigEndian) { frame.append(contentsOf: $0) }
        frame.append(message)
        return frame
    }
}
