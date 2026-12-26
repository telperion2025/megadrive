# Architecture

## Machine scheduler

`TMegadriveMachine` owns the cartridge, mapper, 68000, Z80, VDP, audio,
controllers, 64 KiB work RAM, and 8 KiB Z80 RAM. Emulation advances from 68000
cycle events rather than charging a whole instruction at its end:

1. The CPU hook delivers pending VDP interrupts when the current mask allows.
2. Each bus or internal event carries a start timestamp and duration. Before a
   device access, the machine catches up to that event's start time.
3. The VDP advances at seven master clocks per 68000 clock. The Z80 catches up
   using 15 master clocks per Z80 cycle unless reset or bus requested.
4. Audio, controller timeouts, and Z80 interrupt transitions catch up to the
   same master time. Direct Z80 and VDP DMA bus helpers do not recursively
   emit 68000 events.
5. At the instruction boundary, the machine catches up through the final event.

NTSC uses a 53,693,175 Hz master clock and 262 lines. PAL uses 53,203,424 Hz
and 313 lines. A VDP line is 3,420 master clocks. The current frame targets
are therefore integer master-clock intervals rather than wall-clock timers.

## Address map

| 68000 address | Device |
| --- | --- |
| `000000-3FFFFF` | Cartridge/mapper ROM and detected SRAM |
| `400000-9FFFFF` | Special mapper windows where applicable; otherwise open bus |
| `A00000-A0FFFF` | Z80 RAM, YM2612, bank register, and VDP access when bus granted |
| `A10000-A1001E` | Version register and controller I/O |
| `A11100` | Z80 bus request (`$0100` requests, `$0000` releases) |
| `A11200` | Z80 and YM2612 reset (`$0000` asserts, `$0100` releases) |
| `A130F1` | Cartridge SRAM control: bit 0 maps it over ROM, bit 1 protects it |
| `C00000-C0001F` | VDP data/control/HV ports and PSG, with hardware mirroring |
| `E00000-FFFFFF` | 64 KiB work RAM, mirrored |

The mapper can override normal cartridge reads and writes. Cartridge SRAM uses
the header's `RA` range and byte stride. Mapper-backed battery RAM has its own
state and save-file handling.

## CPU cores

The 68000 is the Lisa project's MIT-licensed Pascal interpreter. It models
24-bit addresses, supervisor/user stack pointers, exceptions, trace, stop/halt,
and instruction timing. A two-word prefetch queue (`IRQ`, `IRC`, and `AU`)
feeds opcode and extension fetches. Bus accesses emit four-clock events with
address, width, direction, and program/data space; long accesses emit two word
events. Internal operations emit separate timestamped events in hardware order.

`cycles68k.inc` contains Musashi-derived base tables and `LastCycles` retains
those compatible instruction totals. The independent `LastTimelineCycles`,
`LastBusCycles`, and `LastInternalCycles` describe the event timeline, including
data-dependent divide, multiply, and shift timing. Timing algorithms adapted
from go-chip-m68k retain its MIT notice. `m68k_bcd.pas` supplies the Atari
ST/PaCifiST packed-BCD implementation for valid BCD operands.

The Z80 is the RetroTuneFPC/RetroMul core. Callback functions connect it to Z80
RAM, sound, VDP ports, and the banked 68000 bus. Bus request and reset are
controlled through the standard I/O addresses.

## VDP

The VDP owns 64 KiB VRAM, 64 words CRAM, and 64 words VSRAM. Control writes
select the address and access code; data reads use a prefetch buffer. Register
15 controls address increments. DMA register decoding supports:

- Register 23 bit 7 clear: memory-to-VRAM DMA, counted in words
- Bit 7 set and bit 6 clear: fill DMA, counted in bytes
- Bits 7 and 6 set: VRAM copy DMA, counted in bytes

Horizontal blanking covers master cycles 0-859 of each line, the line is drawn
at cycle 1710, and the horizontal interrupt counter runs at the end of each
displayed line. The renderer
resolves plane A/B, window, and sprite metadata into a 32-bit ARGB frame buffer.
H32/H40 and 224/240-line modes are supported. Vertical and horizontal interrupt
pending state is held until acknowledged by the machine.

## Audio

The mixer advances at the shared master clock. FM events occur every 1,008
master clocks, PSG events every 240, and PCM output is resampled to 44,100 Hz.
The resulting signed 16-bit stereo samples can be queued to SDL2, saved as WAV,
or included in a save state. `TMegadriveWAVRecorder` streams all captured frames
and finalizes the RIFF sizes on close.

## Input

`TMDInput` tracks button state, TH direction, six-button strobe count, and the
controller timeout in master clocks. I/O direction/data registers determine
whether reads come from the pad or the programmed I/O value.

## Save states

`TStateIO` provides tagged, versioned streams. Each device serializes its own
state in both directions. The machine header contains `MDSTATE`, a version, ROM
size, and an FNV-1a 64-bit ROM fingerprint. Version 3 sections cover the
machine's CPU clock base, CPU prefetch queue and timeline counters, cartridge,
mapper, VDP, audio, and input. Callbacks and object pointers are not serialized;
they remain attached to the running machine.

Some highly regular device records are stored in their native host layout.
States are therefore intentionally restricted to the same emulator version and
compatible host architecture.

## Frontend

The CLI owns the run loop and capture files. `TMDFrontend` creates the SDL
window, renderer, streaming texture, and optional queued-audio device. SDL2 is
bound through `dynlibs` only when windowed mode is constructed. The renderer
uses nearest-neighbor scaling and aspect-ratio letterboxing. Frame pacing uses
SDL ticks and delay when presentation does not already block for vsync.

## Tests

- `tests/cpuexc.pas`: directed interrupt, exception, and address-wrap checks
- `tests/cpuvec.pas`: Musashi binary-vector differential runner, with optional
  timeline and bus-event trace modes
- `tests/cputiming.pas`: directed exact timestamp and bus-order checks
- `tests/runtests.pas`: BCD, ROM/SMD, SRAM, mapper, VDP, DMA, rendering, input,
  Z80, audio, machine boot, and deterministic save-state tests
- `tests/bootrom.pas`: shared synthetic 68000/VDP boot program
- `tests/mkbootrom.pas`: writes that program for CLI smoke tests
- `make smoke`: headless capture and state reload
- `make smoke-sdl`: SDL dummy-driver window, renderer, and audio path
