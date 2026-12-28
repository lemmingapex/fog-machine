# Elevation data

The terrain demos read `.hgt` files. Each covers one square degree and is named after its southwest corner:
`N39W106.hgt` reaches from 39° to 40° north and from 106° to 105° west. Fog Machine reads files with 1201 × 1201
samples (about 90 m apart) and 3601 × 3601 samples (about 30 m).

Only the device that starts a job needs the files. It sends the part that matters to the others.

## Getting data

| Source | How |
|---|---|
| Included | `SampleData` covers 39° to 40° north, 106° to 104° west, around Denver and Boulder |
| Download | The app offers it when you choose an area. On the command line, use `fog tiles download N40W106`. |
| Your own files | **Import HGT Files** on the Group tab, or `fog tiles import N40W106.hgt` |

Downloads come from the [Terrain Tiles](https://registry.opendata.aws/terrain-tiles/) open data set. **The server,
hosted by Amazon Web Services, learns which tiles you request.** If your area of interest is sensitive, get the files
in another way and import them. The app's map comes from Apple, which also learns which area you look at. The
command-line tool shows no map.

## Terms

The included files are from the Shuttle Radar Topography Mission (SRTM):

> SRTM data courtesy of the U.S. Geological Survey

Terrain Tiles combine SRTM with many other sources, and several of them require attribution. If you publish something
made with downloaded data, follow
[their attribution page](https://github.com/tilezen/joerd/blob/master/docs/attribution.md).

## Limits

- **Terrain only.** Buildings and trees are not modeled as such, but radar partly measured their tops instead of the
  ground. A site plan is a starting point for a visit, not a replacement.
- **The sea.** Downloaded files contain the depth of the sea floor. Everything below zero is therefore treated as the
  surface of the sea. For land below sea level, such as Death Valley, use `--land-below-sea-level` on the command
  line, or `flattensSea: false` in code. The app has no setting for this.
- **Gaps** in the measurements are filled with the average of their surroundings.
- **Large areas** are read at a lower resolution.
