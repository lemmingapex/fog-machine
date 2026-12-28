import CoreGraphics
import FogMachine
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Reads the text in a pile of photographed or scanned pages.
///
/// Text recognition uses Apple's Vision framework and happens entirely on the devices in the group. Each page is
/// one piece of work. Pages processed on this device are read straight from disk; pages sent to others are reduced
/// in size first.
public struct DocumentScanTool: FogTool {
    public static let id = ToolID("document-scan")

    /// Vision already uses several cores for each page. On an M4 Max, more than about four pages at once took no
    /// less time, and sixteen took longer.
    public static let maximumConcurrency: Int? = 4

    /// An image to read, either as a file on this device or as the contents of one.
    public struct Document: Sendable {
        public let name: String
        let source: Source

        enum Source: Sendable {
            case file(URL)
            case data(Data)
        }

        public init(file: URL) {
            name = file.lastPathComponent
            source = .file(file)
        }

        public init(name: String, data: Data) {
            self.name = name
            source = .data(data)
        }
    }

    public struct Input: Sendable {
        public var documents: [Document]
        /// Preferred languages, such as `en-US`. Leave empty to detect them.
        public var languages: [String]

        public init(documents: [Document], languages: [String] = []) {
            self.documents = documents
            self.languages = languages
        }
    }

    public init() {}

    /// Every page is its own piece, because sending an image takes longer than anything saved by batching.
    public func split(_ input: Input, into pieces: Int) -> [Document] { input.documents }

    public func process(_ work: Document, input: Input) async throws -> ScannedPage {
        guard let image = work.loadImage() else {
            return try unreadable(work, because: "Not a readable image", input: input)
        }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        if input.languages.isEmpty {
            request.automaticallyDetectsLanguage = true
        } else {
            request.recognitionLanguages = input.languages.map { Locale.Language(identifier: $0) }
        }
        let observations: [RecognizedTextObservation]
        do {
            observations = try await request.perform(on: image)
        } catch {
            try Task.checkCancellation()
            // For example, Vision refuses images that are only a few pixels wide.
            return try unreadable(work, because: error.localizedDescription, input: input)
        }
        let lines = observations.compactMap { $0.topCandidates(1).first }
        let confidence = lines.reduce(0) { $0 + Double($1.confidence) } / Double(max(1, lines.count))
        return ScannedPage(name: work.name, lines: lines.map(\.string), confidence: confidence, problem: nil)
    }

    /// One unreadable page shouldn't stop the others, so it becomes part of the result. But only the device that
    /// started the job decides that. Others may lack support for the format or the language, so they refuse the page.
    private func unreadable(_ work: Document, because problem: String, input: Input) throws -> ScannedPage {
        // Documents aren't sent along with the input, so only that device has them.
        guard !input.documents.isEmpty else { throw ToolError.unreadablePage(problem) }
        return ScannedPage(name: work.name, lines: [], confidence: 0, problem: problem)
    }

    public func merge(_ partials: [ScannedPage], input: Input) throws -> [ScannedPage] {
        guard partials.count == input.documents.count else { throw FogError.invalidPartial }
        // Don't trust names that come back from other devices, because they may be used as file names.
        return zip(partials, input.documents).map { page, document in
            ScannedPage(
                name: document.name,
                lines: page.lines,
                confidence: page.confidence,
                problem: page.problem
            )
        }
    }
}

public struct ScannedPage: Codable, Hashable, Sendable {
    public let name: String
    /// Lines of text from top to bottom.
    public let lines: [String]
    /// From 0 to 1, averaged over all lines.
    public let confidence: Double
    /// Why the page could not be read, if it couldn't.
    public let problem: String?

    /// The lines that contain all words of a query, ignoring case and accents.
    public func matches(_ query: String) -> [String] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return [] }
        return lines.filter { line in words.allSatisfy { line.localizedStandardContains($0) } }
    }
}

extension DocumentScanTool.Input: Codable {
    private enum CodingKeys: CodingKey { case languages }

    /// Leaves out the documents. Peers receive the ones they should read, and nothing about the others.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(languages, forKey: .languages)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(documents: [], languages: try container.decode([String].self, forKey: .languages))
    }
}

extension DocumentScanTool.Document: Codable {
    private enum CodingKeys: CodingKey { case name, data }

    /// Text stays readable at this size, for a page that fills the picture.
    private static let maximumSide = 3000

    /// Encodes the image rather than its location, which would mean nothing on another device.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(name, forKey: .name)
        try container.encode(compactData(), forKey: .data)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try container.decode(String.self, forKey: .name),
            data: try container.decode(Data.self, forKey: .data)
        )
    }

    private var data: Data? {
        switch source {
        case .file(let url): try? Data(contentsOf: url, options: .mappedIfSafe)
        case .data(let data): data
        }
    }

    /// Large photos are scaled down and compressed. Unreadable files become empty, and are reported when processed.
    private func compactData() -> Data {
        guard let data else { return Data() }
        guard data.count > 1_000_000 else { return data }
        guard let image = loadImage() else { return Data() }
        let result = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                result,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            )
        else { return Data() }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? result as Data : Data()
    }

    /// Decodes the image upright, reducing very large ones to the same size as when sent to a peer.
    fileprivate func loadImage() -> CGImage? {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options =
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: Self.maximumSide,
            ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}
