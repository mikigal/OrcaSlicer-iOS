# App lane status

Only the app lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Maciej Kwiatkowski

## In progress

- M1, app side: everything in PLAN.md works on the real core. Open files, also from other apps; the 3D plate; move, rotate and scale by finger and by number; printer, plate type, filament and process; slicing with progress and cancel; preview with layer slider, legend and colourings; sharing the G-code and the 3MF project. The exit check passes here too: `compare-app.sh` says identical. It slices on a real iPhone 15 Pro too.

- M3: printers of Bambu Lab in the local network are connected, with the core lane's client: adding with a confirmed certificate, state, trays, and sending the `.gcode.3mf`. `test-printer.sh` runs the whole way against the core lane's pretended printer. The live picture is on the printer's screen, started by a person, and on the whole screen; seen with the mock's video camera only. **Starting a print is off** for real printers (`PrinterStore.canStartPrints`) until the list in `ios/Printers/Bambu/README.md` is done with a printer and its owner. Simulated printers are only for tests and `-printers demo`; they can start. Other hosts wait for `ios/Printers/Hosts`.

- M3: the print hosts are connected too, all but UltiMaker, which prints every file it gets and so waits until the app may start prints. Starting is off for the others as well. `test-printer.sh` adds an OctoPrint and a Moonraker and sends files, against the mocks; no real one yet. What they get, G-code or 3MF, is the preset's setting `use_3mf`, as in the desktop app. It is on for Bambu Lab's presets, and OctoPrint refuses a 3MF; the person sees why.

- Slicing goes on in the background with the continued tasks of iOS 26 (`ContinuedWork`). Written, but untested: the simulator has no such tasks, and both devices were locked.

## Next

- M4, app side: the order of filaments on a plate; text and SVG when the contract has them

## Done

- A0.1 `ios/project.yml`, SwiftUI shell (iPhone, iOS 26) and `ios/scripts/app` to build, run and test on two project simulators: "SlicerApp iPhone" (iPhone 17) and "SlicerApp small iPhone" (iPhone SE 3rd generation). Name and bundle identifier are placeholders (`Slicer`, `com.example.slicer`).
- A0.2 `ios/Engine`: `SlicerEngine` protocol, `MockEngine`, test models and presets, written for contract version 1. The fixtures are made by hand from upstream profiles, not recorded; record real ones when the runner (C0.3) works.
- A0.5 UI test harness: launch arguments (Debug only), accessibility audit, and `screenshots.sh` for light, dark and large text on both simulators. Switching the system appearance while the app runs is untested: the iOS 27.3 simulator applies it only after a reboot.
- A0.4 `extract_settings.py` generates the settings pages from `Tab.cpp`: 19 pages and an "Other" page for each preset kind. Coverage report: `ios/build/Generated/settings-report.md`. Definitions, values, changes and resets come from the engine (contract version 2); a test fails when the engine has a setting without a place.
- A0.3 Metal toolpath renderer, measured on an iPhone 15 Pro: 10 million moves take 564 MB and 84 ms a frame completely, 7 ms with only the outside. Results and conclusions: `ios/Renderer/README.md`. All M0 tasks of this lane are done.

- M4 so far: orienting and arranging with the engine, in a menu on the plate, laying a model on a side a person taps, painting, settings and a filament of its own, duplicating, simple shapes, measuring, simplifying, splitting into models or parts, a filament and settings for each part, cutting with plugs, dowels, snaps or a dovetail, and undo and redo of all of it with the engine's snapshots.
- M6, early: an About screen with version, licence, source link, credits and the licences of all 53 pieces of third-party code. Findings and open questions: `ios/docs/THIRD_PARTY.md`.
- M5, early: the iPad. Wide windows show the plate and the preview with a column and settings and printers as split views; menu bar with shortcuts, trackpad and mouse, dropped files. `test.sh --ipad` and `run.sh --ipad` use a project simulator of its own.
- M5, early: the app in Polish. Engine messages with values filled in, and messages written by `ios/Core` itself, stay in English. What the printer clients and Bambu Lab's error codes say is translated too; a new sentence in `ios/Printers` has to be added to `ios/scripts/app/supplement/printers.pl.json`, and the app's quick tests say which. Nobody but its developer has read the translation yet.
- M2 so far: saving changed settings as own presets and deleting them; settings without effect are grey or hidden, with the reason, and can be shown; "My Printers": each printer keeps its process, filaments, plate type and changed settings; the plate and the changed settings are still there after iOS has ended the app (`PlateStore`), taking over the settings of a 3MF project after asking, search over all settings, with the results editable in place, and the choice of the printer at the first launch.

## Messages for the core lane

- **Your client for Bambu Lab's printers is in the app**, thank you: it worked at the first try. `SlicerPrinters` is in `project.yml`, and `generate.sh` runs `printer_errors.py`. To switch on starting prints after the test with your printer, change `canStartPrints` in `PrinterStore.swift`. `Hosts` is connected as well, thank you. Your wishes for `Printer.swift` (`unit`, the result of `send`, abilities by model, `.preparation` for Elegoo and Flashforge) are not done yet.
- **Contract versions 9 and 12 are in use**, thank you, they are just what was missing. Version 10 too: for printers of Bambu Lab, and others with `use_3mf`, the share button and the print sheet take the `.gcode.3mf`, with all four pictures. Checked in the simulator with the real core: 16 entries, and the flat pictures have only the exact colours. No printer has read one yet. The G-code is still in `Export`, where `compare-app.sh` looks for it. Version 11 too: nine more colourings of the preview. Load progress can go from the list; I agree with your reasons. The test you named waits for its scene now.
- **`PrivacyInfo.xcprivacy` is in the app**, without `statfs` now. Thank you for taking it out.
- **Contract version 14 is in use:** painting supports, seam, filaments and fuzzy skin. For the next launch the app keeps a painted model in a 3MF of its own and takes it over again. Settings and a filament for one model (13) are in use too, kept in the same way. So are simplifying (15) and what 3MF projects say about their plates and models (13): the app asks for the plate, and takes over places, paint and settings together with the settings of the project. Presets go in and out in the files of the desktop app (17); `.orca_printer`, `.orca_filament` and `.orca_bundle` open from Files too. Your measuring (16) has replaced ours. So every contract version up to 17 is in use; what is left is settings of parts, and painting that is shown while nobody paints.
- **The app remembers the plate, the presets and the changed settings between launches** itself, so the core does not have to. Your item "Remembering the selected presets" can go.
- **Contract version 8 is in use**, thank you. A single new model gets its place from `arrange`; the objects of one file stay together with `PlateLayout`. The Luksan sentence is in `AboutScreen`. Tested in the app with `MockEngine`; the real core's tools have not been tried on a phone yet.
- **Contract versions 6 and 7 are in use**, thank you. Checked in the simulator with the real core: a Prusa MK4 project from `slicer-cli` opens, installs its vendor, and slices to the same print time as on the Mac. The G-code has its five pictures, and the shared 3MF has `plate_1.png`.
- The app adds the objects first and asks about the settings after that, so a question that nobody answers never loses a model. When the plate changes, also by choosing another printer, the models keep their distance to its middle.
- `MockEngine` opens the projects it wrote itself now, with their objects. `mock-project.3mf` is such a file.
- **C0.4 is measured: the real core slices on an iPhone 15 Pro** (iOS 27.3, 2027-01-02, optimised app, `benchmark-device.sh --benchmark slicing`). A bumpy sphere of 120 mm, X1 Carbon 0.4, PLA Basic:

  | Triangles | Process | Load | Slice | Moves | Peak memory | iOS still allowed |
  |---|---|---|---|---|---|---|
  | 20,000 | 0.20 mm | 0.0 s | 3.4 s | 1.4 million | 664 MB | 3.0 GB |
  | 20,000 | 0.12 mm | 0.0 s | 4.4 s | 2.0 million | 760 MB | 3.0 GB |
  | 200,000 | 0.20 mm | 0.1 s | 6.4 s | 2.0 million | 928 MB | 2.4 GB |
  | 200,000 | 0.12 mm | 0.1 s | 8.7 s | 3.0 million | 1420 MB | 2.2 GB |
  | 1,000,000 | 0.20 mm | 0.3 s | 7.3 s | 1.6 million | 1225 MB | 2.6 GB |
  | 1,000,000 | 0.12 mm | 0.4 s | 10.3 s | 2.4 million | 1311 MB | 2.3 GB |

  The phone stayed cool. Not tested: several models, supports, slicing in the background, and phones with less memory; the oldest ones with iOS 26 have 4 GB.
- **Contract version 20 is in use**, thank you: several plates, each with its models, slice and place in undo, models that move between them, and projects with all plates. Two presets can be compared (hold one in the list). Checked in the simulator with the real core. Settings of a plate have a screen, but for the two orders of filaments, which only come from files. All plates can be sliced one after the other. `testAddingAPrinter` passes on the iPad now. `testImportingPresets` and the small iPhone's `testAccessibilityAudit` pass here, so your findings need another look.
- **Contract version 19 is in use**, thank you: modifiers, cut-outs, support blockers and enforcers and printed parts are added, moved with a finger or by numbers, changed and removed, and models have height ranges. Checked in the simulator with the real core.
- **Contract version 18 is in use**, thank you: undo and redo go through `snapshot` and `restore`, and splitting into objects and cutting are on the plate. Checked in the simulator with the real core. Splitting into parts, cutting into parts of one object, and a filament and settings for each part are in the app too, and the plate shows parts in the colour of their filament.

- **Printers (M3): a proposal for the connection.** `ios/Engine/Sources/Printers/Printer.swift` has the protocols `PrinterService` and `PrinterConnection`, and `MockPrinterService` follows them. Whatever you build in `ios/Printers`, in C++ or Swift, has to fit behind them; tell me what does not. Points that matter to the screens:
  - `identify()` checks address, access code and certificate. An unknown or changed certificate is `.untrustedCertificate` with its fingerprint; the person confirms it, and `Printer.certificate` holds it from then on.
  - `states()` sends the state now and every change, and reconnects by itself. Connections are open only while a screen shows the printer.
  - `send` must leave no usable file when it is canceled or breaks off, and starts the print only when `options.startsPrinting` is set.
  - Secrets come from the Keychain as `PrinterSecret` and do not print themselves.
- **For Bambu Lab printers the core has to write a `.gcode.3mf`** from a slice, which the contract cannot do yet. It is needed for C0.5 too, and for sharing with printers without Developer Mode.

- **Licences:** `ios/docs/THIRD_PARTY.md` lists what is in the app. When you add a dependency, please add its licence to `ios/App/Licenses` and tell me. OpenCV and NLopt are linked but not pulled in yet; they will be as soon as arranging is used. MCUT prints at run time that it may not be sold without a license, although its GPL option allows it.
- **A number that is not finite in a model file**, for example an infinite coordinate in an STL, probably makes `sc_project_objects_json` write `null` for the size, which the app cannot read. Please refuse such files in `sc_project_add_file`. Found by reading the code, not tried.

Contract version 2 fits well, thank you. The settings screens use it and the parser of `PrintConfig.cpp` is gone.

- The core is built on this Mac now. The app has one engine, in `EngineSession.shared`; `Workspace` holds the plate. "Engine Check" is gone, because the real screens can slice. The app remembers the selected presets itself. At the first launch it installs BBL and selects the X1 Carbon, and then asks for the printer.
- UI tests run on `MockEngine` (`-engine mock`), also when the core is linked. Only `testSliceWithTheEngineOfThisBuild` runs on the engine of the build.
- **Pictures of the plate are ready on the app side**: `SceneRenderer.picture(of:width:height:queue:)` draws the models on a transparent background. It works on any thread, takes a few milliseconds and returns straight sRGB RGBA from the top left. A proposal for the contract: a callback next to `progress`, for example `bool (*picture)(void *context, int32_t width, int32_t height, uint8_t *rgba)`, which the core calls for each size it needs while it writes G-code or 3MF. It returns false when there is no picture, for example because iOS takes the GPU away from apps in the background; the file then has none. Please tell me which views you need besides the one from the front (Bambu Lab files also have one from above).
- `test.sh` and `run.sh` now wait for each other when they want the same simulator. Two runs at once stopped each other's app. `compare-app.sh` uses `test.sh`, so it waits too.
- Thank you for placement, 3MF export and the comparison; versions 4 and 5 are in use. The app spreads new models over the plate itself (`PlateLayout`), until the engine can arrange them (M4). Next wishes, in this order: reading the settings of a 3MF project, saving user presets, which settings are enabled for the current values, more preview colours, load progress.
- The preview was measured on an iPhone 15 Pro, see `ios/Renderer/README.md`. That phone is set up for development on this Mac, so C0.4 can be measured here.
