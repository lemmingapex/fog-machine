import Foundation

/// Identifies a tool and the version of its wire format.
///
/// Peers only help each other when their tool identifiers match exactly. Bump `version` whenever you change
/// the tool's `Input`, `Work` or `Partial` types, or what `process` computes.
public struct ToolID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let name: String
    public let version: Int

    public init(_ name: String, version: Int = 1) {
        self.name = name
        self.version = version
    }

    public var description: String { "\(name)/\(version)" }
}

/// A job that can be split into pieces, processed on many devices, and merged back together.
///
/// The node that calls ``FogNode/run(_:input:progress:)`` calls ``split(_:into:)`` and
/// ``merge(_:input:)``. Every node in the group, including the caller, may call ``process(_:input:)``.
///
/// A piece can be processed more than once: Fog Machine hands it out again when a device disappears or is slow.
/// `process` must therefore be free of side effects, and should return the same result each time.
///
/// The number of pieces depends on how many devices are in the group. If you want the same output regardless of
/// group size, `merge` must not depend on where the job was cut.
public protocol FogTool: Sendable {
    /// Everything needed to do the job. Sent once to each helping device.
    associatedtype Input: Codable & Sendable
    /// Describes one piece of the job. Sent once per piece, so keep it small.
    associatedtype Work: Codable & Sendable
    /// The result of processing one piece.
    associatedtype Partial: Codable & Sendable
    /// The merged result.
    associatedtype Output: Sendable

    static var id: ToolID { get }

    /// The most pieces one device should process at once, or `nil` to use all of its slots.
    ///
    /// Set this if pieces compete for something other than processor cores, such as the Neural Engine or memory.
    static var maximumConcurrency: Int? { get }

    /// Cuts the job into pieces.
    ///
    /// - Parameters:
    ///   - input: The whole job.
    ///   - pieces: A suggestion based on the size of the group. Returning more or fewer is fine.
    func split(_ input: Input, into pieces: Int) throws -> [Work]

    /// Processes one piece. Long-running implementations should check for task cancellation.
    func process(_ work: Work, input: Input) async throws -> Partial

    /// Combines the results. `partials` is in the same order as the array returned by ``split(_:into:)``.
    func merge(_ partials: [Partial], input: Input) throws -> Output
}

extension FogTool {
    public static var maximumConcurrency: Int? { nil }

    /// How many pieces a device with this many slots processes at once.
    static func concurrency(slots: Int) -> Int { min(slots, max(1, maximumConcurrency ?? slots)) }
}

/// A tool with its types erased, so that a node can run work that arrives from the network.
struct RegisteredTool: Sendable {
    typealias Processor = @Sendable (Data) async throws -> Data

    /// Decodes the job's input once and returns a function that processes its pieces.
    let makeProcessor: @Sendable (Data) throws -> Processor
    /// Applies to this tool only, in addition to the node's own limit.
    let limiter: SlotLimiter

    init<Tool: FogTool>(_ tool: Tool, slots: Int) {
        limiter = SlotLimiter(slots: Tool.concurrency(slots: slots))
        makeProcessor = { inputData in
            let input = try WireCoder.decode(Tool.Input.self, from: inputData)
            return { workData in
                let work = try WireCoder.decode(Tool.Work.self, from: workData)
                return try WireCoder.encode(try await tool.process(work, input: input))
            }
        }
    }
}
