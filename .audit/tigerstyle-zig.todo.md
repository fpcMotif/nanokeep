# Todo: TigerStyle audit and adaptation for nanokeep

- [x] Read the Principles section of the `poteto-mode` skill
- [x] Phase A: Frame
- [x] Phase B: Design the workflow
- [x] Phase C: Run the loop
  - [x] Unit 1: Fix `src/tests.zig` `plutilString` to use `run.capture` so the baseline test suite passes 88/88
  - [x] Unit 2: Harden `src/run.zig`, `src/dir.zig`, `src/plist.zig`, and `src/worktree.zig` (bounded loops, iterative traversal, `*const` parameters, comptime layout and runtime assertions)
  - [x] Unit 3: Harden `src/walk.zig`, `src/cleaner.zig`, `src/apps.zig`, and `src/usage.zig` (bounded loops, iterative listing, `*const` parameters, comptime layout and runtime assertions)
  - [x] Unit 4: Harden `src/procs.zig`, `src/iokit.zig`, `src/metrics.zig`, `src/machine.zig`, `src/fuzzy.zig`, `src/groups.zig`, and `src/measure.zig` (bounded loops, reusable net buffer, `*const` parameters, comptime layout and runtime assertions)
  - [x] Unit 5: Harden `src/app.zig`, `src/main.zig`, `src/fda.zig`, `src/bench.zig`, and `src/view*.zig` (in-place `App.initInPlace`, non-termination assertion, bounded loops, <=70-line functions, `*const` parameters, assertions)
- [x] Phase D: Keep the audit trail
- [x] Phase E: Verify and hand back
