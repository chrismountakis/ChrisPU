import constants::*;

// Store-data queue: the data half of a store.
// Wakes on prs2, issues one DGEN per cycle.
module std_iq (
    input  logic clk,
    input  logic rst,
    input  logic rollback,

    // Dispatch
    input  logic [ISSUE_WIDTH-1:0] dis_valid,
    input  uop_t [ISSUE_WIDTH-1:0] dis_uop,

    output logic [ISSUE_CNT_W-1:0] stdq_ready_count,

    // Wakeup
    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup,

    // Branch Resolution
    input  brupdate_t brupdate,

    // To mem_exu (DGEN)
    output logic dgen_valid,
    output uop_t dgen_uop
);

    localparam int BANK_SIZE = STD_Q_SIZE / ISSUE_WIDTH;
    localparam int LANE_W    = $clog2(ISSUE_WIDTH);

    logic [STD_Q_SIZE-1:0]                 valid;
    uop_t [STD_Q_SIZE-1:0]                 queue;

    // age[i][j] = 1: entry i is older than j
    logic [STD_Q_SIZE-1:0][STD_Q_SIZE-1:0] age;

    logic [STD_Q_SIZE-1:0]                 alloc;
    logic [ISSUE_WIDTH-1:0][LANE_W-1:0]    bank_lane;

    // kept in flops so dispatch does not wait on the valid bits
    logic [ISSUE_WIDTH-1:0]                bank_free;

    iq_bank_alloc #(.Q_SIZE(STD_Q_SIZE)) alloc_inst (
        .valid       (valid),
        .bank_free   (bank_free),
        .dis_valid   (dis_valid),
        .alloc       (alloc),
        .bank_lane   (bank_lane),
        .ready_count (stdq_ready_count)
    );

    logic [STD_Q_SIZE-1:0] ready;
    always_comb begin
        for (int i = 0; i < STD_Q_SIZE; i++)
            ready[i] = valid[i] && !queue[i].prs2_busy;
    end

    logic [STD_Q_SIZE-1:0] grant;
    always_comb begin
        for (int i = 0; i < STD_Q_SIZE; i++) begin
            logic [STD_Q_SIZE-1:0] older_ready;
            older_ready = ready & age[i];
            grant[i]    = ready[i] && (older_ready == '0);
        end

        dgen_valid = |grant;
        dgen_uop   = '0;

        // grant is one-hot: AND-OR select to avoid a priority chain
        for (int i = 0; i < STD_Q_SIZE; i++) begin
            dgen_uop |= queue[i] & {$bits(uop_t){grant[i]}};
        end
    end

    logic [STD_Q_SIZE-1:0]                 next_valid;
    logic [STD_Q_SIZE-1:0][STD_Q_SIZE-1:0] next_age;
    uop_t [STD_Q_SIZE-1:0]                 next_queue;
    logic [ISSUE_WIDTH-1:0][BANK_SIZE-1:0] next_valid_bank;

    always_comb begin
        uop_t [ISSUE_WIDTH-1:0] bank_uop;

        next_valid = valid & ~grant;
        next_age   = age;

        // Branch mispredict clear or dispatch allocation
        if (brupdate.mispredict) begin
            for (int i = 0; i < STD_Q_SIZE; i++) begin
                if (queue[i].br_mask[brupdate.tag])
                    next_valid[i] = 1'b0;
            end
        end else begin
            for (int i = 0; i < STD_Q_SIZE; i++) begin
                if (alloc[i]) begin
                    next_age[i] = next_valid;
                    next_valid[i]      = 1'b1;
                    for (int j = 0; j < STD_Q_SIZE; j++)
                        next_age[j][i] = 1'b0;
                end
            end
        end

        // Steer the incoming uop per bank and run its wakeup in parallel with the existing entries
        for (int b = 0; b < ISSUE_WIDTH; b++) begin
            bank_uop[b]           = dis_uop[bank_lane[b]];
            bank_uop[b].prs2_busy = bank_uop[b].prs2_busy && !woken(wakeup, bank_uop[b].prs2);
        end

        // Queue update
        for (int i = 0; i < STD_Q_SIZE; i++) begin
            if (alloc[i]) begin
                next_queue[i] = bank_uop[i / BANK_SIZE];
            end else begin
                next_queue[i]           = queue[i];
                next_queue[i].prs2_busy = queue[i].prs2_busy && !woken(wakeup, queue[i].prs2);
            end

            if (brupdate.valid)
                next_queue[i].br_mask[brupdate.tag] = 1'b0;
        end
    end

    assign next_valid_bank = next_valid;

    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            valid     <= '0;
            bank_free <= '1;
        end else begin
            valid <= next_valid;
            for (int b = 0; b < ISSUE_WIDTH; b++)
                bank_free[b] <= |(~next_valid_bank[b]);
        end
        age   <= next_age;
        queue <= next_queue;
    end
endmodule
