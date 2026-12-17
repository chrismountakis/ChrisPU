#!/bin/bash
# usage: make_boot.sh [system_wrapper.bit]
# Uses bootgen from the Vivado container (vivado_container must be running) to make
#   build/BOOT.BIN       the firmware as first stage boot loader: copy it to the SD card (FAT32), board boot jumpers on SD
#                        (BOOT_OUT=name writes a different file name instead; the card needs the file called BOOT.BIN)
#   build/system.bit.bin the bitstream in the form the PCAP loader needs (only when a .bit is given)
set -e
HERE=$(cd "$(dirname "$0")" && pwd)
# VIVADO_HOST_DIR is the folder of the host that the container sees as /home/user (default: the vivado-on-silicon-mac setup)
VIVADO_HOST_DIR=${VIVADO_HOST_DIR:-$HOME/Desktop/vivado-on-silicon-mac-main}
STAGE_HOST=$VIVADO_HOST_DIR/chrispu_boot_stage
STAGE=/home/user/chrispu_boot_stage
BOOTGEN="source /home/user/Xilinx/Vivado/2021.1/settings64.sh && bootgen"
mkdir -p "$HERE/../build" "$STAGE_HOST"
[ -f "$HERE/fw.elf" ] || (cd "$HERE" && make)
cp "$HERE/fw.elf" "$STAGE_HOST/fw.elf"
printf 'the_ROM_image:\n{\n  [bootloader] %s/fw.elf\n}\n' "$STAGE" > "$STAGE_HOST/boot.bif"
docker exec -u user vivado_container bash -c "cd $STAGE && $BOOTGEN -image boot.bif -arch zynq -o BOOT.BIN -w on"
cp "$STAGE_HOST/BOOT.BIN" "$HERE/../build/${BOOT_OUT:-BOOT.BIN}"
if [ -n "$1" ]; then
  cp "$1" "$STAGE_HOST/system.bit"
  printf 'all:\n{\n  %s/system.bit\n}\n' "$STAGE" > "$STAGE_HOST/bit.bif"
  docker exec -u user vivado_container bash -c "cd $STAGE && $BOOTGEN -image bit.bif -arch zynq -process_bitstream bin -w on"
  cp "$STAGE_HOST/system.bit.bin" "$HERE/../build/system.bit.bin"
fi
rm -rf "$STAGE_HOST"
ls -l "$HERE/../build"
