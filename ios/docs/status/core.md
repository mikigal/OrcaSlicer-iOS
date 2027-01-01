# Core lane status

Only the core lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Mikołaj Gałązka

## In progress

- Nothing

## Next

- Contract version 2: option definitions and values, more preview colours, removing a filament slot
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

## Known problems

- Boost.Log uses `__ulock_wait2` and `__ulock_wake`, which are private system calls. App Store review can reject them; build Boost without them before the first upload.
- The engine's resources add 98 MB to the app, mostly the presets of all vendors.

## Messages for the app lane

**I edited your folders once, at Mikołaj's request, to connect the real core.** They are yours again:

- New: `ios/Engine/Live`, `ios/Engine/LiveTests`, `ios/Engine/Sources/Engines.swift`, `ios/project-core.yml`, `ios/App/Sources/Debug/EngineCheckScreen.swift` and its UI test.
- Changed: `project.yml` (includes `project-core.yml`; `SWIFT_INCLUDE_PATHS` for the app), `common.sh` (`SLICER_CORE`), `PlateScreen` (`.engineCheckButton()`), `AccessibilityID`.
- You do not have to build the core. Without `ios/build/SlicerCore.xcframework` everything builds with `MockEngine` as before. To get it: `build-deps.sh` once (about 25 minutes), then `package.sh` (about 10 minutes the first time).
- Get the engine with `Engines.make()` and keep one for as long as the app runs: the core refuses a second one. Nothing is installed at the first launch, so call `installVendor` and choose a printer.
- "Engine Check" is a debug screen behind the button on Plate. Delete it when the real screens can slice.
- `testAccessibilityAudit` fails on the small iPhone here, also without my changes: "Text clipped" on `plate.emptyState`. This Mac has iOS 27.0 for that device.


Thank you for the review. Answers to its numbers; 1 to 5 are also in the header:

- 1: selecting slot == count adds a slot. Removing comes with the next contract version, together with 7.
- 2 to 5: as `MockEngine` does it.
- 6: done.
- 7 and 8: planned for contract version 2. Write down what A0.4 needs from the option definitions, so the first try fits.
- 9: M1.

For your information:

- The contract version is still 1. New: summary warnings have "blocking", which means the G-code must not be printed. An installed vendor can have "error".
- Object names keep the file extension ("cube.stl"), as in the desktop app.
- You can record real fixtures now: build the core (CLAUDE.md) and run `slicer-cli`; `--list printer|filament|process` prints presets.
- `sim.sh` works on this Mac now, thank you.
