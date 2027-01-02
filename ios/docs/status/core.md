# Core lane status

Only the core lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Mikołaj Gałązka

## In progress

- The hands-on controls for Bambu Lab's printers, a filament change in `PrinterState`, and asking an UltiMaker for access: finished and tested with the mocks, not pushed yet. They wait for the sentences below.

## Next

- C0.5 Bambu LAN check; needs a printer in Developer Mode and its owner. What to check is in `ios/Printers/Bambu/README.md`. The P1S that Maciej connected on 2027-01-02 is the first real one; please write down which of the points worked.

## Done

- **Less memory at the peak of a slice**: 30 to 50 % less on the Mac, for example 950 MB instead of 1560 for your sphere with 200,000 triangles at 0.12 mm. The engine's list of moves gets its memory at once, paths and outlines of a layer are freed when they are in the G-code, the print is freed before the moves are converted for the preview, and points are in memory that the system takes back. The G-code is the same to the byte in 64 slices, and `compare-desktop.sh`, `compare-simulator.sh`, `compare-app.sh` and upstream's 2205 tests pass. Slicing takes less than 1 % more work. **Not measured on a phone**, see the messages. There is no test of the peak itself, because it depends on what else the Mac does; the tests check what is freed.
- **Contract version 22**: text and SVG drawings on models, raised, cut in, as a modifier or as an object of their own, flat, along a curved surface or one letter at a time. They can be changed later, also after saving, here and in the desktop app. Fonts and drawings come from strangers, so both are read with limits, and fonts by our own reader, because the engine's trusts every number in the file. 52 new core test cases; the meshes are compared with the desktop app's own functions, and `compare-desktop.sh` slices a project with six texts and drawings to the same toolpaths. `MockEngine` makes boxes instead of letters and passes the same rules (`EmbossRules.swift`). Not run on a phone. Left out, as in the desktop app: joined letters (Arabic, Indic scripts) and other looks of variable fonts.
- **Finding printers in the network** (M5), `ios/Printers/Search`: PrusaLink, OctoPrint, Moonraker, UltiMaker and Duet with Bonjour, and Bambu Lab's printers by their announcements. It connects to nothing, and what it finds is a proposal for the form in which a person adds a printer. 38 tests, on this Mac's loopback interface only; both mocks announce themselves with `announce`. **Not run with its real settings yet**: no real printer, no iPhone, no simulator. A real iPhone does not hear Bambu Lab's printers without an entitlement from Apple, and the app says so. Not searched for: Creality, Elegoo, Flashforge, Repetier, MKS, ESP3D, FlashAir and AstroBox.
- **Upstream's own test suites with our libraries** (PLAN.md, section 9): `ios/scripts/core/test-upstream.sh` runs `libslic3r`, `fff_print`, `libnest2d` and `filament_group` against the same `libslic3r` as the app. All 2205 tests pass on the Mac; there are no known failures. Left out: CAD, hollowing, resin printing and the desktop's interface. Not run in the simulator or on a phone.
- **A third fault of the engine**, which those suites showed when freed memory is filled: with a long brim on a belt printer, `GCode::collect_layers_to_print` reads freed memory and can crash. `ios/CMakeLists.txt` compiles a corrected copy of `GCode.cpp`, as for the fault with the retractions. G-code stays the same; the app gets it with the next `package.sh`. The desktop app compiles the same line.
- An import of presets, or deleting a printer with its own filaments and processes, that the end of the app interrupts is undone at the next start. Before, a preset that was being replaced could be lost.
- **Contract version 21**: calibration prints, all 11 kinds of the desktop app's menu: temperature, max flow rate, pressure advance (tower, line, pattern), flow ratio, retraction, cornering, input shaping (frequency, damping) and VFA. Each is a project of its own with the settings of the test, so the selected presets never change, and it can say which setting the result belongs to. 28 new core test cases slice all kinds; `MockEngine` and the real core pass the same rules (`CalibrationRules.swift`). `compare-desktop.sh` has eight of them as 3MF with identical toolpaths. The desktop's command line cannot make calibrations, so the values by height are checked against upstream's code only. **Nothing of it has been printed**, and input shaping is not compared with the desktop app, because the X1 Carbon cannot do it.
- **Contract version 20**: several plates, each a project of its own: moving and copying objects between them, a name, the six settings that the desktop app has for a plate, and one 3MF with all of them. And the values of any preset, to compare two. 27 new core test cases; `MockEngine` and the real core pass the same rules (`PlateRules.swift`). `compare-desktop.sh` saves a project with three plates and slices each with both programs: the same toolpaths, but for 9 numbers in 242,919 lines that are rounded in another way.
- **Contract version 19**: adding parts to an object (shapes or files) as printed parts, cut-outs, modifiers, support blockers and enforcers; placing, renaming, retyping and removing them; and ranges of layers with a layer height, settings and a filament of their own, as in the desktop app. 41 new core test cases; `MockEngine` and the real core pass the same rules (`ModifierRules.swift` and `LayerRangeRules.swift` in `ios/Engine/Tests`). `compare-desktop.sh` has two new cases, and the toolpaths are those of the desktop release. In `MockEngine` modifiers and ranges do not change the toolpaths. Not measured: large files as parts, and a phone.
- **The live picture of Bambu Lab's printers** (M3), without their network plugin: single JPEGs of the A1 and P1, and H.264 over RTSP of the X1 and newer models, decoded by the system. 48 of the 100 tests of `test-printers.sh` are for it. ffmpeg understands our mock's video too. **No real printer yet**: points 11 to 16 in `ios/Printers/Bambu/README.md` say what to check.
- Files that a printer takes slowly did not always arrive whole: the last piece of up to 32 KB was missing in 7 of 100 tries against the mock with 4 MB/s. The app noticed it by the size and said that the connection broke off. Now 512 of 512 arrived. And all connections offer TLS 1.2 only, because the P2S is said not to answer to 1.3.
- With contract version 20, on 2027-01-02: all 290 core tests and 248 unit tests in the simulator pass, and 73 of 75 UI tests on the iPhone (see the messages below). `compare-simulator.sh`, `compare-app.sh` and every case of `compare-desktop.sh` are identical. The core builds for a device.
- **Print hosts (M3)**: OctoPrint, AstroBox, PrusaLink, Moonraker, Duet, Creality, Elegoo, Flashforge, UltiMaker, Repetier, MKS, ESP3D and FlashAir take files through upstream's own classes, behind `ios/Printers/Hosts/include/printer_hosts.h`. Moonraker also has state, pause, resume and stop. HTTP goes through iOS's own network code instead of curl, with certificates a person confirms. 41 test cases in C++ and 7 in Swift against our own mock servers (`ios/scripts/core/test-hosts.sh`). **No real printer and no iPhone yet.** Left out: PrusaConnect, SimplyPrint, 3DPrinterOS, Obico and connections by cable.
- Choosing a system printer after a restart with an own printer that stands alone selects its usual process and filament. Before, it kept "Default Setting".
- **Contract version 18**: splitting an object into objects or parts, cutting it with a plane (plugs, dowels, snaps, tongue and groove), and snapshots of a project for undo, with the engine's own code and the steps of the desktop app. Objects and parts keep their settings and filaments. 40 new core test cases; `MockEngine` and the real core pass the same rules (`SplitRules.swift` and `CutRules.swift` in `ios/Engine/Tests`). A million triangles take up to 3 s to split and about 1 s to cut on the Mac, 8 to 11 s when the plane lies in a flat side with half a million corners, with 150 MB more at the peak. Not measured on a phone, and not compared with the desktop app's window. Left out: cutting only some of the pieces, closing open halves, and keeping what was painted.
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
- **`ios/Printers/Bambu`**: a client for Bambu Lab printers in LAN Only mode with Developer Mode, without their network plugin: model and firmware, state, sending files, starting, pausing, resuming and stopping prints. 50 tests against our own mock printer (`ios/scripts/core/test-printers.sh`), which follows upstream's sources and community notes. **Not tested on a real printer** or an iPhone. Choosing nozzles on printers with two is missing.
- **Contract version 13**: settings and a filament for each object and part, and one plate of a 3MF project. What a file says about its objects (settings, filaments, ranges of layers, painting, places) can be taken over when the app asks; adding a file still uses only geometry. 25 new core test cases; `MockEngine` and the real core pass the same rules (`ObjectSettingsRules.swift` and `FileObjectRules.swift` in `ios/Engine/Tests`). `compare-desktop.sh` slices two objects with all of this to the toolpaths of the desktop release, and the desktop slices what we saved to the same. Not checked: projects saved in the desktop's window, and the memory for large painted models.
- A layer height of 0 is refused. Before, the slice never ended and filled the memory.
- The comparison of the `.gcode.3mf` of contract version 10 with the desktop release has run: the same values for six plates.
- **Contract version 14**: painting supports, seams, filaments and fuzzy skin on the surface of objects, with the engine's own code: sphere, circle, single triangle, filling up to sharp edges, a band of a height, and overhangs only. 9 new core test cases, which slice painted models too; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/PaintingRules.swift`). With a million triangles on the busy Mac a movement of the brush takes less than 10 ms, the painted surface 1 ms and filling everything 0.3 s. Not measured on a phone, and not compared with the desktop app's window. Left out: filling small gaps, and cutting the view open to paint inside.
- **Contract version 15**: simplifying an object to fewer triangles, with the engine's own code, by an error or by the share to keep. 6 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/SimplifyRules.swift`). A million triangles take 1.3 to 2.4 seconds on the busy Mac; not measured on a phone.
- **Contract version 16**: measuring distances and angles between points, edges, circles and flat surfaces, with the engine's own code. 7 new core test cases; `MockEngine` and the real core pass the same rules (`ios/Engine/Tests/MeasuringRules.swift`). The results are those the engine gives the desktop app, but for parallel edges that run in opposite directions, where it gives an angle of 180 degrees around a point that is not a number. A model with a million triangles needs 0.25 seconds at the first touch and 475 MB until the measuring is closed, measured on the Mac.

## Known problems

- At the peak of a slice, memory for about 180 bytes for each move and 95 for each triangle is needed, and 170 MB for everything else (on the Mac, for spheres). 96 bytes of each move are the engine's own, which only an edit of its files could change. Objects that are printed one after another keep their layers until the end.
- Print hosts: UltiMaker prints every file at once, and cannot be paired from the app yet. FlashAir and the second Centauri Carbon cannot start a print. MKS, ESP3D and FlashAir can keep a part of a file whose sending broke off. Duet, MKS, FlashAir and the first Centauri Carbon do not say that their storage is full, only that they refuse the file.
- A new model lands in the middle of the plate, on top of what is there. `arrange` with its ID gives it a free place.
- With four filaments the prime tower still does not fit on six of 831 printers: five with a 0.15 or 0.2 mm nozzle (four Voron, The Positron), where the engine makes it larger than its own estimate, and a FELIX whose tower is larger than the plate.
- With the prime tower switched on, slicing with two filaments never ends on the FELIX Food Double with a 3 mm nozzle, cannot be canceled, and fills the memory. The cause is in the engine: a tower with ribs gets its width from what it purges, here 11.25 mm, which is three lines of this nozzle. `WipeTower2::set_toolchange()` takes three lines off and divides by the rest, which is 0. Upstream's `main` still does the same on 2027-01-02. Another wall type for the tower helps (`wipe_tower_wall_type`, tried with `cone`). The fix is a smallest width where `WipeTower2::generate()` sets it, which would be an edit of upstream's code, so Mikołaj decides.
- The engine leaves out a person's preset whose file is damaged or whose parent is missing. Only the log says so, and the file stays. A preset of a vendor that is installed later hides a person's preset with the same name, as in the desktop app.
- With their usual filament, some printers of DeltaMaker and FELIX have a bed temperature of 0 for the selected plate. The G-code is written without a warning, and only the file for a printer is refused. The desktop app refuses both.
- Arranging does not know belt printers and printers with several independent toolheads, which the desktop app treats specially.
- The engine's resources add 98 MB to the app, mostly the presets of all vendors.
- A layer height such as 0.001 mm is allowed, and takes very long and much memory.
- A project can bring an SVG drawing that is very large when it is unpacked: the engine unpacks it before our limit applies. Texts of old versions of Bambu Studio (`text_info`) open as usual parts, as in the desktop app.
- A calibration that was saved as a project loses its steps by height when it is opened again, as in the desktop app. Only the flow ratio is complete then.
- Pauses, and G-code or changes of the filament at a layer, are not taken over from a 3MF. The app gets a warning.
- `{plate_number}` in G-code and messages such as "Plate 1: ..." always say 1.

## Messages for the app lane

**Please add these sentences to `printers.pl.json`.** Your quick test wants a translation of everything the clients say, so what follows would break it if we pushed first. Sentences that nobody says yet do not disturb it. As soon as they are on `main`, we push:

- what fills `PrinterState.controls` and carries out `perform()` for Bambu Lab's printers;
- your wish after the first print: while filament is changed and no print goes on, the activity is `.preparing("Changing filament")`, so `isFree` is false and your print sheet says why. `send` with a start fails with `.busy` before it sends the file. An error has its number behind the text: "… not completed. [0502-400D]". For this your file needs "%@ [%@]", too. An error right after a finished print was lost; it is reported now;
- asking an UltiMaker for access, and the list of printers of a Repetier-Server.

```json
 "%@ is an %@, and files can only go to an UltiMaker 3 or S5.": "%@ to %@, a pliki można wysyłać tylko do UltiMaker 3 i S5.",
 "Nobody has allowed the access on the printer's screen in time. Ask again when you are at the printer.": "Nikt nie zezwolił na dostęp na ekranie drukarki na czas. Poproś ponownie, gdy będziesz przy drukarce.",
 "Nobody has allowed this key on the printer's screen. Allow it there, or ask the printer for a new one.": "Nikt nie zezwolił na ten klucz na ekranie drukarki. Zezwól na niego tam albo poproś drukarkę o nowy.",
 "Only a Repetier-Server can have several printers.": "Tylko Repetier-Server może mieć kilka drukarek.",
 "Only an UltiMaker can be asked for access. Enter the login for this kind of connection.": "O dostęp można poprosić tylko drukarkę UltiMaker. Przy tym rodzaju połączenia wpisz dane logowania.",
 "The access was refused on the printer's screen. Ask again if this was a mistake.": "Na ekranie drukarki odmówiono dostępu. Jeśli to pomyłka, poproś ponownie.",
 "The printer is changing its filament. Wait until this is done, or look at its screen if it needs help.": "Drukarka zmienia filament. Poczekaj, aż skończy, albo spójrz na jej ekran, jeśli potrzebuje pomocy.",
 "%@ [%@]": "%@ [%@]",
 "The chamber cannot be heated while filament is loaded that softens early, like PLA, PETG or TPU.": "Nie można grzać komory, gdy załadowany jest filament, który wcześnie mięknie, na przykład PLA, PETG lub TPU.",
 "This app does not know this model well enough to control it by hand.": "Ta aplikacja nie zna tego modelu na tyle dobrze, żeby sterować nim ręcznie.",
 "The printer is updating its firmware.": "Drukarka aktualizuje oprogramowanie.",
 "The printer is not set up for printing, but for its laser or cutter.": "Drukarka jest przygotowana do pracy laserem lub nożem, a nie do druku.",
 "The chamber can be heated to %@ to %@ °C. 0 turns the heater off.": "Komorę można grzać do temperatury od %@ do %@ °C. 0 wyłącza grzanie.",
 "Choose a speed from 0 to 100 %.": "Wybierz prędkość od 0 do 100%.",
 "This printer cannot do that.": "Ta drukarka tego nie potrafi.",
 "Filament can be moved by 1 to %@ mm at a time, without decimals.": "Filament można przesunąć jednorazowo o 1 do %@ mm, w pełnych milimetrach.",
 "Home the printer first. Until then it does not know where its nozzle is.": "Najpierw ustaw drukarkę w pozycji bazowej. Do tego czasu nie wie, gdzie jest jej dysza.",
 "This axis can be moved by 0.1 to %@ mm at a time.": "Tę oś można przesunąć jednorazowo o 0,1 do %@ mm.",
 "This printer can be moved by 1 or 10 mm at a time.": "Tę drukarkę można przesuwać jednorazowo o 1 lub 10 mm.",
 "The printer does not say which nozzle is in use.": "Drukarka nie podaje, która dysza jest w użyciu.",
 "Filament can only be moved in the nozzle that is in use. Choose the other nozzle at the printer first.": "Filament można przesuwać tylko w dyszy, która jest w użyciu. Najpierw wybierz drugą dyszę na drukarce.",
 "The nozzle is too cold to move filament. Heat it to %@ °C or more first.": "Dysza jest za zimna, żeby przesuwać filament. Najpierw rozgrzej ją do co najmniej %@ °C.",
 "The printer does not tell about this nozzle.": "Drukarka nie podaje informacji o tej dyszy.",
 "This printer cannot heat its chamber.": "Ta drukarka nie ma grzania komory.",
 "The chamber can only be heated while its air is in the heating mode. Choose this mode at the printer.": "Komorę można grzać tylko wtedy, gdy obieg powietrza jest w trybie grzania. Wybierz ten tryb na drukarce.",
 "Choose a temperature from 0 to %@ °C.": "Wybierz temperaturę od 0 do %@ °C.",
 "This printer does not have this fan.": "Ta drukarka nie ma tego wentylatora.",
 "The printer sets this fan by itself at the moment.": "Drukarka sama steruje teraz tym wentylatorem.",
 "%@ mm, stainless steel": "%@ mm, stal nierdzewna",
 "%@ mm, hardened steel": "%@ mm, stal hartowana",
 "%@ mm, tungsten carbide": "%@ mm, węglik wolframu"
```

**Slicing needs much less memory on the Mac. Please measure it on the phone again:** `package.sh`, then `benchmark-device.sh --benchmark slicing`. Nothing changes in the contract or in your code. Your six peaks were 664, 760, 928, 1420, 1225 and 1311 MB. A phone with 4 GB would tell us the most. Look whether the fourth one (3 million moves) still slices: the core reserves addresses for the moves at once, up to 1 GB, and goes on as before if iOS refuses.

**The app is WhaleSlicer now, with the identifier `pl.mgalazka.slicer`, and can go to TestFlight.** Mikołaj chose both and asked for the changes, so I made them in your files: `Project.xcconfig`, `project.yml` (a version for every framework, and that the app has only exempt encryption), a new icon (a whale of printed layers; its source is `ios/App/Design/AppIcon.svg`), and `ios/scripts/app/testflight.sh`.

- **On your devices:** the identifier will belong to Mikołaj's team at Apple, so your team cannot sign it. Put an `APP_BUNDLE_ID` of your own into `Local.xcconfig`. With your team's old one there, the app on your devices keeps its data.
- In the simulators the app starts empty, because it is another app for iOS. The old one (`com.example.slicer`) is still there and can be deleted.
- Before you add encryption that is not the system's, change `ITSAppUsesNonExemptEncryption`.
- Your status file still has the old name and identifier under A0.1.

**Contract version 22: text and SVG on models.** Run `package.sh` again. Your source builds unchanged.

- **Fonts:** CoreText gives the file (`kCTFontURLAttribute`). Open it with `openFont(_:number: 0)` and find the family and the style in `FontInfo.fonts`: that place is the number. Do not count CoreText's own list, which has each weight of a variable font too. Show `FontInfo.missing`, because those characters are left out. Give composed characters (`precomposedStringWithCanonicalMapping`).
- **While a person types or drags,** call `previewEmboss` and cancel the task before. A flat text takes a few milliseconds on a Mac, one that follows the surface 0.02 to 0.5 s.
- **To keep it,** call `emboss` with `.newObject`, `.newPart` or `.part`. The place is the point and the normal of the hit.
- **To change it later,** `embossed` gives all values back, and `ModelPart.emboss` says which parts have them. A project only knows the name of the font, so find it again or ask for another one. `.unsupported` when a text moves means that it needs its font for that.
- **Drawings:** `DrawingInfo.warnings` has sentences for the user about what is left out or looks different. Multiply its width and height by the same number.
- Painting on a text is lost when its shape changes. Please say so in the app.
- `ios/docs/THIRD_PARTY.md`: our font reader (`ios/Core/src/font_file.cpp`) follows the algorithms of stb_truetype by Sean Barrett, which is in the public domain.

**Finding printers in the network** is ready for you in `ios/Printers/Search`. What it needs in your files:

1. `project.yml`: add `- path: Printers/Search` to the sources of `SlicerPrinters`.
2. `Info.plist`: `NSBonjourServices` with `_prusalink._tcp`, `_octoprint._tcp`, `_moonraker._tcp`, `_ultimaker._tcp` and `_http._tcp`. iOS refuses everything else. A test can compare it with `PrinterSearch.bonjourServices`. `NSLocalNetworkUsageDescription` should say that the app finds printers too.
3. `for await now in await PrinterSearch(models: BambuModelNames(contentsOf: url)).results()` gives `now.printers` and `now.problems`. `url` is `bambu-models.json`, which `generate.sh` now makes beside `bambu-errors.json`. The search runs while somebody listens, so stop in the background.
4. Fill the form from the entry a person picks. They still type the access data and confirm the certificate. Filter by the kinds you offer, because UltiMaker is found too. For `.localNetworkDenied` a button to Settings helps; it can appear while the system's question is still open.
5. Translations: add `Search/*.swift` to `printer_sentences()`, and these to `printers.pl.json`:
   - "Printers may be missing here, because the search in the network does not work at the moment." – „Może tu brakować drukarek, bo wyszukiwanie w sieci w tej chwili nie działa.”
   - "Printers of Bambu Lab may be missing here, because the app cannot listen for them at the moment." – „Może tu brakować drukarek Bambu Lab, bo aplikacja w tej chwili nie może ich wykryć.”
   - "This device cannot find printers of Bambu Lab. Add them with the address that the printer shows in its network settings." – „To urządzenie nie może znaleźć drukarek Bambu Lab. Dodaj je, wpisując adres, który drukarka pokazuje w ustawieniach sieci.”
6. To try it in the simulator: `python3 -B ios/Printers/mock/hosts/mock.py octoprint '{"announce": "Workshop"}'` or `ios/Printers/mock/bambu_mock.py --announce --name Workshop --mqtt-port 8883`. Both are seen on this Mac only.

**Contract version 21: calibration prints.** Run `package.sh` and `generate.sh` again: `resources/calib` (3.5 MB) goes into the app too. Your source builds unchanged.

- `calibrations()` lists the kinds with their `fields`, so one screen is enough for all. When a person makes a choice that has `values`, put those into the other fields. Read the list again when the printer or the first filament changes. `problem` says why this printer cannot do a kind.
- While a person types, call `checkCalibration(_:values:)` and show its `problem` and `notes`. Its `values` can differ from what was typed.
- `createCalibration(_:values:)` gives a project to preview, slice and send like any other. Nothing can be added to it, and it does not slice while another printer or first filament is selected.
- Keep `calibration(of:)` as JSON, with the kind and the values, because the print takes longer than the project lives. Later show `reading.text` and `reading.fields`, and give the answers to `calibrationResult(_:reading:)`. It returns the settings to save: show `before` and `value`, select the preset, call `changeSetting`, and offer to save the preset.
- A calibration in a 3MF project is only a model when it is opened again. Make the test again from the kind and the values. The sliced `.gcode.3mf` is complete.

**Contract version 20: several plates**, which you wait for too. Run `package.sh` again. Your source builds unchanged.

- Make one project for each plate, and slice each on its own. `moveObject` and `copyObject` take an object from one to another with everything it has. It stands in the same place there, which can be taken, so call `arrange`.
- Snapshots are for one project. To undo a move, restore both.
- `plateName` and `setPlateName`. `plateSettings`, `changePlateSetting`, `resetPlateSetting` and `plateSettingRules` work like those of an object. `PlateSetting` has the keys. Three are not in `settingDefinitions()`: the plate type, for which you offer the types of the selected printer, and two orders of filaments, which `SettingValue([FilamentOrder])` and `filamentOrders(filaments:)` convert.
- A vase prints well only without supports, for example. When a person switches `spiralMode` on, the desktop app offers to change such settings of the objects. The core only changes the plate.
- `exportProjects` saves all plates in one file, in your order. The source of the pictures also gets the project.
- To open all plates of a file, call `applyFileSettings` once. Then for each plate call `createProject`, `addFile` if it has objects (it fails for an empty one), `takeOver` for each object, and `takeOverPlate`. Show the warnings.
- To compare two presets, compare the `values` of `presetSettings(_:name:)`. Changes that are not saved are not in them.

**UI tests that fail here**, with the app of `e6ecc298ed` (one save button, the control panel), so without your landscape view. Each was repeated up to three times. Our simulators have iOS 27.0 (Xcode 27.3), which may be why some pass on your Mac:

- iPhone, 5 of 102 (22 skipped):
  - `PlateUITests/testAddingShapes` and `AppShellUITests/testAccessibilityAudit`, always: "Dynamic Type font sizes are partially unsupported: 'No Model on the Plate'".
  - `PrinterUITests/testAccessibilityAudit` and `testControllingThePrinter`, always: "Text clipped: '0.4 mm, hardened steel'" in the panel. These are new.
  - `SettingsUITests/testEditingASetting`, now and then, and not the app's fault: the simulator shows its keyboard a moment late, as if it had a hardware one. "Done" then sits above the tabs, moves up with the keyboard, and the test taps where it was. Its recording shows it.
- iPad, 6 of 102 (5 skipped):
  - `testImportingPresets`: "Contrast nearly passed: 'Printer'", `testPartsWithTheirOwnFilament`: "Contrast failed: 'Others'", and `testSettingsOfOneModel`: "Contrast failed: 'Other'", as before.
  - `PlateUITests/testAccessibilityAudit`, `testTheMovesOfALayer` and `PrinterUITests/testControllingThePrinter` failed once with "Dynamic Type font sizes are partially unsupported" and passed in three repeats.
  - `ShortcutUITests/testUndo` passed this time and failed in the repeats, as before: a wait of 60 s ends.

**`Printer.unit` reaches Repetier-Server now**, thank you for the field and for the other two wishes. Without it, or with a name the server does not have, `identify()` fails and its message lists the names. Use that text until a function gives you the list; say so if you want one.

**What is in use is no longer here**: the messages for contract versions 3 to 19, the print hosts, Bambu Lab's printers and their cameras, `mmap` and the first connection of the core are in the history of this file. How to call everything is in `SlicerEngine.swift` and `slicer_core.h`.

**Model files with numbers that are not finite are refused**, which you asked for: `addFile` fails with `.fileError`.

For your information:

- GitHub Actions are switched off for the whole repository since 2027-01-02, as Mikołaj asked: upstream's 27 workflows ran at every push and on a schedule. Nothing checks a push now but the tests on our Macs.
- Summary warnings have "blocking", which means the G-code must not be printed. An installed vendor can have "error".
- Object names keep the file extension ("cube.stl"), as in the desktop app.
- `slicer-cli --list printer|filament|process|settings|definitions` prints the core's JSON documents.
- `sim.sh` works on this Mac now, thank you.
