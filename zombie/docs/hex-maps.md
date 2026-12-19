# Colored hex maps

All 25 bundled scenario maps use small, pointy-top hexes in an **odd-row offset** layout: odd-numbered rows shift half a hex to the right. `x` is the column and `y` is the row. The preview, Play Mode, distance calculations, route data, and pathfinding use the same geometry.

Each old square has been subdivided into four terrain hexes. Boards now range from 20 × 16 to 28 × 20, with half the previous yards per cell (3–10 yards per hex). The terrain footprint is retained, including roads, fields, vegetation, buildings, structures, and protected areas. All traversable terrain on each map is connected; the Kesh withdrawal objective now uses a traversable road crossing at the river edge.

## Playing

Select a blue unit on the map (or use the Actor picker), then click a cyan-outlined destination. The engine finds a continuous route through shared hex edges, spending at most six movement points. Occupied hexes and blocked terrain cannot be crossed. Use the zoom buttons and scroll the enlarged board for precise selection. Switch to Attack to highlight legal targets in yellow; selected units have white outlines, and acted units show a checkmark.

| Terrain | Color | Movement cost per hex |
| --- | --- | --- |
| Fields | Light green | 2 |
| Vegetation / cover | Dark green | 3 |
| Roads / lanes | Gray | 1 |
| Buildings / bases / checkpoints | Brown | 3 |
| Rails | Dark brown | 1 |
| Walls | Charcoal | Blocked |
| Water | Blue | Blocked |
| Protected areas | Muted purple | Blocked |

The legend shows the terrain present on the current map. Objectives have purple outlines and diamonds; unit and move markers overlay terrain colors. Preview Mode uses the same six-edge, terrain-cost movement rules. Vehicle and aircraft scenarios retain their abstract commands, with continuous adjacent-hex routes.

## Data and compatibility

External `Resources/Maps/*.map.json` files use `schemaVersion: 2` and `topology: "hex-odd-r"`. Every character in `rows` represents one colored terrain hex, using `legend` tags. The catalog's actor positions, objectives, protected areas, structure locations, route paths, and radius values have been converted to the new coordinates. The bundled and authoring catalog schemas both accept the topology field.

Legacy Play Mode saves (state versions 1 and 2) migrate actor positions and selected destinations to the corresponding small hex exactly once. New state and save versions are 3. Old event entries remain historical records of the original coordinates.

## Verification

The core suite checks even/odd-row adjacency, hex distance, terrain budgets, blocked and occupied paths, diagonal commands, save migration, and connected terrain across every bundled map. It also runs the existing deterministic previews and both-side Play Mode replays. Changes to the hex rules can change deterministic outcomes; these maps remain tabletop abstractions, not surveyed geography.
