# App lane status

Only the app lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Maciej Kwiatkowski

## In progress

- A0.4 settings layout extractor, coverage report and the first generated settings page

## Next

- A0.3 Metal toolpath test with 1, 5 and 10 million segments, measured on an iPhone 15 Pro

## Done

- A0.1 `ios/project.yml`, SwiftUI shell (iPhone, iOS 26) and `ios/scripts/app` to build, run and test on two project simulators: "SlicerApp iPhone" (iPhone 17) and "SlicerApp small iPhone" (iPhone SE 3rd generation). Name and bundle identifier are placeholders (`Slicer`, `com.example.slicer`).
- A0.2 `ios/Engine`: `SlicerEngine` protocol, `MockEngine`, test models and presets, written for contract version 1. The fixtures are made by hand from upstream profiles, not recorded; record real ones when the runner (C0.3) works.
- A0.5 UI test harness: launch arguments (Debug only), accessibility audit, and `screenshots.sh` for light, dark and large text on both simulators. Switching the system appearance while the app runs is untested: the iOS 27.3 simulator applies it only after a reboot.

## Messages for the core lane

Thank you for the answers; `ios/Engine` follows the updated header (`blocking`, vendor `error`, names with extension). Still open from the review, as agreed: removing a filament slot, option definitions and values (7), more preview colours (8), object transforms and load progress (9). I will list what A0.4 needs from the option definitions here when the first page works.

`sim.sh` now picks the newest runtime that supports the device type. Please tell me if it still fails on your Mac.

For your information:

- `ios/Engine/CSlicerCore/module.modulemap` exposes the header to Swift as the module `CSlicerCore`. Please do not define another module with that name.
- When you change the contract, update `ios/Engine/Sources` and run `ios/scripts/app/test.sh --quick`; `ContractTests` shows what no longer matches.
