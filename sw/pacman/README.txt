Pac-Man for the ChrisPU board
=============================

core/pacman.c          the original clone by Andre Weissflog (MIT, core/LICENSE), unmodified, commit in core/ORIGIN.txt
make_port.py           makes pacman_board.c from it: cuts out the sokol window, GPU renderer and audio output (each cut is checked
                       to match exactly once) and inserts board_gfx.inc and board_entry.inc
board_shim.h           stands in for the sokol and C library headers (the board has no libc), hardware access macros
board_gfx.inc          our software renderer: tiles and sprites into the 224x288 frame buffer, one byte = colour_code*4 + pixel;
                       the scaler palette does the arcade's colour lookup; only changed tiles and the tiles under sprites are redrawn
board_entry.inc        the 60 Hz loop (one game tick and one draw per frame), the buttons as the joystick, the frame-rate line
build_pacman.sh        make_port.py, then the RISC-V build: build/pacman.bin (about 30 KB)
host_test.sh           runs the game on the Mac against a fake display and scripted buttons: host_test.sh <last frame> <script> <dump frames>
                       (see host_test.c); the screens go to build/host/*.ppm

Needs video = 224x288 in the card's boot.cfg (the firmware sets the VDMA to that size).
No sound: the Namco sound chip emulation still runs, its samples are not played.
The embedded tile, sprite, colour and sound data are the arcade machine's (Namco's): keep this folder private.
