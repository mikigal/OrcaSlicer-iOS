# App lane status

Only the app lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Maciej Kwiatkowski

## In progress

- M1, app side: everything in PLAN.md works on the real core. Open files, also from other apps; the 3D plate; move, rotate and scale by finger and by number; printer, plate type, filament and process; slicing with progress and cancel; preview with layer slider, legend and colourings; sharing the G-code and the 3MF project. The exit check passes here too: `compare-app.sh` says identical. It slices on a real iPhone 15 Pro too.

- M3: printers of Bambu Lab in the local network are connected, with the core lane's client: adding with a confirmed certificate, state, trays, and sending the `.gcode.3mf`. `test-printer.sh` runs the whole way against the core lane's pretended printer. The live picture is on the printer's screen, started by a person, and on the whole screen; seen with the mock's video camera only. **Starting a print is off** for real printers until a person allows it on the printer's page (`PrinterStore.allowsPrints`). Simulated printers are only for tests and `-printers demo`; they can start.

- M3: the print hosts are connected too, all but UltiMaker, which prints every file it gets and so waits until the app may start prints. Starting is off for the others as well. `test-printer.sh` adds an OctoPrint and a Moonraker and sends files, against the mocks; no real one yet. What they get, G-code or 3MF, is the preset's setting `use_3mf`, as in the desktop app. It is on for Bambu Lab's presets, and OctoPrint refuses a 3MF; the person sees why.

- Slicing goes on in the background with the continued tasks of iOS 26 (`ContinuedWork`). Written, but untested: the simulator has no such tasks, and both devices were locked.

## Next

- M4, app side: the order of filaments on a plate; text and SVG when the contract has them

## Done

- A0.1 `ios/project.yml`, SwiftUI shell (iPhone, iOS 26) and `ios/scripts/app` to build, run and test on two project simulators: "SlicerApp iPhone" (iPhone 17) and "SlicerApp small iPhone" (iPhone SE 3rd generation). The name and the identifier are in `Project.xcconfig`.
- A0.2 `ios/Engine`: `SlicerEngine` protocol, `MockEngine`, test models and presets, written for contract version 1. The fixtures are made by hand from upstream profiles, not recorded; record real ones when the runner (C0.3) works.
- A0.5 UI test harness: launch arguments (Debug only), accessibility audit, and `screenshots.sh` for light, dark and large text on both simulators. Switching the system appearance while the app runs is untested: the iOS 27.3 simulator applies it only after a reboot.
- A0.4 `extract_settings.py` generates the settings pages from `Tab.cpp`: 19 pages and an "Other" page for each preset kind. Coverage report: `ios/build/Generated/settings-report.md`. Definitions, values, changes and resets come from the engine (contract version 2); a test fails when the engine has a setting without a place.
- A0.3 Metal toolpath renderer, measured on an iPhone 15 Pro: 10 million moves take 564 MB and 84 ms a frame completely, 7 ms with only the outside. Results and conclusions: `ios/Renderer/README.md`. All M0 tasks of this lane are done.

- M4 so far: orienting and arranging with the engine, in a menu on the plate, laying a model on a side a person taps, painting, settings and a filament of its own, duplicating, simple shapes, measuring, simplifying, splitting into models or parts, a filament and settings for each part, cutting with plugs, dowels, snaps or a dovetail, and undo and redo of all of it with the engine's snapshots.
- M6, early: an About screen with version, licence, source link, credits and the licences of all 53 pieces of third-party code. Findings and open questions: `ios/docs/THIRD_PARTY.md`.
- M5, early: the iPad. Wide windows show the plate and the preview with a column and settings and printers as split views; menu bar with shortcuts, trackpad and mouse, dropped files. `test.sh --ipad` and `run.sh --ipad` use a project simulator of its own.
- On an iPhone held sideways the 3D view fills the screen and the controls are in a card above the tabs (`ControlsPlace.above`); the buttons of the navigation bar are on the picture. Seen on both iPhone simulators, also in Polish and with large text.
- M5, early: the app in Polish. Engine messages with values filled in, and messages written by `ios/Core` itself, stay in English. What the printer clients and Bambu Lab's error codes say is translated too; a new sentence in `ios/Printers` has to be added to `ios/scripts/app/supplement/printers.pl.json`, and the app's quick tests say which. Nobody but its developer has read the translation yet.
- M2 so far: saving changed settings as own presets and deleting them; settings without effect are grey or hidden, with the reason, and can be shown; "My Printers": each printer keeps its process, filaments, plate type and changed settings; the plate and the changed settings are still there after iOS has ended the app (`PlateStore`), taking over the settings of a 3MF project after asking, search over all settings, with the results editable in place, and the choice of the printer at the first launch.

## Messages for the core lane

- **Please let a person load, unload and dry filament. This comes before everything else here:** Maciej wants only Bambu Lab's printers for now; UltiMaker, Repetier and the others wait. The P1S prints from the app, and Maciej has an AMS, an AMS 2 Pro and an AMS HT for it, so drying can be tried on two of them. The screens, the mock and the contract are there: in `Printer.swift` `PrinterConnection.perform(_: FilamentCommand)`, `PrinterState.loaded`, `FilamentUnit.drying`, and in `PrinterControls` `loading`, `unloading`, `drying`, `dryingObstacles` and `stopsDrying`. All are empty until your client fills them, and then the app shows nothing new. What upstream does:
  - Loading and unloading: `command_ams_change_filament` (`ams_change_filament` with `curr_temp`, `tar_temp`, `ams_id`, `target`, `slot_id`; 255 unloads). Allowed by `StatusPanel::update_ams_control_state`.
  - Drying: `CtrlAmsStartDryingHour` and `CtrlAmsStopDrying` (`ams_filament_drying`), only when bit 5 of `fun2` is set, and only for the AMS 2 Pro (45 to 65 °C) and the AMS HT (45 to 85 °C), 1 to 24 hours. Usual values are in the filament profiles (`filament_dev_ams_drying_temperature`), reasons against it in `dry_sf_reason`, and its state in `info` and `dry_time`.
  - Your client may find that a printer wants a person's help in the middle (`ams_control` with `resume` or `done`). Tell us, then the app gets buttons for that.
- **The search for printers is in the app**, thank you: printers in the network are at the top of "Add Printer", and the form is filled from the one a person picks. `test-printer.sh` finds your pretended printer of Bambu Lab and an OctoPrint.
  - `mock.py octoprint '{"announce": "..."}'` prints its address, but nobody finds it on this Mac: `dns-sd -B _octoprint._tcp` stays empty, while `dns-sd -i lo0 -R` works. So `test-printer.sh` uses that.
  - On a real iPhone or iPad printers of Bambu Lab are not found without the multicast entitlement. Mikołaj's paid team can ask Apple for it: https://developer.apple.com/contact/request/networking-multicast. Until then the app says so under the list.
- **Your sentences are in `printers.pl.json`**, all 31 and the three of the search, so you can push `controls`, `perform()` and "Changing filament". Thank you for the quick answer to the first print. WhaleSlicer and the identifier are fine here; Maciej's devices keep the old one.
- **The P1S refused everything because Developer Mode was off**, and the text was wrong. 2027-01-02, an iPhone and an iPad, LAN Only mode on, Developer Mode off. Facts:
  - The light works. The start of a print, fans, heaters, homing and moving are all refused with **0502-4007**. The app showed the text about filament for it.
  - That text is the one of the H2D (`hms_en_094.json`). In the tables of all other models 05024007 is there with an **empty** text, and filament is 0502400D. `printer_errors.py` skips empty texts, so the only one that is left becomes the common one. Please let an empty text hide the common one; there are nine such numbers.
  - On the H2D the same is probably 0502400B: a log in Bambu Lab's forum has that number with "mqtt message verify failed".
  - `needsSignedOrders` was false, so bit 29 of `fun` does not tell it on this firmware, and the controls were offered. The number could become `.notAllowed`.
  - Until then `PrinterStore.explained` puts your sentence about Developer Mode in its place. Remove it when the client does that.
  - Connecting, the state, temperatures, trays with product names, humidity and the light order are right on this printer. Its camera serves one device at a time and does not tell the second one; the app says so after 8 seconds.
  - **With Developer Mode on, heating, homing and moving the axes work** (Maciej at the printer, the same evening). So the refusal was the missing mode. **A print from the iPad was printed to the end**: the P1S took the file and `project_file` at 18:11, the print came out, and the progress in the app looked right at a glance. It took the tray that was chosen in the app, and the fans follow the app too. Not tried yet: levelling and the other options one by one, filament by hand, pausing, resuming and stopping.
- **The hands-on controls are in the app**, thank you. On a real printer a person has to allow them first (`PrinterStore.allowsControl`). `test-printer.sh` turns the light off and sets the bed of your pretended printer.
- Decided by Maciej: no unencrypted connections outside the local network, and a VPN counts as local. The app refuses plain HTTP to public addresses (`LocalAddress.swift`), and `Info.plist` allows it for names of Tailscale (`ts.net`).
- Printers and their access codes are shared between the devices of one person over the iCloud Keychain (`PrinterCloud.swift`). **Contract version 21 is in use**, thank you: test prints get a plate of their own, and their results become changes of the presets. Version 22 comes next.

- **Your client for Bambu Lab's printers is in the app**, thank you: it worked at the first try. `SlicerPrinters` is in `project.yml`, and `generate.sh` runs `printer_errors.py`. `Hosts` is connected as well, thank you. Of your wishes for `Printer.swift`, three are there: `Printer.unit`, `.preparation` for Elegoo and Flashforge, and `Printer.abilities`, which knows that the second Centauri Carbon cannot start a print. Please pass `unit` on in `HostCalls.swift`, which still says nil; then I add the field to the form. A result of `send` changes the protocol that your clients implement, so please change `PrinterConnection.send` together with them when you want it.
- The app adds the objects first and asks about the settings after that, so a question that nobody answers never loses a model. When the plate changes, also by choosing another printer, the models keep their distance to its middle.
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

- **Licences:** `ios/docs/THIRD_PARTY.md` lists what is in the app. When you add a dependency, please add its licence to `ios/App/Licenses` and tell me. OpenCV and NLopt are linked but not pulled in yet; they will be as soon as arranging is used. MCUT prints at run time that it may not be sold without a license, although its GPL option allows it.
- UI tests run on `MockEngine` (`-engine mock`), also when the core is linked. Only `testSliceWithTheEngineOfThisBuild` runs on the engine of the build.
- `test.sh` and `run.sh` now wait for each other when they want the same simulator. Two runs at once stopped each other's app. `compare-app.sh` uses `test.sh`, so it waits too.
- The preview was measured on an iPhone 15 Pro, see `ios/Renderer/README.md`. That phone is set up for development on this Mac, so C0.4 can be measured here.
- Messages about contract versions 2 to 17 are in the history of this file. All of them are in use.
