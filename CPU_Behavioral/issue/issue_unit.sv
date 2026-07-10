import constants::*;

module issue_unit (
    input  logic clk,
    input  logic rst,

    input  logic kill, 

    // from Dispatch
    input  logic         dis_intq_en,
    input  uop_t         dis_intq_uop,
    input  logic         dis_memq_en,
    input  uop_t         dis_memq_uop,

    // Backpressure to Dispatch
    output logic         intq_full,
    output logic         memeq_full,

    // Wakeup Broadcast (From CDB)
    input  logic [NUM_WB_PORTS-1:0]                   wakeup_en,
    input  logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] wakeup_tag,

    input  logic                  brupdate_valid,
    input  logic                  brupdate_mispredict,
    input  logic [BR_TAG_LEN-1:0] brupdate_tag,
    input  logic [MAX_BR-1:0]     brupdate_uop_mask,

    // to Register Read Stage
    // From Integer Queue (2 Ports)
    output logic [1:0] iss_int_valid,
    output uop_t [1:0] iss_int_uop,

    // Memory Queue (AGEN and DGEN)
    output logic       iss_agen_valid,
    output uop_t       iss_agen_uop,
    output logic       iss_dgen_valid,
    output uop_t       iss_dgen_uop
);

    int_iq int_iq_inst (
        .clk                (clk),
        .rst                (rst),
        .kill               (kill),

        .dis_valid          (dis_intq_en),
        .dis_uop            (dis_intq_uop),
        .intq_full          (intq_full),

        .wakeup_en          (wakeup_en),
        .wakeup_tag         (wakeup_tag),

        .brupdate_valid     (brupdate_valid),
        .brupdate_mispredict(brupdate_mispredict),
        .brupdate_tag       (brupdate_tag),
        .brupdate_uop_mask  (brupdate_uop_mask),

        .issue_valid        (iss_int_valid),
        .issue_uop          (iss_int_uop)
    );
endmodule