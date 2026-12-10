<div align="center">

<img src="docs/images/icon.svg" width="128" height="128" alt="GloomyBoy icon">

# GloomyBoy

### 🤖 One of the first fully playable Game Boy Advance and Game Boy Color emulators in the world vibe-coded from scratch.

**A Game Boy Color and Game Boy Advance emulator for macOS, written in pure Swift, entirely by AI.**<br>
Play with your keyboard or a Bluetooth controller.

AppKit · Metal · AVFoundation · GameController, and nothing else.

![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![macOS 15+](https://img.shields.io/badge/macOS-15%2B-000000?logo=apple&logoColor=white)
![Metal](https://img.shields.io/badge/rendering-Metal-8A8A8A)
![Controllers](https://img.shields.io/badge/controllers-Xbox%20%C2%B7%20PlayStation%20%C2%B7%20MFi-107C10?logo=xbox&logoColor=white)
![Dependencies](https://img.shields.io/badge/dependencies-none-2EA44F)
[![100% vibe-coded with Claude Code](https://img.shields.io/badge/100%25%20vibe--coded-Claude%20Code-D97757)](#-vibe-coded-from-scratch)

<img src="docs/images/demo.png" width="720" alt="GloomyBoy running the bundled demo ROM">

<sub>The bundled demo ROM (<code>Tests/roms/demo.s</code>): move the square with the D-pad, press A for a beep.</sub>

</div>

---

## Highlights

- 🤖 **Vibe-coded from scratch.** Every part of the emulator was written by AI in Claude Code, from the CPU to the game library, with no third-party code. One of the first Game Boy Advance and Game Boy Color emulators in the world made this way that plays commercial games.
- 🕹️ **Plays real games.** Game Boy Advance, Game Boy Color and original Game Boy games run with full graphics and sound, battery saves and the cartridge real-time clock.
- 📚 **Game library.** Add your games once and pick them from their box art. GloomyBoy keeps its own copy, and shows each game's real name and cover.
- 🎮 **Play with a controller.** Pair an Xbox controller over Bluetooth and play; PlayStation and MFi controllers work too. Remap any control by pressing the button you want.
- 🧩 **No BIOS required.** A built-in high-level BIOS covers every system call games use, including the BIOS sound driver.
- ⚡ **Fast.** An event-driven core runs a Game Boy Advance game at about 470 fps (7.9× real time) on an M3 Pro, and the Game Boy Color core runs a game at about 48× real time.
- 🧪 **Tested against dozens of ROMs.** More than 50 in all: 29 public test ROMs (gba-tests, armwrestler, Blargg's CPU tests and the acid2 graphics tests), 3 hand-written demo ROMs, and more than 20 small test ROMs built by the 89 unit tests.
- 📦 **No dependencies.** Only Apple frameworks; no third-party libraries.

## Features

| Area | What's emulated |
| --- | --- |
| **Game Boy Color CPU** | Sharp SM83 interpreter: all 501 opcodes, interrupts, HALT and its bug, the double-speed mode of the Color model. Passes Blargg's `cpu_instrs` and `instr_timing` |
| **CPU** | ARM7TDMI interpreter: full ARM and Thumb instruction sets, banked registers, exceptions, two-opcode prefetch pipeline and approximate wait-state timing |
| **Video** | All six display modes; tiled, affine and bitmap backgrounds; regular and affine sprites; semi-transparent sprites; sprite windows; windows 0 and 1; alpha blending; brightness effects; mosaic |
| **Game Boy Color video and audio** | Tiles, sprites and window with the original model's four shades or the Color model's palettes, second video RAM bank and tile attributes; HDMA; four sound channels mixed at 32768 Hz |
| **Game Boy cartridges** | No mapper, MBC1, MBC2, MBC3 with its real-time clock, and MBC5; battery saves and clock written to disk automatically. Original Game Boy games play too |
| **Audio** | The four legacy sound channels plus Direct Sound A/B, fed by timers and DMA, mixed at 32768 Hz |
| **System** | Four DMA channels (including sound FIFO and EEPROM transfers), four timers with cascade, interrupts and the keypad interrupt |
| **Saves** | SRAM, 64/128 KB Flash and 512 B / 8 KB EEPROM, detected from the ROM and written to disk automatically |
| **Cartridge clock** | Seiko S-3511 real-time clock on the GPIO port, used by games that keep track of time, following the Mac's clock |
| **BIOS** | High-level replacements for the system calls: decompression, CpuSet, affine setup, division, square root, ArcTan, IntrWait, Halt, and the full sound driver (music players, sequencer, Direct Sound mixer with envelopes and reverb). A real 16 KB BIOS dump can be used instead, intro included |
| **Controllers** | Any controller macOS supports: Xbox Wireless, PlayStation DualShock 4 and DualSense, MFi. Several at once, connected or disconnected while a game runs. D-pad or a stick, triggers as buttons, and every control remappable by pressing the button you want; inputs you haven't chosen are ignored, so a drifting stick can't move you |
| **Cheats** | Game Boy Advance: CodeBreaker, GameShark v1/v2 and Action Replay MAX (GameShark v3) codes, including conditional, keypad, slide, fill and ROM-patch codes; the format is detected automatically. Game Boy and Game Boy Color: GameShark codes. Managed per game in a Cheats window |
| **Library** | A grid of your Game Boy, Game Boy Color and Game Boy Advance games with box art and official titles, matched by checksum; GloomyBoy plays its own copy of each ROM; open, pause, stop and delete from a context menu |
| **App** | 9 save-state slots, fast-forward, 1×–6× window sizes, integer and smooth scaling, full screen, drag and drop, recent ROMs, rebindable keys |

## 🤖 Vibe-coded from scratch

GloomyBoy is one of the first fully playable Game Boy Advance and Game Boy Color emulators in the world written
entirely by AI. All of its code was written by Claude in
[Claude Code](https://claude.com/claude-code), directed by the author's prompts and working from
public hardware documentation. It contains no code from other emulators and uses no third-party
libraries, only Apple's frameworks.

**What the AI built**

| Part | What it does |
| --- | --- |
| CPU | ARM7TDMI interpreter with the full ARM and Thumb instruction sets, and an SM83 interpreter for the Game Boy and Game Boy Color |
| Video | All six Game Boy Advance display modes, sprites, windows, blending, brightness effects and mosaic, and the Game Boy and Game Boy Color screens, drawn with Metal |
| Audio | The four legacy channels, Direct Sound, and the BIOS sound driver with its mixer and reverb; the Game Boy's four channels |
| BIOS | A high-level BIOS, so no BIOS dump is needed |
| Cartridge | SRAM, Flash and EEPROM saves, the cartridge real-time clock, and the Game Boy mappers MBC1, MBC2, MBC3 and MBC5 |
| App | Save states, fast-forward, scaling, controllers with remapping, cheats in four formats, and a game library with covers |
| Tools | `gloomyboy-cli`, a headless runner used to test games with scripted input, screenshots and memory reads |

**How it was checked**

- Dozens of ROMs, more than 50 in all:
  - 14 public test ROMs from the gba-tests and armwrestler suites, which all pass;
  - 15 public Game Boy test ROMs: Blargg's CPU and timing tests pass, and the acid2 graphics tests render correctly;
  - 3 hand-written demo ROMs (`Tests/roms`);
  - more than 20 small test ROMs that the unit tests assemble and run.
- Commercial games were played from boot, saving in game and continuing after a restart.
- Bugs found by playing were fixed and covered by a test. For example, partial brightness
  fades did nothing, so a game menu that dims the options that aren't selected showed no
  selected option.

Other AI-built Game Boy Advance emulators exist, so GloomyBoy doesn't claim to be the first, but it is one of
the earliest in the world to run commercial games as a native, complete app.

## Getting started

**Requirements:** macOS 15 or later on an Apple silicon or Intel Mac, and Xcode 16 or later
(Swift 6 toolchain) to build.

```bash
./scripts/build-app.sh                              # builds a universal GloomyBoy.app in the project root
open GloomyBoy.app
```

GloomyBoy opens to its **Library**. Add games with the **+** button, by dropping .gba, .gbc or .gb files on
the Library, or with **File › Open ROM…** (<kbd>⌘</kbd><kbd>O</kbd>), which also starts the game. Double-click
a game to play it. `open -a GloomyBoy.app game.gbc` works too.

> [!NOTE]
> No games or BIOS files are included. Use games and BIOS dumps you own.
> A BIOS dump is optional; choose one in **Settings**.

## 🎮 Game controllers

Play with a controller instead of the keyboard. Any controller macOS supports works: Xbox Wireless,
PlayStation DualShock 4 and DualSense, and MFi controllers.

### Connect an Xbox controller

1. Turn the controller on, then hold the **pair** button on its top edge until the Xbox logo
   flashes fast.
2. On your Mac, choose it in **System Settings › Bluetooth**.
3. Open a game and play. **GloomyBoy › Settings** shows the controller as connected.

### Default layout

| Game Boy Advance and Game Boy Color | Xbox controller |
| --- | --- |
| A / B | **B** / **A** |
| L / R (Game Boy Advance only) | **LB** / **RB** |
| Start / Select | **Menu** (☰) / **View** (⧉) |
| D-pad | D-pad |
| Fast-forward (hold) | **RT** |

The buttons follow the Game Boy Advance's layout: the right face button is A and the bottom one is B, as
on the real console. Other controllers use the same positions.

### Remap any button

Open **Settings**, click a control in the **Controller** column, and press the button you
want: a face button, shoulder, trigger, D-pad direction or stick direction. Press
<kbd>Esc</kbd> to cancel. Each input does one thing, so binding it takes it from wherever it
was used before. **Restore Default Controller Buttons** brings back the layout above.

Only the inputs listed in the Controller column control the game. Everything else on the
controller is ignored, so a stick that drifts or gets bumped can't move your character. To
move with the left stick instead of the D-pad, click each direction and push the stick that
way.

> [!NOTE]
> Controllers work while GloomyBoy is the active app. The Xbox button is reserved by macOS.

## Controls

| Game Boy Advance and Game Boy Color | Keyboard | Xbox controller |
| --- | --- | --- |
| A / B | <kbd>X</kbd> / <kbd>Z</kbd> | B / A |
| L / R (Game Boy Advance only) | <kbd>A</kbd> / <kbd>S</kbd> | LB / RB |
| Start / Select | <kbd>Return</kbd> / <kbd>Delete</kbd> | Menu / View |
| D-pad | arrow keys | D-pad |
| Fast-forward (hold) | <kbd>Tab</kbd> | RT |

Keys can be changed in **Settings**; for controllers, see [Game controllers](#-game-controllers).

| Action | Shortcut |
| --- | --- |
| Save / load state | <kbd>⌘</kbd><kbd>S</kbd> / <kbd>⌘</kbd><kbd>L</kbd> |
| State slot 1–9 | <kbd>⌥</kbd><kbd>⌘</kbd><kbd>1</kbd>–<kbd>9</kbd> |
| Pause / reset | <kbd>⌘</kbd><kbd>P</kbd> / <kbd>⌘</kbd><kbd>R</kbd> |
| Toggle fast-forward | <kbd>⌘</kbd><kbd>F</kbd> |
| Window size 1×–6× | <kbd>⌘</kbd><kbd>1</kbd>–<kbd>6</kbd> |
| Full screen | <kbd>⌃</kbd><kbd>⌘</kbd><kbd>F</kbd> |
| Cheats | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>C</kbd> |
| Library / add to Library | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>L</kbd> / <kbd>⇧</kbd><kbd>⌘</kbd><kbd>O</kbd> |
| Stop the game | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>W</kbd> |

## 📚 Library

**Window › Library** (<kbd>⇧</kbd><kbd>⌘</kbd><kbd>L</kbd>) shows your games as a grid of covers. The game
that is running is marked **Playing** or **Paused**.

- **Your files stay yours.** Adding a game copies the ROM into GloomyBoy, and the game plays
  from that copy. You can move or delete the file you downloaded; the game stays in the
  Library. Saves, save states and cheats belong to the game, not the file name, so they carry
  over.
- **Real names and covers.** GloomyBoy identifies each ROM by its SHA-1 checksum, not its
  file name, and shows the game's official title and box art in the Library and in the game
  window's title. Games that aren't recognized, such as homebrew, keep their file name and get
  a plain cover.
- **Covers are cached.** Each cover is downloaded once and kept, even when you delete the game,
  so adding it again shows the cover straight away.
- **Context menu.** Right-click a game to **Open** it, **Pause** or **Resume** it, **Stop**
  it, or **Delete from Library…**. Deleting removes only GloomyBoy's copy. Your original file, your saves and the cover are kept.

Games for all three consoles share the Library; each game opens in a window that fits its screen (240×160 or 160×144). Downloads are checked before use: covers must decode as images and are stored as PNG, and
title data is opened read-only and read as text.

## Cheats

Open **Emulation › Cheats…** and click **+**. Give the cheat a name and paste its code, one
code per line. The window checks the code as you type and says what is wrong with it. Tick or
untick a cheat to switch it on or off; changes apply from the next frame.

| Format | Looks like | Supported |
| --- | --- | --- |
| CodeBreaker | `82025D5A 0063` | Writes, OR/AND/add, slides, byte blocks, conditions (==, !=, >, <, AND) and button conditions. Master codes are accepted and ignored. Encrypted codes (type 9) are not supported |
| GameShark v1/v2 | `17768E81 0445C534` | 8/16/32-bit writes, group writes, ROM patches and if-equal conditions. Master and ID codes are accepted and ignored. Codes that change the encryption key (`DEADFACE`) are not supported |
| Action Replay MAX / GameShark v3 | `BFF956FA 2F9EC50D` | 8/16/32-bit writes with repeat counts, I/O writes, adds, fills, ROM patches, and conditions (==, !=, <, >, signed and unsigned, AND) on the next line, the next two lines or a block with ELSE/ENDIF. Hook and ID lines are accepted and ignored. Pointer codes, "turn codes off" conditions, slowdown and button codes, and key changes (`DEADFACE`) are not supported |

**Game Boy and Game Boy Color** games use GameShark codes of eight hex digits, one per line, like `01FF16D0`: it writes the value `FF` to the address `D016` after every frame. The codes `80` and `81` pick a video RAM bank and `90` to `97` a work RAM bank, on the Color model.

GameShark v1/v2 and Action Replay MAX codes look the same (`XXXXXXXX YYYYYYYY`), so the
window decrypts each code both ways and keeps the format whose lines make sense; the status
line says which one it chose. A code that makes sense in neither format, usually a typo or a
code for another device or game, is rejected instead of being applied.

Codes that write to a fixed address can hit different data in games that move their save data
around in RAM, for example each time you enter a new area. A fixed-address item code then
only lands on the item list some of the time; at other times it changes nearby data instead. A
real Action Replay behaves the same. Turn such codes on only while you use them.

## Files

| What | Where |
| --- | --- |
| Battery saves | `~/Library/Application Support/GloomyBoy/Saves/<SHA-1>.sav` (raw, compatible with other emulators) |
| Clock settings | `<SHA-1>.rtc` next to the save; holds the offset of a time set in the game (Game Boy games keep the whole clock) |
| Save states | `~/Library/Application Support/GloomyBoy/States/<SHA-1>.ss1`–`.ss9` |
| Cheats | `~/Library/Application Support/GloomyBoy/Cheats/<SHA-1>.json` |
| Library | `~/Library/Application Support/GloomyBoy/Library/`: `library.json` (the list), `ROMs/<sha1>/<rom file>` (the copies), `Covers/<sha1>.png` (cached covers), `games.json` (game titles) |

`<SHA-1>` is the ROM's SHA-1 checksum, the same ID the Library uses, so these files follow the
game rather than its file name. If you delete a game and add it again under another name, it
finds its saves, states and cheats. Files from older versions, named after the ROM file, are
renamed the first time the new version starts.

## Command-line runner

`gloomyboy-cli` runs games headless, for testing, debugging and benchmarks. It picks the console
from the file's extension. For Game Boy games `--frames`, `--png`, `--png-every`, `--hash`, `--regs`,
`--wav`, `--bench`, `--press`, `--input`, `--save`, `--state-in`, `--state-out`, `--rtc`, `--cheat`,
`--peek` and `--serial` work; the options about the Game Boy Advance's BIOS, sprites and I/O
registers do not.

```bash
swift build -c release --product gloomyboy-cli
.build/release/gloomyboy-cli game.gba --frames 600 --png out.png --bench
```

<details>
<summary><b>All options</b></summary>

```text
usage: gloomyboy-cli <rom.gba|rom.gbc|rom.gb> [options]
  --frames N          frames to run (default 60)
  --png FILE          write the last frame as a PNG
  --png-every N DIR   also write every Nth frame to DIR/frame-NNNNN.png
  --hash              print a hash of the last frame
  --regs              print CPU registers at the end
  --dump-oam          print the visible sprites at the end
  --dump-io           print the display, sound and interrupt registers at the end
  --wav FILE          write the audio output (32768 Hz stereo, 16-bit)
  --hide LAYERS       do not draw these layers, e.g. bg0,obj (for debugging)
  --bench             report emulation speed
  --bios FILE         use a BIOS dump instead of the built-in BIOS
  --boot-logo         with --bios, run the BIOS intro
  --press KEYS@F[+N]  hold buttons from frame F (for N frames, or to the end),
                      e.g. start,a@120 or down@60+2; may be repeated
  --input FILE        button script: lines of "FRAME KEYS[+N]"; FRAME may be +D,
                      meaning D frames after the previous line; # starts a comment
  --save FILE         load battery save FILE if it exists, and write it at the end
  --state-in FILE     load a save state before running (frame numbers continue from it)
  --state-out FILE    write a save state at the end
  --rtc TIME          start the cartridge clock at TIME (yyyy-MM-ddTHH:mm:ss) and advance
                      it with emulated time, for repeatable runs
  --cheat CODE        apply a CodeBreaker, GameShark v1/v2 or Action Replay MAX cheat;
                      separate its lines with ";", e.g. "82025D5A 0063"; may be repeated
  --peek ADDR         print the halfword (Game Boy: byte) at ADDR (hex) at the end; may be repeated
  --serial            Game Boy only: print what the game sent over the serial port,
                      which is how Blargg's test ROMs report their results
```

</details>

## How it works

The core runs on an **event scheduler**. Instead of ticking every component every cycle, the
CPU runs until the next video, timer or audio event. With the heaviest rendering stress ROM it
runs at about 10× real time.

Without a BIOS dump, a **high-level BIOS** handles software interrupts in Swift. A small
hand-assembled stub in the BIOS region still dispatches interrupts, so games' handlers run as
they would on hardware. The **BIOS sound driver** works directly on the game's structures in
RAM. When it needs game code (CGB sound, replaced note or command handlers), it runs that code
inside the call, just like the real BIOS.

<details>
<summary><b>Source layout</b></summary>

```
Sources/GloomyBoyCore     emulator library (no UI)
  CPU/                    ARM7TDMI: core state, ARM and Thumb instruction sets
  Memory/Bus.swift        memory map, I/O dispatch, wait states
  Video/PPU.swift         timing and scanline renderer
  Audio/                  PSG channels, FIFOs, mixer, lock-free audio ring buffer
  System/                 scheduler, DMA, timers, interrupts, keypad, save-state I/O
  Cartridge/              ROM loading, save-type detection, SRAM/Flash/EEPROM, GPIO and clock
  BIOS/                   high-level BIOS, sound driver and BIOS image loading
  GBA.swift               top level: frame loop, save states
Sources/GloomyBoyColorCore  Game Boy and Game Boy Color emulator library (no UI)
  CPU/                    SM83: registers, flags, interrupts, all opcodes
  Memory/GBBus.swift      memory map, banked RAM, OAM DMA, HDMA, double speed
  Cartridge/              header, MBC1/2/3/5 mappers, battery RAM and the MBC3 clock
  Video/GBPPU.swift       dot timing, STAT, scanline renderer, Color palettes
  Audio/GBAPU.swift       four channels, frame sequencer, mixer
  System/                 timer, joypad, serial port, GameShark codes
  GameBoy.swift           top level: frame loop, save states
Sources/GloomyBoyLibrary  game library: ROM copies, game database, cover cache
Sources/GloomyBoy         AppKit app: windows, Metal view, audio, input, settings
Sources/GloomyBoyCLI      headless runner (gloomyboy-cli)
Tests/                    XCTest suites and assembly test ROMs (Tests/roms/*.s)
scripts/                  app bundling, ROM assembly and test-ROM helpers
docs/images/              README images
```

</details>

## Testing

```bash
swift test
```

This runs **89 unit tests**. The 53 Game Boy Advance emulator tests each assemble a small ARM/Thumb program
with Xcode's clang (armv4t) and check one area:
- CPU semantics, interrupts, timers and DMA;
- BIOS calls, including the sound driver;
- save memory, the real-time clock and save states;
- cheat parsing, decryption, format detection and application;
- rendering and audio.

The 18 Game Boy tests run small programs written as byte arrays and check the SM83 instructions and flags, interrupts, the timer, banked memory, DMA, the mappers and the cartridge clock, save states and GameShark codes.

The 18 library tests check reading the game database for all three consoles, cover names and the cover cache, telling the consoles' ROMs apart, old library lists, and
that the library copies ROMs, lists each game once, rejects non-ROM files, and keeps the
original file and cover when a game is deleted. They also check that save files named after a
ROM file are renamed to its SHA-1 without changing them, overwriting a file, or guessing between
games that share a file name.

`scripts/asm-rom.py file.s out.gba` builds a ROM from an assembly file. For example,
`Tests/roms/demo.s` is the demo in the screenshot above.

### Test ROMs

GloomyBoy has been run against more than 50 ROMs: the 29 public test ROMs below, the 3 demo ROMs in
`Tests/roms`, more than 20 small ROMs built by the unit tests, and commercial games.

Public test ROMs are data files and are not part of the repository. Put them under
`testroms/downloads/` (gitignored) and run `scripts/run-test-roms.sh`. Each Game Boy Advance ROM runs for 300
frames and each Game Boy ROM for 3000, and the last screen is written to `.build/test-rom-results/`. Results as of December 2026:

| Suite | Result |
| --- | --- |
| [gba-tests](https://github.com/jsmolka/gba-tests): arm, thumb, memory, bios, nes, unsafe | ✅ pass |
| gba-tests save: sram, flash64, flash128, none | ✅ pass |
| gba-tests ppu: hello, shades, stripes | ✅ render as expected (visual check) |
| [armwrestler](https://github.com/destoer/armwrestler-gba-fixed): ARM ALU, LDR/STR, LDM/STM; Thumb ALU, LDR/STR, LDM/STM | ✅ all OK |
| [Blargg's Game Boy tests](https://github.com/retrio/gb-test-roms): `cpu_instrs` (all 11 parts, also run one by one) and `instr_timing` | ✅ pass ("Passed" on the serial port) |
| [dmg-acid2](https://github.com/mattcurrie/dmg-acid2) and [cgb-acid2](https://github.com/mattcurrie/cgb-acid2) | ✅ render the expected face (visual check) |
| mGBA suite | ⏭️ not run: no prebuilt ROM, and building it needs devkitARM |

armwrestler is menu driven: `--press start@40+3` opens the first test, and adding
`--press start@100+3` shows its second page.

### Tested games

Commercial games for the Game Boy Advance and the Game Boy Color were played in the app and with `gloomyboy-cli` input scripts, from boot
through their intros and into gameplay. Checked along the way:
- graphics, music and sound effects;
- setting the cartridge clock in game;
- saving in game, then continuing from the Flash or SRAM save after a restart;
- cheat codes, including Action Replay MAX item codes.

## Known limitations

- The prefetch buffer and DMA timing are approximate, so timing-sensitive test ROMs may fail.
- GPIO hardware other than the clock (rumble, solar and tilt sensors) is not emulated.
- The high-level sound driver is checked only by unit tests. No tested game uses it, because
  most games carry their own copy. Its mixing may differ from the real BIOS
  in small details.
- MultiBoot and HardReset (SWI 0x25, 0x26) are not implemented in high-level mode.
- Link cable and serial I/O are not emulated.
- Game Boy and Game Boy Color: link cable and infrared, the Game Boy Camera, the MBC6 and MBC7 mappers, HuC1 and HuC3 cartridges, Game Genie codes and Super Game Boy features are not supported. The console starts in its after-boot state instead of running the boot ROM, and the CPU is timed per instruction, not per memory access, so tests that need that precision may fail.
- The cheat encryption keys follow community documentation, and the GameShark v1/v2 key
  matches mGBA's. The CodeBreaker button condition has not been checked against a real device.
- Action Replay MAX pointer, slowdown, button and "turn codes off" codes, and encryption key
  changes, are not supported.

## Legal

GloomyBoy is released under the [MIT License](LICENSE).

GloomyBoy is not affiliated with or endorsed by Nintendo. Game Boy, Game Boy Color and Game Boy Advance are trademarks
of Nintendo. Use only games and BIOS dumps you own.
