# Project plan: OrcaSlicer engine on iOS

A native iPhone and iPad slicer built on OrcaSlicer's C++ engine. This file holds the decisions, the architecture and the order of work. Progress is in [status/core.md](status/core.md) and [status/app.md](status/app.md). Working rules are in [CLAUDE.md](../../CLAUDE.md).

## 1. Decisions

Made by the project owner on 2027-01-01.

| Topic | Decision |
|---|---|
| Base | Upstream stable releases only, starting at v2.5.5. Upstream `main` is not followed. |
| Devices | iPhone first, iPad second. |
| Minimum system | iOS 26. |
| First release | FFF (filament) printing only, no SLA (resin). |
| Not included | CAD Design tab, Python plugins, post-processing scripts. |
| Settings | Every setting is available on the iPhone from the start, including advanced editing. |
| Printers | Everything OrcaSlicer supports. Bambu Lab is mandatory. |
| Bambu Lab | Our own LAN client for printers in Developer Mode. In parallel, ask Bambu Lab about an official integration. |
| Code | Our own bridge, renderer and interface. Existing iOS ports are read for ideas; their code is not copied. |
| Distribution | App Store as WhaleSlicer (`pl.mgalazka.slicer`), accepting the licence risk in section 8. |
| Team | Two developers, both working through Claude Code, both pushing to `main`. |

## 2. What the analysis found

Checked by running something. The upgrade test used v2.5.5; the other checks used the 2.6.0-dev tree and need repeating on v2.5.5 as part of M0.

- **Upgrades.** Merging the next major line into v2.5.5 the usual way gives 250 conflicts with no changes of ours, because upstream release branches diverge from `main`. Merging it as a snapshot (section 7) gives conflicts only in files we edited. An existing port that edits 12 upstream build and source files got conflicts in 9 of them.
- **Engine build.** `src/libslic3r/CMakeLists.txt` configures for the iOS simulator from a separate top-level project with CAD off. This used stub packages. The engine itself has not been compiled for iOS yet.
- **Bundled libraries.** clipper2, mcut, qhull, miniz, glu-libtess, md4c and others build for device and simulator.
- **libvgcode** (upstream's toolpath library) compiles and links for iOS in its OpenGL ES mode with a small header shim. Whether it renders correctly is not verified.
- **Settings layout.** A prototype script recovered 17 pages, 101 groups and 615 settings from upstream's `Tab.cpp`.

Read in the code:

- `src/libslic3r` has no GUI dependency. `src/slic3r/GUI` is tied to wxWidgets and is not portable, apart from selected files.
- v2.5.5 always looks for OpenVDB in the root CMake project, but only SLA hollowing uses it. It has no MCP server, so desktop automation through MCP is not available on this base.
- All Bambu Lab traffic, LAN included, goes through a closed library loaded at run time. iOS does not allow that.
- Most other print hosts are plain HTTP clients over `Http.cpp` and look reusable with a few replacement headers. Not compiled yet.

Two public ports show that the approach works, by their authors' accounts: [OrcaSlicer-for-iPad](https://github.com/JoeBobtx/OrcaSlicer-for-iPad) and [OrcaPad](https://github.com/iSteeb/OrcaPad). Both target the iPad, and neither prints to Bambu Lab printers.

## 3. Architecture

```
ios/App        SwiftUI screens, UIKit canvas host                Swift
ios/Renderer   plate scene and toolpath preview                  Swift, Metal
ios/Engine     SlicerEngine protocol, live and mock versions     Swift
---------------- contract: ios/Core/include/slicer_core.h -------------------
ios/Core       projects, presets, slicing jobs, preview data     C++
ios/Printers   print hosts, Bambu LAN client, discovery          C++, some Swift
ios/compat     replacement headers for iOS and wxWidgets
ios/deps       third-party libraries for each platform
src/libslic3r  OrcaSlicer's engine, unchanged                    upstream
```

**The contract** is a C API: opaque handles, plain structs for bulk data, JSON for presets and option metadata.

- No C++ exception crosses it; every call returns a typed error.
- It has no UI types, so the core also builds for macOS, where tests run fast.
- Long work runs as jobs with progress and cancel.
- Swift wraps it in an actor behind `SlicerEngine`. `MockEngine` implements the same protocol, so the app lane never waits for the core.

**Core**

- Slicing runs on `Slic3r::create_thread`, which gives the 16 MB stack upstream relies on. Never on a GCD queue or a Swift task.
- Upstream logic that lives in the GUI has to be rebuilt in the core: config assembly before slicing (`Plater`), plate origins and overrides (`PartPlate`, `BackgroundSlicingProcess`). G-code comparison with the desktop app guards it.

**Settings on the iPhone**

- A build script turns upstream's `Tab.cpp` into `layout.json` (pages, groups, lines). Labels, tooltips, units, limits and enum values come from `print_config_def`.
- Rules for which settings are enabled come from upstream's `ConfigManipulation.cpp`, compiled unchanged against small wxWidgets stand-ins. If that fails, port it by hand with a test that detects upstream changes.
- A coverage test fails when an FFF setting has no place in the interface. Settings without a known place go to an "Other" page, so an upgrade never hides one.
- The screens offer search, Simple/Advanced/Expert modes, changed-value markers, reset to preset, and per-object overrides.

**Renderer**

- Metal for the plate and the preview. OpenGL ES has been deprecated since iOS 12, and the ES shaders in libvgcode read positions at low precision, which a real iPhone may turn into visible errors.
- The preview uses libvgcode's data model where it can run without OpenGL. Spike A0.3 decides how much of it is usable.
- Preview memory needs a budget: upstream's structures take 108 bytes per G-code move and 84 bytes per preview vertex, so 10 million moves need about 2 GB if both are kept. The core must hand over compact buffers and release the originals.

**Left out**

- CAD Design tab, Python plugins, post-processing scripts, the desktop updater, serial and USB.
- SLA printing, in the first release.
- Presets that depend on a missing feature show a warning.

## 4. Two lanes

Each lane has one developer. A lane edits only its own folders, which is what keeps direct pushes to `main` safe.

| | Core lane | App lane |
|---|---|---|
| Owns | `ios/deps`, `ios/compat`, `ios/Core`, `ios/Printers`, `ios/scripts/core`, upstream upgrades | `ios/App`, `ios/Renderer`, `ios/Engine`, `ios/project.yml`, `ios/scripts/app` |
| Status file | `status/core.md` | `status/app.md` |
| Tests | host tests, G-code comparison, mock printers | unit tests, UI tests, screenshots |

Shared files:

- **`slicer_core.h`** belongs to the core lane. The app lane asks for changes in its status file. A contract change is one commit that also updates `MockEngine` and the contract version, so `main` always builds.
- **`PLAN.md`** and **`CLAUDE.md`**: small separate commits, pulled right before editing.

Generated files (Xcode project, `layout.json`, built libraries) are never committed.

## 5. Milestones

Work in order within a lane. A milestone is done when its exit check passes, not when its tasks are ticked.

### M0: Foundations and risk checks

First, both lanes agree on contract v0: load a model, choose presets, slice, read progress, get preview buffers, export G-code.

| Task | Result |
|---|---|
| C0.1 | `ios/CMakeLists.txt`, toolchains and dependency builds for macOS, simulator and device. Reuses upstream recipes; own recipes for GMP and MPFR. |
| C0.2 | `libslic3r` builds for all three platforms with CAD and SLA hollowing (OpenVDB) left out. Every unavoidable upstream edit is listed in `UPSTREAM_EDITS.md`. |
| C0.3 | Contract v0 and a macOS command-line runner that turns an STL and presets into G-code. |
| C0.4 | The same slice runs in the simulator and on a real iPhone, with peak memory and time logged. |
| C0.5 | Bambu LAN check on a real printer in Developer Mode: read status and upload a file. Starting a print needs its owner at the printer. |
| A0.1 | Xcode project from `project.yml`, app shell, scripts to build, run and test on a dedicated simulator. |
| A0.2 | `SlicerEngine`, `MockEngine` and recorded fixtures. |
| A0.3 | Metal toolpath test with 1, 5 and 10 million segments on a real iPhone: frame rate and memory. |
| A0.4 | Settings layout extractor with a coverage report, and the first generated settings page. |
| A0.5 | UI test harness with accessibility identifiers and screenshots. |

**Exit check:** our G-code for the reference models matches the desktop app on macOS, and one slice completes on a real iPhone. If TBB, CGAL or memory blocks this, stop and revisit the plan with the owner.

### M1: First complete path on the iPhone

- Core: import STL, 3MF, OBJ and STEP; printer, filament and process presets with compatibility rules; validation messages; G-code and 3MF export with thumbnails.
- App: open from Files, one plate, move/rotate/scale, preset pickers, slice with progress and cancel, preview with layer slider, share sheet.

**Exit check:** a UI test on the simulator goes from STL to exported G-code, and that file equals the one from the macOS runner.

### M2: Every setting

- Core: read, change, reset, save and compare presets; dependency rules; per-object and per-plate overrides; user preset import and export.
- App: all printer, filament and process pages on the iPhone, search, modes, multi-value fields, G-code editors, unsaved-changes handling, first-run printer selection.

**Exit check:** the coverage test finds every FFF setting, and projects saved on the phone open in desktop OrcaSlicer 2.5.5 with the same values.

### M3: Printers, Bambu Lab first

- Bambu LAN client: pairing by address and access code, upload, start with AMS mapping, status, pause, resume, stop, camera.
- All upstream hosts built from upstream sources (section 6), typed addresses, connection test, credentials in the Keychain.
- App: printer list, send dialog, device screen, the printer's own web page where one exists.

**Exit check:** automated uploads to mock servers pass for every host, and a real print has been sent to a Bambu Lab printer and to each other printer the team owns.

### M4: Plate tools

Several plates, arrange, orient, cut, support and seam painting, multi-material painting, height ranges, modifiers, text and SVG, measure, simplify, undo and redo.

**Exit check:** each tool has a UI test, and its result survives a round trip through the desktop app.

### M5: iPad and the rest

iPad layout, pointer, keyboard and Pencil; calibration prints; printer discovery; live Klipper status; Orca Cloud and profile updates if their owner agrees; translations from upstream's catalogs.

### M6: App Store release

Licence work from section 8, privacy labels, store page, TestFlight round, performance and memory pass on the oldest supported iPhone.

### After each upstream release

The core lane runs the upgrade in section 7 as a task of its own, never mixed with feature work.

## 6. Printers

**Bambu Lab**

- In January 2025 Bambu Lab [described Developer Mode](https://blog.bambulab.com/updates-and-third-party-integration-with-bambu-connect/): it leaves MQTT, live stream and FTP open on the local network, is switched on at the printer, and comes without support. The post names the X1, P1, A1 and A1 mini. Newer models and current firmware need checking on a printer.
- Secondary sources say Developer Mode needs LAN Only mode, which disconnects the cloud and Bambu Handy. The app must explain this before asking anyone to enable it.
- [Community notes](https://github.com/Doridian/OpenBambuAPI) document MQTT over TLS on port 8883, FTPS on port 990, and model-dependent camera streams. They are unofficial: confirm each message on a real printer.
- Without Developer Mode the app exports `.gcode.3mf` only. We do not work around Bambu Lab's authorization, and we never bundle or load its network plugin.
- The owner writes to devpartner@bambulab.com about an official route. Claude can draft the message.

**Other hosts in v2.5.5:** Moonraker, OctoPrint, PrusaLink, PrusaConnect, Duet, Creality Print, Elegoo, Flashforge, UltiMaker, Repetier, MKS, ESP3D, FlashAir, AstroBox, Obico, SimplyPrint, 3DPrinterOS. Compile upstream's classes unchanged where possible. The last three also need a login screen of ours.

**iOS limits to design for**

- Local network permission prompt on first contact with a printer.
- Discovery by multicast or broadcast needs an entitlement from Apple, so a typed address always works.
- An upload can stop when the app goes to the background. Ask for extra time and tell the user.
- Certificates: trust a printer's self-signed certificate only after the user confirms it, then remember it. Upstream's `Http.cpp` skips verification by default; ours must not.

## 7. Upstream upgrades

Upstream fixes reach release branches as separate commits, so a plain merge of a release tag conflicts with the same work on `main`. We merge a snapshot instead: a commit with the release's exact tree whose first parent is the previous snapshot. Git then compares release with release, and only files we changed can conflict.

```bash
git fetch --no-tags upstream refs/tags/vX.Y.Z:refs/tags/vX.Y.Z
PREV=$(git log -1 --format=%H --grep='^Upstream-release: ')
SNAP=$(git commit-tree 'vX.Y.Z^{tree}' -p "$PREV" -p 'vX.Y.Z^{commit}' -m "Upstream snapshot vX.Y.Z" -m "Upstream-release: vX.Y.Z")
git merge --no-ff "$SNAP"
```

Before pushing an upgrade:

1. Review what changed in the files we compile or parse: `deps/`, `src/libslic3r/CMakeLists.txt`, `Tab.cpp`, `ConfigManipulation.cpp`, `src/slic3r/Utils`, `Plater::priv::update_background_process`, `PartPlate`.
2. Build all three platforms and run all tests.
3. Rebuild the desktop reference G-code for the new version and compare.
4. Review new settings reported by the layout extractor.

After pushing it, switch off the workflows that are new in the release. Only ours may run here; upstream's would act on pull requests and issues:

```bash
gh workflow list -R mikigal/OrcaSlicer-iOS --json id,path --jq '.[] | select(.path != ".github/workflows/ios-testflight.yml") | .id' | xargs -n1 gh workflow disable -R mikigal/OrcaSlicer-iOS
```

## 8. App Store and licence

This is an engineering summary, not legal advice.

- **A new name is not enough.** It settles trademarks and Apple's rules on using other products' names. It does not change the licence.
- **The conflict:** AGPLv3 section 10 forbids adding restrictions for recipients, and section 12 says not to distribute if you cannot meet both sets of terms. The Free Software Foundation [argued in 2010](https://www.fsf.org/blogs/licensing/more-about-the-app-store-gpl-enforcement) that Apple's usage rules are such restrictions. Apple's standard licence has since gained an exception for open-source components, but it does not clearly cover redistribution.
- **Who could fix it:** only the copyright holders, by granting an extra permission. That means Slic3r, PrusaSlicer, Bambu Studio and OrcaSlicer contributors plus GPL libraries such as CGAL and mcut. We do not expect to get it.
- **Accepted risk:** a holder can complain and Apple can remove the app, as happened with VLC in 2011. Consult a lawyer before M6. Alternative distribution in the EU is the fallback.

What we do to comply as far as we can:

- Publish the complete source for every released build, tagged, with build instructions.
- Show the licence, credits, changes and source link inside the app.
- Keep the app free of added restrictions: no DRM of ours, no closed components, no locked features.
- Keep an inventory of third-party licences, checked when a dependency is added.
- Respond to a rights holder's notice at once; AGPLv3 section 8 allows a violation to be cured.
- Do not use "Orca", "Bambu" or other product names in our name or icon.

## 9. Testing without a person

| Level | What it proves | Runs on |
|---|---|---|
| Core tests (Catch2) | contract, presets, projects, error handling | macOS |
| Upstream suites `libslic3r`, `fff_print`, `libnest2d` | our dependency builds behave like upstream's | macOS |
| G-code comparison | same model and settings give the same G-code as desktop 2.5.5, ignoring timestamps and version lines | macOS |
| Mock printers | uploads, wrong password, timeouts, dropped connections; hash of the received file. Includes a Bambu mock with MQTT and FTPS | macOS, simulator |
| Swift unit tests | view models against `MockEngine` | simulator |
| UI tests (XCUITest) | whole flows by accessibility identifier, with screenshots | simulator |
| Render tests | offscreen Metal images against references, with a tolerance | simulator |
| Claude in the simulator | layout, touch targets, dark mode, large text; looked at, not assumed | simulator |
| Device checklist | memory, GPU, heat, local network prompt, background behaviour | real iPhone |

Test hooks:

- Debug builds accept launch arguments that open a fixture, a screen or a mock printer directly. Release builds do not contain them.
- Every control has a stable accessibility identifier, which also helps VoiceOver.
- Each developer uses a simulator created for this project and never touches others on the machine.

The simulator cannot show real memory limits, GPU precision or speed. Anything that depends on them stays open until it has run on a device.

## 10. Main risks

| Risk | Answer |
|---|---|
| A dependency does not build for iOS (TBB, GMP/MPFR, OCCT) | C0.1 tests this first |
| iOS ends the app during large slices | Measure in C0.4; compact preview buffers; increased-memory entitlement; a clear message instead of a crash |
| Our copy of the desktop's plate and config logic drifts | G-code comparison on every core change |
| The settings extractor breaks on an upgrade | Coverage test and the "Other" page |
| Bambu Lab changes or removes Developer Mode | Isolated client, export fallback, contact with Bambu Lab |
| Removal from the App Store | Section 8 |
| Two lanes block each other | Mock engine, folder ownership, additive contract changes |

## 11. Assumptions and open questions

Used until the owner says otherwise: the interface is in English first, and other languages follow in M5.

Needed from the owner:

| Question | Needed for |
|---|---|
| Which real iPhones and which Bambu Lab models can be used for tests? | C0.4, C0.5, A0.3 |
| Do both authors agree to add an App Store permission to the code in `ios/`? It covers only our own code, and it is easiest before outside contributions arrive. | M1 |
| May the app use Orca Cloud and the profile update service? Ask the OrcaSlicer team. | M5 |
