import constants::*;

module mem_exu (
    input logic clk,
    input logic rst,
    input logic rollback,

    // From Issue (mem_iq's single port)
    input  logic iss_valid,
    input  uop_t iss_uop,

    // Global Branch Broadcast
    input  brupdate_t             brupdate,

    // From Issue (std_iq): the data half of a store
    input  logic     iss_dgen_valid,
    input  uop_t iss_dgen_uop,

    // To/From PRF: rs1 for the address, rs2 for the store data
    output logic [PRF_ADDR_LEN-1:0] prf_rs1_addr,
    input  logic [DATA_LEN-1:0]     prf_rs1_data,
    output logic [PRF_ADDR_LEN-1:0] prf_rs2_addr,
    input  logic [DATA_LEN-1:0]     prf_rs2_data,

    // To LSU
    output logic                  agen_valid,
    output logic [ROB_ADDR_W-1:0] agen_rob_idx,
    output logic [ADDR_LEN-1:0]   agen_addr,
    output logic                  agen_uses_ldq,
    output logic                  agen_uses_stq,
    output logic [LDQ_ADDR_W-1:0] agen_ldq_idx,
    output logic [STQ_ADDR_W-1:0] agen_stq_idx,

    // To LSU: the data half of a store
    output logic                  dgen_valid,
    output logic [STQ_ADDR_W-1:0] dgen_stq_idx,
    output logic [DATA_LEN-1:0]   dgen_data
);

    // RRD Stage Registers
    logic rrd_valid;
    uop_t rrd_uop;

    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            rrd_valid <= 1'b0;
        end else begin
            rrd_valid <= iss_valid && !br_killed(iss_uop.br_mask, brupdate);
            rrd_uop   <= iss_uop;
        end
        if (brupdate.valid)
            rrd_uop.br_mask[brupdate.tag] <= 1'b0;
    end

    // PRF read address driven by RRD stage
    assign prf_rs1_addr = rrd_uop.prs1;

    // EXE Stage Registers
    logic                exe_valid;
    uop_t                exe_uop;
    logic [DATA_LEN-1:0] exe_base;

    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            exe_valid <= 1'b0;
        end else begin
            exe_valid <= rrd_valid && !br_killed(rrd_uop.br_mask, brupdate);
            exe_uop   <= rrd_uop;
            exe_base  <= prf_rs1_data;
        end
        if (brupdate.valid)
            exe_uop.br_mask[brupdate.tag] <= 1'b0;
    end

    // ADDRESS GENERATION
    logic [DATA_LEN-1:0] agu_addr;

    agu agu_inst (
        .port_a (exe_base),
        .port_b (exe_uop.imm),
        .result (agu_addr)
    );

    always_comb begin
        agen_valid    = exe_valid;
        agen_rob_idx  = exe_uop.rob_idx;
        agen_addr     = agu_addr[ADDR_LEN-1:0];
        agen_uses_ldq = exe_uop.uses_ldq;
        agen_uses_stq = exe_uop.uses_stq;
        agen_ldq_idx  = exe_uop.ldq_idx;
        agen_stq_idx  = exe_uop.stq_idx[STQ_ADDR_W-1:0];
    end


    // DGEN lane: RRD reads rs2, EXE holds the data for the STQ
    logic     dgen_rrd_valid;
    uop_t dgen_rrd_uop;

    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            dgen_rrd_valid <= 1'b0;
        end else begin
            dgen_rrd_valid <= iss_dgen_valid && !br_killed(iss_dgen_uop.br_mask, brupdate);
            dgen_rrd_uop   <= iss_dgen_uop;
        end
        if (brupdate.valid)
            dgen_rrd_uop.br_mask[brupdate.tag] <= 1'b0;
    end

    assign prf_rs2_addr = dgen_rrd_uop.prs2;

    always_ff @(posedge clk) begin
        if (rst || rollback)
            dgen_valid <= 1'b0;
        else
            dgen_valid <= dgen_rrd_valid && !br_killed(dgen_rrd_uop.br_mask, brupdate);

        dgen_stq_idx <= dgen_rrd_uop.stq_idx[STQ_ADDR_W-1:0];
        dgen_data    <= prf_rs2_data;
    end

endmodule
