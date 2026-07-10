import constants::*;

module pipelined_multiplier (
    input  logic clk,
    input  logic rst,
    input  logic kill,

    // Input Stage (Cycle 0)
    input  logic                exe_valid,
    input  uop_t                exe_uop,
    input  logic [DATA_LEN-1:0] op_a,
    input  logic [DATA_LEN-1:0] op_b,

    // Output Stage (Cycle 3)
    output logic                    cdb_valid,
    output logic [PRF_ADDR_LEN-1:0] cdb_pdst,
    output logic [DATA_LEN-1:0]     cdb_data,
    
    output logic                  rob_wb_valid,
    output logic [ROB_ADDR_W-1:0] rob_wb_idx,
    output logic                  rob_wb_exc
);

    // Stage 1 (Cycle 1)
    logic                s1_valid;
    uop_t                s1_uop;
    logic [DATA_LEN-1:0] s1_result;

    // Stage 2 (Cycle 2)
    logic                s2_valid;
    uop_t                s2_uop;
    logic [DATA_LEN-1:0] s2_result;

    // Stage 3 (Cycle 3 - Output)
    logic                s3_valid;
    uop_t                s3_uop;
    logic [DATA_LEN-1:0] s3_result;

    always_ff @(posedge clk) begin
        if (rst || kill) begin
            s1_valid <= 1'b0;
            s2_valid <= 1'b0;
            s3_valid <= 1'b0;
        end else begin
            // Stage 1: Multiply
            s1_valid  <= exe_valid && exe_uop.fu_code[FC_MUL];
            s1_uop    <= exe_uop;
            s1_result <= op_a * op_b;

            // Stage 2: Pass through
            s2_valid  <= s1_valid;
            s2_uop    <= s1_uop;
            s2_result <= s1_result;

            // Stage 3: Pass through
            s3_valid  <= s2_valid;
            s3_uop    <= s2_uop;
            s3_result <= s2_result;
        end
    end

    // Combinational Output (Cycle 3)
    always_comb begin
        cdb_valid = s3_valid && s3_uop.uses_prf && (s3_uop.pdst != '0);
        cdb_pdst  = s3_uop.pdst;
        cdb_data  = s3_result;

        rob_wb_valid = s3_valid;
        rob_wb_idx   = s3_uop.rob_idx;
        rob_wb_exc   = 1'b0;
    end

endmodule
