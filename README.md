# Mega Drive Pascal

A Sega Mega Drive/Genesis emulator written in Free Pascal. It includes a
Motorola 68000 core derived from the Lisa emulator, a Z80 core, VDP rendering
and DMA, cartridge mappers, two-controller input, YM2612/SN76489 audio, save
states, a headless runner, and a dynamically loaded SDL2 frontend.

The emulator is verified with synthetic hardware tests, directed bus-timing
checks, and 100,000 random Musashi CPU vectors. The 68000 has timestamped
bus/internal events and a two-word prefetch queue; hardware advances at those
event boundaries. The complete machine is not hardware-proven cycle-accurate,
and commercial-game compatibility has not been established. See
[docs/ACCURACY.md](docs/ACCURACY.md).

## Features

- 68000 instructions, exceptions, interrupt masks, and cycle counting
- Two-word 68000 prefetch queue with four-clock bus events and internal-clock timing
- Event-driven VDP, Z80, audio, and controller synchronization
- Z80 execution with 68000 bus request/reset and banked cartridge access
- H32/H40, 224/240-line NTSC/PAL VDP modes
- Plane A/B, window, sprites, scrolling, shadow/highlight, CRAM/VSRAM, and
  memory/fill/copy DMA
- Standard three-button and sequenced six-button controllers
- YM2612 FM and SN76489 PSG mixed to 44.1 kHz stereo PCM
- Sega, ExtendedSSF, Realtec, Radica, SF001/SF002/SF004, SegaNet, and multi-cart mappers
- Binary ROM and SMD deinterleaving, battery RAM, and ROM-checked save states
- Headless PPM/WAV capture and an SDL2 window with keyboard and queued audio

No game ROMs or BIOS images are included.

## Build

Requirements:

- Free Pascal 3.2.2 or newer
- `make`
- SDL2 runtime for windowed mode only; it is loaded dynamically and is not
  needed to compile or use `--headless`

On Debian/Ubuntu, the build and optional SDL runtime can be installed with:

```sh
sudo apt-get install fp-compiler make libsdl2-dev
```

Then:

```sh
make
make check
```

`make check` runs the CPU exception tests, directed bus-timing tests, the
hardware regression suite, and a headless CLI smoke test. To exercise the SDL frontend using dummy video and
audio drivers:

```sh
make smoke-sdl
```

The executables are written to `build/`; generated objects and smoke artifacts
stay under that directory.

## Run

```sh
build/megadrive path/to/game.bin
build/megadrive --region pal --scale 3 path/to/game.smd
```

Headless capture example:

```sh
build/megadrive --headless --frames 120 \
  --ppm frame.ppm --wav audio.wav --save-state final.mdstate \
  path/to/game.bin
```

Reload a state:

```sh
build/megadrive --load-state final.mdstate path/to/game.bin
```

Run `build/megadrive --help` for all options. Headless mode defaults to 60
frames; windowed mode runs until quit unless `--frames` is supplied. `--wav`
records every emulated frame as 44.1 kHz, 16-bit stereo PCM. `--ppm` writes the
final frame.

SDL2 is found using the host's normal library names. Set `MEGADRIVE_SDL2` to a
specific library path if needed.

## Controls

| Input | Player 1 | Player 2 |
| --- | --- | --- |
| Directions | Arrow keys | I/J/K/L |
| A / B / C | Z / X / C | N / M / comma |
| Start | Enter | Period |
| X / Y / Z | A / S / D | Q / W / E |
| Mode | Space | Tab |

| Hotkey | Action |
| --- | --- |
| F5 | Save to the current state file |
| F6 | Load from the current state file |
| F8 | Reset the machine |
| F11 | Toggle fullscreen |
| Escape | Quit |

Battery RAM defaults to the ROM filename with a `.sav` extension. The F5/F6
state defaults to `.mdstate`; override these with `--sram` and `--state`, or
disable battery files with `--no-sram`.

Save states contain a format version and a 64-bit ROM fingerprint. They are
intended for the same emulator version and host data layout, not as a portable
cross-version archive format.

## Source layout

- `src/m68k.pas`, `src/cycles68k.inc`: Lisa-derived 68000 core and timing tables
- `src/m68k_bcd.pas`: PaCifiST/Atari ST packed-BCD routines
- `src/MD.Z80.pas`: Mega Drive Z80 core
- `src/machine.pas`: memory map and CPU-event-driven hardware scheduler
- `src/vdp.pas`: VDP ports, DMA, timing, and renderer
- `src/cartridge.pas`, `src/mapper.pas`: ROM loading, SRAM, and banking
- `src/audio.pas`, `src/psg.pas`, `src/HW.Sound.*.pas`: audio devices and mixer
- `src/input.pas`: controller protocol
- `src/mdfrontend.pas`, `src/sdl2lib.pas`: SDL2 frontend and dynamic bindings
- `tests/`: CPU, hardware, save-state, and synthetic boot-ROM tests

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the memory map and
scheduling model.

## Verification

```sh
make clean
make all
make check
make smoke-sdl
```

The Pascal vector runner can also be built with `make build/cpuvec` and run as
`build/cpuvec vectors.bin`. During development, two independent 50,000-vector
runs covering normal instructions and trace/address-error cases completed with
zero mismatches in registers, flags, writes, PCs, and Musashi-compatible cycle
counts. `build/cputiming` separately checks exact bus-event timestamps and
ordering; the independent timeline can differ from `LastCycles` for instructions
such as DIVU, whose hardware time is data-dependent.

## Licensing

Original integration code is under Apache License 2.0. Reused Lisa, Musashi,
go-chip-m68k, PaCifiST, RetroMul, RetroTuneFPC, and trueLMAO material retains
its original MIT or Apache terms. See [NOTICE](NOTICE), [LICENSE](LICENSE), and
[`third_party/licenses/`](third_party/licenses/) for file-by-file attribution
and modification notices.
