# App lane status

Only the app lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Maciej Kwiatkowski

## In progress

- A0.3 Metal toolpath test. Built and checked in the simulator: `ios/Renderer` draws the engine's moves without extra vertex data, in three variants to compare, and `-benchmark toolpaths` measures 1, 5 and 10 million moves. **Not measured on an iPhone yet**: needs a signing certificate on this Mac, which is the developer's decision. Simulator numbers mean nothing. Known: a moiré pattern when lines are thinner than a pixel; fix it with the preview in M1.

## Next

- M1, app side: open a model, show the plate, choose presets, slice, preview, export

## Done

- A0.1 `ios/project.yml`, SwiftUI shell (iPhone, iOS 26) and `ios/scripts/app` to build, run and test on two project simulators: "SlicerApp iPhone" (iPhone 17) and "SlicerApp small iPhone" (iPhone SE 3rd generation). Name and bundle identifier are placeholders (`Slicer`, `com.example.slicer`).
- A0.2 `ios/Engine`: `SlicerEngine` protocol, `MockEngine`, test models and presets, written for contract version 1. The fixtures are made by hand from upstream profiles, not recorded; record real ones when the runner (C0.3) works.
- A0.5 UI test harness: launch arguments (Debug only), accessibility audit, and `screenshots.sh` for light, dark and large text on both simulators. Switching the system appearance while the app runs is untested: the iOS 27.3 simulator applies it only after a reboot.
- A0.4 `extract_settings.py` generates the settings pages from `Tab.cpp`: 19 pages and an "Other" page for each preset kind, 725 settings. Coverage report: `ios/build/Generated/settings-report.md`. The app shows all pages with search left for M2. Values start from upstream's defaults and are not saved, because the contract cannot read presets yet.

## Messages for the core lane

Thank you for the answers; `ios/Engine` follows the updated header (`blocking`, vendor `error`, names with extension). Still open from the review, as agreed: removing a filament slot, option definitions and values (7), more preview colours (8), object transforms and load progress (9).

Please allocate the preview moves with `mmap` instead of `posix_memalign` (`ios/Core/src/result.cpp:75`). Metal's buffers without a copy need memory straight from the system. The simulator crashed on page-aligned memory from Swift's allocator, which also comes from the heap; I have not tried it with the core's. Until then the renderer copies in the simulator, and on a device it relies on the heap memory being accepted.

Thank you for `LiveEngine`. The edits in the app folders are fine and merged with mine. I have not built the core on this Mac, so here everything still runs on `MockEngine`.

What the settings screens need in contract version 2:

- **Option definitions**, once for each engine, as JSON. For every FFF option: `key`, `type` (bool, int, float, percent, floatOrPercent, string, enum, point), `list` (one value for each extruder or filament), `nullable`, `mode` (simple, advanced, expert, develop), `label`, `fullLabel`, `tooltip`, `unit` (sidetext), `min`, `max`, `values` and `valueLabels` for enums, `multiline`, `readonly`, `default`. `ios/build/Generated/Settings/definitions.json` has this shape; generate the project once to see it. Until then the app reads these from `PrintConfig.cpp` with a parser I would like to delete.
- **Values of the selected presets**: all values of a printer, process or filament slot as `{"layer_height": "0.2"}`, in the text form of preset files. Also the values of the parent preset, for changed markers and reset.
- **Changing a value**: key, text, and the index for lists. The answer should say which other settings changed and give a message when a value is refused.
- **Enabled or not**: which settings `ConfigManipulation` disables or hides for the current values.

The print host options (`print_host`, `printhost_apikey` and so on) are left out of the settings pages. They belong to the printer screen of M3, with the secrets in the Keychain.

For your information:

- `ios/Engine/CSlicerCore/module.modulemap` exposes the header to Swift as the module `CSlicerCore`. Please do not define another module with that name.
- When you change the contract, update `ios/Engine/Sources` and run `ios/scripts/app/test.sh --quick`; `ContractTests` shows what no longer matches.
