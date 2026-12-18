# BSP-1

A native macOS Doom level editor. Built in Swift with SwiftUI, AppKit and Metal. The design takes after minimalist, retro tech hardware: matte graphite surfaces, warm off-white type, small monospaced labels, and orange used only for the selection and the primary action.

## Build & run

You need macOS 14 or later and Swift 6. The Command Line Tools are enough; Xcode isn't required.

```bash
./Scripts/build-app.sh            # release build → build/BSP-1.app (with icon + .wad document type)
open build/BSP-1.app
```

During development:

```bash
swift build && .build/debug/BSP1 ~/Documents/DOOM/DOOM2.WAD
```

Tests use Swift Testing. With only the Command Line Tools installed, point the build at the Testing framework:

```bash
F=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
swift test -Xswiftc -F$F -Xlinker -F$F -Xlinker -rpath -Xlinker $F -Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/Library/Developer/usr/lib
```

## Features (v0.1)

- **WAD I/O.** Opens IWADs and PWADs and lists every map in the file. Doom-format maps are read and written. Edits to an IWAD are always exported to a new PWAD, never written back into the IWAD.
- **Four edit modes: Vertices, Linedefs, Sectors, Things.**
  - Select by clicking or box-dragging. Shift-click adds to the selection.
  - Dragged geometry snaps to the grid. Vertices dropped on another vertex merge with it.
  - When you switch modes, the selection carries over (for example, a selected sector becomes its linedefs).
- **Draw tool.** Drawing a closed shape creates a sector automatically. A line drawn across a room splits it in two. A shape drawn inside a room becomes a two-sided inner sector. A room drawn off an existing wall (start and end on it) joins through it: the drawing finishes when you touch the wall again, and that stretch of wall becomes an open two-sided passage with its middle texture removed. Lines crossing existing geometry are split where they meet.
- **Snapping while drawing.** Points snap to an existing vertex first, then onto a nearby line, then to the grid. Near a line, the line lights up and a diamond marks where the new vertex will go: on a grid crossing along the line if there's one close by, otherwise straight across from the pointer. Placing a point there splits the line. Hold ⌥ to place freely.
- **Shapes.** In the draw tool, choose **RECT**, **ELLIPSE** or **GRID** from the bar at the top of the map (Tab cycles them) and drag from corner to corner, or click both corners. ⇧ makes a square or circle. Set an ellipse's sides, or a grid's columns and rows, in the same bar. Shapes become sectors the same way drawn lines do, and a grid becomes one sector per cell.
- **Curves.** Select lines and use **Curve** in the inspector (or **Map ▸ Curve Lines**). It bends each line into an arc of the angle and number of pieces you set, bulging **OUT** (away from the front side, so a room's wall pushes outward) or **IN**. Hover **CURVE** to preview the arcs. Texture offsets follow the curve.
- **Join and merge sectors (⌘J, ⇧⌘J).** Joining makes the selected sectors one sector, using the settings of the first one you selected. Merging also removes the lines between them.
- **Gradients.** With several sectors selected, **SPREAD** steps floor, ceiling or light evenly from the first selected sector to the last. **STEP** sets each one to the first's value plus a fixed amount per sector, for stairs. ⇧-click sectors in the order you want; a box selection adds them by index.
- **Inspector.**
  - Works on the whole selection at once; mixed values show as "—".
  - Number fields can be typed into (`++8` and `--8` also work), stepped with − and +, or scrubbed by dragging the label.
  - Texture swatches, a light-level fader, an angle dial for things, flag toggles, and a searchable picker for line specials.
- **Pickers.** Searchable browsers for textures, flats and things, with previews drawn in the game's own palette.
- **Tag highlighting.** Selecting a tagged line highlights the sectors it affects, and selecting a tagged sector highlights its lines.
- **Live checks.** Flags a missing player start, unclosed sectors, missing or unknown textures, things outside the map, a ceiling below its floor, and more. Click an issue to select the objects involved.
- **Node builder.** Builds vanilla-compatible SEGS, SSECTORS, NODES, BLOCKMAP and REJECT on save. All 68 maps in DOOM and DOOM2 rebuild in about 0.1 s each in release builds.
- **REJECT table.** A sector pair is marked as unable to see each other only when no straight line can pass through any chain of two-sided lines between them. Doors and lifts count as open, because they move. Monsters skip sight checks for those pairs, which speeds the game up, and visible pairs are never rejected. DOOM2 MAP01 rejects about half of its pairs; MAP15 (301 sectors) builds in 0.3 s.
- **Vanilla limit warnings.** Checks warn about:
  - vertex, line, side, sector, seg, node and subsector counts past the 16-bit limits
  - BLOCKMAP over 64 KB
  - more than 64 scrolling walls (crashes at level start)
  - lift or crusher triggers that move more than 30 sectors
  - multi-patch textures on two-sided middles (Medusa effect)
  - visplane (128), drawseg (256) and opening overflows. The checker samples views across the map (every 64 units, 16 directions, plus every thing's position) and replays vanilla's renderer through the map's nodes. Click the issue to select the sectors where a limit is exceeded. MAP15's 11,000 views take about 0.02 s in release builds. Counts are estimates: sprites and moving sectors aren't modelled, so leave some headroom.
  - Boom/MBF specials, sector types and thing flags
- **3D preview (`).** Metal renderer with Doom-accurate lighting, sky, texture alignment and sprites. WASD to move, drag to look, G switches between walk and fly, N turns collisions on and off (also **Map ▸ 3D Collisions**).
  - Walk mode follows the floor. Collisions are off by default, so you pass through walls. With collisions on, you collide like the player: a 16-unit radius, steps up to 24, 56 units of headroom. You slide along walls and are blocked by closed doors, impassable lines and solid things. The setting is remembered, and the HUD shows CLIP or NOCLIP. Fly mode always passes through everything.
  - Flats (nukage, water, lava, blood, slime…) and walls (falls, fire walls, gargoyle faces…) animate at the game's speed. Frames come from resource order, so PWAD frames placed inside a range are included. Lines with special 48 scroll.
- **Door builder (O, or ⌥⌘D).** Select a two-sided doorway line and choose **Insert Door** to carve a door sector of the depth you pick, with tracks on the jambs. Or select sectors and choose **Make Door**.
  - Pick the face from the stock door textures in your IWAD (BIGDOOR, DOOR, SPCDOOR…).
  - Pick the lock: none, or the blue, yellow or red key. Keyed doors get matching DOORBLU, DOORYEL or DOORRED jambs automatically.
  - Choose auto-close or stay-open, and fast or normal speed.
  - Choose what opens it: **THE DOOR** (press it) or **A SWITCH** (once or repeatable). A switch door's faces get no action; the door sector gets a new tag, and the editor then asks you to click the line that opens it, a switch or a line to walk over, which gets the matching special and tag (Esc skips this). Locked switch doors (#133/#99 blue, #135/#134 red, #137/#136 yellow) always open fast and stay open, the only kind vanilla Doom has. Build several doors together and one switch opens them all.
  - The editor sets the correct vanilla special, closes the door, centres the face on the line, leaves the face pegged so it travels with the door, and lower-unpegs the tracks so they stay put.
- **Texturing in 3D (`).** Point at any wall part, floor or ceiling and it highlights.
  - The wall, floor or ceiling under the pointer glows faintly, so you can see what a click, drop or paint stroke will hit (orange in Paint). Click to select a surface; Shift-click adds more. Selected surfaces get a light orange tint and a thin orange outline; walls in front hide both, like the hover glow. ⌥-click samples a surface's texture into the brush.
  - **B** switches to Paint, where you click or drag across surfaces to paint them in one undoable stroke.
  - **T** opens the texture browser for the selection. **⌘C** / **⌘V** copy and apply textures. **⌫** clears a wall texture.
  - **O** switches to Offset: drag a wall to slide its texture, so the texel under the pointer follows it (⇧ snaps to 8). Drag a floor or ceiling up or down to change its height in steps of 8 (⇧ for single units). **⌘-drag** does the same from any tool. Dragging a selected surface moves the whole selection.
  - **⌥ arrow keys** nudge X/Y offsets (⇧ for steps of 8), or raise and lower floors and ceilings.
  - **X** auto-aligns. Point at (or select) one wall and it follows the texture around every connected wall that continues it. X is set so the texture flows across the walls, and Y is set so the texture lines up vertically. The vertical alignment uses vanilla pegging rules, so it works across different ceiling and floor heights, upper/lower/middle parts, and pegged or unpegged walls. With several walls selected, it aligns just those. **0** resets offsets.
  - A palette bar holds the wall and flat brushes and your recently used textures.
- **Texture import (⌥⌘I).** Bring in your own PNG, TGA, BMP, GIF, JPEG or TIFF images as wall textures, flats or sprites.
  - Open **Map ▸ Import Textures…**, press **IMPORT** in any texture or flat picker, or drop image files onto the picker. In the 3D view, drop an image onto a wall, floor or ceiling to import it and apply it there in one undoable step.
  - Each image is matched to the IWAD's 256-colour palette. A side-by-side preview shows the original and the converted result, with dithering on or off. Flats that aren't 64×64 are cropped or stretched to fit.
  - The editor writes the lumps for you. Wall textures become a patch between PP_START/PP_END plus PNAMES and TEXTURE1 entries. The PWAD gets full copies of the IWAD's lists, since a PWAD's lists replace the IWAD's. Flats go between FF_START/FF_END, sprites between SS_START/SS_END (with editable offsets). Importing under an existing name replaces that texture, flat or sprite.
  - Imports show up straight away in the pickers and the 3D view, and ⌘Z undoes them.
  - The sheet warns about things the original game can't do: wall widths that aren't a power of two, textures taller than 128, transparent one-sided walls, and PWAD flats and sprites (which need -merge in vanilla; Boom, DSDA-Doom, Woof and Crispy load them directly).
  - Textures imported while editing an IWAD are exported with your maps in the new PWAD.
 (⌘C ⌘X ⌘V).** Copy sectors, lines or things. Paste picks the copy up as a ghost that follows the pointer: click to drop it, **R** rotates, **M** mirrors, ⌥-click stamps repeat copies, Esc cancels. ⇧⌘V pastes in place.
  - Edges that faced a room outside the copy join whatever room you drop them into. Paste a raised platform into another room and it becomes two-sided with that room around it.
  - Floor and ceiling heights shift to match the new room, so a platform 24 above its old floor stays 24 above its new one.
  - Pasted geometry welds into the map. Shared corners merge. Lines are split where they touch or cross existing walls. A wall placed on an existing wall becomes one two-sided line with the new room on one side and the old room on the other. Existing walls that end up inside a pasted pillar are removed, and existing walls under a pasted room now face that room.
  - A pasted wall that cuts an existing room in two makes it two rooms, as drawing a line across it does. The bigger piece keeps the sector; the other gets a copy with the same heights, flats, light, special and tag.
- **Prefabs.** The sidebar's **PREFABS** tab has built-in pieces (pillar, round column, raised platform, 8-step stairs, ceiling light, nukage pool) and your own.
  - Select something and press **SAVE SELECTION** (⇧⌘P) to add it.
  - Click a card to pick it up, then place it like a paste.
  - Prefabs are JSON files in `~/Library/Application Support/BSP-1/Prefabs`.
- **Find & Replace (⌘F).** Search wall textures (choose upper, middle or lower), flats (floor, ceiling or both), thing types, line specials, line tags, sector types or sector tags. Names take `*` and `?` wildcards. Search the whole map or only the selection, click a result to select and zoom to it, **SELECT ALL** to select every match, or **REPLACE ALL** in one undoable step. Opening it with something selected starts from that object's texture, flat or type.
- **Game setup.** Choose the IWAD and source port on the welcome screen, in Settings (⌘,), from the chips in the editor's top bar, or from the Map menu. Each can be browsed for or picked from the detected list. Changing the IWAD reloads textures in open PWADs.
- **Map names.** Maps are named the way the game plays them: E1M1–E4M9 for Doom 1 IWADs (DOOM.WAD, freedoom1.wad) and MAP01–MAP32 for Doom 2 IWADs (DOOM2.WAD, freedoom2.wad, TNT, Plutonia). The editor reads which style the IWAD uses from its maps. **New Map** and **Rename Map…** (Map menu, or right-click a map in the list) offer only free names in that style, because most ports never reach a map named anything else, and neither would players of your WAD. Maps with other names still open and save; the Checks panel warns about them.
- **Play (⌘R).** Builds the nodes and launches your source port on the map open in the editor (the one highlighted in the map list; the PLAY button shows its name). GZDoom-family ports start the map with `+map`; other ports use `-warp`. If the map's name isn't one the game can reach, Play explains and offers to rename it first. crispy-doom, dsda-doom, woof, chocolate-doom and GZDoom/UZDoom are detected automatically. **Play from 3D Camera** (⌥⌘R, ⌥-click PLAY, or right-click ▸ **Test from Here** on the map) starts you where the 3D camera is, facing the same way; only the test copy's player 1 start moves.

## Keys

| Key | Action |
|---|---|
| V L S T / 1–4 | Edit mode |
| D | Draw tool (click start point to close, ⏎ to finish, ⌫ to remove a point) |
| Tab (drawing) | Cycle draw shape: lines, rectangle, ellipse, grid |
| ⌘J · ⇧⌘J | Join · merge selected sectors |
| I | Insert thing / split nearest line |
| F / X | Flip / split selected linedefs |
| [ ] | Grid size · G snap |
| PgUp / PgDn | Floor ±8 (⇧ ceiling) |
| , . | Light ±16 (sectors) / rotate (things) |
| ⌫ | Delete selection |
| Arrows | Nudge by grid |
| H / Z | Frame map / selection |
| Space-drag, middle-drag, 2-finger scroll | Pan |
| Scroll wheel, pinch | Zoom |
| ` (key left of 1) | 3D view on/off (Esc also leaves 3D) |
| O | Insert door (lines) / make door (sectors) |
| ⌘C ⌘X ⌘V · ⇧⌘V | Copy · cut · paste (ghost: click to place, R rotate, M mirror, ⌥-click stamp) · paste in place |
| ⇧⌘P | Save selection as prefab |
| ⌥⌘I | Import textures, flats or sprites |
| 3D: click · ⇧click · ⌥click | Select · add to selection · sample texture |
| 3D: G · N | Walk/fly · collisions on/off |
| 3D: B · O · T · X · 0 · ⌫ | Paint tool · offset tool · texture picker · auto-align · reset offsets · clear texture |
| 3D: ⌘-drag | Slide texture (walls) / move height (flats) |
| 3D: ⌥ arrows | Offsets (walls) / heights (flats) |
| ⌘F | Find & Replace |
| ⌥⌘R · ⌥-click PLAY | Play from the 3D camera |
| ⌘Z ⇧⌘Z ⌘S ⌘B ⌘R | Undo · Redo · Save · Build nodes · Play |

## Layout

```
Sources/BSPCore/     Platform-independent engine
  WAD/               WAD archive read/write
  Map/               Map model, codec, geometry, editing ops (draw/auto-sector), checker, triangulator
  Nodes/             BSP node builder + blockmap
  Resources/         Palette, patches, textures, flats, sprites; Doom/Doom 2 definitions
Sources/BSP1/        macOS app
  App/               App shell, windows, menus, welcome screen, theme
  Editor/            EditorDocument (state, undo, save, test-play), editor layout
  Canvas/            2D map canvas (Core Graphics)
  Panels/            Inspector and pickers
  Components/        Hardware-style controls
  Viewport3D/        Metal 3D preview
Tests/BSPCoreTests/  Swift Testing suites (use real IWADs when present)
```

## Roadmap

- Hexen and UDMF map formats, plus Boom/MBF21 line and sector specials
