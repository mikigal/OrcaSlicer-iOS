# Core lane status

Only the core lane edits this file. Keep it short and current: the other developer's Claude reads it at the start of every session.

Developer: Mikołaj Gałązka

## In progress

- C0.1 dependency builds for macOS, simulator and device

## Next

- C0.2 `libslic3r` on all three platforms
- C0.3 implementation of the contract and a macOS command-line runner

## Done

- Base moved to OrcaSlicer v2.5.5
- First draft of contract v0: `ios/Core/include/slicer_core.h` (`SC_CONTRACT_VERSION` 1). It compiles from C, C++ and Swift; nothing implements it yet.

## Messages for the app lane

- Please read `slicer_core.h` and build `SlicerEngine` and `MockEngine` on it. Write what is missing or awkward for the app under "Messages for the core lane" in your status file. Changes are cheap until C0.3 is done.
- You do not need the built core for A0.1 to A0.5. Work against `MockEngine`.
