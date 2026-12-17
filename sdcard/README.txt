ChrisPU standalone boot from the SD card
========================================
How to play (menu, games, controls): sdcard/HOW_TO_PLAY.md

Power on the ZedBoard (boot jumpers on SD) and the board starts by itself: the firmware reads the card, programs the
FPGA, starts the menu on the core, and the menu loads whatever you pick. The Mac is not needed (a serial terminal is
only for watching what happens).

What happens at power on (firmware/main.c)
  1. BootROM loads BOOT.BIN (our firmware) from the card into the on-chip RAM
  2. firmware: ps7_init, UART, global timer; mounts the card, reads boot.cfg                      firmware/loader.c
  3. reads the bitstream from the card and programs the FPGA through the PCAP                     firmware/platform.c
  4. loads the menu program to 0x10000000, sets up the VDMA and the HDMI chip, starts the core    firmware/platform.c
  5. the core runs the menu (software/menu); the firmware forwards its console text to the UART and waits for a request
  6. menu: BTNU/BTND move, BTNC (or SW1) starts the entry. The menu writes the request into the launch block in
     DDR (software/common/boardmap.h). The firmware sees it, puts the core in reset, loads the entry's files from the card,
     restarts the core
  7. back to the menu from a running program: press a PS push button (PS-PB1/PS-PB2 on the board, MIO 50/51), or let the
     program write LAUNCH_MENU into the launch block
If the card cannot be booted (files missing, bad boot.cfg, ...) the firmware prints the reason and falls back to the
serial command loop (firmware/hostcmd.c).

Card layout (FAT32, files in the root)
  BOOT.BIN                   the firmware (the BootROM needs exactly this name)
  system_wrapper.bit.bin     the bitstream, bootgen's .bit.bin (not the plain .bit)
  boot.cfg                   the manifest, format described at the top of the file
  menu/menu.bin              the menu program
  games/doom.bin  tests/*.bin  ... whatever boot.cfg lists

Making the card contents
  1. build the pieces once: software/menu/build_menu.sh, software/doom/build_doom.sh, software/hello/build_hello.sh, ...
  2. firmware/make_sdcard.sh   builds the firmware and collects everything into sdcard/out/ (needs Docker with the chrispu-armgcc
                         image and the running vivado_container, for bootgen). the firmware goes to build/BOOT.BIN and
                         on the card as BOOT.BIN
  3. copy sdcard/out/* to the card. On the Mac (macOS refuses the card's partition, so use mtools; look at "diskutil
     list" for the disk number first, click Ignore on the pop-up, then):
        sudo bash -c 'export MTOOLS_SKIP_CHECK=1; mcopy -o -s -i /dev/rdiskN@@1048576 sdcard/out/* ::'
        diskutil eject diskN
     (the partition starts at 1 MiB, sector 2048)

Video mode per entry: boot.cfg can give an entry its own frame size with   video = WIDTHxHEIGHT   (width a multiple of 4, up to
1024x480; without the line the frame is 320x200). The firmware sets the VDMA to it when it starts the entry; the program sets the
scaler to the same size.
Adding a program: put its .bin (linked at 0x10000000, like software/hello) on the card and add a [section] to boot.cfg. No
rebuild of the firmware or the menu. Up to 16 entries, up to 4 images per entry.

Watching the boot
  screen /dev/cu.usbmodemXXXX 230400        (leave with Ctrl-A K; close the loader scripts first, one program at a time)
A good boot prints, in this order:
  [fw] ChrisPU firmware, ps7_init ok
  [fw] booting from the SD card
  [fw] SD card mounted (FAT type 3)
  [fw] 0:/boot.cfg: 4 entries            and the entry list
  [fw] loaded 0:/system_wrapper.bit.bin: 4045568 bytes to 0x01000000 in ... ms
  [fw] programming the FPGA / [fw] FPGA programmed
  [fw] loaded 0:/menu/menu.bin ...
  [fw] vdma started / [fw] ADV7511 id 7511 / [fw] hdmi configured
  [fw] core running, console follows     then "menu: 4 entries"
Error numbers (also shown by the menu): 1 card not readable, 2 bad boot.cfg, 3 file not found, 4 read error,
5 image does not fit (must be inside 0x10000000..0x17FFFFFF), 6 no such entry, 7 bitstream.

Testing without the board
  software/menu/host_test.sh     the menu logic and drawing with fake hardware, writes the screens to software/menu/build/host/
  software/tetris/host_test.sh   the same for Tetris

If the firmware does not come up, check the boot jumpers, the card and the UART at 230400 baud.

Source map
  firmware/main.c        the flow (boot, launch, console loop)
  firmware/loader.c      card, manifest, file loading
  firmware/platform.c    our hardware: bitstream, HDMI, VDMA, core
  firmware/hostcmd.c     the serial command loop (fallback)
  firmware/libc_min.c    the few memcpy/strlen-type functions the drivers call
  firmware/vendor/       Xilinx drivers (sdps, xilffs, uartps, iicps, standalone BSP pieces); vendor/shim = what Vitis would
                         generate (xparameters.h, bspconfig.h, cache stubs, string.h/ctype.h). One edit inside vendor: FF_CODE_PAGE 437
  software/menu/         the menu program, font.h (Spleen 8x16 pixel font, BSD, see SPLEEN_LICENSE.txt), host_test.c
  software/tetris/       the native Tetris (tetris.c), host_test.c, host_test.sh (logic checks and screenshots on the Mac)
