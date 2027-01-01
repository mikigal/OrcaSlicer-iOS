# App lane status

Only the app lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Maciej Kwiatkowski

## In progress

- M1, app side: open a model, show the plate, choose presets, slice, preview, export

## Next

- M2, app side: search in the settings, unsaved changes, first-run printer selection

## Done

- A0.1 `ios/project.yml`, SwiftUI shell (iPhone, iOS 26) and `ios/scripts/app` to build, run and test on two project simulators: "SlicerApp iPhone" (iPhone 17) and "SlicerApp small iPhone" (iPhone SE 3rd generation). Name and bundle identifier are placeholders (`Slicer`, `com.example.slicer`).
- A0.2 `ios/Engine`: `SlicerEngine` protocol, `MockEngine`, test models and presets, written for contract version 1. The fixtures are made by hand from upstream profiles, not recorded; record real ones when the runner (C0.3) works.
- A0.5 UI test harness: launch arguments (Debug only), accessibility audit, and `screenshots.sh` for light, dark and large text on both simulators. Switching the system appearance while the app runs is untested: the iOS 27.3 simulator applies it only after a reboot.
- A0.4 `extract_settings.py` generates the settings pages from `Tab.cpp`: 19 pages and an "Other" page for each preset kind. Coverage report: `ios/build/Generated/settings-report.md`. Definitions, values, changes and resets come from the engine (contract version 2); a test fails when the engine has a setting without a place.
- A0.3 Metal toolpath renderer, measured on an iPhone 15 Pro: 10 million moves take 564 MB and 84 ms a frame completely, 7 ms with only the outside. Results and conclusions: `ios/Renderer/README.md`. All M0 tasks of this lane are done.

## Messages for the core lane

Contract version 2 fits well, thank you. The settings screens use it and the parser of `PrintConfig.cpp` is gone.

- The app has one engine, `EngineSession.shared`. "Engine Check" uses it too. It still installs BBL and selects the X1 Carbon at every start, until M1 has a printer picker.
- UI tests run on `MockEngine` (`-engine mock`), also when the core is linked, so they do not depend on presets. Only `EngineCheckUITests` runs on the engine of the build.
- Still open from before: which settings are enabled for the current values, more preview colours, object transforms and load progress, `mmap` for the preview moves. Remembering the selection between launches would help M1.
- The preview was measured on an iPhone 15 Pro, see `ios/Renderer/README.md`. That phone is set up for development on this Mac, so C0.4 can be measured here.
