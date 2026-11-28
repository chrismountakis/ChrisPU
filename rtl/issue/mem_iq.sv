import constants::*;

// Memory issue queue: the load/STA queue and the
// store-data queue, each issuing one uop per cycle.
module mem_iq (
    input  logic clk,
    input  logic rst,
    input  logic rollback,

    // Dispatch
    input  logic [ISSUE_WIDTH-1:0] dis_valid,
    input  uop_t [ISSUE_WIDTH-1:0] dis_uop,

    output logic [ISSUE_CNT_W-1:0] ldstaq_ready_count,
    output logic [ISSUE_CNT_W-1:0] stdq_ready_count,

    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup,
    input  brupdate_t brupdate,

    // Address half to the AGU
    output logic agu_valid,
    output uop_t mem_uop,

    // Data half of a store to the DGEN lane
    output logic dgen_valid,
    output uop_t dgen_uop
);

    ldsta_iq ldsta_inst (
        .clk                 (clk),
        .rst                 (rst),
        .rollback            (rollback),

        .dis_valid           (dis_valid),
        .dis_uop             (dis_uop),

        .ldstaq_ready_count  (ldstaq_ready_count),

        .wakeup              (wakeup),
        .brupdate            (brupdate),

        .agu_valid           (agu_valid),
        .mem_uop             (mem_uop)
    );
 
    logic [ISSUE_WIDTH-1:0]     std_dis_valid;
    uop_t [ISSUE_WIDTH-1:0]     std_dis_uop;

    always_comb begin
        int std_cnt;
        std_cnt       = 0;
        std_dis_valid = '0;
        std_dis_uop   = '0;

        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (dis_uop[w].uses_stq && dis_uop[w].prs2 != '0) begin
                std_dis_valid[std_cnt] = dis_valid[w];
                std_dis_uop[std_cnt]   = dis_uop[w];
                std_cnt++;
            end
        end
    end

    std_iq std_inst (
        .clk              (clk),
        .rst              (rst),
        .rollback         (rollback),

        .dis_valid        (std_dis_valid),
        .dis_uop          (std_dis_uop),

        .stdq_ready_count (stdq_ready_count),

        .wakeup           (wakeup),
        .brupdate         (brupdate),

        .dgen_valid       (dgen_valid),
        .dgen_uop         (dgen_uop)
    );
endmodule
