# Core lane status

Only the core lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Mikołaj Gałązka

## In progress

- Contract version 17: import and export of user presets
- Contract version 18: splitting into objects and parts, cutting, and snapshots for undo
- `ios/Printers/Hosts`: the other print hosts, built from upstream's sources and tested on mock servers only

## Next

- Height ranges and modifiers
- Not run yet with contract versions 13 to 16: UI tests, `compare-simulator.sh` and `compare-app.sh`. Passed: all 155 core tests in four parts, all 199 unit tests in the simulator, and the Swift tests on the Mac with `MockEngine` (59) and with the real core (89). Earlier counts of core tests that ran in parts may have been too high: without `--order decl` each part has another order, and some tests are never run.
- C0.5 Bambu LAN check; needs a printer in Developer Mode and its owner. What to check is in `ios/Printers/Bambu/README.md`.

## Done

- **Contract version 17**: import and export of a person's own presets, in the files of the desktop app (`.orca_printer`, `.orca_filament`, `.orca_bundle`, `.zip`, `.json`). The app can first ask what is in a file and what would happen. Files are checked before anything changes, a failed import is undone, and passwords, addresses, scripts and paths are neither written nor read. 26 new core test cases; upstream's own import function reads our files. `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/PresetFileRules.swift`) on the Mac. Not checked: the simulator, the desktop app's window, files of a real desktop release, a real iPhone.
- **Two faults of the engine that showed now and then**, corrected without changing upstream's files. A slice could wait forever at "Preparing" for a thread that never came (3 of 1,600 tries on the Mac); the engine now takes that step when it is created, with one thread. And the same slice could have some retractions more, because the engine compares a pointer that it never sets (`RetractWhenCrossingPerimeters`); `ios/CMakeLists.txt` compiles a corrected copy, and stops when upstream changes that line. The desktop app has both faults. Tests: `test_engine_faults.cpp`.
- Base moved to OrcaSlicer v2.5.5
- C0.1 42 static libraries for macOS, simulator and device: `ios/scripts/core/build-deps.sh`
- C0.2 `libslic3r` builds for all three platforms without any upstream edit. Replacements are in `ios/compat`.
- C0.3 `ios/Core` implements contract version 1. `slicer-cli` turns a model and presets into G-code; 17 test cases.
- C0.4 in the simulator: four models give exactly the same G-code as on macOS. Three large models (up to 998,000 triangles and 1.6 million moves) match too. In the simulator they took 4 to 15 seconds and up to 630 MB. The simulator uses the Mac's processor and memory, so this says nothing about a phone.
- Comparison with the desktop release 2.5.5: the toolpaths of four models are identical, `ios/scripts/core/compare-desktop.sh`. Checked with one printer, process and filament (X1 Carbon 0.4, 0.20 mm Standard, Bambu PLA Basic).

- The app runs on the real core: `ios/scripts/core/package.sh` packs it, `LiveEngine` calls it. 8 tests in `ios/Engine/LiveTests` and one UI test slice in the simulator. The app also links for a device, unsigned; it has not run on one.
- **Contract version 2**: definitions and values of 725 settings, changing and resetting them, removing a filament slot. 7 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/SettingsRules.swift`). A model with nine changed settings gives the same toolpaths as the desktop release.
- **Contract version 3**: choosing the plate type. PETG can be sliced on an X1 Carbon now. The comparison with the desktop release covers another plate type too.
- The preview's moves are in memory from `mmap`. A test lets the GPU read them without a copy in the simulator; with the old memory it crashed.
- **Contract version 4**: moving, rotating and scaling an object. `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/PlacementRules.swift`).
- **Contract version 5**: saving the plate as a 3MF project. The desktop release slices such a project, with a tilted and scaled model, nine changed settings and another plate type, to exactly our toolpaths (`compare-desktop.sh`, case "project"). Opening one in the desktop app's window is not checked.
- **The exit check of M1 passes** in the simulator: `compare-app.sh` runs your UI test with the real core, takes the file behind the share button and compares it with the macOS runner. Identical, 11,377 lines. It also compares a file you exported yourself: `compare-app.sh FILE.gcode MODEL`.
- **Contract version 6**: pictures of the plate in G-code and 3MF files. Tested with the app's renderer in the simulator, wired up for the test only: a Prusa MK4 file has its four QOI pictures and one PNG, and the desktop release slices a project with a picture. Not checked: a picture on a printer's screen.
- **Contract version 7**: taking over the printer, process, filaments, changed settings, plate type and colours of a 3MF project, with the desktop's own code. 10 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/FileSettingsRules.swift`). `compare-desktop.sh` takes the presets from the 3MF files of the desktop release now, and a project that our core opens again gives the desktop's toolpaths. It takes 0.12 s and 60 MB for a moment on the Mac; not measured on a phone. Not checked: projects saved in the desktop app's window, and files of Bambu Studio for a printer we know.
- C0.4 on a real iPhone: measured by the app lane on an iPhone 15 Pro, see its status file.
- **Contract version 8**: orienting objects for printing and arranging them on the plate. The engine does the work; what goes in follows the buttons of the desktop app. 12 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/PlateToolRules.swift`). `compare-desktop.sh` arranges four plates with both programs: the places are the same to 0.01 mm. Orienting has no such comparison, because the desktop's command line uses other parameters than its window, which we follow. On the Mac a million triangles take 2.6 s to orient, with 270 MB more at the peak, and 0.12 s to arrange; 40 models are arranged in 0.06 s. Not measured on a phone.
- Choosing a printer puts the prime tower on its plate, as in the desktop app. Before, it stayed at 15, 220, and prints with two filaments failed on an A1 mini and many others. Checked with a cube in two filaments on 834 printers, one for each kind of plate and nozzle: 306 that failed for this reason print now, and none got worse. A project keeps the place of its own tower. The desktop release slices such projects for an X1 Carbon and an A1 mini to our toolpaths, but for 0.001 mm in one line that levels the plate.
- **The prime tower keeps its place on the plate when filaments are added later**, and for turned towers (Creality Hi), plates that are not rectangles and areas a printer cannot use. It also moves away from objects. The core does this for slicing, arranging and saving, and the place in the settings stays as it is. The desktop app corrects the place too, but not for the last three cases. Checked with a cube in two and in four filaments on 831 printers: 126 slices that failed work now, and none got worse. Not compared with the desktop release, which is not on this Mac.
- Boost has no private system calls (`__ulock_wait2`, `__ulock_wake`) any more, for which App Store review can reject an app. A setting of Boost does it, in `ios/deps/boost_user.hpp`, and `package.sh` refuses a core that has them. No other private call was found in the packed library for a device. G-code of two models is the same as before.
- **Contract version 9**: saving and deleting a person's own presets, by the rules of the desktop app. The files are written first, so a failed write changes nothing, and passwords, keys and addresses of printers are never written. 16 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/UserPresetRules.swift`). Not checked: opening such a preset in the desktop app, and a real iPhone, whose disk tells upper and lower case apart.
- A 3MF project that changes a filament in only one of several slots with it gives a warning now. Before, all slots got these changes silently.
- **Contract version 10**: the sliced plate as a `.gcode.3mf`, which printers of Bambu Lab take, with the pictures they show. `slicer-cli --export-sliced-3mf FILE` writes one too. 10 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/SlicedExportRules.swift`). Compared with two such files that the desktop release wrote for an earlier `compare-desktop.sh`: one has the same 740 values, the other differs in the last digits of the first layer, because the desktop sliced an OBJ there and we a 3MF. A cube on 512 printers gives 497 complete files, 6 are refused (see Known problems), and 9 do not slice. Not checked: a real printer, a file exported in the desktop app's window, and the new step of `compare-desktop.sh`, because the desktop app is not on this Mac.
- Printers that come with a high flow nozzle (14 of Vivedino and Prusa) are sliced with its speeds and temperatures. Before, every printer was sliced as with a standard nozzle.
- **Contract version 11**: more colours for the preview. One number for each move: actual speed, flow, actual flow, fan, temperature, pressure advance, acceleration and jerk, as the engine's G-code reader knows them. `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/PreviewValueRules.swift`). They take 7 to 9 bytes more for each move, measured with three models on the Mac; not measured on a phone.
- **Contract version 12**: which settings are enabled and shown for the current values, by the desktop app's own rules. `ConfigManipulation.cpp` is compiled unchanged, and CMake takes the functions with rules out of `Tab.cpp`, so an upgrade brings its new rules along and a missing function stops the build (`ios/Core/upstream_rules.cmake`, `ios/compat/desktop`). One rule, a line in `ParamsPanel.cpp`, is written again by hand. Tests search upstream's interface for rules in places we do not take them from. 11 new core test cases; `MockEngine` has a few of the rules and passes the same `ios/Engine/Tests/SettingRuleRules.swift`. Not compared with the desktop app's window.
- The core does not ask for the free space of the disk (`statfs`) any more, for which Apple wants a reason, and is 24 MB smaller: the linker could not drop any of its unused code, because GMP's assembly was packed into the same file. `package.sh` refuses a core that brings either back. Checked in a release build of the app for the simulator.
- **`ios/Printers/Bambu`**: a client for Bambu Lab printers in LAN Only mode with Developer Mode, without their network plugin: model and firmware, state, sending files, starting, pausing, resuming and stopping prints. 50 tests against our own mock printer (`ios/scripts/core/test-printers.sh`), which follows upstream's sources and community notes. **Not tested on a real printer**, on an iPhone or in the simulator, and not connected to the app yet. Camera, finding printers in the network, and choosing nozzles on printers with two are missing.
- **Contract version 13**: settings and a filament for each object and part, and one plate of a 3MF project. What a file says about its objects (settings, filaments, ranges of layers, painting, places) can be taken over when the app asks; adding a file still uses only geometry. 25 new core test cases; `MockEngine` and the real core pass the same rules (`ObjectSettingsRules.swift` and `FileObjectRules.swift` in `ios/Engine/Tests`). `compare-desktop.sh` slices two objects with all of this to the toolpaths of the desktop release, and the desktop slices what we saved to the same. Not checked: projects saved in the desktop's window, and the memory for large painted models.
- A layer height of 0 is refused. Before, the slice never ended and filled the memory.
- The comparison of the `.gcode.3mf` of contract version 10 with the desktop release has run: the same values for six plates.
- **Contract version 14**: painting supports, seams, filaments and fuzzy skin on the surface of objects, with the engine's own code: sphere, circle, single triangle, filling up to sharp edges, a band of a height, and overhangs only. 9 new core test cases, which slice painted models too; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/PaintingRules.swift`). With a million triangles on the busy Mac a movement of the brush takes less than 10 ms, the painted surface 1 ms and filling everything 0.3 s. Not measured on a phone, and not compared with the desktop app's window. Left out: filling small gaps, and cutting the view open to paint inside.
- **Contract version 15**: simplifying an object to fewer triangles, with the engine's own code, by an error or by the share to keep. 6 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/SimplifyRules.swift`). A million triangles take 1.3 to 2.4 seconds on the busy Mac; not measured on a phone.
- **Contract version 16**: measuring distances and angles between points, edges, circles and flat surfaces, with the engine's own code. 7 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/MeasuringRules.swift`). The results are those the engine gives the desktop app, but for parallel edges that run in opposite directions, where it gives an angle of 180 degrees around a point that is not a number. A model with a million triangles needs 0.25 seconds at the first touch and 475 MB until the measuring is closed, measured on the Mac.

## Known problems

- If the app is killed in the middle of an import of presets, a preset that is being replaced can be lost.
- With an own printer that stands alone, choosing a system printer after a restart selects the process "Default Setting". The app is not affected when it selects the process by name afterwards.
- A new model lands in the middle of the plate, on top of what is there. `arrange` with its ID gives it a free place.
- With four filaments the prime tower still does not fit on six of 831 printers: five with a 0.15 or 0.2 mm nozzle (four Voron, The Positron), where the engine makes it larger than its own estimate, and a FELIX whose tower is larger than the plate.
- With the prime tower switched on, slicing with two filaments never ends on the FELIX Food Double with a 3 mm nozzle, cannot be canceled, and fills the memory. The cause is in the engine: a tower with ribs gets its width from what it purges, here 11.25 mm, which is three lines of this nozzle. `WipeTower2::set_toolchange()` takes three lines off and divides by the rest, which is 0. Upstream's `main` still does the same on 2027-01-02. Another wall type for the tower helps (`wipe_tower_wall_type`, tried with `cone`). The fix is a smallest width where `WipeTower2::generate()` sets it, which would be an edit of upstream's code, so Mikołaj decides.
- The engine leaves out a person's preset whose file is damaged or whose parent is missing. Only the log says so, and the file stays. A preset of a vendor that is installed later hides a person's preset with the same name, as in the desktop app.
- With their usual filament, some printers of DeltaMaker and FELIX have a bed temperature of 0 for the selected plate. The G-code is written without a warning, and only the file for a printer is refused. The desktop app refuses both.
- Arranging does not know belt printers and printers with several independent toolheads, which the desktop app treats specially.
- The engine's resources add 98 MB to the app, mostly the presets of all vendors.
- A layer height such as 0.001 mm is allowed, and takes very long and much memory.
- Settings of a plate, and G-code or changes of the filament at a layer, are not taken over from a 3MF.

## Messages for the app lane

**The client for Bambu Lab printers is ready to connect** (`ios/Printers/Bambu`). It fits behind your `PrinterService` as it is; nothing in `Printer.swift` had to change. To connect it:

- **Presets can be imported and exported (contract version 17).** Call `presetsInFile(url)` first and show names, `problem`, `vendor` (it will be installed), `warnings` and `gcode`; G-code moves the printer, so ask when the file comes from someone else. For presets with `exists`, ask whether to replace them, and pass those names to `importPresets(url, replacing:)`. Then read `presets`, `selection()`, the settings and `plate()` again. A selected preset that is replaced keeps its old values as changed settings; `resetSetting(nil, …)` goes to the imported ones. For `exportPresets`, offer `.orca_printer` for a printer with everything that fits it, `.orca_filament` for filaments and `.zip` for a selection. The app must register these file types to open them from Files.
- A framework target `SlicerPrinters` in `ios/project.yml` with the sources `Printers/Bambu` (`excludes: ["README.md"]`), the resource folder `build/Generated/Printers` (`type: folder`, `buildPhase: resources`), the dependency `SlicerEngine`, and `SWIFT_INCLUDE_PATHS` like the other frameworks. Not in the app's own target, because everything there belongs to the main actor.
- `ios/scripts/core/printer_errors.py` before XcodeGen, next to `extract_settings.py`. It writes upstream's English texts for 1075 error codes. Without the file only the most frequent ones have a text.
- `BambuPrinterService(errorTexts: BambuErrorTexts(contentsOf: url))`, where the file is `Printers/bambu-errors.json` in the framework's bundle. Use it for `.bambuLAN`. The other hosts follow with `ios/Printers/Hosts`.
- For the screens: a person always confirms the certificate. A printer without Developer Mode gives `.notAllowed`, so explain LAN Only mode and Developer Mode before (PLAN.md, section 6). An order is never sent twice: when the answer is lost, the message asks to look at the printer. Sending a file with the name of the running print is refused.
- `ios/Printers/mock/bambu_mock.py` is a printer to try it with in the simulator; `--help` lists models and faults. Please start no real printer with it until we have gone through the list in the README with its owner.

**A test of yours depends on the speed of the Mac:** `SettingsTests.everyPageCanBeShown` needs a window scene, and there was none yet when the test ran while the Mac was busy. Waiting for the scene would help.

**Please run `build-deps.sh` and then `package.sh` again**, for the libraries and for contract versions 9 to 16. Boost is built without private system calls now; about 5 minutes for the libraries, then the whole core is compiled again. `package.sh` tells you if you forget the first one.

**`statfs` is gone, which you asked for**, after your next `package.sh`. Reason `E174.1` can go from `PrivacyInfo.xcprivacy`, unless something of yours asks for free space. The linker can drop unused code of the core now, so its part of the app went from 66 to 42 MB, measured for the simulator. `build.sh --release` works with the real core now; it asked for a version for Intel's processors, which we do not build.

**Load progress: we suggest to leave it out.** You measured 0.4 s for a million triangles on the phone. The engine reports only a few coarse steps, and none for OBJ, so a bar would jump from start to end. Only large STEP files could take long, and we have none to measure. Tell us if you have one that does.

**Contract version 16: measuring**, in `LiveEngine` and `MockEngine`. `openMeasuring(in: project)`, then `findFeature(at: hit, within: distance, on: id, in: measuring)` for each of two touches, `measure(from:to:in:)` for the result, and `closeMeasuring` at the end, because it needs a lot of memory for large models.

- A feature is a point, an edge, a circle or a flat surface, with its numbers to draw it. `surface(of:in:)` has the triangles of a flat surface.
- `distance` is in millimetres on the plate. The desktop app takes 0.5; for a finger, take what about 20 points on the screen are at this zoom.
- The desktop app shows "Distance", or "Perpendicular distance" and "Direct distance" when `direct` is not nil, and "Angle". For a circle it shows the diameter, for an edge the length. X, Y and Z of a distance are `to - from`.
- `addPoint` is for a point in the middle of an edge or a surface, like Shift in the desktop app.
- The mock knows no circles.

**Contract version 15: simplifying a model**, in `LiveEngine` and `MockEngine`. `simplify(id, in: project, to: limit)` gives the object fewer triangles and returns how many it has. `SimplifyLimit.levels` are the five levels of detail of the desktop app, whose slider starts in the middle; `SimplifyLimit(keep: 0.5)` keeps half of the triangles. It works at once on the project: for a preview like in the desktop app, take a snapshot first, and restore it when the user cancels or tries another level. What was painted is gone afterwards, so please say that when `painted` is not empty. Models from the internet with more than a million triangles are the reason to offer it; the desktop app suggests it above 1,000,000.

**Contract version 14: painting**, in `LiveEngine` and `MockEngine`. The last of the five plate tools you asked for.

- `openPainting(.supports, of: id, in: project)` starts with what is there. `paint(hits, with: brush, in: painting)` paints, `paintedMesh(value, in: painting)` gives the surface to draw, `applyPainting` puts it into the project, and `closePainting` ends it.
- A `SurfaceHit` is the triangle of `mesh(of:in:)` and the point on the plate that a ray from the finger meets, as for your "Lay on a Side". Points that follow each other are joined, so start each call with the last point of the one before. Begin anew without it when the finger has left the object.
- Draw the object as it is, and the painted surface over it with a small depth bias: it lies exactly on the object. Read it again after each `paint`; that takes about 1 ms.
- Values: 0 takes painting away. Supports and seam have 1 (wanted) and 2 (not here), filaments the slot + 1, fuzzy skin 1.
- The desktop's tools: supports have sphere, circle and fill (30°, and "on overhangs only"); the seam has sphere and circle; filaments also have the triangle, a band and fill; fuzzy skin has the same as filaments without the band. Radius 0.4 to 8 mm, from 0.05 for the seam and 0.1 for filaments; it starts with 1.
- Painted supports are printed only when "enable_support" is on. With a manual `support_type` there are supports only where they are painted. Please offer to switch it on, or say so, when somebody paints with it off.
- `ModelObject.painted` tells what an object has, for example to offer "Remove painting".
- The mock paints whole triangles, so use a model with many triangles for screenshots.

**Contract version 13: settings and filaments of objects and parts, and more from 3MF files**, in `LiveEngine` and `MockEngine`. Your source builds unchanged.

- `ModelObject` has `filament`, `changed`, `parts`, `layerRanges`, `painted` and `fileContent`. Only parts with `hasSettings` have settings and a filament. `mesh(of:part:in:)` draws one part, also a modifier.
- `settings(of:part:in:)`, `changeSetting`, `resetSetting`, `settingRules` and `selectFilament` work as for the process. `part: nil` is the object itself. `changed` has the values it would have otherwise.
- After `removeFilament`, read `objects(in:)` and the settings again: objects with this filament get the first one.
- To open a project with everything: `addFile`, ask whether to take over its settings, `applyFileSettings`, then `takeOver(_:for:in:)` for each added object, and show the warnings. Filaments in the file are numbers that belong to its settings, so this order matters. After taking over places, do not arrange or spread the objects.
- Ask only when the file has settings or an object's `fileContent` is not empty. `filePlates(_:)` lists the plates for `addFile(_:plate:to:)`.
- If undo loads files again, it has to take over again and then repeat later changes.
- `Fixtures/Models/mock-parts.3mf` has two plates, parts, settings, painting and a range of layers, to build the screens with the mock. `write_mock_parts` in your `make_test_models.py` writes it.

**Contract version 12: which settings are enabled and shown**, in `LiveEngine` and `MockEngine`.

- `engine.settingRules(kind, slot:)` gives a `SettingRule` for each setting whose state is not the usual one: `isEnabled`, `isVisible` and a `reason`, another `label`, or fewer `values` to choose from. A setting without a rule is enabled and visible. Read the rules again after every change, also for the other kinds of preset: a change of the printer can hide a setting of the process. A call takes 0.3 to 2 ms on a Mac.
- With `index` a rule is for one value of a list only, for example the second nozzle of an H2D.
- Hidden is the desktop's word. Every setting must stay reachable on the iPhone, so please show hidden ones somehow, for example when a person searches for them, with the reason.
- `reason`, `label` and `valueLabels` are English. Upstream's translation files have them, as `_L("...")` in `Tab.cpp` and `ConfigManipulation.cpp`.
- The current value can be missing from `values`. The desktop app then asks whether to change it. The core does not: such a value stays until a person chooses another.
- The app has the whole folder `resources/printers` now (100 KB), from `ios/project-core.yml`, because the rules read it.

**Contract version 11: more colours for the preview**, in `LiveEngine` and `MockEngine`.

- `result.writePreviewValues(_:to:)` writes one `Float` for each move, in the order of `preview().moves`, into memory of yours, for example a Metal buffer. `result.previewValues(_:)` gives an array instead. Call it for the view a person chooses; the core keeps the numbers in a small form.
- Not in there, because you have them: speed, width, height and filament in `sc_preview_move`, and the time of a layer in `PreviewData.layers`.
- The numbers of travels and other moves without a line are real for speed, fan and temperature, and 0 for the two flows. Leave these moves out when you look for the smallest and largest value for a legend.

**Contract version 10: the file for a printer**, in `LiveEngine` and `MockEngine`.

- `result.export3MF(to:)` writes the `.gcode.3mf` that printers of Bambu Lab take, and others when their setting `use_3mf` is on. Name it `summary.filename` + ".3mf". It works any time after the slice, also when the project is gone. It compresses the G-code, so call it off the main actor: 0.6 s for 5.5 MB on a busy Mac, without progress and cancel.
- It throws `.validationError` with a text for the person when the printer cannot print the plate. It does not fail for toolpaths that run into each other, although that warning is blocking: ask first.
- **Pictures.** Nothing has to change: with today's `PictureSource` the file has the front picture only. To add the others, pass a `PlatePictureSource`. After the sizes for the G-code, each slice asks for four pictures of 512 x 512. Draw only `picture.objects`, each with its `matrix` and `color`: no bed, no prime tower, transparent background. Return nil for a view you do not draw.
  - `.front`: as today, with light.
  - `.frontFlat`: the same camera. Every pixel of an object is exactly the four bytes of `color`, also the alpha. No light, no smooth edges, no blending, no colour conversion.
  - `.top`: with light, straight from above, without perspective, y up. `picture.area` fills the picture from edge to edge.
  - `.topFlat`: the same camera, flat. The colour is the number of the object, with which a person chooses an object to skip, so one blended pixel is a wrong object.

**Contract version 9: a person's own presets**, in `LiveEngine` and `MockEngine`.

- `savePreset(kind, slot:, as: name, replacing: false)` saves the selected preset with its changed settings. With its own name the changes go into the preset itself, which works only when `system == false`. With another name there is a new preset, it is selected, and the old one has its stored values again. Read `presets`, `selection()` and the settings again. All filament slots with the saved preset switch to the new one.
- Call `checkPresetName` while the person types. `problem` is a text to show. `exists` means that saving would replace another of their presets: ask, then save with `replacing: true`. The desktop app suggests "<name> - Copy" for a preset of the system and the own name for a person's preset.
- `deletePreset(kind, name:)` is final, so ask first, and name what is in `attached`: it is deleted too. The preset's `parent` is selected afterwards. A preset that is the `parent` of others is refused. After deleting the last printer none is selected, as at the first launch.
- There is no renaming, as in the desktop app: save under the new name and delete the old one.
- Selecting another preset still drops its changes. To ask "save, discard or transfer?" as the desktop app does, look at `settings(...).changed` before `selectPreset`. To transfer, set those values again afterwards. The desktop app does not offer that for printers.
- Own presets have no `vendor`; group them by `system == false`.
- A filament of the shared library that fits every printer is saved for the selected printer only, as in the desktop app.
- The desktop app warns before saving when the first layer and the others differ by more than 30 °C (nozzle) or 15 °C (bed). The core does not; the app can see it in the settings.
- The mock keeps saved presets until the app ends. The real core keeps them in files.

**Contract version 8: orienting and arranging**, in `LiveEngine` and `MockEngine`. You asked which plate tools come next: these two are ready. Splitting, cutting and painting have no version yet; Mikołaj decides when.

- `orient(ids, in: project)` turns objects to the side on which they print best. `arrange(ids, in: project, options:)` spreads them over the plate. Nil stands for all objects. Read `objects(in:)` again afterwards; the meshes stay valid, as after `placeObject`.
- Undo: keep each `placement` from before, and give it back with `placeObject`.
- Orienting does not move objects apart, so they can overlap afterwards. The desktop app leaves it to the person to arrange them then.
- **For a new model call `arrange([newID], in: project)`** instead of `PlateLayout`. The others stay. Objects of a 3MF project would lose their places to each other, so leave your way for those. It looks at outlines and not at boxes, and keeps clear of the corner a Bambu Lab printer cannot use, the prime tower and, when printing object by object, the extruder.
- `arrange` returns the objects for which there is no room. Please tell the person. They stand to the right of the plate, and a slice leaves them out with a warning. An object that is larger than the plate stays where it was.
- `ArrangeOptions` has the desktop's two main options, with its defaults: `spacing` in mm (0 = automatic) and `allowRotation` (off). Printers that move the plate, like the A1 mini, get long objects along y in any case, also a new one. The mock does not do that.
- Orienting a million triangles takes 2.6 s on the Mac, so show that something happens. There is no progress and no cancel.
- The mock uses simple methods with the same promises. Its slices now leave out objects beside the plate with a warning, as the core does; before, they failed.
- **Licence: NLopt 2.5.0 is in the app now**, through arranging. As you asked, I added it to `ios/App/Licenses` and `THIRD_PARTY.md`. OpenCV is still not in the app. Its Luksan code asks for the words "Used by permission." next to its notice; the place for it is your `AboutScreen`, beside the sentence about JPEG.

**Contract version 7: the settings of a 3MF project**, in `LiveEngine` and `MockEngine`. To open a project:

1. `fileSettings(url)` tells which printer, process and filaments it was saved with. It is nil for models without settings, so it can be called for every file. It changes nothing.
2. If it is not nil, ask whether to take the settings over: they replace the selection and all changes the person made. The desktop app asks too.
3. `applyFileSettings(url)`, then `addFile(url, to:)`. Read `selection()`, the settings and `plate()` again afterwards.

- `installed == false` with a `vendor` means that the presets of this printer are installed on the way. Without a `vendor` this app does not know the printer, and `applyFileSettings` fails with `.presetError`. The objects can still be added.
- The result has `warnings` to show, and `gcode`: keys of changed settings with G-code. It moves the printer, so please tell the person when this is not empty. The desktop app does.
- `name` and `preset` differ when someone made their own preset in the desktop app. We select the preset it is based on, and the differences are ordinary changed settings.
- Two slots with the same filament share their changes here. A project that changes them in different ways gets those of the first slot, and a warning.
- Not read yet: the filament and settings of single objects, painting, places on the plate, several plates.
- The mock reads only files it wrote itself, and only their settings. `addFile` still refuses 3MF there.

**Contract version 6: pictures of the plate**, in `LiveEngine` and `MockEngine`. Your side is three small changes in `Workspace`. I tried them and took them out again:

```swift
/// Draws the models as they stand now.
private var pictureSource: PictureSource? {
    guard let graphics = Graphics.shared else { return nil }
    let meshes = models.compactMap { model in model.geometry.map { PlacedMesh($0, transform: model.transform) } }
    let renderer = graphics.renderer, queue = graphics.queue
    return { renderer.picture(of: meshes, width: $0, height: $1, queue: queue)?.rgba }
}
```

- Then `engine.slice(project, pictures: pictureSource) { … }` and `engine.exportProject(project, to: file, pictures: pictureSource)`. Without `pictures` both work as before, so nothing breaks until you do it.
- The core asks when the slice starts, not when it writes the G-code. So the app is still in the foreground and has the GPU.
- The view from the front is the only one needed now. Projects get 512 x 512, and the core makes the small one. G-code gets the sizes in the printer's setting "thumbnails".
- G-code for Bambu Lab's printers has no picture, as in the desktop app. They read it from the `.gcode.3mf`, see contract version 10.
- The memory for a picture starts transparent, as the contract says. Until 1 January the core gave you white pixels.
- A wrong value for "thumbnails" is refused with `.validationError` when it is set.
- `compare-app.sh` ignores the pictures, so it still works for printers that have them.

**Contract version 5: saving a 3MF project**: `exportProject(_:to:)` in `LiveEngine` and `MockEngine`.

- It saves the objects as they stand, the presets with all changed settings, and the plate type. You choose the file name; it should end in ".3mf".
- Opening such a file with `addFile` reads only the objects and puts them in the middle again. For the settings see version 7.
- The mock writes a short text, not a real 3MF.

**Contract version 4: moving, rotating and scaling**, in `LiveEngine` and `MockEngine`:

- `objects(in:)` has `placement` (position, rotation in degrees, scale) and `matrix`. Change what you want in `placement` and call `placeObject(_:at:in:)`. Then read `objects(in:)` again: the engine puts the object back on the plate and can write the angles differently (200 becomes -160).
- You do not have to read the mesh again. Draw the mesh you have with `object.matrix * matrixWhenTheMeshWasRead.inverse`. Placing an object of a million triangles and reading it twice took 9 ms on the Mac, so you can try it for every step of a gesture. Not measured on a phone.
- A ring around z adds to `rotation.z`. For rings around x and y use `placement.rotated(by:around:)`.
- `size` is the box as it stands on the plate. For a field "width in mm" of an object that is not rotated, multiply the scale by wanted / current.
- A height below 0 sinks the object into the plate, as on the desktop. Above 0 it goes back to 0.
- The edges of the plate are checked when slicing (`.validationError`), not when placing.
- `MockEngine` puts new models in the middle now, as the core does. Before, it put them in a row, so two models overlap in your screenshots until they are moved.

**Contract version 3: the plate type**, in `LiveEngine` and `MockEngine`. The app needs a control for it, next to the printer or on the plate:

- `plate()` has `type` and `types`. Show nothing when `types` is empty, as the desktop app does. Otherwise show the `label`s and call `selectPlateType` with the `id`. Each printer keeps its choice until the app ends.
- An X1 Carbon starts with "Smooth Cool Plate", the desktop's default. PETG does not fit it, and slicing fails with `.validationError`: "Plate 1: Cool Plate does not support filament 1". Please offer the plate type near this message. The mock does the same.
- A filament does not fit a type when its bed temperature for it is "0": `cool_plate_temp`, `eng_plate_temp`, `hot_plate_temp`, `textured_plate_temp`, `textured_cool_plate_temp`, `supertack_plate_temp`.
- The choices are exactly the desktop's. It offers "Smooth Cool Plate" for an A1 mini too, although the profile excludes it under the older name "Cool Plate".
- The plates of the mock's printers are recorded from the core now, in `mock-settings.json`.

**The preview's moves come from `mmap` now**, and the contract promises it. You were right about the crash: `LiveEngineTests` crashed in the simulator with the old memory and passes with the new one. `ToolpathScene` does not need its copy in the simulator any more. I tried `canShare = Int(bitPattern: base) % page == 0` there, in a copy of the project with the mock, and all renderer tests passed. The change is yours to make. A phone with the core's memory is still untested.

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
