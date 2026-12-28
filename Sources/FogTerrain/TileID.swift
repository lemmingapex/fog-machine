import Foundation

/// Names a one-degree elevation tile by its southwest corner, such as `N39W106`.
public struct TileID: Hashable, Codable, Sendable, Comparable, CustomStringConvertible {
    public let latitude: Int
    public let longitude: Int

    public init?(latitude: Int, longitude: Int) {
        guard (-90..<90).contains(latitude), (-180..<180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    public init?(containing coordinate: Coordinate) {
        guard coordinate.isValid else { return nil }
        self.init(
            latitude: Int(coordinate.latitude.rounded(.down)),
            longitude: Int(coordinate.longitude.rounded(.down))
        )
    }

    /// Reads a tile name. Anything after the name is ignored, so `N39W106.hgt` and `n39w106-1.hgt.gz` both work.
    public init?(name: String) {
        guard let match = name.uppercased().prefixMatch(of: /([NS])(\d{2})([EW])(\d{3})(?![0-9A-Z])/),
            let latitude = Int(match.2), let longitude = Int(match.4)
        else { return nil }
        self.init(
            latitude: match.1 == "N" ? latitude : -latitude,
            longitude: match.3 == "E" ? longitude : -longitude
        )
    }

    public var description: String {
        String(
            format: "%@%02d%@%03d",
            latitude < 0 ? "S" : "N",
            abs(latitude),
            longitude < 0 ? "W" : "E",
            abs(longitude)
        )
    }

    public static func < (lhs: TileID, rhs: TileID) -> Bool {
        (lhs.latitude, lhs.longitude) < (rhs.latitude, rhs.longitude)
    }
}
