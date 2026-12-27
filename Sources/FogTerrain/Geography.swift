import Foundation

public struct Coordinate: Hashable, Codable, Sendable {
    /// Degrees north.
    public var latitude: Double
    /// Degrees east, from -180 up to but not including 180.
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = Self.normalized(longitude)
    }

    public var isValid: Bool { (-90...90).contains(latitude) && (-180..<180).contains(longitude) }

    static func normalized(_ longitude: Double) -> Double {
        guard longitude.isFinite, !(-180..<180).contains(longitude) else { return longitude }
        let positive = (longitude + 180).truncatingRemainder(dividingBy: 360)
        return (positive < 0 ? positive + 360 : positive) - 180
    }
}

/// A rectangle in latitude and longitude.
///
/// The 180th meridian is not special: `east` is simply greater than 180 when the area crosses it.
public struct GeoBounds: Hashable, Codable, Sendable {
    public let south: Double
    public let west: Double
    public let north: Double
    public let east: Double

    /// Returns `nil` unless the area has a positive size and stays clear of the poles.
    public init?(south: Double, west: Double, north: Double, east: Double) {
        guard [south, west, north, east].allSatisfy(\.isFinite), south >= -89, north <= 89, south < north
        else {
            return nil
        }
        let normalizedWest = Coordinate.normalized(west)
        var width = east - west
        if width < 0 { width += 360 }
        guard width > 0, width < 180 else { return nil }
        self.south = south
        self.north = north
        self.west = normalizedWest
        self.east = normalizedWest + width
    }

    /// The smallest area that contains a circle.
    public init?(center: Coordinate, radius meters: Double) {
        let scale = Geodesy.metersPerDegree(atLatitude: center.latitude)
        let height = meters / scale.latitude
        let width = meters / scale.longitude
        self.init(
            south: center.latitude - height,
            west: center.longitude - width,
            north: center.latitude + height,
            east: center.longitude + width
        )
    }

    public var center: Coordinate {
        Coordinate(latitude: (south + north) / 2, longitude: (west + east) / 2)
    }
}

public enum Geodesy {
    /// Mean radius of the Earth in meters.
    public static let earthRadius = 6_371_008.8

    /// The length of one degree of latitude and longitude, on the WGS 84 ellipsoid.
    public static func metersPerDegree(atLatitude latitude: Double) -> (latitude: Double, longitude: Double) {
        let semiMajorAxis = 6_378_137.0
        let eccentricitySquared = 6.694379990141e-3
        let phi = latitude * .pi / 180
        let w = 1 - eccentricitySquared * sin(phi) * sin(phi)
        let meridional = semiMajorAxis * (1 - eccentricitySquared) / (w * w.squareRoot())
        let transverse = semiMajorAxis / w.squareRoot()
        return (meridional * .pi / 180, transverse * cos(phi) * .pi / 180)
    }

    /// Great-circle distance in meters. Accurate to about 0.5%.
    public static func distance(from a: Coordinate, to b: Coordinate) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLat = lat2 - lat1
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let h = pow(sin(dLat / 2), 2) + cos(lat1) * cos(lat2) * pow(sin(dLon / 2), 2)
        return 2 * earthRadius * asin(min(1, h.squareRoot()))
    }
}
