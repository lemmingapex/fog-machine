import Foundation

/// Something that happened on a node. See ``FogNode/events()``.
public enum FogEvent: Sendable {
    case peerConnected(PeerInfo)
    case peerDisconnected(PeerInfo)
    case log(String)
}

/// How far a job has come.
public struct JobProgress: Sendable, Hashable {
    public let finishedPieces: Int
    public let totalPieces: Int
    /// How many results each node contributed so far.
    public let piecesByPeer: [PeerID: Int]

    public var fraction: Double {
        totalPieces == 0 ? 1 : Double(finishedPieces) / Double(totalPieces)
    }
}

/// The output of a job, and how it was produced.
public struct JobResult<Output: Sendable>: Sendable {
    public let output: Output
    public let statistics: JobStatistics
}

public struct JobStatistics: Sendable {
    public struct Contribution: Sendable, Hashable {
        public let name: String
        public internal(set) var pieces: Int
        /// Time spent processing, summed over all pieces. Exceeds the elapsed time when pieces ran in parallel.
        public internal(set) var computeSeconds: Double
    }

    /// From the call to `run` until the merged output was ready.
    public internal(set) var elapsedSeconds: Double
    public internal(set) var pieces: Int
    /// Which node produced the results that were used. Work that was repeated or discarded isn't counted.
    public internal(set) var contributions: [PeerID: Contribution]
}

public enum FogError: Error, Equatable, Sendable, LocalizedError {
    /// The node was stopped while the job was running, or was never started.
    case notRunning
    /// The tool returned an invalid piece result.
    case invalidPartial

    public var errorDescription: String? {
        switch self {
        case .notRunning: "This device is not connected to a group."
        case .invalidPartial: "A device returned a result that doesn't fit the job."
        }
    }
}
