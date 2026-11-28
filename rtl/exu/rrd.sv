import constants::*;

// Register read for NUM_LANES issue lanes
// Issue -> RRD (read PRF) -> EXE operands
module rrd #(
    parameter NUM_LANES = INT_ISSUE_PORTS
)(
    input  logic clk,
    input  logic rst,

    // From Issue
    input  logic [NUM_LANES-1:0] iss_valid,
    input  uop_t [NUM_LANES-1:0] iss_uop,

    // Branch Recovery
    input  brupdate_t             brupdate,

    // From ROB
    input  logic                  rollback,

    // Cycle counter (read by rdcycle / rdtime)
    input  logic [63:0]           cycle_cnt,

    // To/From PRF
    output logic [NUM_LANES-1:0][PRF_ADDR_LEN-1:0] prf_rs1_addr,
    output logic [NUM_LANES-1:0][PRF_ADDR_LEN-1:0] prf_rs2_addr,
    input  logic [NUM_LANES-1:0][DATA_LEN-1:0]     prf_rs1_data,
    input  logic [NUM_LANES-1:0][DATA_LEN-1:0]     prf_rs2_data,

    // RRD stage (int_exu_top reads it for div_busy)
    output logic [NUM_LANES-1:0] rrd_valid,
    output uop_t [NUM_LANES-1:0] rrd_uop,

    // To EXE
    output logic [NUM_LANES-1:0]               exe_valid,
    output uop_t [NUM_LANES-1:0]               exe_uop,
    output logic [NUM_LANES-1:0][DATA_LEN-1:0] exe_op_a,
    output logic [NUM_LANES-1:0][DATA_LEN-1:0] exe_op_b
);

    always_ff @(posedge clk) begin
        for (int p = 0; p < NUM_LANES; p++) begin
            // RRD
            if (rst || rollback)
                rrd_valid[p] <= 1'b0;
            else
                rrd_valid[p] <= iss_valid[p] && !br_killed(iss_uop[p].br_mask, brupdate);

            rrd_uop[p] <= iss_uop[p];
            if (brupdate.valid)
                rrd_uop[p].br_mask[brupdate.tag] <= 1'b0;

            // EXE: operands are selected
            if (rst || rollback)
                exe_valid[p] <= 1'b0;
            else
                exe_valid[p] <= rrd_valid[p] && !br_killed(rrd_uop[p].br_mask, brupdate);

            exe_uop[p]  <= rrd_uop[p];
            case (rrd_uop[p].sel_opa_csr)
                2'd1:    exe_op_a[p] <= cycle_cnt[31:0];
                2'd2:    exe_op_a[p] <= cycle_cnt[63:32];
                default: exe_op_a[p] <= rrd_uop[p].sel_opa_pc ? rrd_uop[p].pc : prf_rs1_data[p];
            endcase
            exe_op_b[p] <= rrd_uop[p].sel_opb_imm ? rrd_uop[p].imm : prf_rs2_data[p];
            if (brupdate.valid)
                exe_uop[p].br_mask[brupdate.tag] <= 1'b0;
        end
    end

    // PRF read addresses driven by the RRD stage
    always_comb begin
        for (int p = 0; p < NUM_LANES; p++) begin
            prf_rs1_addr[p] = rrd_uop[p].prs1;
            prf_rs2_addr[p] = rrd_uop[p].prs2;
        end
    end
endmodule
