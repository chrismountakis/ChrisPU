# Builds BOOT.BIN content (fw.elf) with the arm-none-eabi toolchain from a Docker image, nothing to install on the Mac.
#   make image    one time: builds the toolchain image (firmware/docker)
#   make          fw.elf (the firmware that boots from the SD card)
# -mno-unaligned-access: the MMU is off, so all data accesses are strongly ordered and an unaligned load faults.
# Our own sources are in this folder; vendor/ holds the Xilinx drivers (sdps, xilffs, uartps, iicps, standalone) and
# vendor/shim the hand-written replacements for what Vitis generates (xparameters.h, bspconfig.h, cache stubs).
DOCKER = docker run --rm -v $(abspath ..):/work -w /work/firmware chrispu-armgcc
UART_BAUD ?= 230400
INC = -I. -Ivendor/shim -Ivendor/standalone -Ivendor/sdps -Ivendor/xilffs -Ivendor/uartps -Ivendor/iicps
CFLAGS = -DUART_BAUD=$(UART_BAUD) -DINLINE=inline -include bspconfig.h -mcpu=cortex-a9 -marm -mfloat-abi=soft -mno-unaligned-access -O2 -Wall \
         -ffreestanding -fno-builtin -nostdlib -fno-tree-loop-distribute-patterns -ffunction-sections -fdata-sections $(INC)
LDFLAGS = -T link.ld -Wl,--gc-sections

OWN = start.S main.c platform.c loader.c hostcmd.c libc_min.c
VENDOR = vendor/sdps/xsdps.c vendor/sdps/xsdps_card.c vendor/sdps/xsdps_g.c vendor/sdps/xsdps_host.c vendor/sdps/xsdps_options.c vendor/sdps/xsdps_sinit.c \
         vendor/xilffs/ff.c vendor/xilffs/diskio.c vendor/xilffs/ffsystem.c vendor/xilffs/ffunicode.c \
         vendor/uartps/xuartps.c vendor/uartps/xuartps_hw.c vendor/uartps/xuartps_g.c vendor/uartps/xuartps_sinit.c vendor/uartps/xuartps_options.c \
         vendor/iicps/xiicps.c vendor/iicps/xiicps_g.c vendor/iicps/xiicps_hw.c vendor/iicps/xiicps_master.c vendor/iicps/xiicps_options.c \
         vendor/iicps/xiicps_sinit.c vendor/iicps/xiicps_xfer.c \
         vendor/standalone/xil_assert.c vendor/standalone/xil_printf.c vendor/standalone/xil_mem.c vendor/standalone/xplatform_info.c \
         vendor/standalone/sleep.c vendor/standalone/usleep.c vendor/standalone/xil_sleepcommon.c vendor/standalone/xtime_l.c
HEADERS = $(wildcard *.h vendor/*/*.h ../software/common/boardmap.h)

.PHONY: all image clean
all: fw.elf
image:
	docker build -t chrispu-armgcc docker

# the Xilinx sources are compiled once into a library (their warnings are not ours to fix)
build/vendor.a: $(VENDOR) $(HEADERS) Makefile
	rm -rf build/vendor && mkdir -p build/vendor
	$(DOCKER) bash -c 'set -e; for f in $(VENDOR); do arm-none-eabi-gcc $(CFLAGS) -w -c $$f -o build/vendor/$$(basename $$f .c).o; done; \
	                   rm -f build/vendor.a; arm-none-eabi-ar rcs build/vendor.a build/vendor/*.o'

fw.elf: $(OWN) ps7_init.c $(HEADERS) link.ld build/vendor.a Makefile
	$(DOCKER) arm-none-eabi-gcc $(CFLAGS) $(LDFLAGS) -Wl,-Map=fw.map $(OWN) ps7_init.c build/vendor.a -o fw.elf -lgcc
	$(DOCKER) arm-none-eabi-size fw.elf

clean:
	rm -rf build fw.elf fw.map
