import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct MapColor: Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// This color painted on top of another.
    public func over(_ background: MapColor) -> MapColor {
        let total = alpha + background.alpha * (1 - alpha)
        guard total > 0 else { return MapColor(red: 0, green: 0, blue: 0, alpha: 0) }
        func blend(_ top: Double, _ bottom: Double) -> Double {
            (top * alpha + bottom * background.alpha * (1 - alpha)) / total
        }
        return MapColor(
            red: blend(red, background.red),
            green: blend(green, background.green),
            blue: blend(blue, background.blue),
            alpha: total
        )
    }

    /// A color somewhere along a series of evenly spaced colors.
    public static func ramp(_ colors: [MapColor], at position: Double) -> MapColor {
        let scaled = min(max(position, 0), 1) * Double(colors.count - 1)
        let index = min(Int(scaled), colors.count - 2)
        let fraction = scaled - Double(index)
        let (a, b) = (colors[index], colors[index + 1])
        return MapColor(
            red: a.red + (b.red - a.red) * fraction,
            green: a.green + (b.green - a.green) * fraction,
            blue: a.blue + (b.blue - a.blue) * fraction,
            alpha: a.alpha + (b.alpha - a.alpha) * fraction
        )
    }
}

/// Draws gridded data so that it lines up with a map.
///
/// Rows of an elevation grid are evenly spaced in latitude, but web maps use the Mercator projection, where they
/// are not. Stretching the grid over its bounding box would shift the middle of the image north or south, by
/// several cells for a large area. Each row of the image is therefore looked up separately.
public enum MapImage {
    /// - Parameters:
    ///   - bounds: The area the image will cover on the map.
    ///   - color: Returns the color at a position given as fractions from the north and west edges of the area.
    ///     The fraction from the north is linear in latitude.
    public static func render(
        width: Int,
        height: Int,
        bounds: GeoBounds,
        color: (_ south: Double, _ east: Double) -> MapColor
    ) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let south = latitudeFraction(atImageFraction: (Double(y) + 0.5) / Double(height), bounds: bounds)
            for x in 0..<width {
                let value = color(south, (Double(x) + 0.5) / Double(width))
                let offset = (y * width + x) * 4
                for (channel, component) in [value.red, value.green, value.blue].enumerated() {
                    pixels[offset + channel] = UInt8(
                        (min(max(component * value.alpha, 0), 1) * 255).rounded()
                    )
                }
                pixels[offset + 3] = UInt8((min(max(value.alpha, 0), 1) * 255).rounded())
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
            let space = CGColorSpace(name: CGColorSpace.sRGB)
        else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Converts a vertical position in a Mercator image to a position that is linear in latitude.
    static func latitudeFraction(atImageFraction fraction: Double, bounds: GeoBounds) -> Double {
        let top = mercator(bounds.north)
        let bottom = mercator(bounds.south)
        let latitude = atan(sinh(top + (bottom - top) * fraction)) * 180 / .pi
        return (bounds.north - latitude) / (bounds.north - bounds.south)
    }

    /// Shaded relief, as a background for images that are viewed without a map.
    ///
    /// - Parameters:
    ///   - south: The distance from the north edge of `bounds`, as a fraction of its height.
    ///   - east: The distance from the west edge of `bounds`, as a fraction of its width.
    public static func relief(
        of grid: ElevationGrid,
        in bounds: GeoBounds,
        atSouth south: Double,
        east: Double
    ) -> MapColor {
        let latitude = bounds.north - south * (bounds.north - bounds.south)
        let degreesEast = Coordinate.normalized(bounds.west - grid.west) + east * (bounds.east - bounds.west)
        let row = min(max(Int(((grid.north - latitude) / grid.step).rounded()), 0), grid.rows - 1)
        let column = min(max(Int((degreesEast / grid.step).rounded()), 0), grid.columns - 1)
        let left = Double(grid[row, max(0, column - 1)])
        let right = Double(grid[row, min(grid.columns - 1, column + 1)])
        let above = Double(grid[max(0, row - 1), column])
        let below = Double(grid[min(grid.rows - 1, row + 1), column])
        let slopeEast = (right - left) / (2 * grid.cellWidth)
        let slopeNorth = (above - below) / (2 * grid.cellHeight)
        // Light from the northwest, 45 degrees above the horizon.
        let normal = 1 / (1 + slopeEast * slopeEast + slopeNorth * slopeNorth).squareRoot()
        let light = max(0, normal * (0.7071 + 0.5 * slopeEast - 0.5 * slopeNorth))
        let shade = 0.25 + 0.75 * light
        return MapColor(red: shade, green: shade, blue: shade)
    }

    /// Draws numbered markers on an image made by ``render(width:height:bounds:color:)``.
    public static func mark(_ coordinates: [Coordinate], on image: CGImage, bounds: GeoBounds) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: image.width,
                height: image.height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        context.draw(image, in: CGRect(origin: .zero, size: size))

        let radius = max(size.width, size.height) / 60
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, radius * 1.3, nil)
        let white = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        for (index, coordinate) in coordinates.enumerated() {
            let position = position(of: coordinate, in: bounds)
            // Core Graphics measures from the bottom.
            let center = CGPoint(x: position.x * size.width, y: (1 - position.y) * size.height)
            context.addEllipse(
                in: CGRect(x: center.x, y: center.y, width: 0, height: 0).insetBy(dx: -radius, dy: -radius)
            )
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.1, blue: 0.15, alpha: 1))
            context.setStrokeColor(white)
            context.setLineWidth(radius / 6)
            context.drawPath(using: .fillStroke)

            let label = NSAttributedString(
                string: String(index + 1),
                attributes: [
                    NSAttributedString.Key(kCTFontAttributeName as String): font as Any,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): white,
                ]
            )
            let line = CTLineCreateWithAttributedString(label)
            let box = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            context.textPosition = CGPoint(x: center.x - box.midX, y: center.y - box.midY)
            CTLineDraw(line, context)
        }
        return context.makeImage()
    }

    /// Where a coordinate is in an image that covers `bounds`, as fractions from the left and top.
    static func position(of coordinate: Coordinate, in bounds: GeoBounds) -> (x: Double, y: Double) {
        let east = Coordinate.normalized(coordinate.longitude - bounds.west)
        let top = mercator(bounds.north)
        let y = (top - mercator(coordinate.latitude)) / (top - mercator(bounds.south))
        return ((east < 0 ? east + 360 : east) / (bounds.east - bounds.west), y)
    }

    private static func mercator(_ latitude: Double) -> Double { asinh(tan(latitude * .pi / 180)) }

    public static func png(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
