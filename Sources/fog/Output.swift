import ArgumentParser
import CoreGraphics
import FogMachine
import FogTerrain
import Foundation
import Synchronization

/// Something went wrong that isn't about how the command was typed.
struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Prints a message for people. Results go to standard output, so that they can be used in scripts.
func note(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func format(_ value: Double, digits: Int) -> String {
    value.formatted(
        .number.precision(.fractionLength(digits)).grouping(.never).locale(Locale(identifier: "en_US"))
    )
}

func percent(_ share: Double) -> String { format(share * 100, digits: 1) + "%" }

func describe(_ coordinate: Coordinate) -> String {
    "\(format(coordinate.latitude, digits: 5)), \(format(coordinate.longitude, digits: 5))"
}

func write(_ image: CGImage?, to path: String) throws {
    guard let image, let data = MapImage.png(image) else { throw CocoaError(.fileWriteUnknown) }
    try data.write(to: URL(filePath: path))
    note("Wrote \(path).")
}

/// A line that shows how far a job has come. Only appears in a terminal.
final class ProgressLine: Sendable {
    private let isTerminal = isatty(STDERR_FILENO) == 1
    private let finished = Mutex(0)

    func show(_ progress: JobProgress) {
        guard isTerminal else { return }
        finished.withLock {
            // Updates can arrive out of order.
            guard progress.finishedPieces > $0 else { return }
            $0 = progress.finishedPieces
            let text = "\r\(progress.finishedPieces) of \(progress.totalPieces) pieces"
            FileHandle.standardError.write(Data(text.utf8))
        }
    }

    func clear() {
        guard isTerminal else { return }
        FileHandle.standardError.write(Data("\r\u{1b}[K".utf8))
    }
}

extension Coordinate: ExpressibleByArgument {
    /// Parses text such as `39.99,-105.29`.
    public init?(argument: String) {
        let parts = argument.split(separator: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, let latitude = parts[0], let longitude = parts[1] else { return nil }
        self.init(latitude: latitude, longitude: longitude)
        guard isValid else { return nil }
    }
}

extension TileID: ExpressibleByArgument {
    public init?(argument: String) { self.init(name: argument.uppercased()) }
}
