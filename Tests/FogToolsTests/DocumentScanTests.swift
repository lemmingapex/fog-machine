import FogMachine
import Foundation
import Testing

@testable import FogTools

struct DocumentScanTests {
    typealias Document = DocumentScanTool.Document

    @Test(.needsTextRecognition) func readsPagesInOrder() async throws {
        let documents = [
            Document(
                name: "1",
                data: try makePage(["Shelter inventory", "Blankets 42", "Water 300 liters"])
            ),
            Document(name: "2", data: Data("not an image".utf8)),
            Document(name: "3", data: try makePage(["Road closed at Main Street"])),
        ]
        let input = DocumentScanTool.Input(documents: documents, languages: ["en-US"])
        let pages = try await run(DocumentScanTool(), input: input, nodes: 2).output
        #expect(pages.map(\.name) == ["1", "2", "3"])
        #expect(pages[0].problem == nil)
        #expect(pages[0].lines == ["Shelter inventory", "Blankets 42", "Water 300 liters"])
        #expect(pages[0].confidence > 0.3)
        #expect(pages[1].problem != nil && pages[1].lines.isEmpty)
        #expect(pages[2].matches("main ROAD") == ["Road closed at Main Street"])
        #expect(pages[2].matches("bridge").isEmpty)
        #expect(pages[2].matches(" ").isEmpty)
    }

    @Test func sendsContentsInsteadOfPaths() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "secret-\(UUID().uuidString).png")
        let page = try makePage(["Hello"])
        try page.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        let document = try PropertyListEncoder().encode(Document(file: file))
        let decoded = try PropertyListDecoder().decode(Document.self, from: document)
        guard case .data(let data) = decoded.source else { throw ToolError.invalidInput("expected data") }
        #expect(data == page)

        // The input goes to every peer, so it must not reveal which other documents there are.
        let input = try PropertyListEncoder().encode(
            DocumentScanTool.Input(documents: [Document(file: file)])
        )
        #expect(input.count < 300)
        #expect(try PropertyListDecoder().decode(DocumentScanTool.Input.self, from: input).documents.isEmpty)
    }

    @Test func missingFilesAreReportedNotFatal() async throws {
        let missing = Document(file: URL(filePath: "/nonexistent/page.jpg"))
        let input = DocumentScanTool.Input(documents: Array(repeating: missing, count: 20))
        let pages = try await run(DocumentScanTool(), input: input, nodes: 2).output
        #expect(pages.count == 20)
        #expect(pages.allSatisfy { $0.problem != nil })
    }

    @Test(.needsTextRecognition) func imagesThatVisionRefusesDontStopTheOthers() async throws {
        let documents = [
            Document(name: "tiny", data: try makePage([], width: 1, height: 1)),
            Document(name: "page", data: try makePage(["Bring a headlamp"])),
        ]
        let pages = try await run(DocumentScanTool(), input: .init(documents: documents), nodes: 1).output
        #expect(pages.map(\.name) == ["tiny", "page"])
        #expect(pages[0].lines.isEmpty)
        #expect(pages[1].problem == nil)
        #expect(pages[1].lines == ["Bring a headlamp"])
    }

    /// Another device may be able to read what this one can't.
    @Test func helpersRefuseUnreadablePages() async throws {
        let document = Document(name: "text", data: Data("not an image".utf8))
        let input = DocumentScanTool.Input(documents: [document])
        let received = try PropertyListDecoder().decode(
            DocumentScanTool.Input.self,
            from: try PropertyListEncoder().encode(input)
        )
        await #expect(throws: ToolError.self) {
            try await DocumentScanTool().process(document, input: received)
        }
        #expect(try await DocumentScanTool().process(document, input: input).problem != nil)
    }

    /// Names are used as file names, so they must not come from another device.
    @Test func ignoresNamesFromOtherDevices() throws {
        let input = DocumentScanTool.Input(documents: [Document(name: "page", data: Data())])
        let forged = ScannedPage(name: "../../escaped", lines: ["text"], confidence: 1, problem: nil)
        #expect(try DocumentScanTool().merge([forged], input: input).map(\.name) == ["page"])
        #expect(throws: FogError.invalidPartial) { try DocumentScanTool().merge([], input: input) }
    }
}
