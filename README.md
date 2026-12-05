# SwiftAdvance

A Game Boy Advance emulator for macOS, written in Swift with only Apple frameworks:
AppKit, Metal, AVFoundation and GameController. It uses no third-party libraries.

## Features

- **CPU:** ARM7TDMI interpreter covering the full ARM and Thumb instruction sets, banked
  registers and exceptions, with approximate wait-state timing.
- **Video:** all six display modes, tiled, affine and bitmap backgrounds, regular and affine
  sprites, semi-transparent sprites, sprite windows, windows 0 and 1, alpha blending,
  brightness effects and mosaic.
- **Audio:** the four legacy sound channels plus Direct Sound A/B, fed by timers and DMA,
  mixed at 32768 Hz.
- **System:** four DMA channels (including sound FIFO and EEPROM transfers), four timers with
  cascade, interrupts and the keypad interrupt.
- **Saves:** SRAM, 64/128 KB Flash and 512 B / 8 KB EEPROM, detected from the ROM. Saves
  are written to disk automatically.
- **Cartridge clock:** the Seiko S-3511 real-time clock on the GPIO port, used by Pokémon
  Ruby, Sapphire and Emerald. It follows the Mac's clock; a time the game sets is kept as an
  offset in `<rom name>.rtc` next to the save.
- **BIOS:** a built-in high-level BIOS replaces the software interrupts, including
  decompression, CpuSet, affine setup, division and square root, ArcTan, IntrWait and Halt,
  and the BIOS sound driver (music players, sequencer, Direct Sound mixer with envelopes and
  reverb, and the jump list games call into).
  You can also supply your own 16 KB BIOS dump in Settings and optionally watch its intro.
- **App:** save states (9 slots), fast-forward (hold Tab or the right trigger, or toggle with
  ⌘F), 1×–6× window sizes, integer and smooth scaling, full screen, drag and drop, recent
  ROMs, rebindable keys and automatic game-controller support.

No ROMs or BIOS files are included. Use games and BIOS dumps you own.

## Building

Requires Xcode 16 or later (Swift 6 toolchain) and macOS 15 or later.

```bash
./scripts/build-app.sh          # builds SwiftAdvance.app in the project root
swift test                      # unit tests (use Xcode's clang to assemble test programs)
swift build -c release --product advance-cli
```

## Default controls

| GBA | Key | Controller |
| --- | --- | --- |
| A / B | X / Z | right / bottom face button |
| L / R | A / S | shoulders |
| Start / Select | Return / Delete | Menu / Options |
| D-pad | arrow keys | D-pad or left stick |
| Fast-forward (hold) | Tab | right trigger |

Save State ⌘S · Load State ⌘L · State slot ⌥⌘1–9 · Pause ⌘P · Reset ⌘R · Window size ⌘1–6

## Files

- Battery saves: `~/Library/Application Support/SwiftAdvance/Saves/<rom name>.sav` (raw,
  compatible with other emulators)
- Save states: `~/Library/Application Support/SwiftAdvance/States/<rom name>.ss1`–`.ss9`

## Layout

```
Sources/AdvanceCore     emulator library (no UI)
  CPU/                  ARM7TDMI: core state, ARM and Thumb instruction sets
  Memory/Bus.swift      memory map, I/O dispatch, wait states
  Video/PPU.swift       timing and scanline renderer
  Audio/                PSG channels, FIFOs, mixer, lock-free audio ring buffer
  System/               scheduler, DMA, timers, interrupts, keypad, save-state I/O
  Cartridge/            ROM loading, save-type detection, SRAM/Flash/EEPROM
  BIOS/                 high-level BIOS and BIOS image loading
  GBA.swift             top level: frame loop, save states
Sources/SwiftAdvance    AppKit app: window, Metal view, audio, input, settings
Sources/AdvanceCLI      headless runner: advance-cli rom.gba --frames N --png out.png --bench
                        (also input scripts, saves, states, a fixed clock, WAV and debug dumps)
Tests/                  XCTest suites and assembly test ROMs (Tests/roms/*.s)
scripts/                app bundling and ROM assembly helpers
```

The core runs on an event scheduler: the CPU executes until the next video, timer or audio
event instead of ticking every component every cycle. With the heaviest rendering stress ROM
it runs at about 10× real time on an M3 Pro.

## Testing

`swift test` runs 35 tests. They assemble small ARM/Thumb programs with Xcode's clang
(armv4t) and check CPU semantics, interrupts, timers, DMA, BIOS calls (including the sound
driver), save memory, the real-time clock, save states, rendering and audio.

`scripts/asm-rom.py file.s out.gba` builds a ROM from an assembly file. For example,
`Tests/roms/demo.s` is an interactive demo with a movable square and a beep on A.

Public test ROMs are data files, not part of the repository. Put them under
`testroms/downloads/` (gitignored) and run `scripts/run-test-roms.sh`, which runs each ROM
for 300 frames and writes its last screen to `.build/test-rom-results/`. Results as of
December 2026:

| Suite | Result |
| --- | --- |
| [gba-tests](https://github.com/jsmolka/gba-tests): arm, thumb, memory, bios, nes, unsafe | pass |
| gba-tests save: sram, flash64, flash128, none | pass |
| gba-tests ppu: hello, shades, stripes | render as expected (visual check) |
| [armwrestler](https://github.com/destoer/armwrestler-gba-fixed): ARM ALU 1-2, ARM LDR/STR 1-2, ARM LDM/STM, Thumb ALU, Thumb LDR/STR, Thumb LDM/STM | all OK |
| mGBA suite | not run: it has no prebuilt ROM and building it needs devkitARM |

armwrestler is menu driven. `advance-cli` can press buttons, e.g. `--press start@40+3`
opens the first test and adding `--press start@100+3` shows its second page.

### Tested games

Pokémon Emerald was played with `advance-cli` input scripts from boot through the intro,
naming, Littleroot Town and Route 101 to the first battle. Checked along the way:
- graphics, music and sound effects;
- setting the clock (no "internal battery has run dry" message);
- saving in game, then continuing from the 128 KB Flash save after a restart.

It runs at about 470 frames per second (7.9× real time) on an M3 Pro.

## Known limitations

- GPIO hardware other than the clock (rumble, solar and tilt sensors) is not emulated.
- The prefetch buffer and DMA timing are approximate. Timing-sensitive test ROMs may fail.
- The high-level BIOS sound driver reimplements the BIOS's music-player engine and is
  checked only by unit tests: no tested game uses it, because most games (Emerald included)
  carry their own copy. Its mixing may differ from the real BIOS in small details.
- MultiBoot and HardReset (SWI 0x25, 0x26) are not implemented in high-level mode.
- Link cable and serial I/O are not emulated.
