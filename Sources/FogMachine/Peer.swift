import Foundation

/// A random identifier for a node. It is new every time a node is created, so it can't be used to track a device.
public struct PeerID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let uuid: UUID

    public init(_ uuid: UUID = UUID()) {
        self.uuid = uuid
    }

    public static func < (lhs: PeerID, rhs: PeerID) -> Bool {
        lhs.uuid.uuidString < rhs.uuid.uuidString
    }

    public var description: String { uuid.uuidString }

    /// The first eight characters, for logs.
    public var short: String { String(uuid.uuidString.prefix(8)) }
}

/// What a node tells the others about itself.
public struct PeerInfo: Hashable, Codable, Sendable, Identifiable {
    public let id: PeerID
    /// A human-readable name, such as "Scott's iPhone".
    public let name: String
    /// For example "iOS 27.3".
    public let system: String
    /// How many pieces the node processes at the same time.
    public let slots: Int
    public let tools: Set<ToolID>

    public init(id: PeerID, name: String, system: String, slots: Int, tools: Set<ToolID>) {
        self.id = id
        self.name = name
        self.system = system
        self.slots = slots
        self.tools = tools
    }

    static var currentSystem: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        #if os(iOS)
            let name = "iOS"
        #elseif os(macOS)
            let name = "macOS"
        #else
            let name = "Unknown"
        #endif
        return "\(name) \(version.majorVersion).\(version.minorVersion)"
    }
}
