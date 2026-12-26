# Claude Handover — Sega Mega Drive Emulator

## 1. Current status

Repository: **telperion2025/megadrive**

GitHub: https://github.com/telperion2025/megadrive

- The Free Pascal emulator is implemented and merged into `main`.
- [PR #1](https://github.com/telperion2025/megadrive/pull/1) was merged with merge commit **`59b7fe8`**.
- Important commits:
  - `b15eed3` — 68000 bus/internal timing, event-driven machine scheduling, save-state v2, tests, and documentation.
  - `f0c1ee4` — GitHub Actions CI workflow.
  - `59b7fe8` — merge into `main`.
- The old task branch `vibe/emulator-docs-9a77cd` was retained.
- No emulator source edits were pending when this handover was written. Verify the current repository state before starting new work.
- **No `v0.1.0` tag or GitHub release exists.** Release creation was refused with:

  > Creating GitHub releases is not allowed.

  Do not bypass that refusal or use an alternative route.

## 2. Original requirements

Preserve these requirements when changing the emulator:

- Write the emulator in **Free Pascal**.
- Retain the **Lisa-derived Pascal Motorola 68000 core**.
- Use Atari ST/PaCifiST routines where relevant.
- Use only properly licensed third-party code and retain attribution.
- Do **not** replace the Lisa core with the Go implementation. `go-chip-m68k` was used only as a timing reference.

## 3. Architecture

### 68000 core

`src/m68k.pas` contains:

- The Lisa-derived functional interpreter.
- A two-word prefetch queue:
  - `FPrefetchIRQ`
  - `FPrefetchIRC`
  - `FPrefetchAU`
- Four-clock byte/word bus events; long accesses use two word events.
- Separate internal-clock events for covered instruction paths.
- Timed branches, exceptions, stack accesses, multiply/divide, shifts, and read-modify-write writeback.
- `TM68kCycleEvent` fields:
  - `StartCycle`
  - `Cycles`
  - `BusAccess`
  - `Address`
  - `Size`
  - `IsWrite`
  - `IsProgram`

**Important:** external users changing the PC or opcode memory must call `SetPC(Address)`, not assign `PC` directly. Direct assignment can leave the prefetch queue stale.

### Timing counters

Do not conflate these:

- `LastCycles` preserves Musashi-compatible instruction totals.
- `LastTimelineCycles` reports the independent hardware-oriented timeline.
- `LastBusCycles` and `LastInternalCycles` break down that timeline.
- `LastTimingDelta` is the difference between timeline and compatibility totals.

For example, DIVU has data-dependent timeline timing while its Musashi compatibility total remains fixed. Do not “fix” this by adding an end-of-instruction residual adjustment.

### Machine scheduler

`src/machine.pas` advances hardware from CPU events rather than whole-instruction totals:

- Before a device access, hardware catches up to the event’s start timestamp.
- The target is based on `FCPUBaseTime + Event.StartCycle * 7`.
- Hardware catches up through the final event at instruction end.
- Direct Z80 and VDP DMA helpers do not recursively emit CPU events.
- Halted CPUs and `ResetMainCPU` have explicit clock-base handling.

### Save states

`STATE_VERSION` is **2**. States include:

- Prefetch queue and timeline counters.
- Machine CPU clock base.
- Functional cartridge, mapper, VDP, audio, input, and CPU state.

Some device records use native host layout. States are intended for the same emulator version and compatible host architecture.

## 4. Important files

- `src/m68k.pas` — Lisa-derived 68000 core and timing model.
- `src/cycles68k.inc` — Musashi-derived compatibility timing tables.
- `src/machine.pas` — memory map and event-driven scheduler.
- `src/savestate.pas` — versioned state streams.
- `src/vdp.pas` — VDP ports, DMA, timing, and rendering.
- `src/MD.Z80.pas` — Z80 core.
- `tests/cpuexc.pas` — directed exception tests.
- `tests/cputiming.pas` — exact bus-event timestamp/order tests.
- `tests/cpuvec.pas` — Musashi differential runner with `timeline` and `trace` modes.
- `tests/runtests.pas` — hardware, machine-clock, and save-state tests.
- `.github/workflows/ci.yml` — push/pull-request CI.
- `docs/ACCURACY.md` — authoritative limitations and verification scope.
- `NOTICE` and `third_party/licenses/` — licensing and attribution.

## 5. Verification performed

At the emulator handover point:

- `cpuexc`: **190 checks passed**.
- `cputiming`: **71 checks passed**.
- `runtests`: **80,051 checks passed**.
- Clean headless and SDL smoke tests passed.
- Musashi differential runs:
  - 50,000 normal vectors: zero failures, 62 documented skips.
  - 50,000 exception vectors: zero failures, 254 documented skips.
- 6,022 comparable non-exception bus traces matched the `go-chip-m68k` reference.
- [Main CI](https://github.com/telperion2025/megadrive/actions/runs/51955241379) passed every step.

Useful commands:

```sh
git status --short --branch
make clean
make check
make build/cpuvec
make smoke-sdl
```

The external Musashi corpora and reference repositories were development artifacts under `/tmp`, not durable repository fixtures. Do not assume they still exist. CI builds `cpuvec` but does not run those external corpora.

## 6. Compatibility decisions and limitations

Do not claim unrestricted hardware cycle accuracy.

- Exception stack order, fault PCs, and partial register updates retain Musashi compatibility where the Go reference differs.
- Group-0 fault PCs remain approximate.
- Some odd branch targets fault at the following instruction boundary.
- The reference-only DBcc expired-counter read is suppressed for odd targets to preserve established behavior.
- `go-chip-m68k` describes its own timing as cycle-approximate; some interrupt and exception sequences are unvalidated.
- Open-bus behavior, DTACK/wait states, and bus arbitration are incomplete.
- VDP DMA bandwidth and CPU stalls are not cycle-exact; several DMA forms complete immediately.
- Z80/shared-bus arbitration is approximate.
- Interlace, sprite behavior, and some VDP edge cases remain simplified.
- Commercial-game compatibility has not been established.

See `docs/ACCURACY.md` before making accuracy claims.

## 7. Licensing

Original integration code is Apache-2.0. Reused components retain their own licenses, including Lisa, Musashi, go-chip-m68k, PaCifiST, RetroMul, RetroTuneFPC, and trueLMAO.

When adapting more reference code:

- Confirm the license first.
- Add the complete license under `third_party/licenses/`.
- Update `NOTICE` with source, copyright, reused files, and modifications.
- Do not use Genesis Plus GX’s non-commercial code or repositories without clear licensing.

## 8. Recommended next work

1. Validate exception/interrupt timing and odd-target behavior against hardware traces.
2. Improve group-0 exception PC modeling without breaking the differential suites.
3. Add VDP FIFO timing, DMA bandwidth, CPU stalls, and shared-bus arbitration.
4. Test representative commercial games and record concrete failures.
5. Integrate reproducible Musashi vector generation into CI if desired.
6. Address the non-blocking `actions/checkout@v4` Node.js deprecation annotation after verifying the appropriate newer Action version.
7. Create `v0.1.0` only when release creation is explicitly available; the previous session was refused.

For new changes, inspect `git status`, create the task branch required by the current session, run focused tests before the full suite, and open a new PR rather than modifying the merged PR.
