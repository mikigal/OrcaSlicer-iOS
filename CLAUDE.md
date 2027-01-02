# CLAUDE.md

Native iOS slicer built on OrcaSlicer's C++ engine, iPhone first, iPad second. This repository is a fork of OrcaSlicer. Our work is in `ios/`; everything else is the upstream release tree, currently v2.5.5.

This file overrides [AGENTS.md](AGENTS.md), which is upstream's guide for the desktop app. Read AGENTS.md only when you work on upstream code. Ignore its pull request workflow and the `commit-push-pr` command.

## Before any work

Always pull first: `git pull --rebase --autostash`. Do it at the start of a session and again before every new task, because the other developer pushes to the same branch. If the pull fails, fix that before you change anything.

Then, at the start of a session:

1. Read [ios/docs/PLAN.md](ios/docs/PLAN.md) and both files in `ios/docs/status/`.
2. Find out which lane you work in, **core** or **app**. It is written in `CLAUDE.local.md`. If that file is missing, ask the developer, create it with one line (`Lane: core` or `Lane: app`), and add it to `.git/info/exclude`.

## Rules from the owner

- Commit as you go, in small commits that each build. Never save up one big commit for the end of a stage.
- Push to `main` right after every commit. No feature branches and no pull requests.
- Code, comments, commit messages and documents are always in English, even when the conversation is in Polish. Answer in the language you are addressed in.
- Never add `Co-Authored-By` or any other AI attribution to commits.
- Always ask when you have a question or a suggestion. Do not silently choose product behaviour, scope, or anything that is hard to undo.

## Two developers on one branch

Two people work here at the same time, each through Claude Code. Lanes and the folders they own are in PLAN.md, section 4.

- Edit only your lane's folders. If you need something from the other lane, write it under "Messages" in your own status file and tell your developer.
- The core lane owns `ios/Core/include/slicer_core.h`. One commit changes the contract, its version and `MockEngine` together.
- Before a push: `git pull --rebase --autostash`, then your lane's quick tests. If the push is rejected, pull again and retry.
- Never force-push, rewrite pushed commits, or use `git add -A`. Stage the files you changed by name.
- If `main` is broken, fixing it comes before anything else. If the cause is in the other lane, tell your developer.
- Update your status file when you start and finish a task, in the same commit as the work where possible.
- Never commit generated files: Xcode projects, built libraries, `layout.json`, downloads.

## Architecture rules

- Swift never includes engine headers. Everything goes through the C contract in `slicer_core.h`.
- No C++ exception may cross the contract. Report typed errors, and never fail silently.
- The core has no UI types and must keep building for macOS.
- Slicing runs on `Slic3r::create_thread` (16 MB stack), never on a GCD queue or Swift task.
- Every FFF setting must stay reachable on the iPhone. Settings screens are generated from upstream data, not written by hand.
- Do not save absolute paths: the app's container path can change.
- Passwords, access codes and API keys go in the Keychain, never in presets, logs or fixtures.
- Do not copy code from other iOS ports of OrcaSlicer. Reading them for ideas is fine.

## Upstream code

Each edit outside `ios/` can become a conflict at the next upgrade, so avoid them. Try in this order:

1. Configure it from `ios/CMakeLists.txt`.
2. Put a replacement header in `ios/compat`.
3. Leave a source file out of the target and supply ours.
4. Edit upstream: ask first, keep it minimal, mark it `// IOS:`, and list it with the reason in `ios/docs/UPSTREAM_EDITS.md`.

`CLAUDE.md` is the only file outside `ios/` changed so far. To list all changes since the current release:

```bash
git diff --stat "$(git log -1 --format=%H --grep='^Upstream-release: ')" HEAD -- . ':!ios'
```

Upgrade only to stable release tags and only with the snapshot procedure in PLAN.md, section 7. Never merge or rebase onto `upstream/main` or a release tag directly. New clones need the remote:

```bash
git remote add upstream https://github.com/OrcaSlicer/OrcaSlicer.git
```

```bash
git remote set-url --push upstream DISABLED
```

## Build and test

Add each command here in the commit that makes it work, and only after running it.

Core (needs Xcode and `brew install cmake ninja autoconf automake libtool`). Output goes to `ios/build/`:

```bash
ios/scripts/core/build-deps.sh                    # third-party libraries for macOS, simulator and device; about 25 minutes, once
ios/scripts/core/test.sh                          # build for macOS and run the core's tests; run before every push
ios/scripts/core/build.sh iphonesimulator iphoneos  # build for the other platforms; the first build takes about 10 minutes
ios/scripts/core/compare-simulator.sh             # the same slices on the Mac and in the simulator must give the same G-code
ios/scripts/core/compare-desktop.sh /path/to/OrcaSlicer.app  # the desktop release must give the same toolpaths; run after an upgrade
ios/scripts/core/compare-app.sh                   # the app in the simulator must export the same G-code as the Mac; run after package.sh
ios/scripts/core/package.sh                       # pack the core for the app into ios/build/SlicerCore.xcframework
ios/scripts/core/test-hosts.sh                    # print hosts against mock servers on this Mac; one to two minutes; run after changes in ios/Printers/Hosts
ios/scripts/core/test-printers.sh                 # the clients for printers against mock printers, and a build for the iPhone; about a minute
ios/scripts/core/test-upstream.sh                 # upstream's own test suites with our libraries; about three minutes, the first time ten; run after an upgrade and after changes in ios/deps or ios/compat
ios/scripts/core/record_fixture.py                # record the settings of MockEngine's presets; run after an upgrade or when LiveEngineTests asks for it
```

`slicer-cli` slices a model through the contract. `--set process.layer_height=0.28` changes a setting. Run it without arguments for help:

```bash
ios/build/macosx/core/Core/slicer-cli --resources resources --data /tmp/slicer-data --vendor BBL --printer "Bambu Lab X1 Carbon 0.4 nozzle" --output /tmp/cube.gcode tests/data/20mm_cube.obj
```

App (needs Xcode 26 or newer with an iOS simulator runtime, and `brew install xcodegen`). `build.sh`, `run.sh` and `test.sh` take `--small` for the small iPhone simulator and `--ipad` for the iPad:

```bash
ios/scripts/app/build.sh                          # generate the Xcode project from ios/project.yml and build
ios/scripts/app/run.sh --screenshot out.png       # build, install, launch, save a screenshot; --dark for dark mode
ios/scripts/app/test.sh --quick                   # unit tests; run before every push
ios/scripts/app/test.sh                           # unit and UI tests
ios/scripts/app/screenshots.sh                    # UI tests on all three simulators, screenshots in ios/build/Screenshots; about 90 minutes
ios/scripts/app/test-printer.sh                   # the app's clients against a pretended Bambu Lab printer, OctoPrint and Moonraker on this Mac
ios/scripts/app/sim.sh open                       # show the project simulator in Simulator.app
ios/scripts/app/benchmark-device.sh               # preview speed and memory on a real iPhone; needs its owner's approval, see the script
ios/scripts/app/extract_settings.py --check       # which settings are on which page, and which are missing; run after an upgrade
```

The app links the real core when `ios/build/SlicerCore.xcframework` exists, and has only `MockEngine` otherwise. Run `package.sh` again after every change in `ios/Core`; delete the file to go back to the mock.

A change is done when you have run it, not when it compiles:

- Core: host tests on macOS, plus the G-code comparison if slicing, presets or projects are affected.
- App: unit and UI tests in the simulator. Open the changed screen yourself, take a screenshot and look at it, on a small iPhone too.
- Printers: the mock servers. Never start, stop or heat a real printer unless its owner asks for it in the conversation and is at the printer.
- Memory, GPU and background behaviour: only a real device counts. Until then, say it is untested.

Use a simulator created for this project. Do not boot, change or delete other simulators on the machine.

Fix a bug with a test that fails without the fix. Report failures and skipped checks as they are.

## Licence

The project is AGPLv3 and meant for the App Store; the risk and our duties are in PLAN.md, section 8.

- Ask before adding a dependency. Record its licence, and reject anything closed or incompatible with AGPLv3.
- Never bundle, download or load Bambu Lab's network plugin, and do not work around its authorization.
- Do not use "Orca", "Bambu" or other product names in the app's name, icon or bundle identifier.
- Keep upstream copyright notices.
