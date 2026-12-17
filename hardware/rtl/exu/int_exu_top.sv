import constants::*;

// Integer execute 
// rrd, 1 ALU per issue port
// MUL/DIV on MUL_PORT sharing WB_MUL
module int_exu_top (
    input  logic clk,
    input  logic rst,

    // From Issue
    input  logic [INT_ISSUE_PORTS-1:0] iss_valid,
    input  uop_t [INT_ISSUE_PORTS-1:0] iss_uop,

    // Branch Recovery
    input  brupdate_t             brupdate,

    // From ROB
    input  logic                  rollback,

    input  logic [63:0]           cycle_cnt,

    // To/From PRF (2 read ports per issue port)
    output logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] prf_rs1_addr,
    output logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] prf_rs2_addr,
    input  logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     prf_rs1_data,
    input  logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     prf_rs2_data,

    // EXE bypass from the ALU's
    output logic [INT_ISSUE_PORTS-1:0]                   byp_valid,
    output logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] byp_prd,
    output logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     byp_data,

    // To CDB
    output logic [INT_WB_PORTS-1:0]                   cdb_valid,
    output logic [INT_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] cdb_prd,
    output logic [INT_WB_PORTS-1:0][DATA_LEN-1:0]     cdb_data,

    // WB_MUL's wakeup (MUL early, DIV at writeback)
    output wakeup_t                 mul_wakeup,

    // To ROB Writeback
    output logic [INT_WB_PORTS-1:0]                 rob_wb_valid,
    output logic [INT_WB_PORTS-1:0][ROB_ADDR_W-1:0] rob_wb_idx,
    output logic [INT_WB_PORTS-1:0]                 rob_wb_exc,
    output logic [INT_WB_PORTS-1:0][DATA_LEN-1:0]   rob_wb_data,

    // Branch resolution (BR_PORT)
    output brupdate_t             br_resolve,

    // Divider occupied: the IQ holds the next divide
    output logic                  div_busy
`ifdef RVFI
    ,
    // verification only: RRD-stage lanes that will execute, and their ROB index
    output logic [INT_ISSUE_PORTS-1:0]                  rvfi_rrd_live,
    output logic [INT_ISSUE_PORTS-1:0][ROB_ADDR_W-1:0]  rvfi_rrd_rob_idx
`endif
);

    // REGISTER READ
    logic [INT_ISSUE_PORTS-1:0]               rrd_valid;
    uop_t [INT_ISSUE_PORTS-1:0]               rrd_uop;
    logic [INT_ISSUE_PORTS-1:0]               exe_valid;
    uop_t [INT_ISSUE_PORTS-1:0]               exe_uop;
    logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0] exe_op_a;
    logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0] exe_op_b;

    rrd #(.NUM_LANES(INT_ISSUE_PORTS)) rrd_inst (
        .clk                 (clk),
        .rst                 (rst),
        .rollback            (rollback),
        .cycle_cnt           (cycle_cnt),
        .iss_valid           (iss_valid),
        .iss_uop             (iss_uop),
        .brupdate            (brupdate),
        .prf_rs1_addr        (prf_rs1_addr),
        .prf_rs2_addr        (prf_rs2_addr),
        .prf_rs1_data        (prf_rs1_data),
        .prf_rs2_data        (prf_rs2_data),
        .rrd_valid           (rrd_valid),
        .rrd_uop             (rrd_uop),
        .exe_valid           (exe_valid),
        .exe_uop             (exe_uop),
        .exe_op_a            (exe_op_a),
        .exe_op_b            (exe_op_b)
    );

    // ALUS
    brupdate_t [INT_ISSUE_PORTS-1:0] port_br;  // only BR_PORT is driven

    for (genvar p = 0; p < INT_ISSUE_PORTS; p++) begin : g_port
        alu_exu #(.HAS_BRANCH(p == BR_PORT)) alu_inst (
            .clk                     (clk),
            .rst                     (rst),
            .rollback                (rollback),

            // ALU takes every uop except MUL/DIV
            .exe_valid               (exe_valid[p] && !exe_uop[p].fu_code[FC_MUL] && !exe_uop[p].fu_code[FC_DIV]),
            .exe_uop                 (exe_uop[p]),
            .exe_op_a                (exe_op_a[p]),
            .exe_op_b                (exe_op_b[p]),

            .brupdate                (brupdate),

            .byp_valid               (byp_valid[p]),
            .byp_prd                 (byp_prd[p]),
            .byp_data                (byp_data[p]),

            .cdb_valid               (cdb_valid[p]),
            .cdb_prd                 (cdb_prd[p]),
            .cdb_data                (cdb_data[p]),

            .rob_wb_valid            (rob_wb_valid[p]),
            .rob_wb_idx              (rob_wb_idx[p]),
            .rob_wb_exc              (rob_wb_exc[p]),
            .rob_wb_data             (rob_wb_data[p]),

            .br_resolve              (port_br[p])
        );
    end

    assign br_resolve = port_br[BR_PORT];

    // MULTIPLIER AND DIVIDER 
    logic                    mul_port_free;
    logic                    div_unit_busy;

    wakeup_t                 mul_wake,      div_wake;
    logic                    mul_cdb_valid, div_cdb_valid;
    logic [PRF_ADDR_LEN-1:0] mul_cdb_prd,   div_cdb_prd;
    logic [DATA_LEN-1:0]     mul_cdb_data,  div_cdb_data;
    logic                    mul_rob_valid, div_rob_valid;
    logic [ROB_ADDR_W-1:0]   mul_rob_idx,   div_rob_idx;
    logic                    mul_rob_exc,   div_rob_exc;
    logic [DATA_LEN-1:0]     mul_rob_data,  div_rob_data;

    mul_exu mul_inst (
        .clk                 (clk),
        .rst                 (rst),
        .rollback            (rollback),

        .exe_valid           (exe_valid[MUL_PORT] && exe_uop[MUL_PORT].fu_code[FC_MUL]),
        .exe_uop             (exe_uop[MUL_PORT]),
        .exe_op_a            (exe_op_a[MUL_PORT]),
        .exe_op_b            (exe_op_b[MUL_PORT]),

        .brupdate            (brupdate),

        .wakeup              (mul_wake),

        .cdb_valid           (mul_cdb_valid),
        .cdb_prd             (mul_cdb_prd),
        .cdb_data            (mul_cdb_data),

        .rob_wb_valid        (mul_rob_valid),
        .rob_wb_idx          (mul_rob_idx),
        .rob_wb_exc          (mul_rob_exc),
        .rob_wb_data         (mul_rob_data),

        .port_free           (mul_port_free)
    );

    div_exu #(.DIV_UNROLL(DIV_UNROLL)) div_inst (
        .clk                 (clk),
        .rst                 (rst),
        .rollback            (rollback),

        .exe_valid           (exe_valid[DIV_PORT] && exe_uop[DIV_PORT].fu_code[FC_DIV]),
        .exe_uop             (exe_uop[DIV_PORT]),
        .exe_op_a            (exe_op_a[DIV_PORT]),
        .exe_op_b            (exe_op_b[DIV_PORT]),

        .brupdate            (brupdate),

        .port_free           (mul_port_free),
        .busy                (div_unit_busy),

        .wakeup              (div_wake),

        .cdb_valid           (div_cdb_valid),
        .cdb_prd             (div_cdb_prd),
        .cdb_data            (div_cdb_data),

        .rob_wb_valid        (div_rob_valid),
        .rob_wb_idx          (div_rob_idx),
        .rob_wb_exc          (div_rob_exc),
        .rob_wb_data         (div_rob_data)
    );

    assign mul_wakeup = mul_wake.valid ? mul_wake : div_wake;

    assign cdb_valid[WB_MUL] = mul_cdb_valid || div_cdb_valid;
    assign cdb_prd[WB_MUL]   = mul_port_free ? div_cdb_prd  : mul_cdb_prd;
    assign cdb_data[WB_MUL]  = mul_port_free ? div_cdb_data : mul_cdb_data;

    assign rob_wb_valid[WB_MUL] = mul_rob_valid || div_rob_valid;
    assign rob_wb_idx[WB_MUL]   = mul_port_free ? div_rob_idx  : mul_rob_idx;
    assign rob_wb_exc[WB_MUL]   = mul_port_free ? div_rob_exc  : mul_rob_exc;
    assign rob_wb_data[WB_MUL]  = mul_port_free ? div_rob_data : mul_rob_data;

    // A divide in RRD or EXE is on its way to the divider
    assign div_busy = div_unit_busy
                   || (rrd_valid[DIV_PORT] && rrd_uop[DIV_PORT].fu_code[FC_DIV])
                   || (exe_valid[DIV_PORT] && exe_uop[DIV_PORT].fu_code[FC_DIV]);

`ifdef RVFI
    // same survival condition as exe_valid
    for (genvar p = 0; p < INT_ISSUE_PORTS; p++) begin : g_rvfi_probe
        assign rvfi_rrd_live[p]    = rrd_valid[p] && !br_killed(rrd_uop[p].br_mask, brupdate) && !rollback;
        assign rvfi_rrd_rob_idx[p] = rrd_uop[p].rob_idx;
    end
`endif
endmodule
