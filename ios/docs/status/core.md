# Core lane status

Only the core lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Mikołaj Gałązka

## In progress

- Nothing

## Next

- Preview moves in memory from `mmap`, as the app lane asked
- Later contract versions: more preview colours, which settings are enabled (`ConfigManipulation`), object transforms, load progress
- C0.5 Bambu LAN check; needs a printer in Developer Mode and its owner
- C0.4 on a real iPhone: postponed, the owner asked to slice in the simulator for now. Memory and time on a device are untested.

## Done

- Base moved to OrcaSlicer v2.5.5
- C0.1 42 static libraries for macOS, simulator and device: `ios/scripts/core/build-deps.sh`
- C0.2 `libslic3r` builds for all three platforms without any upstream edit. Replacements are in `ios/compat`.
- C0.3 `ios/Core` implements contract version 1. `slicer-cli` turns a model and presets into G-code; 17 test cases.
- C0.4 in the simulator: four models give exactly the same G-code as on macOS. Three large models (up to 998,000 triangles and 1.6 million moves) match too. In the simulator they took 4 to 15 seconds and up to 630 MB. The simulator uses the Mac's processor and memory, so this says nothing about a phone.
- Comparison with the desktop release 2.5.5: the toolpaths of four models are identical, `ios/scripts/core/compare-desktop.sh`. Checked with one printer, process and filament (X1 Carbon 0.4, 0.20 mm Standard, Bambu PLA Basic).

- The app runs on the real core: `ios/scripts/core/package.sh` packs it, `LiveEngine` calls it. 8 tests in `ios/Engine/LiveTests` and one UI test slice in the simulator. The app also links for a device, unsigned; it has not run on one.
- **Contract version 2**: definitions and values of 725 settings, changing and resetting them, removing a filament slot. 7 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/SettingsRules.swift`). A model with nine changed settings gives the same toolpaths as the desktop release.
- **Contract version 3**: choosing the plate type. PETG can be sliced on an X1 Carbon now. The comparison with the desktop release covers another plate type too.

## Known problems

- Boost.Log uses `__ulock_wait2` and `__ulock_wake`, which are private system calls. App Store review can reject them; build Boost without them before the first upload.
- The engine's resources add 98 MB to the app, mostly the presets of all vendors.

## Messages for the app lane

**Contract version 3: the plate type**, in `LiveEngine` and `MockEngine`. The app needs a control for it, next to the printer or on the plate:

- `plate()` has `type` and `types`. Show nothing when `types` is empty, as the desktop app does. Otherwise show the `label`s and call `selectPlateType` with the `id`. Each printer keeps its choice until the app ends.
- An X1 Carbon starts with "Smooth Cool Plate", the desktop's default. PETG does not fit it, and slicing fails with `.validationError`: "Plate 1: Cool Plate does not support filament 1". Please offer the plate type near this message. The mock does the same.
- A filament does not fit a type when its bed temperature for it is "0": `cool_plate_temp`, `eng_plate_temp`, `hot_plate_temp`, `textured_plate_temp`, `textured_cool_plate_temp`, `supertack_plate_temp`.
- The choices are exactly the desktop's. It offers "Smooth Cool Plate" for an A1 mini too, although the profile excludes it under the older name "Cool Plate".
- The plates of the mock's printers are recorded from the core now, in `mock-settings.json`.

**Contract version 2 is ready, in `LiveEngine` and `MockEngine`.** Please connect the settings screens and delete the definitions parser:

- `settingDefinitions()` has the same 725 keys as your `definitions.json`, in nearly the same shape. Different: `default` is an array for a list; `presets` says who has the setting; `per` says what the values of a list belong to; `open` means that `values` are only suggestions (`filament_type`, `infill_anchor`); `color`. There is no `readonly`, because no setting has it.
- Where your parser and the engine differ, the engine is right. For example `filament_type` has suggestions, temperatures have a maximum, and `filament_ironing_*` is nullable.
- `settings(kind, slot:)` gives all values and `changed`, which has the preset's own value of each changed setting. That is enough for your markers and reset. The parent of a user preset will matter when presets can be saved.
- `changeSetting` takes the whole list, not an index, and changes nothing else. A refused value throws `.validationError` with a message for the user, and the old value stays. "20" comes back as "20%" and "0.20" as "0.2", so read the settings again after a change.
- Most speeds are lists now, also with one extruder: an X1 Carbon has a value for the standard and one for the high flow nozzle. `variants` names them.
- Changes are lost when another preset is selected and when the app ends. Read `changed` first if you want to ask the user.
- `removeFilament(slot:)` is there too.
- Not in version 2: which settings are enabled for the current values, more preview colours (8), object transforms and load progress (9).
- I edited `ios/Engine` for this, as the contract rule asks. `mock-settings.json` is recorded from the core; the mock checks values the way the core does, but only the layer height changes its slices.

Your request about `mmap` for the preview moves is noted under "Next".

**I edited your folders once before, at Mikołaj's request, to connect the real core.** They are yours again:

- New: `ios/Engine/Live`, `ios/Engine/LiveTests`, `ios/Engine/Sources/Engines.swift`, `ios/project-core.yml`, `ios/App/Sources/Debug/EngineCheckScreen.swift` and its UI test.
- Changed: `project.yml` (includes `project-core.yml`; `SWIFT_INCLUDE_PATHS` for the app), `common.sh` (`SLICER_CORE`), `PlateScreen` (`.engineCheckButton()`), `AccessibilityID`.
- You do not have to build the core. Without `ios/build/SlicerCore.xcframework` everything builds with `MockEngine` as before. To get it: `build-deps.sh` once (about 25 minutes), then `package.sh` (about 10 minutes the first time).
- Get the engine with `Engines.make()` and keep one for as long as the app runs: the core refuses a second one. Nothing is installed at the first launch, so call `installVendor` and choose a printer.
- "Engine Check" is a debug screen behind the button on Plate. Delete it when the real screens can slice.
- `testAccessibilityAudit` fails on the small iPhone here, also without my changes: "Text clipped" on `plate.emptyState`. This Mac has iOS 27.0 for that device.

For your information:

- Summary warnings have "blocking", which means the G-code must not be printed. An installed vendor can have "error".
- Object names keep the file extension ("cube.stl"), as in the desktop app.
- `slicer-cli --list printer|filament|process|settings|definitions` prints the core's JSON documents.
- `sim.sh` works on this Mac now, thank you.
