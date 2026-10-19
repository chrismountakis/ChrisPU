import constants::*;

// Pipelined multiplier on WB_MUL
// port_free tells the divider when it can use the port
module mul_exu #(
    parameter MUL_STAGES = 2
)(
    input  logic clk,
    input  logic rst,
    input  logic rollback,

    // From RRD (MUL_PORT)
    input  logic                  exe_valid,
    input  uop_t                  exe_uop,
    input  logic [DATA_LEN-1:0]   exe_op_a,
    input  logic [DATA_LEN-1:0]   exe_op_b,

    // Branch Broadcast
    input  brupdate_t             brupdate,

    // Wakes dependents so they read the result from cdb
    output wakeup_t                 wakeup,

    // To CDB
    output logic                    cdb_valid,
    output logic [PRF_ADDR_LEN-1:0] cdb_prd,
    output logic [DATA_LEN-1:0]     cdb_data,

    // To ROB Writeback
    output logic                  rob_wb_valid,
    output logic [ROB_ADDR_W-1:0] rob_wb_idx,
    output logic                  rob_wb_exc,
    output logic [DATA_LEN-1:0]   rob_wb_data,

    // No MUL writes back or sends a wakeup this cycle
    output logic                  port_free
);

    if (MUL_STAGES < 2) begin : g_stage_check
        $error("mul_exu: wakeup timing needs MUL_STAGES >= 2");
    end

    logic [MUL_STAGES-1:0]                 valid;
    uop_t [MUL_STAGES-1:0]                 uop;
    logic [MUL_STAGES-2:0][2*DATA_LEN-1:0] prod;     // 64-bit product
    logic [DATA_LEN-1:0]                   result;   // selected half

    // Sign-extend the operands to 33 bits so one signed multiply covers all four:
    //   MUL    : low 32 bits (sign doesn't matter)
    //   MULH   : signed x signed
    //   MULHSU : signed x unsigned
    //   MULHU  : unsigned x unsigned
    logic                     signed_a, signed_b;
    logic signed [DATA_LEN:0] op_a_ext, op_b_ext;

    always_comb begin
        signed_a = (exe_uop.uop == MULH) || (exe_uop.uop == MULHSU);
        signed_b = (exe_uop.uop == MULH);
        op_a_ext = {signed_a && exe_op_a[DATA_LEN-1], exe_op_a};
        op_b_ext = {signed_b && exe_op_b[DATA_LEN-1], exe_op_b};
    end

    // Stage 0 takes the product, later stages delay it
    // Synthesis can move these registers into the DSP cascade (MREG/PREG)
    always_ff @(posedge clk) begin
        prod[0] <= op_a_ext * op_b_ext;

        for (int s = 1; s < MUL_STAGES-1; s++)
            prod[s] <= prod[s-1];

        // Lower 32 bits for MUL, upper 32 for MULH*
        if (uop[MUL_STAGES-2].uop == MUL)
            result <= prod[MUL_STAGES-2][DATA_LEN-1:0];
        else
            result <= prod[MUL_STAGES-2][2*DATA_LEN-1:DATA_LEN];
    end

    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            valid <= '0;
        end
        else begin
            valid[0] <= exe_valid && !br_killed(exe_uop.br_mask, brupdate);

            for (int s = 1; s < MUL_STAGES; s++)
                valid[s] <= valid[s-1] && !br_killed(uop[s-1].br_mask, brupdate);
        end

        uop[0] <= exe_uop;
        for (int s = 1; s < MUL_STAGES; s++)
            uop[s] <= uop[s-1];

        if (brupdate.valid) begin
            for (int s = 0; s < MUL_STAGES; s++)
                uop[s].br_mask[brupdate.tag] <= 1'b0;
        end
    end

    // The MUL that sends this cycle's wakeup, two cycles before its CDB write
    logic wake_active;

    if (MUL_STAGES == 2) begin : g_wakeup_in
        assign wake_active  = exe_valid;
        assign wakeup.valid = exe_valid && exe_uop.uses_prf;
        assign wakeup.prd   = exe_uop.prd;
    end else begin : g_wakeup_stage
        assign wake_active  = valid[MUL_STAGES-3];
        assign wakeup.valid = valid[MUL_STAGES-3] && uop[MUL_STAGES-3].uses_prf;
        assign wakeup.prd   = uop[MUL_STAGES-3].prd;
    end

    assign port_free = !valid[MUL_STAGES-1] && !wake_active;

    logic wb_valid;
    assign wb_valid = valid[MUL_STAGES-1] && !br_killed(uop[MUL_STAGES-1].br_mask, brupdate);

    assign cdb_valid = wb_valid && uop[MUL_STAGES-1].uses_prf;
    assign cdb_prd   = uop[MUL_STAGES-1].prd;
    assign cdb_data  = result;

    assign rob_wb_valid = wb_valid;
    assign rob_wb_idx   = uop[MUL_STAGES-1].rob_idx;
    assign rob_wb_data  = result;
    assign rob_wb_exc   = 1'b0;
endmodule
