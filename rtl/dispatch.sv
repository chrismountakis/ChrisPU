import constants::*;

// Dispatch: stamps queue indices 
// steers uops to the ROB and sends them to issue queues
module dispatch_unit (
    // From Rename
    input  logic [ISSUE_WIDTH-1:0]     ren_valid,
    input  uop_t [ISSUE_WIDTH-1:0]     ren_uop,

    // Backpressure to Rename
    output logic                       dis_ready,

    // Queue Tails
    input  logic [ROB_ADDR_W-1:0]      rob_tail_idx,
    input  logic [LDQ_ADDR_W-1:0]      ldq_tail_idx,
    input  logic [STQ_PTR_W-1:0]       stq_tail_idx,

    // Resource Status
    input  logic [ISSUE_CNT_W-1:0]     rob_ready_count,
    input  logic                       rob_empty,
    input  logic [INT_ISSUE_PORTS-1:0] int_bank_free,
    input  logic [ISSUE_CNT_W-1:0]     ldstaq_ready_count,
    input  logic [ISSUE_CNT_W-1:0]     ldq_ready_count,
    input  logic [ISSUE_CNT_W-1:0]     stq_ready_count,
    input  logic [ISSUE_CNT_W-1:0]     stdq_ready_count,

    // Allocation (to Queues/ROB)
    output logic [ISSUE_WIDTH-1:0] dis_rob_en,
    output uop_t [ISSUE_WIDTH-1:0] dis_rob_uop,

    output logic [INT_ISSUE_PORTS-1:0] dis_int_en,
    output uop_t [INT_ISSUE_PORTS-1:0] dis_int_uop,

    output logic [ISSUE_WIDTH-1:0] dis_memq_en,
    output uop_t [ISSUE_WIDTH-1:0] dis_memq_uop
);

    if (INT_ISSUE_PORTS != 2) begin : g_bank_check
        $error("dispatch_unit: lane swapping needs INT_ISSUE_PORTS == 2");
    end

    logic [ISSUE_WIDTH-1:0] blocked;
    logic [ISSUE_WIDTH-1:0] dispatch_fire;

    logic                   swap_lanes;
    logic [ISSUE_WIDTH-1:0] to_int_iq;
    logic [ISSUE_WIDTH-1:0] int_bank;

    logic [ISSUE_WIDTH-1:0] csr_wait;     // a counter read that has to wait for an empty ROB
    logic [ISSUE_WIDTH-1:0] needs_br;     // must go to BR_PORT
    logic [ISSUE_WIDTH-1:0] needs_mul;    // must go to MUL_PORT
    logic [ISSUE_WIDTH-1:0] wants_swap;   // lane w needs a port other than bank w

    logic [ISSUE_WIDTH:0][ISSUE_CNT_W-1:0] memq_cnt;
    logic [ISSUE_WIDTH:0][ISSUE_CNT_W-1:0] ldq_cnt;
    logic [ISSUE_WIDTH:0][ISSUE_CNT_W-1:0] stq_cnt;

    uop_t [ISSUE_WIDTH-1:0] stamped_uop;

    always_comb begin
        // Branches and MULs have a fixed port
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            needs_br[w]   = ren_uop[w].fu_code[FC_BR];
            needs_mul[w]  = ren_uop[w].fu_code[FC_MUL] || ren_uop[w].fu_code[FC_DIV];  // DIV_PORT = MUL_PORT
            wants_swap[w] = ren_valid[w] && ((needs_br[w]  && BR_PORT  != w)
                                          || (needs_mul[w] && MUL_PORT != w));
        end
        swap_lanes = |wants_swap;

        memq_cnt[0] = '0;
        ldq_cnt[0]  = '0;
        stq_cnt[0]  = '0;

        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            to_int_iq[w] = ren_uop[w].iq_type[IQ_INT];
            int_bank[w]  = swap_lanes ? 1'(ISSUE_WIDTH - 1 - w) : 1'(w);

            memq_cnt[w+1] = memq_cnt[w] + ren_uop[w].iq_type[IQ_MEM];
            ldq_cnt[w+1]  = ldq_cnt[w]  + ren_uop[w].uses_ldq;
            stq_cnt[w+1]  = stq_cnt[w]  + ren_uop[w].uses_stq;

            // A read of the cycle counter goes in program order: it dispatches as the oldest instruction, into an empty ROB.
            // Every older instruction, and so every older counter read, has committed, and nothing older can still be
            // mispredicted
            csr_wait[w] = (ren_uop[w].sel_opa_csr != 2'd0) && (w != 0 || !rob_empty);

            blocked[w] = (w + 1 > rob_ready_count)
                      || csr_wait[w]
                      || (to_int_iq[w]               && !int_bank_free[int_bank[w]])
                      // Port conflict (both lanes need the same port): the younger lane waits
                      || (needs_br[w]                && (int_bank[w] != BR_PORT))
                      || (needs_mul[w]               && (int_bank[w] != MUL_PORT))
                      || (ren_uop[w].iq_type[IQ_MEM] && (memq_cnt[w+1] > ldstaq_ready_count))
                      || (ren_uop[w].uses_ldq        && (ldq_cnt[w+1]  > ldq_ready_count))
                      || (ren_uop[w].uses_stq        && (stq_cnt[w+1]  > stq_ready_count
                                                      ||  stq_cnt[w+1]  > stdq_ready_count));
        end
    end

    // In-order: a lane fires only if every older lane fired
    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            dispatch_fire[w] = ren_valid[w] && !blocked[w];
            for (int k = 0; k < w; k++) begin
                if (!dispatch_fire[k]) dispatch_fire[w] = 1'b0;
            end
        end
        dis_ready = (dispatch_fire == ren_valid);
    end

    // Queue indices
    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            stamped_uop[w]         = ren_uop[w];
            stamped_uop[w].rob_idx = rob_tail_idx + ROB_ADDR_W'(w);
            stamped_uop[w].ldq_idx = ldq_tail_idx + LDQ_ADDR_W'(ldq_cnt[w]);
            stamped_uop[w].stq_idx = stq_tail_idx + STQ_PTR_W'(stq_cnt[w]);
        end
    end

    // Allocation
    always_comb begin
        dis_rob_en   = '0;
        dis_rob_uop  = '0;
        dis_int_en   = '0;
        dis_int_uop  = '0;
        dis_memq_en  = '0;
        dis_memq_uop = '0;

        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            dis_rob_en[w]  = dispatch_fire[w];
            dis_rob_uop[w] = stamped_uop[w];

            if (dispatch_fire[w] && to_int_iq[w])
                dis_int_en[int_bank[w]] = 1'b1;

            if (dispatch_fire[w] && ren_uop[w].iq_type[IQ_MEM])
                dis_memq_en[memq_cnt[w]] = 1'b1;
        end

        // The issue queues read a uop only where its enable is set, so the payload is
        // steered without waiting for dispatch_fire
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            dis_int_uop[int_bank[w]]  = stamped_uop[w];
            dis_memq_uop[memq_cnt[w]] = stamped_uop[w];
        end
    end
endmodule
