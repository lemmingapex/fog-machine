import Foundation

@testable import FogTerrain

/// A grid near Boulder with cells of about 78 by 93 meters, built from a function of row and column.
func makeGrid(
    rows: Int,
    columns: Int,
    north: Double = 40,
    west: Double = -105.5,
    step: Double = 1 / 1200,
    _ elevation: (Int, Int) -> Int = { _, _ in 1000 }
) -> ElevationGrid {
    var elevations: [Int16] = []
    for row in 0..<rows { for column in 0..<columns { elevations.append(Int16(elevation(row, column))) } }
    return ElevationGrid(
        rows: rows,
        columns: columns,
        north: north,
        west: west,
        step: step,
        elevations: elevations
    )
}

extension ElevationGrid {
    var allCells: [GridCell] {
        (0..<rows).flatMap { row in (0..<columns).map { GridCell(row: row, column: $0) } }
    }
}
