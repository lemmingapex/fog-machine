import CoreText
import FogTerrain
import FogTools
import Foundation

/// Draws made-up pages, for trying out document scanning without any documents.
enum SamplePages {
    private nonisolated static let reports = [
        (
            "Trail Inspection",
            "The north trail is clear up to the second bridge. A fallen tree blocks the path near marker 14. Two people with a saw can remove it in about an hour."
        ),
        (
            "Radio Check",
            "Channel 3 works from the ridge to the parking area. There is no signal in the lower canyon. Place a repeater near the old lookout before the weekend."
        ),
        (
            "Water Sample",
            "Sample 27 was taken below the dam at 9:40. The water was clear and 11 degrees. Send the bottle to the laboratory together with samples 25 and 26."
        ),
        (
            "Supply List",
            "Twelve blankets, four stretchers, two generators and one box of batteries arrived on Monday. The second tent is missing its poles."
        ),
        (
            "Weather Report",
            "Strong wind from the west is expected after noon. Snow is possible above 2,800 meters. Finish all work on the ridge before two o'clock."
        ),
        (
            "Vehicle Log",
            "Truck 6 needs new front tires. The odometer shows 84,120 kilometers. The spare key hangs in the office next to the map."
        ),
        (
            "Bird Survey",
            "We counted 31 swallows and 4 hawks at the reservoir between 6:00 and 8:00. The nest on the east cliff is occupied again this year."
        ),
        (
            "Meeting Notes",
            "The next exercise starts at the visitor center on Saturday at 8:30. Bring a charged phone, a headlamp and lunch. Teams of three leave every ten minutes."
        ),
    ]

    @concurrent
    nonisolated static func make() async -> [DocumentScanTool.Document] {
        reports.compactMap { title, text in
            page(title: title, text: text).flatMap(MapImage.png).map {
                DocumentScanTool.Document(name: title, data: $0)
            }
        }
    }

    private nonisolated static func page(title: String, text: String) -> CGImage? {
        let size = CGSize(width: 1240, height: 1754)
        guard
            let context = CGContext(
                data: nil,
                width: Int(size.width),
                height: Int(size.height),
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            )
        else { return nil }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(origin: .zero, size: size))

        let content = NSMutableAttributedString()
        for (string, fontSize) in [(title + "\n\n", 64.0), (text, 40.0)] {
            let font = CTFontCreateWithName("Times New Roman" as CFString, fontSize, nil)
            let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font]
            content.append(NSAttributedString(string: string, attributes: attributes))
        }
        let path = CGPath(rect: CGRect(origin: .zero, size: size).insetBy(dx: 120, dy: 140), transform: nil)
        let framesetter = CTFramesetterCreateWithAttributedString(content)
        CTFrameDraw(CTFramesetterCreateFrame(framesetter, CFRange(), path, nil), context)
        return context.makeImage()
    }
}
