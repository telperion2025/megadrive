
This emulator has a complete synthetic boot path, broad unit coverage, and a
timestamped 68000 bus/internal timeline. It is not a hardware-proven
cycle-accurate Mega Drive implementation. Commercial-game compatibility has
not been established. The following limits are explicit so that passing tests
are not mistaken for hardware proof.

## 68000

- The Lisa-derived functional interpreter is retained. A two-word prefetch
  queue feeds opcode and extension fetches. Byte and word bus accesses take
  four clocks, long accesses use two word events, and internal operations have
  separate events in hardware order for the covered instruction paths.
- `LastCycles` preserves Musashi-compatible instruction totals.
  `LastTimelineCycles`, `LastBusCycles`, and `LastInternalCycles` independently
  describe the new timeline. For example, DIVU has data-dependent hardware
  timing while its Musashi compatibility total remains fixed.
- Directed tests check exact event timestamps and ordering for prefetches,
  predecrement, branches, multiplication, shifts, read-modify-write writeback,
  long predecrement writes, division, and exception entry. Two independent
  50,000-vector Musashi runs passed with zero mismatches in registers, flags,
  writes, PCs, and compatibility cycle counts.
- During development, 6,022 comparable non-exception vectors had identical
  bus-event traces and totals to the MIT-licensed go-chip-m68k reference. That
  reference calls its own timing cycle-approximate; this comparison is not
  physical-hardware proof. Its interrupt placement and some DBcc/exception
  sequences are explicitly unvalidated.
- Exception stack order, fault PCs, and partial register updates retain
  Musashi compatibility where the reference differs. Group-0 fault PCs remain
  an approximation. Some odd branch targets are rejected at the following
  instruction boundary, and the reference-only DBcc expired-counter read is
  suppressed for an odd target to preserve established behavior.
- Open-bus transitions, DTACK/wait states, bus arbitration, and every
  undocumented flag or double-fault corner case are not modeled. Exception and
  interrupt timing is therefore less strongly verified than the directed normal
  instruction paths.
- Packed-BCD routines use the Atari ST implementation for valid BCD operands.
  Invalid-BCD behavior retains the Lisa core's established behavior.

## VDP

- FIFO behavior and port access slots are not modeled. Every DMA moves its data
  at once; fill DMA starts on the following data write. Memory DMA then holds the
  68000 for a time based on average access slots per line. Fill and copy DMA take
  no time, and the DMA busy flag is never seen set.
- Rendering is scanline-based: each line starts with 860 cycles of horizontal
  blanking and is drawn whole at cycle 1710. The status register always reports
  an empty FIFO, because writes complete at once. Mid-frame
  register/CRAM changes do not have hardware-exact dot timing, although CPU
  accesses now occur at their event-start timestamps.
- Double-resolution interlace draws both fields every frame instead of
  alternating them, and does not add the extra half line.
- H/V counter readback is approximated from the current line and line cycle.
- Sprite collision and overflow are simplified. Shadow/highlight mode is
  implemented, with approximate output levels.
- Horizontal/vertical scrolling and window edge cases need comparison with
  hardware tests, especially H40, interlace, and invalid register modes.

## Z80 and shared bus

- The Z80, audio, input, and VDP catch up at 68000 event boundaries and at the
  instruction end, rather than only after whole-instruction cycle totals.
- Shared-bus contention, every wait state, and all word-access byte lanes are
  not modeled exactly. Direct Z80 accesses do not recursively generate 68000
  cycle events.
- VDP and sound accesses from the Z80 use the same functional registers but not
  a cycle-exact arbitration model.

## Audio

- FM, PSG, and PCM are scheduled at fixed master-clock intervals and resampled
  to 44.1 kHz stereo.
- The final analog-style filtering and DC blocking used by more detailed
  emulators are not implemented.
- Timer, busy-flag, DAC, and channel edge cases need hardware-oriented tests.

## Cartridges and expansion

- Common Sega and several unlicensed/multi-cart mappers are implemented, but
  every variant and protection mechanism is not verified.
- EEPROM devices, 32X, Mega CD, and other expansion hardware are not implemented.
- ROM loading supports raw binary and SMD files; ZIP and other compressed ROM
  containers are not supported.

## Save states

Version 3 states restore the prefetch queue, CPU timeline, machine CPU-clock
base, functional device state, and deterministic synthetic execution. They use
native records for some devices and are restricted to the same emulator version
and compatible host data layout. They are not intended as a stable
cross-version or cross-architecture format.

## Verification scope

`make check` verifies directed CPU timing, synthetic CPU/VDP output, hardware
registers, DMA, controllers, sound generation, CLI capture, and save-state round
trips. `make smoke-sdl` verifies the frontend with dummy drivers. These tests do
not replace per-game testing, logic-analyzer traces, or hardware A/B comparison.

## Homebrew check

All 61 games in the freely distributed
[retrobrews/md-games](https://github.com/retrobrews/md-games) collection load
and draw a picture, with Start, A and Right pressed at intervals. Pictures were
looked over by eye at one moment each, not compared with hardware or another
emulator, and sound was only checked for being present. The ROMs are not
included here. No commercial game has been tested.
