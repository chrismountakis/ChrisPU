# ChrisPU verification entry point
# the Vivado build is unaffected.
VERIF_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
SPIKE_BIN := $(VERIF_DIR)/build/spike/bin
export PATH := $(SPIKE_BIN):$(PATH)

.PHONY: tools-check
tools-check:
	@fail=0; \
	chk() { if command -v $$1 >/dev/null 2>&1; then printf "  %-18s ok   %s\n" $$1 "$$($$2 2>&1 | head -1)"; \
	        else printf "  %-18s MISSING\n" $$1; fail=1; fi; }; \
	echo "ChrisPU verification tools:"; \
	chk verilator      "verilator --version"; \
	chk spike          "spike --help"; \
	chk riscv64-elf-gcc "riscv64-elf-gcc --version"; \
	chk python3        "python3 --version"; \
	python3 -c "import cocotb; print('  cocotb             ok  ', cocotb.__version__)" 2>/dev/null || { echo "  cocotb             MISSING"; fail=1; }; \
	for d in riscv-dv riscv-isa-sim; do \
	  [ -d $(VERIF_DIR)/third_party/$$d ] && echo "  $$d (source)   ok" || { echo "  $$d MISSING"; fail=1; }; done; \
	exit $$fail

# ---- RVFI simulation (Verilator) -------------------------------------------------
ROOT      := $(abspath $(VERIF_DIR)/..)
OBJ       := $(VERIF_DIR)/build/obj_rvfi
SIM       := $(OBJ)/VChrisPU
RTL_FILES := $(shell grep -v '^//' $(VERIF_DIR)/rtl.f | sed 's|^|$(ROOT)/|')

# Builds the core with +define+RVFI and the C++ harness. The normal RTL build never defines RVFI.
$(SIM): $(RTL_FILES) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp
	@echo "verilator: building RVFI model (log: $(OBJ).log)"
	@mkdir -p $(OBJ)
	@verilator --cc --exe --build -j 8 --sv -Wno-fatal -Wno-lint -Wno-style \
	  +define+RVFI +define+SVA --assert --no-timing --top-module ChrisPU --Mdir $(OBJ) -o VChrisPU \
	  $(RTL_FILES) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp > $(OBJ).log 2>&1 \
	  || { tail -30 $(OBJ).log; exit 1; }

.PHONY: rvfi-build rvfi-test
rvfi-build: $(SIM)

# Every riscv-test through the RVFI build + self-consistency checks. ISA_DIR=<dir with *.bin>
rvfi-test: $(SIM)
	@python3 $(VERIF_DIR)/cosim/run_rvfi.py $(ARGS)

# ---- Spike co-simulation ------------------------------------------------------------
# Same RVFI build, but fetch starts at BASE so the ELF Spike runs is the ELF ChrisPU runs.
BASE      ?= 0x80000000
OBJ_CO    := $(VERIF_DIR)/build/obj_cosim
SIM_CO    := $(OBJ_CO)/VChrisPU

$(SIM_CO): $(RTL_FILES) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp
	@echo "verilator: building co-sim model, entry $(BASE) (log: $(OBJ_CO).log)"
	@mkdir -p $(OBJ_CO)
	@verilator --cc --exe --build -j 8 --sv -Wno-fatal -Wno-lint -Wno-style \
	  +define+RVFI +define+SVA --assert --no-timing "+define+CHRISPU_ENTRY=32'h$(patsubst 0x%,%,$(BASE))" --top-module ChrisPU \
	  --Mdir $(OBJ_CO) -o VChrisPU \
	  $(RTL_FILES) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp > $(OBJ_CO).log 2>&1 \
	  || { tail -30 $(OBJ_CO).log; exit 1; }

.PHONY: cosim-build tests cosim
cosim-build: $(SIM_CO)

tests:
	@python3 $(VERIF_DIR)/cosim/build_tests.py --base $(BASE)

# ChrisPU vs Spike, every test. ARGS="rv32ui-add" to filter.
cosim: $(SIM_CO) tests
	@python3 $(VERIF_DIR)/cosim/cosim.py --sim $(SIM_CO) --base $(BASE) $(ARGS)

# ---- Random regression -------------------------------------------------------------------
SEEDS ?= 200
.PHONY: regress
# make regress SEEDS=500 [START=0] [LEN=200] [PROFILE=branchy]
regress: $(SIM_CO)
	@python3 $(VERIF_DIR)/gen/regress.py --seeds $(SEEDS) $(if $(START),--start $(START)) \
	  $(if $(LEN),--len $(LEN)) $(if $(PROFILE),--profile $(PROFILE)) --base $(BASE)

# ---- RTL code coverage (Verilator line + toggle) ------------------------------------------
OBJ_COV := $(VERIF_DIR)/build/obj_cov
SIM_COV := $(OBJ_COV)/VChrisPU

$(SIM_COV): $(RTL_FILES) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp
	@echo "verilator: building coverage model (log: $(OBJ_COV).log)"
	@mkdir -p $(OBJ_COV)
	@verilator --cc --exe --build -j 8 --sv -Wno-fatal -Wno-lint -Wno-style --coverage-line --coverage-toggle --coverage-user \
	  +define+RVFI +define+SVA --assert --no-timing "+define+CHRISPU_ENTRY=32'h$(patsubst 0x%,%,$(BASE))" --top-module ChrisPU \
	  --Mdir $(OBJ_COV) -o VChrisPU \
	  $(RTL_FILES) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp > $(OBJ_COV).log 2>&1 \
	  || { tail -30 $(OBJ_COV).log; exit 1; }

.PHONY: cov-build cov-regress cov-report
cov-build: $(SIM_COV)
cov-regress: $(SIM_COV)
	@python3 $(VERIF_DIR)/gen/regress.py --cov --seeds $(SEEDS) --out $(VERIF_DIR)/build/regress_cov --base $(BASE)
cov-report:
	@python3 $(VERIF_DIR)/gen/covreport.py $(VERIF_DIR)/build/regress_cov/cov $(ARGS)

# ---- SVA check: every assertion is clean on all workloads AND fires when forced to fail ----------
.PHONY: sva-check
sva-check: tests
	@python3 $(VERIF_DIR)/sva/check_sva.py $(ARGS)

# ---- Hostile cache + random initial state ---------------------------------------------------------
# The data port (dmem_axi) is replaced by models/dcache_stub_hostile.sv: loads miss, get NACKed, wait for
# retry hints; the request port has back-pressure; stores are acked, NACKed or left pending. Registers
# start from random values (--x-initial unique). Knobs and the random seed are plusargs (see the model).
OBJ_H       := $(VERIF_DIR)/build/obj_hostile
SIM_H       := $(OBJ_H)/VChrisPU
RTL_FILES_H := $(RTL_FILES) $(VERIF_DIR)/models/dcache_stub_hostile.sv

$(SIM_H): $(RTL_FILES) $(VERIF_DIR)/models/dcache_stub_hostile.sv $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp
	@echo "verilator: building hostile-cache model (log: $(OBJ_H).log)"
	@mkdir -p $(OBJ_H)
	@verilator --cc --exe --build -j 8 --sv -Wno-fatal -Wno-lint -Wno-style --x-initial unique --x-assign unique \
	  +define+RVFI +define+SVA +define+HOSTILE_CACHE --assert --no-timing "+define+CHRISPU_ENTRY=32'h$(patsubst 0x%,%,$(BASE))" --top-module ChrisPU \
	  --Mdir $(OBJ_H) -o VChrisPU \
	  $(RTL_FILES_H) $(VERIF_DIR)/rvfi/rvfi_tap.sv $(VERIF_DIR)/sva/chrispu_sva.sv $(VERIF_DIR)/cosim/tb_main.cpp > $(OBJ_H).log 2>&1 \
	  || { tail -30 $(OBJ_H).log; exit 1; }

.PHONY: hostile-build cosim-hostile regress-hostile
hostile-build: $(SIM_H)
cosim-hostile: $(SIM_H) tests
	@python3 $(VERIF_DIR)/cosim/cosim.py --sim $(SIM_H) --base $(BASE) --hostile $(ARGS)
regress-hostile: $(SIM_H)
	@python3 $(VERIF_DIR)/gen/regress.py --hostile --sim $(SIM_H) --seeds $(SEEDS) $(if $(START),--start $(START)) \
	  $(if $(LEN),--len $(LEN)) $(if $(PROFILE),--profile $(PROFILE)) --out $(VERIF_DIR)/build/regress_hostile --base $(BASE)

# ---- Everything: what to run after any RTL change ----------------------------------------------------
.PHONY: all-checks
all-checks: cosim sva-check regress regress-hostile cosim-hostile

# local extras, not part of the published tree
-include $(VERIF_DIR)/local/local.mk
