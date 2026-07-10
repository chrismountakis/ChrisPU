import constants::*;

module int_exu (
    input  logic clk,
    input  logic rst,
    input  logic kill,

    // From Issue
    input  logic iss_valid,
    input  uop_t iss_uop,

    // To/From PRF 
    output logic [PRF_ADDR_LEN-1:0] prf_rs1_addr,
    output logic [PRF_ADDR_LEN-1:0] prf_rs2_addr,
    input  logic [DATA_LEN-1:0]     prf_rs1_data,
    input  logic [DATA_LEN-1:0]     prf_rs2_data,

    // To CDB (cpu assigns to port 0)
    output logic                    cdb_valid,
    output logic [PRF_ADDR_LEN-1:0] cdb_pdst,
    output logic [DATA_LEN-1:0]     cdb_data,

    // To CDB (cpu assigns to port 1 for MUL)
    output logic                    cdb_valid_1,
    output logic [PRF_ADDR_LEN-1:0] cdb_pdst_1,
    output logic [DATA_LEN-1:0]     cdb_data_1,

    // To ROB Writeback
    output logic                  rob_wb_valid,
    output logic [ROB_ADDR_W-1:0] rob_wb_idx,
    output logic                  rob_wb_exc,

    output logic                  rob_wb_valid_1,
    output logic [ROB_ADDR_W-1:0] rob_wb_idx_1,
    output logic                  rob_wb_exc_1,

    output logic                  brupdate_valid,
    output logic                  brupdate_mispredict,
    output logic [BR_TAG_LEN-1:0] brupdate_tag,
    output logic [MAX_BR-1:0]     brupdate_uop_mask,
    output logic [ROB_ADDR_W-1:0] brupdate_rob_idx,
    output logic [DATA_LEN-1:0]   brtarget
);

    
    assign prf_rs1_addr = iss_uop.prs1;
    assign prf_rs2_addr = iss_uop.prs2;

    logic [DATA_LEN-1:0] next_op_a;
    logic [DATA_LEN-1:0] next_op_b;

    always_comb begin
        next_op_a = iss_uop.sel_opa_pc  ? iss_uop.pc  : prf_rs1_data;
        next_op_b = iss_uop.sel_opb_imm ? iss_uop.imm : prf_rs2_data;
    end

    logic                exe_valid;
    uop_t                exe_uop;
    logic [DATA_LEN-1:0] exe_op_a;
    logic [DATA_LEN-1:0] exe_op_b;

    // RR / EX pipeline register //
    always_ff @(posedge clk) begin
        if (rst || kill || brupdate_mispredict) begin
            exe_valid <= 1'b0;
        end else begin
            exe_valid <= iss_valid;
            exe_uop   <= iss_uop;
            exe_op_a  <= next_op_a;
            exe_op_b  <= next_op_b;
        end
    end

    // EXECUTE & WRITEBACK 
    logic [DATA_LEN-1:0] alu_result;
    logic                br_taken;

    alu alu_inst (
        .port_a      (exe_op_a),
        .port_b      (exe_op_b),
        .uop         (exe_uop.uop),
        .alu_result  (alu_result),
        .branch_taken(br_taken)
    );

    always_comb begin
        cdb_valid = exe_valid && exe_uop.uses_prf && (exe_uop.pdst != '0) && !exe_uop.fu_code[FC_MUL];
        cdb_pdst  = exe_uop.pdst;
        cdb_data  = (exe_uop.uop == JAL || exe_uop.uop == JALR)
                    ? (exe_uop.pc + 32'd4)
                    : alu_result;
    end

    always_comb begin
        rob_wb_valid = exe_valid && !exe_uop.fu_code[FC_MUL];
        rob_wb_idx   = exe_uop.rob_idx;
        rob_wb_exc   = 1'b0;
    end

    assign brtarget = (exe_uop.uop == JAL || exe_uop.uop == JALR)
                     ? {alu_result[DATA_LEN-1:1], 1'b0}
                     : exe_uop.pc + exe_uop.imm;

    always_comb begin
        brupdate_valid      = exe_valid && exe_uop.is_branch;
        brupdate_tag        = exe_uop.br_tag;
        brupdate_rob_idx    = exe_uop.rob_idx;
        brupdate_uop_mask   = exe_uop.br_mask;
        brupdate_mispredict = brupdate_valid && (br_taken != exe_uop.pred_taken);
    end

    pipelined_multiplier mul_inst (
        .clk         (clk),
        .rst         (rst),
        .kill        (kill),
        .exe_valid   (exe_valid),
        .exe_uop     (exe_uop),
        .op_a        (exe_op_a),
        .op_b        (exe_op_b),
        .cdb_valid   (cdb_valid_1),
        .cdb_pdst    (cdb_pdst_1),
        .cdb_data    (cdb_data_1),
        .rob_wb_valid(rob_wb_valid_1),
        .rob_wb_idx  (rob_wb_idx_1),
        .rob_wb_exc  (rob_wb_exc_1)
    );

endmodule