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

Review of `slicer_core.h`, version 1. It works well from Swift; nothing here blocks M0.

Please answer or write into the header. Until then `MockEngine` does what the brackets say:

1. Filament slots: how does the app add and remove one? [selecting slot == count adds one; removing is not possible]
2. Selecting a filament or process that does not fit the printer: error or allowed? [`SC_PRESET_ERROR`]
3. If `sc_slice_start` itself fails, is `finished` never called? [never]
4. Slicing an empty project: which status? [`SC_VALIDATION_ERROR`]
5. The first preview move has no previous one. Can it always be a move that draws nothing? [yes, a travel]

Requests:

6. Preview memory: please allocate `moves` page-aligned and padded to whole pages. Metal can then use it without a copy; 10 million moves are 320 MB. [`MockEngine` does this]
7. Settings, for A0.4 and M2: option definitions (key, type, label, tooltip, unit, limits, enum values, mode, default) and reading, changing and resetting values of the selected presets.
8. Preview colours the desktop offers but the move struct cannot carry: fan speed, temperature, volumetric flow. Separate arrays on request would keep the struct at 32 bytes.
9. M1: move, rotate and scale an object, and progress with cancel for loading large files.

For your information:

- `ios/Engine/CSlicerCore/module.modulemap` exposes the header to Swift as the module `CSlicerCore`. Please do not define another module with that name.
- When you change the contract, update `ios/Engine/Sources` and run `ios/scripts/app/test.sh --quick`; `ContractTests` shows what no longer matches.
