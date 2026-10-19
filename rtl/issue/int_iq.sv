import constants::*;

// Integer issue queue
// one bank per issue port
// banks grant their oldest ready entry (age matrix)
module int_iq (
    input  logic clk,
    input  logic rst,

    // Dispatch
    input  logic [INT_ISSUE_PORTS-1:0] dis_en,
    input  uop_t [INT_ISSUE_PORTS-1:0] dis_uop,
    output logic [INT_ISSUE_PORTS-1:0] bank_has_free,

    // Wakeups
    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup,

    // Branch Recovery
    input  brupdate_t                  brupdate,

    // From ROB
    input  logic                       rollback,

    // divider takes one div at a time
    input  logic                       div_busy,

    // To RRD
    output logic [INT_ISSUE_PORTS-1:0] issue_valid,
    output uop_t [INT_ISSUE_PORTS-1:0] issue_uop
);

    localparam BANK_SIZE = INT_Q_SIZE / INT_ISSUE_PORTS;

    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0] valid;
    uop_t [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0] queue;

    // age[b][i][j] = 1: entry i is older than j (bank b)
    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0][BANK_SIZE-1:0] age;  

    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0] alloc; // one-hot: slot receiving this cycle's dispatch
    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0] ready;
    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0] grant; // one-hot: oldest ready entry

    function automatic logic woken(input wakeup_t [NUM_WB_PORTS-1:0] wakeups,
                                   input logic [PRF_ADDR_LEN-1:0]    preg);
        woken = 1'b0;
        for (int p = 0; p < NUM_WB_PORTS; p++)
            if (wakeups[p].valid && wakeups[p].prd == preg) woken = 1'b1;
    endfunction

    always_comb begin
        for (int b = 0; b < INT_ISSUE_PORTS; b++) begin
            // Allocate first free slot in bank
            alloc[b] = '0;
            for (int i = 0; i < BANK_SIZE; i++) begin
                if (dis_en[b] && !valid[b][i]) begin
                    alloc[b][i] = 1'b1;
                    break;
                end
            end

            // Ready and Grant
            for (int i = 0; i < BANK_SIZE; i++) begin
                ready[b][i] = valid[b][i] && !queue[b][i].prs1_busy && !queue[b][i].prs2_busy
                            && !(b == DIV_PORT && queue[b][i].fu_code[FC_DIV] && div_busy);
            end

            for (int i = 0; i < BANK_SIZE; i++) begin
                logic [BANK_SIZE-1:0] older_ready;
                older_ready = ready[b] & age[b][i];
                grant[b][i] = ready[b][i] && (older_ready == '0);
            end

            issue_valid[b] = |grant[b];
            issue_uop[b]   = '0;

            // grant is one-hot: AND-OR select to avoid priority chain
            for (int i = 0; i < BANK_SIZE; i++) begin
                issue_uop[b] |= queue[b][i] & {$bits(uop_t){grant[b][i]}};
            end
        end
    end

    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0]                next_valid;
    logic [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0][BANK_SIZE-1:0] next_age;
    uop_t [INT_ISSUE_PORTS-1:0][BANK_SIZE-1:0]                next_queue;

    always_comb begin
        for (int b = 0; b < INT_ISSUE_PORTS; b++) begin
            // Invalidate issued and speculative entries
            next_valid[b] = valid[b] & ~grant[b];

            if (brupdate.mispredict) begin
                for (int i = 0; i < BANK_SIZE; i++) begin
                    if (queue[b][i].br_mask[brupdate.tag]) begin
                        next_valid[b][i] = 1'b0;
                    end
                end
            end

            // New entry is younger than everything still waiting. Nothing allocates on a
            // mispredict: anything dispatching now was renamed after the branch
            next_age[b] = age[b];
            if (!brupdate.mispredict) begin
                for (int i = 0; i < BANK_SIZE; i++) begin
                    if (alloc[b][i]) begin
                        next_age[b][i]  = next_valid[b];
                        next_valid[b][i] = 1'b1;

                        for (int j = 0; j < BANK_SIZE; j++) begin
                            next_age[b][j][i] = 1'b0;
                        end
                    end
                end
            end

            // Write the dispatched uop or keep the existing one
            for (int i = 0; i < BANK_SIZE; i++) begin
                if (alloc[b][i]) begin
                    next_queue[b][i] = dis_uop[b];
                end else begin
                    next_queue[b][i] = queue[b][i];
                end

                if (woken(wakeup, next_queue[b][i].prs1)) next_queue[b][i].prs1_busy = 1'b0;
                if (woken(wakeup, next_queue[b][i].prs2)) next_queue[b][i].prs2_busy = 1'b0;
                if (brupdate.valid) next_queue[b][i].br_mask[brupdate.tag] = 1'b0;
            end
        end
    end

    // queue is only read where valid is set
    always_ff @(posedge clk) begin
        if (rst || rollback) begin
            valid         <= '0;
            age           <= '0;
            bank_has_free <= '1;
        end else begin
            valid <= next_valid;
            age   <= next_age;
            for (int b = 0; b < INT_ISSUE_PORTS; b++)
                bank_has_free[b] <= |(~next_valid[b]);
        end
        queue <= next_queue;
    end
endmodule
