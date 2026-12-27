import Foundation

struct JobID: Hashable, Codable, Sendable, CustomStringConvertible {
    let uuid: UUID

    init() { uuid = UUID() }

    var description: String { String(uuid.uuidString.prefix(8)) }
}

/// Everything one node can say to another.
enum Message: Codable, Sendable {
    /// Sent by both sides as soon as they connect.
    case hello(PeerInfo)
    /// Initiator to worker: a job is starting. Always precedes the job's first `work`.
    case jobStart(job: JobID, tool: ToolID, input: Data)
    /// Initiator to worker: process this piece.
    case work(job: JobID, piece: Int, payload: Data)
    /// Initiator to worker: the job is over, drop everything related to it.
    case jobEnd(job: JobID)
    /// Worker to initiator.
    case result(job: JobID, piece: Int, payload: Data, seconds: Double)
    /// Worker to initiator: this piece could not be processed here.
    case failure(job: JobID, piece: Int, reason: String)
}

/// Binary property lists store `Data` as raw bytes, where JSON would expand it by a third.
enum WireCoder {
    static func encode<Value: Encodable>(_ value: Value) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(Box(value: value))
    }

    static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
        try PropertyListDecoder().decode(Box<Value>.self, from: data).value
    }

    /// Property lists need a container at the top level, but tools may use plain values such as `Int`.
    struct Box<Value> {
        let value: Value
    }
}

extension WireCoder.Box: Encodable where Value: Encodable {}
extension WireCoder.Box: Decodable where Value: Decodable {}
