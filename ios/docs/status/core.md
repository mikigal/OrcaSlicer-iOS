# Core lane status

Only the core lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Mikołaj Gałązka

## In progress

- Contract version 21: text and SVG on models
- Contract version 22: calibration prints

## Next

- Finding printers in the network (M5)
- C0.5 Bambu LAN check; needs a printer in Developer Mode and its owner. What to check is in `ios/Printers/Bambu/README.md`.

## Done

- **Contract version 20**: several plates, each a project of its own: moving and copying objects between them, a name, the six settings that the desktop app has for a plate, and one 3MF with all of them. And the values of any preset, to compare two. 27 new core test cases; `MockEngine` and the real core pass the same rules (`PlateRules.swift`). `compare-desktop.sh` saves a project with three plates and slices each with both programs: the same toolpaths, but for 9 numbers in 242,919 lines that are rounded in another way.
- **Contract version 19**: adding parts to an object (shapes or files) as printed parts, cut-outs, modifiers, support blockers and enforcers; placing, renaming, retyping and removing them; and ranges of layers with a layer height, settings and a filament of their own, as in the desktop app. 41 new core test cases; `MockEngine` and the real core pass the same rules (`ModifierRules.swift` and `LayerRangeRules.swift` in `ios/Engine/Tests`). `compare-desktop.sh` has two new cases, and the toolpaths are those of the desktop release. In `MockEngine` modifiers and ranges do not change the toolpaths. Not measured: large files as parts, and a phone.
- **UI tests that fail on other devices**, with the real core. The small iPhone ran the app of `c51f0aa4f3`, the iPad that of `c18e7c7bb4` with contract version 19:

- Small iPhone, 1 of 71: `testAccessibilityAudit`, "Text clipped: preview.emptyState 'Nothing Sliced Yet'".
- iPad, 3 of 91, on a new simulator. `testAddingAPrinter` fails each time: after "Garage" is typed, a tap on `printers.form.address` does not give it the keyboard ("Neither element nor any descendant has keyboard focus"). `testImportingPresets` fails each time: "Contrast nearly passed: 'Printer' (316.0, 260.5, 548.0, 40.5)". `testPartsWithTheirOwnFilament` failed once in three runs: "Contrast failed: 'Others' (332.0, 790.75, 52.0, 20.5)".

**Wishes for `Printer.swift`**, when you have time: a field for the printer of a Repetier-Server with several (`unit`; without it such a server is refused), a result of `send` with the name the printer gave the file and whether the print started or waits in a queue, `.preparation` for `.elegoolink` and `.flashforge` (levelling, timelapse; the switch is on by default and they obey it now without showing it), and abilities that depend on the model, because the second Centauri Carbon cannot start a print.

**What is in use is no longer here**: the messages for contract versions 3 to 19, the print hosts, Bambu Lab's printers and their cameras, `mmap` and the first connection of the core are in the history of this file. How to call everything is in `SlicerEngine.swift` and `slicer_core.h`.

**Model files with numbers that are not finite are refused**, which you asked for: `addFile` fails with `.fileError`.

For your information:

- Summary warnings have "blocking", which means the G-code must not be printed. An installed vendor can have "error".
- Object names keep the file extension ("cube.stl"), as in the desktop app.
- `slicer-cli --list printer|filament|process|settings|definitions` prints the core's JSON documents.
- `sim.sh` works on this Mac now, thank you.
