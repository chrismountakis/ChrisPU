import constants::*;

// Loads and the address half of stores
// wakes on prs1, issues one AGEN per cycle.
module ldsta_iq (
    input  logic clk,
    input  logic rst,
    input  logic rollback,

    // Dispatch
    input  logic [ISSUE_WIDTH-1:0] dis_valid,
    input  uop_t [ISSUE_WIDTH-1:0] dis_uop,

    output logic [ISSUE_CNT_W-1:0] ldstaq_ready_count,

    // Wakeup
    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup,

    // Branch Resolution
    input  brupdate_t brupdate,

    // Output to AGU
    output logic agu_valid,
    output uop_t mem_uop
);

    localparam int BANK_SIZE = LDSTA_Q_SIZE / ISSUE_WIDTH;
    localparam int LANE_W    = $clog2(ISSUE_WIDTH);

    logic [LDSTA_Q_SIZE-1:0]                 valid;
    uop_t [LDSTA_Q_SIZE-1:0]                 queue;
    
    // age[i][j] = 1: entry i is older than j
    logic [LDSTA_Q_SIZE-1:0][LDSTA_Q_SIZE-1:0] age;

    logic [LDSTA_Q_SIZE-1:0]                 alloc;
    logic [ISSUE_WIDTH-1:0][LANE_W-1:0]    bank_lane;

    // kept in flops so dispatch does not wait on the valid bits
    logic [ISSUE_WIDTH-1:0]                bank_free;

    iq_bank_alloc #(.Q_SIZE(LDSTA_Q_SIZE)) alloc_inst (
        .valid       (valid),
        .bank_free   (bank_free),
        .dis_valid   (dis_valid),
        .alloc       (alloc),
        .bank_lane   (bank_lane),
        .ready_count (ldstaq_ready_count)
    );

    logic [LDSTA_Q_SIZE-1:0] ready;
    always_comb begin
        for (int i = 0; i < LDSTA_Q_SIZE; i++)
            ready[i] = valid[i] && !queue[i].prs1_busy;
    end

    logic [LDSTA_Q_SIZE-1:0] grant;
    always_comb begin
        for (int i = 0; i < LDSTA_Q_SIZE; i++) begin
            logic [LDSTA_Q_SIZE-1:0] older_ready;
            older_ready = ready & age[i];
            grant[i]    = ready[i] && (older_ready == '0);
        end

        agu_valid = |grant;
        mem_uop   = '0;

        // grant is one-hot: AND-OR select to avoid a priority chain
        for (int i = 0; i < LDSTA_Q_SIZE; i++) begin
            mem_uop |= queue[i] & {$bits(uop_t){grant[i]}};
        end
    end

    logic [LDSTA_Q_SIZE-1:0]                 next_valid;
    logic [LDSTA_Q_SIZE-1:0][LDSTA_Q_SIZE-1:0] next_age;
    uop_t [LDSTA_Q_SIZE-1:0]                 next_queue;
    logic [ISSUE_WIDTH-1:0][BANK_SIZE-1:0] next_valid_bank;

    always_comb begin
        uop_t [ISSUE_WIDTH-1:0] bank_uop;

        // Invalidate issued entries
        next_valid = valid & ~grant;
        next_age   = age;

        // Branch mispredict clear or dispatch allocation
        if (brupdate.mispredict) begin
            for (int i = 0; i < LDSTA_Q_SIZE; i++) begin
                if (queue[i].br_mask[brupdate.tag])
                    next_valid[i] = 1'b0;
            end
        end else begin
            for (int i = 0; i < LDSTA_Q_SIZE; i++) begin
                if (alloc[i]) begin
                    next_age[i]   = next_valid;
                    next_valid[i] = 1'b1;
                    for (int j = 0; j < LDSTA_Q_SIZE; j++)
                        next_age[j][i] = 1'b0;
                end
            end
        end

        // Steer the incoming uop per bank and run its wakeup in parallel with the existing entries
        for (int b = 0; b < ISSUE_WIDTH; b++) begin
            bank_uop[b]           = dis_uop[bank_lane[b]];
            bank_uop[b].prs1_busy = bank_uop[b].prs1_busy && !woken(wakeup, bank_uop[b].prs1);
        end

        // Queue update
        for (int i = 0; i < LDSTA_Q_SIZE; i++) begin
            if (alloc[i]) begin
                next_queue[i] = bank_uop[i / BANK_SIZE];
            end else begin
                next_queue[i]           = queue[i];
                next_queue[i].prs1_busy = queue[i].prs1_busy && !woken(wakeup, queue[i].prs1);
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
