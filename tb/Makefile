ifndef TESTCASE
default_target:
	@rm -f sim_integer.log sim_random.log sim_dep_chain.log sim_ext_ops.log sim_halt.log sim_mul.log sim_jal.log sim_muldiv.log sim_div_stress.log sim_fence.log
	@echo "================================================================="
	@echo " [1/10] Running Pure Integer Pipeline Test (test_cpu_integer)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_integer | tee sim_integer.log
	@echo ""
	@echo "================================================================="
	@echo " [2/10] Running Mixed Branch Pipeline Test (test_cpu_random)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_random | tee sim_random.log
	@echo ""
	@echo "================================================================="
	@echo " [3/10] Running Dependency Chain Stall Test (test_cpu_dep_chain)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_dep_chain | tee sim_dep_chain.log
	@echo ""
	@echo "================================================================="
	@echo " [4/10] Running LUI/AUIPC/MUL Mix Test (test_cpu_ext_ops)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_ext_ops | tee sim_ext_ops.log
	@echo ""
	@echo "================================================================="
	@echo " [5/10] Running Halt / done_flag Test (test_cpu_halt)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_halt | tee sim_halt.log
	@echo ""
	@echo "================================================================="
	@echo " [6/10] Running MUL Test (test_cpu_mul)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_mul | tee sim_mul.log
	@echo ""
	@echo "================================================================="
	@echo " [7/10] Running JAL Mix Test (test_cpu_jal)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_jal | tee sim_jal.log
	@echo ""
	@echo "================================================================="
	@echo " [8/10] Running MUL/DIV Mix Test (test_cpu_muldiv)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_muldiv | tee sim_muldiv.log
	@echo ""
	@echo "================================================================="
	@echo " [9/10] Running DIV Kill / WB Contention Test (test_cpu_div_stress)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_div_stress | tee sim_div_stress.log
	@echo ""
	@echo "================================================================="
	@echo " [10/10] Running FENCE Mix Test (test_cpu_fence)..."
	@echo "================================================================="
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) TESTCASE=test_cpu_fence | tee sim_fence.log
	@echo ""
	@echo "================================================================="
	@echo "                CPU VERIFICATION & IPC SUMMARY                   "
	@echo "================================================================="
	@grep -E "(SUCCESS|IPC|Branches Executed|Branches Taken|STUCK|MISMATCH)" sim_integer.log sim_random.log sim_dep_chain.log sim_ext_ops.log sim_halt.log sim_mul.log sim_jal.log sim_muldiv.log sim_div_stress.log sim_fence.log | grep "test_cpu" | sed -E 's/.*(INFO|ERROR) +test +//' || true
	@echo "================================================================="
else
default_target: sim
endif

# Official riscv-tests (rv32ui, rv32um): builds them in ../sw, then runs every test on the CPU
.PHONY: isa
isa:
	@$(MAKE) -C ../sw
	@$(MAKE) -f $(firstword $(MAKEFILE_LIST)) MODULE=test_isa TESTCASE=test_riscv_tests | tee sim_isa.log
	@grep "\[isa\]" sim_isa.log | sed 's/.*\[isa\] //'

SIM ?= verilator
TOPLEVEL_LANG ?= verilog

VERILOG_SOURCES += $(PWD)/../rtl/constants.sv
VERILOG_SOURCES += $(PWD)/../rtl/frontend/bpu/gshare.sv
VERILOG_SOURCES += $(PWD)/../rtl/frontend/bpu/btb.sv
VERILOG_SOURCES += $(PWD)/../rtl/frontend/fetch_skid_buffer.sv
VERILOG_SOURCES += $(PWD)/../rtl/frontend/predecode.sv
VERILOG_SOURCES += $(PWD)/../rtl/frontend/fetch_stage.sv
VERILOG_SOURCES += $(PWD)/../rtl/decode.sv
VERILOG_SOURCES += $(PWD)/../rtl/dec_rename_q.sv
VERILOG_SOURCES += $(PWD)/../rtl/rename/rename_unit.sv
VERILOG_SOURCES += $(PWD)/../rtl/rename/rat.sv
VERILOG_SOURCES += $(PWD)/../rtl/rename/free_list.sv
VERILOG_SOURCES += $(PWD)/../rtl/rename/branch_mask_gen.sv
VERILOG_SOURCES += $(PWD)/../rtl/rename/busy_table.sv
VERILOG_SOURCES += $(PWD)/../rtl/dispatch.sv
VERILOG_SOURCES += $(PWD)/../rtl/issue/int_iq.sv
VERILOG_SOURCES += $(PWD)/../rtl/issue/issue_unit.sv
VERILOG_SOURCES += $(PWD)/../rtl/prf.sv
VERILOG_SOURCES += $(PWD)/../rtl/exu/alu.sv
VERILOG_SOURCES += $(PWD)/../rtl/exu/rrd.sv
VERILOG_SOURCES += $(PWD)/../rtl/exu/alu_exu.sv
VERILOG_SOURCES += $(PWD)/../rtl/exu/mul_exu.sv
VERILOG_SOURCES += $(PWD)/../rtl/exu/div_exu.sv
VERILOG_SOURCES += $(PWD)/../rtl/exu/int_exu_top.sv
VERILOG_SOURCES += $(PWD)/../rtl/rob.sv
VERILOG_SOURCES += $(PWD)/../rtl/cpu.sv

# Enable SystemVerilog support in Verilator and suppress warnings
EXTRA_ARGS += --trace --sv -Wno-fatal -Wno-lint

# Per-cycle fetch trace: make FETCH_DEBUG=1
ifdef FETCH_DEBUG
EXTRA_ARGS += +define+FETCH_DEBUG
endif

TOPLEVEL = ChrisPU
MODULE = test_cpu

include $(shell cocotb-config --makefiles)/Makefile.sim
