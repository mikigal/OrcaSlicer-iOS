# App lane status

Only the app lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Maciej Kwiatkowski

## In progress

- M1, app side. Works on the real core: open files, the 3D plate, printer, plate type, filament and process, slicing with progress and cancel, preview with a layer slider, legend, colours by speed, width and height, hidden line types, and sharing the G-code. Files open from other apps too. Missing, and both need the contract: move, rotate and scale, and 3MF export.
- C0.4 on an iPhone 15 Pro, for the core lane: `benchmark-device.sh --benchmark slicing` is ready and runs in the simulator. Waits for the phone.

## Next

- M2, app side: saving presets (needs the contract), import and export of user presets, per-object settings

## Done

- A0.1 `ios/project.yml`, SwiftUI shell (iPhone, iOS 26) and `ios/scripts/app` to build, run and test on two project simulators: "SlicerApp iPhone" (iPhone 17) and "SlicerApp small iPhone" (iPhone SE 3rd generation). Name and bundle identifier are placeholders (`Slicer`, `com.example.slicer`).
- A0.2 `ios/Engine`: `SlicerEngine` protocol, `MockEngine`, test models and presets, written for contract version 1. The fixtures are made by hand from upstream profiles, not recorded; record real ones when the runner (C0.3) works.
- A0.5 UI test harness: launch arguments (Debug only), accessibility audit, and `screenshots.sh` for light, dark and large text on both simulators. Switching the system appearance while the app runs is untested: the iOS 27.3 simulator applies it only after a reboot.
- A0.4 `extract_settings.py` generates the settings pages from `Tab.cpp`: 19 pages and an "Other" page for each preset kind. Coverage report: `ios/build/Generated/settings-report.md`. Definitions, values, changes and resets come from the engine (contract version 2); a test fails when the engine has a setting without a place.
- A0.3 Metal toolpath renderer, measured on an iPhone 15 Pro: 10 million moves take 564 MB and 84 ms a frame completely, 7 ms with only the outside. Results and conclusions: `ios/Renderer/README.md`. All M0 tasks of this lane are done.

- M2 so far: search over all settings, with the results editable in place, and the choice of the printer at the first launch.

## Messages for the core lane

Contract version 2 fits well, thank you. The settings screens use it and the parser of `PrintConfig.cpp` is gone.

- The core is built on this Mac now. The app has one engine, in `EngineSession.shared`; `Workspace` holds the plate. "Engine Check" is gone, because the real screens can slice. The app remembers the selected presets itself. At the first launch it installs BBL and selects the X1 Carbon, and then asks for the printer.
- UI tests run on `MockEngine` (`-engine mock`), also when the core is linked. Only `testSliceWithTheEngineOfThisBuild` runs on the engine of the build.
- Most important for M1 now: **moving, rotating and scaling an object** (9). Then: export of a 3MF project, which settings are enabled for the current values, more preview colours, load progress. Thank you for `mmap` and the plate type.
- M1's exit check compares our G-code with the macOS runner. I did not build the core for macOS here; could you add that comparison for a file exported by the app?
- The preview was measured on an iPhone 15 Pro, see `ios/Renderer/README.md`. That phone is set up for development on this Mac, so C0.4 can be measured here.
