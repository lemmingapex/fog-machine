import CoreGraphics
import CoreText
import FogMachine
import FogTerrain
import Foundation
import Testing
import Vision

@testable import FogTools

func makeGrid(
    rows: Int,
    columns: Int,
    north: Double = 40,
    west: Double = -105.5,
    _ elevation: (Int, Int) -> Int = { _, _ in 1000 }
) -> ElevationGrid {
    var elevations: [Int16] = []
    for row in 0..<rows { for column in 0..<columns { elevations.append(Int16(elevation(row, column))) } }
    return ElevationGrid(
        rows: rows,
        columns: columns,
        north: north,
        west: west,
        step: 1 / 1200,
        elevations: elevations
    )
}

/// Hilly ground without any symmetry.
func hills(rows: Int, columns: Int) -> ElevationGrid {
    makeGrid(rows: rows, columns: columns) { row, column in
        let (y, x) = (Double(row), Double(column))
        return Int(1500 + 150 * sin(y / 9 + 1) * cos(x / 13) + 60 * sin((x + 2 * y) / 7))
    }
}

/// Runs a tool on this many connected nodes, one of which starts the job.
func run<Tool: FogTool>(_ tool: Tool, input: Tool.Input, nodes count: Int) async throws -> JobResult<
    Tool.Output
> {
    let network = LoopbackNetwork()
    let nodes = (0..<count).map {
        FogNode(name: "node \($0)", transport: network.makeTransport(), tools: [tool], slots: 2)
    }
    for node in nodes { try await node.start() }
    while await nodes[0].peers.count < count - 1 { try await Task.sleep(for: .milliseconds(5)) }
    let result = try await nodes[0].run(tool, input: input)
    for node in nodes { await node.stop() }
    return result
}

/// Draws black text on a white page.
func makePage(_ lines: [String], width: Int = 1200, height: Int = 800) throws -> Data {
    let context = try #require(
        CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
    )
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let font = CTFontCreateWithName("Helvetica" as CFString, 48, nil)
    for (index, line) in lines.enumerated() {
        let attributes = [kCTFontAttributeName: font] as CFDictionary
        let text = try #require(CFAttributedStringCreate(nil, line as CFString, attributes))
        context.textPosition = CGPoint(x: 80, y: CGFloat(height - 120 - index * 90))
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
    let image = try #require(context.makeImage())
    return try #require(MapImage.png(image))
}

extension Trait where Self == ConditionTrait {
    /// Skips a test if Vision reports an error for a simple page. That happens on virtual machines such as GitHub's,
    /// which can't load the model for accurate recognition. If Vision returns the wrong text, the test still fails.
    static var needsTextRecognition: Self {
        .enabled("Vision can't recognize text on this machine") {
            var request = RecognizeTextRequest()
            request.recognitionLevel = .accurate
            let page = try makePage(["Hello"])
            return (try? await request.perform(on: page)) != nil
        }
    }
}
