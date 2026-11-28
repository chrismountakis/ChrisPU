`ifdef RVFI
import constants::*;

// RVFI tap for ChrisPU (verification only, compiled with +define+RVFI).
//
// RVFI wants one record per retired instruction. The ROB only keeps rd, the result and
// a few flags, so this module keeps a side table indexed by ROB slot:
//
//   dispatch  : pc, raw instruction, rs1/rs2 numbers, default next pc (pc+4, or pc+imm for JAL)
//   reg read  : rs1/rs2 values, the same PRF read data the EXU latches
//   br resolve: next pc of branches and JALR (brupdate.target is the real next pc)
//
// and reads that table at ROB head + lane when the ROB commits. Nothing here feeds back
// into the core. The RVFI outputs are combinational, valid in the cycle the ROB commits.
//
//   address gen: the memory address of loads and stores, by ROB slot
//   store data  : the data written by the store-data lane, by STQ slot (a store's STQ slot is
//                 fixed at dispatch and is not reused before the store commits)
//
// Memory fields at commit: mem_addr, rmask/wmask (byte lanes from the size and the address offset),
// store data in wdata (lane aligned), the loaded value (as written to rd) in rdata. For loads and
// stores rs1 is recovered as address - immediate and rs2 (stores) is the store data.
//
// Not covered yet (documented, not forgotten):
//   * the halting instruction (all-zero word / illegal) never commits, so it has no record;
//     the testbench uses done_flag/illegal_flag for the end of the program
//   * rvfi_trap is always 0 (no exceptions)
module rvfi_tap (
    input  logic clk,
    input  logic rst,
    input  logic rollback,
    input  brupdate_t brupdate,

    // Dispatch into the ROB
    input  logic [ISSUE_WIDTH-1:0]                  dis_en,
    input  uop_t [ISSUE_WIDTH-1:0]                  dis_uop,
    input  logic [ROB_ADDR_W-1:0]                   rob_tail_idx,

    // Register read stage (same data the EXU latches)
    input  logic [INT_ISSUE_PORTS-1:0]                 rrd_live,
    input  logic [INT_ISSUE_PORTS-1:0][ROB_ADDR_W-1:0] rrd_rob_idx,
    input  logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]   rrd_rs1_data,
    input  logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]   rrd_rs2_data,

    // Address generation and store data (LSU side)
    input  logic                                    agen_valid,
    input  logic [ROB_ADDR_W-1:0]                   agen_rob_idx,
    input  logic [ADDR_LEN-1:0]                     agen_addr,
    input  logic                                    dgen_valid,
    input  logic [STQ_ADDR_W-1:0]                   dgen_stq_idx,
    input  logic [DATA_LEN-1:0]                     dgen_data,

    // ROB commit
    input  logic [ROB_ADDR_W-1:0]                   rob_head_idx,
    input  logic [ISSUE_WIDTH-1:0]                  com_valid,
    input  rob_uop_t [ISSUE_WIDTH-1:0]              com_uop,
    input  logic [ISSUE_WIDTH-1:0][DATA_LEN-1:0]    com_result,

    // RVFI (flat, riscv-formal layout, one channel per commit lane)
    output logic [ISSUE_WIDTH-1:0]                  rvfi_valid,
    output logic [ISSUE_WIDTH*64-1:0]               rvfi_order,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_insn,
    output logic [ISSUE_WIDTH-1:0]                  rvfi_trap,
    output logic [ISSUE_WIDTH-1:0]                  rvfi_halt,
    output logic [ISSUE_WIDTH-1:0]                  rvfi_intr,
    output logic [ISSUE_WIDTH*2-1:0]                rvfi_mode,
    output logic [ISSUE_WIDTH*2-1:0]                rvfi_ixl,
    output logic [ISSUE_WIDTH*5-1:0]                rvfi_rs1_addr,
    output logic [ISSUE_WIDTH*5-1:0]                rvfi_rs2_addr,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_rs1_rdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_rs2_rdata,
    output logic [ISSUE_WIDTH*5-1:0]                rvfi_rd_addr,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_rd_wdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_pc_rdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_pc_wdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_mem_addr,
    output logic [ISSUE_WIDTH*4-1:0]                rvfi_mem_rmask,
    output logic [ISSUE_WIDTH*4-1:0]                rvfi_mem_wmask,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_mem_rdata,
    output logic [ISSUE_WIDTH*32-1:0]               rvfi_mem_wdata
);

    // Side table, one entry per ROB slot
    logic [31:0]            t_pc      [ROB_SIZE];
    logic [31:0]            t_insn    [ROB_SIZE];
    logic [31:0]            t_next_pc [ROB_SIZE];
    logic [31:0]            t_rs1     [ROB_SIZE];
    logic [31:0]            t_rs2     [ROB_SIZE];
    logic [ARF_ADDR_LEN-1:0] t_lrs1   [ROB_SIZE];
    logic [ARF_ADDR_LEN-1:0] t_lrs2   [ROB_SIZE];
    logic                   t_ld      [ROB_SIZE];
    logic                   t_st      [ROB_SIZE];
    logic [1:0]             t_msize   [ROB_SIZE];
    logic [STQ_ADDR_W-1:0]  t_stq     [ROB_SIZE];
    logic [31:0]            t_maddr   [ROB_SIZE];
    logic [31:0]            st_data   [STQ_SIZE];

    // Written at dispatch: same slot the ROB uses (rob_tail + lane), same rollback gating
    always_ff @(posedge clk) begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (dis_en[w] && !rollback) begin
                automatic logic [ROB_ADDR_W-1:0] i = rob_tail_idx + ROB_ADDR_W'(w);
                t_pc[i]      <= dis_uop[w].pc;
                t_insn[i]    <= dis_uop[w].insn;
                t_lrs1[i]    <= dis_uop[w].lrs1;
                t_lrs2[i]    <= dis_uop[w].lrs2;
                t_rs1[i]     <= '0;
                t_rs2[i]     <= '0;
                t_ld[i]      <= dis_uop[w].uses_ldq;
                t_st[i]      <= dis_uop[w].uses_stq;
                t_stq[i]     <= dis_uop[w].stq_idx[STQ_ADDR_W-1:0];
                t_maddr[i]   <= '0;
                case (dis_uop[w].uop)
                    LB, LBU, SB: t_msize[i] <= 2'd0;
                    LH, LHU, SH: t_msize[i] <= 2'd1;
                    default:     t_msize[i] <= 2'd2;
                endcase
                // A store of x0 never gets a DGEN write: its data is 0
                if (dis_uop[w].uses_stq)
                    st_data[dis_uop[w].stq_idx[STQ_ADDR_W-1:0]] <= '0;
                // JAL is resolved in the frontend and never reaches the branch unit
                t_next_pc[i] <= (dis_uop[w].uop == JAL) ? (dis_uop[w].pc + dis_uop[w].imm)
                                                         : (dis_uop[w].pc + 32'd4);
            end
        end

        // Operand values, one lane per int issue port
        for (int p = 0; p < INT_ISSUE_PORTS; p++) begin
            if (rrd_live[p]) begin
                t_rs1[rrd_rob_idx[p]] <= (t_lrs1[rrd_rob_idx[p]] == '0) ? 32'd0 : rrd_rs1_data[p];
                t_rs2[rrd_rob_idx[p]] <= (t_lrs2[rrd_rob_idx[p]] == '0) ? 32'd0 : rrd_rs2_data[p];
            end
        end

        // Memory address of loads and stores, and the data of stores
        if (agen_valid)
            t_maddr[agen_rob_idx] <= agen_addr;
        if (dgen_valid)
            st_data[dgen_stq_idx] <= dgen_data;

        // Real next pc of conditional branches and JALR
        if (brupdate.valid)
            t_next_pc[brupdate.rob_idx] <= brupdate.target;
    end

    // Retire counter: lane 0 is always older than lane 1
    logic [63:0] order_cnt;
    always_ff @(posedge clk) begin
        if (rst) order_cnt <= '0;
        else     order_cnt <= order_cnt + 64'(com_valid[0]) + (ISSUE_WIDTH > 1 ? 64'(com_valid[1]) : 64'd0);
    end

    always_comb begin
        rvfi_valid     = com_valid;
        rvfi_order     = '0;
        rvfi_insn      = '0;
        rvfi_trap      = '0;
        rvfi_halt      = '0;
        rvfi_intr      = '0;
        rvfi_mode      = '0;
        rvfi_ixl       = '0;
        rvfi_rs1_addr  = '0;
        rvfi_rs2_addr  = '0;
        rvfi_rs1_rdata = '0;
        rvfi_rs2_rdata = '0;
        rvfi_rd_addr   = '0;
        rvfi_rd_wdata  = '0;
        rvfi_pc_rdata  = '0;
        rvfi_pc_wdata  = '0;
        rvfi_mem_addr  = '0;
        rvfi_mem_rmask = '0;
        rvfi_mem_wmask = '0;
        rvfi_mem_rdata = '0;
        rvfi_mem_wdata = '0;

        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            automatic logic [ROB_ADDR_W-1:0] i = rob_head_idx + ROB_ADDR_W'(w);
            if (com_valid[w]) begin
                rvfi_order[w*64 +: 64]    = order_cnt + 64'(w);
                rvfi_insn[w*32 +: 32]     = t_insn[i];
                rvfi_mode[w*2 +: 2]       = 2'd3;      // machine mode
                rvfi_ixl[w*2 +: 2]        = 2'd1;      // XLEN = 32
                rvfi_rs1_addr[w*5 +: 5]   = t_lrs1[i];
                rvfi_rs2_addr[w*5 +: 5]   = t_lrs2[i];
                rvfi_rs1_rdata[w*32 +: 32] = t_rs1[i];
                rvfi_rs2_rdata[w*32 +: 32] = t_rs2[i];
                rvfi_rd_addr[w*5 +: 5]    = com_uop[w].lrd;
                // x0 reads as zero whatever the pipeline produced
                rvfi_rd_wdata[w*32 +: 32] = (com_uop[w].lrd == '0) ? 32'd0 : com_result[w];
                rvfi_pc_rdata[w*32 +: 32] = t_pc[i];
                rvfi_pc_wdata[w*32 +: 32] = t_next_pc[i];

                if (t_ld[i] || t_st[i]) begin
                    automatic logic [31:0] imm  = t_ld[i] ? {{20{t_insn[i][31]}}, t_insn[i][31:20]}
                                                          : {{20{t_insn[i][31]}}, t_insn[i][31:25], t_insn[i][11:7]};
                    automatic logic [1:0]  off  = t_maddr[i][1:0];
                    automatic logic [3:0]  mask = (t_msize[i] == 2'd0) ? (4'b0001 << off)
                                                : (t_msize[i] == 2'd1) ? (4'b0011 << off) : 4'b1111;
                    rvfi_mem_addr[w*32 +: 32]  = t_maddr[i];
                    rvfi_mem_rmask[w*4 +: 4]   = t_ld[i] ? mask : 4'b0;
                    rvfi_mem_wmask[w*4 +: 4]   = t_st[i] ? mask : 4'b0;
                    rvfi_mem_rdata[w*32 +: 32] = t_ld[i] ? com_result[w] : 32'd0;
                    rvfi_mem_wdata[w*32 +: 32] = t_st[i] ? (st_data[t_stq[i]] << (8 * off)) : 32'd0;
                    rvfi_rs1_rdata[w*32 +: 32] = (t_lrs1[i] == '0) ? 32'd0 : (t_maddr[i] - imm);
                    rvfi_rs2_rdata[w*32 +: 32] = t_st[i] ? st_data[t_stq[i]] : t_rs2[i];
                end
            end
        end
    end
endmodule
`endif
