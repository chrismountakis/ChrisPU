Doom on the core: doomgeneric (the portable Doom source) with our port (port.c, minlibc.c, crt0.S) and no C library.

Needed to build, none of it is in this repository:
  doomgeneric   git clone https://github.com/ozkl/doomgeneric          -> $REF/doomgeneric (the sources are in $REF/doomgeneric/doomgeneric)
  doom1.wad     the shareware WAD                                       -> $REF/doom1.wad (it is built into the image)
  newlib headers  the system headers (stdint.h, strings.h ...) of a RISC-V bare metal toolchain. We used the headers of
                  xpack-dev-tools riscv-none-elf-gcc 12.5.0-1, unpacked at $REF/xpack-riscv-none-elf-gcc-12.5.0-1.
                  Nothing from that toolchain is run. NEWLIB_INC=<folder> points to another copy of the headers.
  riscv64-elf-gcc with rv32 multilib (the compiler that runs)

  REF=<folder> ./build_doom.sh        -> build/doom.bin

Then put build/doom.bin on the card as games/doom.bin (firmware/make_sdcard.sh does it).
