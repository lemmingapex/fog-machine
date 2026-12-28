import ArgumentParser
import FogTools
import Foundation
import UniformTypeIdentifiers

struct ScanCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "scan",
        abstract: "Read the text in photographed or scanned pages.",
        discussion: "Pages are only sent to devices in your group. Nothing is uploaded to a server."
    )

    @Argument(help: "Images, or folders of images.")
    var paths: [String]

    @Option(help: "Only print lines that contain all of these words.")
    var find: String?

    @Option(help: ArgumentHelp("A language to expect. Can be repeated.", valueName: "en-US"))
    var language: [String] = []

    @Option(name: .shortAndLong, help: ArgumentHelp("Save one text file per page.", valueName: "folder"))
    var output: String?

    @OptionGroup var job: JobOptions

    func run() async throws {
        let files = try paths.flatMap(Self.images(at:))
        guard !files.isEmpty else { throw Failure("No images found.") }
        let input = DocumentScanTool.Input(
            documents: files.map { DocumentScanTool.Document(file: $0) },
            languages: language
        )
        let pages = try await job.run(DocumentScanTool(), input: input)

        if let output { try save(pages, to: URL(filePath: output, directoryHint: .isDirectory)) }
        for page in pages {
            if let problem = page.problem {
                note("\(page.name): \(problem)")
            } else if let find {
                for line in page.matches(find) { print("\(page.name): \(line)") }
            } else if output == nil {
                print("=== \(page.name)\n\(page.lines.joined(separator: "\n"))\n")
            }
        }
    }

    private static func images(at path: String) throws -> [URL] {
        let url = URL(filePath: path)
        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { return [url] }
        return try FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.contentTypeKey],
            options: .skipsHiddenFiles
        )
        .filter {
            try $0.resourceValues(forKeys: [.contentTypeKey]).contentType?.conforms(to: .image) == true
        }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Never replaces a file, because pages from different folders can have the same name.
    private func save(_ pages: [ScannedPage], to folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for page in pages where page.problem == nil {
            let text = Data(page.lines.joined(separator: "\n").utf8)
            var file = folder.appending(path: page.name + ".txt")
            var number = 2
            while FileManager.default.fileExists(atPath: file.path) {
                file = folder.appending(path: "\(page.name) \(number).txt")
                number += 1
            }
            try text.write(to: file, options: .withoutOverwriting)
        }
        note("Wrote text files to \(folder.path).")
    }
}
