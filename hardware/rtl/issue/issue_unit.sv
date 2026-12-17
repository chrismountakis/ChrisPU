import constants::*;

// Issue: the int issue queue and the 
// memory issue queues (load/STA + store data)
module issue_unit (
    input  logic clk,
    input  logic rst,

    // From Dispatch
    input  logic [INT_ISSUE_PORTS-1:0] dis_int_en,
    input  uop_t [INT_ISSUE_PORTS-1:0] dis_int_uop,
    input  logic [ISSUE_WIDTH-1:0]     dis_memq_en,
    input  uop_t [ISSUE_WIDTH-1:0]     dis_memq_uop,

    // Backpressure to Dispatch
    output logic [INT_ISSUE_PORTS-1:0] int_bank_free,
    output logic [ISSUE_CNT_W-1:0]     ldstaq_ready_count,
    output logic [ISSUE_CNT_W-1:0]     stdq_ready_count,

    // Wakeups
    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup,

    // Branch Recovery
    input  brupdate_t                  brupdate,

    // From ROB
    input  logic                       rollback,

    // The divider takes one divide at a time
    input  logic                       div_busy,

    // To RRD
    output logic [INT_ISSUE_PORTS-1:0] iss_int_valid,
    output uop_t [INT_ISSUE_PORTS-1:0] iss_int_uop,

    // To the LSU (AGEN)
    output logic                       iss_agen_valid,
    output uop_t                       iss_agen_uop,

    // To the LSU (DGEN, data half of store)
    output logic                       iss_dgen_valid,
    output uop_t                       iss_dgen_uop
);

    int_iq int_iq_inst (
        .clk                (clk),
        .rst                (rst),
        .rollback           (rollback),

        .dis_en             (dis_int_en),
        .dis_uop            (dis_int_uop),
        .bank_has_free      (int_bank_free),

        .wakeup             (wakeup),

        .brupdate           (brupdate),

        .div_busy           (div_busy),

        .issue_valid        (iss_int_valid),
        .issue_uop          (iss_int_uop)
    );

    mem_iq mem_iq_inst (
        .clk                (clk),
        .rst                (rst),
        .rollback           (rollback),

        .dis_valid          (dis_memq_en),
        .dis_uop            (dis_memq_uop),

        .ldstaq_ready_count (ldstaq_ready_count),
        .stdq_ready_count   (stdq_ready_count),

        .wakeup             (wakeup),

        .brupdate           (brupdate),

        .agu_valid          (iss_agen_valid),
        .mem_uop            (iss_agen_uop),

        .dgen_valid         (iss_dgen_valid),
        .dgen_uop           (iss_dgen_uop)
    );
endmodule
