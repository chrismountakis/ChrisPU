import constants::*;

// Free list: two pregs are searched a cycle ahead (lowest and highest free)
// rename takes them from flops. Commits free their stale pregs a cycle late
module free_list (
    input  logic clk,
    input  logic rst,

    // Allocations (Rename)
    input  logic [ISSUE_WIDTH-1:0]                   alloc_req,
    output logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] alloc_preg,
    output logic [ISSUE_WIDTH-1:0]                   alloc_valid,

    // Commit Ports
    input  logic [ISSUE_WIDTH-1:0]                   com_en,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_prd,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_stale_prd,

    // Branch Snapshots
    input  logic [ISSUE_WIDTH-1:0]                 ren_br_alloc,
    input  logic [ISSUE_WIDTH-1:0][BR_TAG_LEN-1:0] ren_br_tag,

    // Branch Recovery
    input  brupdate_t brupdate,

    // From ROB
    input  logic rollback
);

    if (ISSUE_WIDTH != 2) begin : g_width_check
        $error("free_list: the lo/hi search needs ISSUE_WIDTH == 2");
    end

    // p0-p31 start mapped to x0-x31
    localparam logic [PREG_NUM-1:0] RESET_FREE = {{(PREG_NUM-AREG_NUM){1'b1}}, AREG_NUM'(0)};

    logic [PREG_NUM-1:0] free_vector;
    logic [PREG_NUM-1:0] com_free; // free list as of last commit
    logic [PREG_NUM-1:0] snapshots [MAX_BR-1:0];

    logic [PREG_NUM-1:0] next_free_vector;
    logic [PREG_NUM-1:0] next_com_free;
    logic [PREG_NUM-1:0] next_snapshots [MAX_BR-1:0];

    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prealloc_preg;
    logic [ISSUE_WIDTH-1:0]                   prealloc_valid;

    assign alloc_preg  = prealloc_preg;
    assign alloc_valid = prealloc_valid;

    // Commits, a cycle late
    logic [ISSUE_WIDTH-1:0]                   com_en_q;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_prd_q;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_stale_q;

    // Masks
    logic [PREG_NUM-1:0] freed_mask;      // stale pregs of the delayed commits
    logic [PREG_NUM-1:0] committed_mask;  // their new pregs
    logic [PREG_NUM-1:0] prealloc_mask;

    always_comb begin
        freed_mask     = '0;
        committed_mask = '0;
        prealloc_mask  = '0;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (com_en_q[w] && (com_stale_q[w] != '0))
                freed_mask[com_stale_q[w]] = 1'b1;
            if (com_en_q[w] && (com_prd_q[w] != '0))
                committed_mask[com_prd_q[w]] = 1'b1;
            if (prealloc_valid[w])
                prealloc_mask[prealloc_preg[w]] = 1'b1;
        end
    end

    // Intermediate states within the bundle
    logic [ISSUE_WIDTH:0][PREG_NUM-1:0] free_state;
    logic [ISSUE_WIDTH-1:0]             alloc_fire;

    always_comb begin
        free_state[0] = free_vector | prealloc_mask | freed_mask;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            alloc_fire[w]   = alloc_req[w] && prealloc_valid[w] && !brupdate.mispredict;
            free_state[w+1] = free_state[w];

            if (alloc_fire[w])
                free_state[w+1][prealloc_preg[w]] = 1'b0;
        end
    end

    // Free Register Search: port 0 takes lowest preg, port 1 highest
    logic [PREG_NUM-1:0]                      cand;
    logic [PREG_NUM-1:0]                      lo_oh;
    logic [PREG_NUM-1:0]                      hi_oh;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] search_preg;
    logic [ISSUE_WIDTH-1:0]                   search_valid;
    logic [ISSUE_WIDTH-1:0]                   refill_en;

    // exclude p0
    assign cand = {free_vector[PREG_NUM-1:1], 1'b0};

    always_comb begin
        lo_oh = '0;
        hi_oh = '0;
        for (int i = 0; i < PREG_NUM; i++) begin
            if (cand[i]) begin
                lo_oh[i] = 1'b1;
                break;
            end
        end
        for (int i = PREG_NUM-1; i >= 0; i--) begin
            if (cand[i]) begin
                hi_oh[i] = 1'b1;
                break;
            end
        end

        search_valid[0] = |cand;
        search_valid[1] = |cand && (lo_oh != hi_oh);

        // AND-OR tree to avoid a priority encoder
        search_preg = '0;
        for (int i = 0; i < PREG_NUM; i++) begin
            search_preg[0] |= {PRF_ADDR_LEN{lo_oh[i]}} & PRF_ADDR_LEN'(i);
            search_preg[1] |= {PRF_ADDR_LEN{hi_oh[i]}} & PRF_ADDR_LEN'(i);
        end

        for (int w = 0; w < ISSUE_WIDTH; w++)
            refill_en[w] = (!prealloc_valid[w] || alloc_fire[w]) && search_valid[w]
                        && !brupdate.mispredict && !rollback;
    end

    always_comb begin
        // Committed Free List
        next_com_free = (com_free & ~committed_mask) | freed_mask;

        // Free Vector
        if (rollback) begin
            next_free_vector = next_com_free;
        end else if (brupdate.mispredict) begin
            // Snapshot, minus the pregs sitting in the prealloc slots
            next_free_vector = (snapshots[brupdate.tag] | freed_mask) & ~prealloc_mask;
        end else begin
            next_free_vector = free_vector | freed_mask;
            if (refill_en[0]) next_free_vector &= ~lo_oh;
            if (refill_en[1]) next_free_vector &= ~hi_oh;
        end

        // Snapshots Updates
        for (int s = 0; s < MAX_BR; s++)
            next_snapshots[s] = snapshots[s] | freed_mask;

        if (!brupdate.mispredict && !rollback) begin
            for (int w = 0; w < ISSUE_WIDTH; w++) begin
                if (ren_br_alloc[w])
                    next_snapshots[ren_br_tag[w]] = free_state[w+1];
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            free_vector    <= RESET_FREE;
            com_free       <= RESET_FREE;
            prealloc_valid <= '0;
            com_en_q       <= '0;
        end else begin
            free_vector    <= next_free_vector;
            com_free       <= next_com_free;
            prealloc_valid <= rollback ? '0 : (prealloc_valid & ~alloc_fire) | refill_en;
            com_en_q       <= com_en;
        end

        snapshots   <= next_snapshots;
        com_prd_q   <= com_prd;
        com_stale_q <= com_stale_prd;
        for (int w = 0; w < ISSUE_WIDTH; w++)
            if (refill_en[w]) prealloc_preg[w] <= search_preg[w];
    end
endmodule
