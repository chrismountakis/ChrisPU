# Builds the official riscv-tests (rv32ui, rv32um) for GoonChrisPU.
# Output: build/<suite>-<test>.bin (flat image loaded at address 0) and .dump
CC      = riscv64-elf-gcc
OBJCOPY = riscv64-elf-objcopy
OBJDUMP = riscv64-elf-objdump
CFLAGS  = -march=rv32im_zifencei -mabi=ilp32 -nostdlib -nostartfiles -static \
          -Ienv -Iriscv-tests/isa/macros/scalar -Tenv/link.ld

SUITES  = rv32ui rv32um
SRCS    = $(foreach s,$(SUITES),$(wildcard riscv-tests/isa/$(s)/*.S))
BINS    = $(foreach f,$(SRCS),build/$(notdir $(patsubst %/,%,$(dir $(f))))-$(basename $(notdir $(f))).bin)

all: $(BINS)

build/%.elf:
	@mkdir -p build
	$(CC) $(CFLAGS) riscv-tests/isa/$(firstword $(subst -, ,$*))/$(word 2,$(subst -, ,$*)).S -o $@

build/%.bin: build/%.elf
	$(OBJCOPY) -O binary $< $@
	$(OBJDUMP) -d $< > build/$*.dump

clean:
	rm -rf build

.PRECIOUS: build/%.elf
