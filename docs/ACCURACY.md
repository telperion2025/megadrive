# Accuracy and compatibility limits

This emulator has a complete synthetic boot path and broad unit coverage, but
it is not a cycle-accurate Mega Drive implementation. Commercial-game
compatibility has not been established. The following limits are explicit so
that passing tests are not mistaken for hardware proof.

## 68000

- Instructions execute at instruction granularity rather than modeling every
  bus cycle, prefetch, and open-bus transition.
- Directed exceptions and 100,000 random Musashi vectors passed with zero
  mismatches. Undefined behavior, double-fault corner cases, and undocumented
  flag behavior can still differ from a physical 68000.
- Packed-BCD routines use the Atari ST implementation for valid BCD operands.
  Invalid-BCD behavior retains the Lisa core's established behavior.

## VDP

- FIFO behavior, port access slots, DMA bandwidth, and CPU stalls are not
  cycle-exact. Memory and copy DMA complete immediately; fill DMA starts on the
  following data write.
- Rendering is scanline-based, with events at cycles 860 and 1710. Mid-frame
  register/CRAM changes do not have hardware-exact dot timing.
- Interlace currently duplicates lines instead of reproducing interlace field
  behavior and exact vertical timing.
- H/V counter readback is approximated from the current line and line cycle.
- Plane/window/sprite priority, sprite collision, and sprite overflow are
  simplified. Shadow/highlight mode is not implemented.
- Horizontal/vertical scrolling and window edge cases need comparison with
  hardware tests, especially H40, interlace, and invalid register modes.

## Z80 and shared bus

- Z80 instructions are synchronized to master time after 68000 instructions.
- Shared-bus contention, every wait state, and all word-access byte lanes are
  not modeled exactly.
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

States restore functional device state and deterministic synthetic execution.
They use native records for some devices and are restricted to the same
emulator version and compatible host data layout. They are not intended as a
stable cross-version or cross-architecture format.

## Verification scope

`make check` verifies synthetic CPU/VDP output, hardware registers, DMA,
controllers, sound generation, CLI capture, and save-state round trips.
`make smoke-sdl` verifies the frontend with dummy drivers. These tests do not
replace per-game testing, logic-analyzer traces, or hardware A/B comparison.
