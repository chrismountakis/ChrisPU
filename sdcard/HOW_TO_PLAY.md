# How to play on the ChrisPU board

Power the board with the SD card in, HDMI connected and the boot jumpers on SD. After a few seconds the menu appears.
The serial port is not needed to play; it only shows what the firmware and the games print.

## The buttons

The board has five push buttons in a cross (up, down, left, right and the one in the middle) and eight switches.

| Name | Where |
|---|---|
| BTNU, BTND, BTNL, BTNR | the four outer push buttons (up, down, left, right) |
| BTNC | the push button in the middle |
| SW0 .. SW7 | the eight slide switches |
| PS push button | the small buttons on the processor side of the board, marked PS-PB1 and PS-PB2 |

A switch stays where you leave it, so in games that read a switch it acts like a key you hold down. Tap it up and down.

## The menu

| Do | How |
|---|---|
| Move the selection | BTNU and BTND (one press, one step; holding does not repeat) |
| Start the selected entry | BTNC (or SW1) |
| Go back to the menu from a running program | press a **PS push button** (the board reloads the menu from the card, a few seconds) |

The list shows eight entries at once and scrolls; small arrows at the right edge say there is more above or below. If a
launch fails, the menu comes back with a red line saying why (file not found, read error, and so on).
If the PS button does not react, **PS-RST** restarts everything (about 15 seconds, it reads the FPGA bitstream again).

## Tetris

A Tetris written for this board: coloured pieces, next piece, ghost piece, scoring, levels, smooth 60 frames per second.

**Title screen**
- BTNL / BTNR: choose the starting level, 0 to 9 (0-2 EASY, 3-5 NORMAL, 6-8 HARD, 9 INSANE). A higher level means faster falling.
- BTNU / BTND: ghost piece on or off (the ghost is the grey outline showing where the piece will land).
- BTNC: start.

**Playing**
| Action | Control |
|---|---|
| Move left / right | BTNL / BTNR (hold: it repeats after a short pause) |
| Rotate clockwise | BTNU |
| Rotate counter-clockwise | flip SW0 (either direction) |
| Soft drop (faster fall, 1 point per row) | hold BTND |
| Hard drop (straight down, 2 points per row) | BTNC |
| Pause | SW7 up (SW7 down continues) |

- **Scoring:** 40, 100, 300 or 1200 points for 1, 2, 3 or 4 lines, multiplied by (level + 1).
- **Levels:** the level goes up every 10 lines. Falling speed follows the classic NES table: 48 frames per row at level 0, 6 at level 9, 1 at level 29.
- **Lock delay:** a piece resting on something locks after half a second, and moving or rotating it gives it a little more time (up to 15 times).
- **Game over:** when a new piece has no room. BTNC returns to the title screen.

## Pac-Man

The arcade game, running from a C version of it that keeps the arcade's own graphics, colours and rules. No sound.

- **Start:** on the title screen press any button (or flip any switch). No coin is needed, although the screen says "CREDIT 0".
- **Controls:** BTNU, BTND, BTNL and BTNR steer. Pac-Man turns at the next corner once you have pressed a direction, as in the arcade.
- **Goal:** eat all the dots, avoid the four ghosts, eat an energizer (the big dots) to turn the ghosts blue and eat them, and
  catch the bonus fruit under the ghost house. You have 3 lives.
- **Differences from the arcade:** the author left out the intro chase cartoon and the short cartoons between levels, and the
  extra difficulty of later levels (faster ghosts and so on) is only partly there.
- **Picture size:** the arcade screen is 224x288 pixels and this is shown at its real size, so it is smaller on the TV than the other games.
- **Speed check:** every 5 seconds the game prints a line on the serial port; it should say `600 tenths of frames/s` (60.0 fps).
  If it says less, the game runs slower than the arcade.
- Back to the menu: a PS push button.

## Doom

| Action | Control |
|---|---|
| Walk forward / backward | BTNU / BTND |
| Turn left / right | BTNL / BTNR |
| Fire | BTNC |
| Use (open doors, press switches) | SW0 |
| Menu: select | SW1 (enter) |
| Menu: back | SW2 (escape) |
| Run (hold) | SW3 |
| Strafe left / right | SW6 / SW7 |
| Alt | SW5 |
| Answer "yes" at the quit prompt | SW4 |

Tap the switches, they act as held keys. **Do not use SW4 unless you want to quit**: after "yes", Doom stops for good;
press a PS push button to return to the menu.

## Test programs

| Entry | What it does |
|---|---|
| Colour bars | A fixed bar pattern, to check the video path and the palette. No controls. |
| Memory test | Writes and reads memory. The LEDs show progress: 0x01 started, 0x03 load ok, 0x07 word store ok, 0x0F byte store ok, 0x1F halfword store ok, 0x3F 256 words ok, 0xFF all done (then blinking). 0xE1 to 0xE4 means a wrong read-back. |

## If something does not work

- **Blank screen:** check that the HDMI plug is pushed in all the way, then press PS-RST. The firmware prints what it is doing on the serial port (`screen /dev/cu.usbmodemXXXX 230400`).
- **Buttons ignore you in the menu:** make sure the card has the newest `menu/menu.bin` (see `sdcard/README.txt` for the copy command). An older version missed presses part of the time.
- **A game shows its title but will not start:** use the start key named above (BTNC for Space Invaders).
