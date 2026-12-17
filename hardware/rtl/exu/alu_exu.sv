import constants::*;

// ALU execute unit
// one-cycle result, written back a cycle later
// BR_PORT also resolves branches
module alu_exu #(
    parameter HAS_BRANCH = 0
)(
    input  logic clk,
    input  logic rst,

    // From RRD
    input  logic                exe_valid,
    input  uop_t                exe_uop,
    input  logic [DATA_LEN-1:0] exe_op_a,
    input  logic [DATA_LEN-1:0] exe_op_b,

    // Branch Recovery
    input  brupdate_t brupdate,

    // From ROB
    input  logic rollback,

    // EXE bypass: result for operand reads this cycle
    output logic                    byp_valid,
    output logic [PRF_ADDR_LEN-1:0] byp_prd,
    output logic [DATA_LEN-1:0]     byp_data,

    // To CDB (WB stage: writes the PRF one cycle after EXE)
    output logic                    cdb_valid,
    output logic [PRF_ADDR_LEN-1:0] cdb_prd,
    output logic [DATA_LEN-1:0]     cdb_data,

    // To ROB Writeback
    output logic                  rob_wb_valid,
    output logic [ROB_ADDR_W-1:0] rob_wb_idx,
    output logic                  rob_wb_exc,
    output logic [DATA_LEN-1:0]   rob_wb_data,

    // Branch resolution, a cycle after EXE (HAS_BRANCH only)
    output brupdate_t br_resolve
);

    logic [DATA_LEN-1:0] alu_result;
    logic                br_taken;

    alu alu_inst (
        .port_a       (exe_op_a),
        .port_b       (exe_op_b),
        .uop          (exe_uop.uop),
        .alu_result   (alu_result),
        .branch_taken (br_taken)
    );

    // A predicted return has offset 0 (target = rs1) and carries the predicted target in imm
    logic                ret_pred;
    logic [DATA_LEN-1:0] jalr_target;
    assign ret_pred    = exe_uop.uop == JALR && exe_uop.pred_taken;
    assign jalr_target = ret_pred ? exe_op_a : alu_result;

    logic is_jump;
    assign is_jump = (exe_uop.uop == JAL) || (exe_uop.uop == JALR);

    logic live;
    assign live = exe_valid && !br_killed(exe_uop.br_mask, brupdate);
    
    assign byp_valid = live && exe_uop.uses_prf;
    assign byp_prd   = exe_uop.prd;
    assign byp_data  = is_jump ? exe_uop.pc + DATA_LEN'(4) : alu_result;

    // WB: PRF write and ROB completion one cycle after EXE.
    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            cdb_valid    <= 1'b0;
            rob_wb_valid <= 1'b0;
        end else begin
            cdb_valid    <= byp_valid;
            rob_wb_valid <= live;
        end

        cdb_prd     <= byp_prd;
        cdb_data    <= byp_data;
        rob_wb_idx  <= exe_uop.rob_idx;
        rob_wb_data <= byp_data;
    end

    assign rob_wb_exc = 1'b0; 

    if (HAS_BRANCH) begin : g_branch
        always_ff @(posedge clk) begin
            if (rst || rollback) begin
                br_resolve.valid      <= 1'b0;
                br_resolve.mispredict <= 1'b0;
            end else begin
                br_resolve.valid      <= live && exe_uop.is_branch;
                // predecode already checked the target of a predicted-taken branch, except a JALR's (a return's is checked
                // against the stack there, an indirect jump's only here). An unpredicted JALR always mispredicts (pred_taken is 0)
                br_resolve.mispredict <= live && exe_uop.is_branch
                                      && (br_taken != exe_uop.pred_taken
                                          || (ret_pred && jalr_target[DATA_LEN-1:1] != exe_uop.imm[DATA_LEN-1:1]));
            end

            br_resolve.tag     <= exe_uop.br_tag;
            br_resolve.rob_idx <= exe_uop.rob_idx;
            br_resolve.ldq_idx <= exe_uop.ldq_idx;
            br_resolve.stq_idx <= exe_uop.stq_idx;
            br_resolve.br_mask <= exe_uop.br_mask;
            if (brupdate.valid)
                br_resolve.br_mask[brupdate.tag] <= 1'b0;

            if (exe_uop.uop == JALR)
                br_resolve.target <= {jalr_target[DATA_LEN-1:1], 1'b0};
            else if (br_taken)
                br_resolve.target <= exe_uop.pc + exe_uop.imm;
            else
                br_resolve.target <= exe_uop.pc + ADDR_LEN'(4);

            br_resolve.cfi     <= (exe_uop.uop == JALR) ? CFI_JALR : CFI_BR;
            br_resolve.btb_ind <= exe_uop.uop == JALR && !exe_uop.is_ret && (exe_uop.pred_taken || exe_uop.imm == '0);
            br_resolve.taken   <= br_taken;
            br_resolve.pc      <= exe_uop.pc;
            br_resolve.ghr     <= exe_uop.ghr;
            br_resolve.ctr     <= exe_uop.ctr;
            br_resolve.ras_ptr <= exe_uop.ras_ptr;
        end
    end else begin : g_no_branch
        assign br_resolve = '0;
    end
endmodule
