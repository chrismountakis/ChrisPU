import constants::*;

// Reorder buffer
// In-order commit up to ISSUE_WIDTH per cycle
// A mispredict truncates the tail after the branch
// An exception at the head empties it (rollback a cycle later)
module rob (
    input  logic clk,
    input  logic rst,

    // Dispatch
    input  logic [ISSUE_WIDTH-1:0] enq_valid,
    input  uop_t [ISSUE_WIDTH-1:0] enq_uop,
    input  logic [ISSUE_WIDTH-1:0] enq_starts_bsy,
    input  logic [ISSUE_WIDTH-1:0] enq_starts_unsafe,
    input  logic [ISSUE_WIDTH-1:0] enq_exc,

    // Status
    output logic [ROB_ADDR_W-1:0]  rob_tail_idx,
    output logic [ROB_ADDR_W-1:0]  rob_head_idx,
    output logic [ISSUE_CNT_W-1:0] ready_count,
    output logic                   empty,   // not used yet: FENCE will wait on it
    output logic                   head_halt,
    output logic                   head_illegal,

    // Writeback (CDB)
    input  logic [NUM_WB_PORTS-1:0]                 wb_valid,
    input  logic [NUM_WB_PORTS-1:0][ROB_ADDR_W-1:0] wb_idx,
    input  logic [NUM_WB_PORTS-1:0]                 wb_exc,
    input  logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]   wb_data,

    // LSU
    input  logic                  lsu_clr_unsafe_valid,
    input  logic [ROB_ADDR_W-1:0] lsu_clr_unsafe_idx,

    // STQ — stores have no destination register, so they're reported
    // ready separately from the generic CDB/wb_valid ports above: a
    // load and a store could both want to clear bsy on different
    // entries the same cycle, so this needs its own port.
    input  logic                  stq_clr_bsy_valid,
    input  logic [ROB_ADDR_W-1:0] stq_clr_bsy_idx,

    // Branch Recovery
    input  brupdate_t brupdate,

    // Commit
    output logic [ISSUE_WIDTH-1:0]               com_valid,
    output rob_uop_t [ISSUE_WIDTH-1:0]           com_uop,
    output logic [ISSUE_WIDTH-1:0]               com_exc,
    output logic                                 rollback,  // exception flush, a cycle after com_exc
    output logic [ISSUE_WIDTH-1:0][DATA_LEN-1:0] com_result
);

    // Reorder Buffer
    rob_entry_t [ROB_SIZE-1:0] rob;
    logic [ROB_ADDR_W-1:0]     rob_tail;
    logic [ROB_ADDR_W-1:0]     rob_head;
    logic [ROB_ADDR_W:0]       rob_count;

    logic [ISSUE_WIDTH-1:0]                 head_is_ready;
    logic [ISSUE_WIDTH-1:0][ROB_ADDR_W-1:0] head_ptr;
    logic [ISSUE_WIDTH-1:0][ROB_ADDR_W-1:0] tail_ptr;

    assign rob_tail_idx = rob_tail;
    assign rob_head_idx = rob_head;

    assign empty = (rob_count == '0);

    // A halt stops commit at the head; the CPU reports done
    assign head_halt    = rob[rob_head].val && rob[rob_head].rob_uop.halt;
    assign head_illegal = head_halt && rob[rob_head].rob_uop.illegal;

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            head_ptr[w] = rob_head + ROB_ADDR_W'(w);
            tail_ptr[w] = rob_tail + ROB_ADDR_W'(w);

            head_is_ready[w] = rob[head_ptr[w]].val && !rob[head_ptr[w]].bsy && !rob[head_ptr[w]].unsafe;

            // In-Order Commit
            com_valid[w] = head_is_ready[w] && !rob[head_ptr[w]].exc;
            com_exc[w]   = head_is_ready[w] &&  rob[head_ptr[w]].exc;

            for (int k = 0; k < w; k++) begin
                if (!com_valid[k]) begin
                    com_valid[w] = 1'b0;
                    com_exc[w]   = 1'b0;
                end
            end

            com_uop[w]        = rob[head_ptr[w]].rob_uop;
            com_result[w]     = rob[head_ptr[w]].result;
        end
    end

    logic [ROB_ADDR_W:0]    rob_free;
    logic [ROB_ADDR_W:0]    n_enq, n_com, n_keep;
    logic [ISSUE_WIDTH-1:0] enq_fire;
    logic                   flush;        // exception at commit
    logic                   mispredict;

    always_ff @(posedge clk) begin
        if (rst) rollback <= 1'b0;
        else     rollback <= flush;
    end

    assign flush      = |com_exc;
    assign mispredict = brupdate.mispredict && !rollback;
    assign enq_fire   = rollback ? '0 : enq_valid;

    // Free slots
    assign rob_free    = (ROB_ADDR_W+1)'(ROB_SIZE) - rob_count;
    assign ready_count = (rob_free >= ISSUE_WIDTH) ? ISSUE_CNT_W'(ISSUE_WIDTH) : ISSUE_CNT_W'(rob_free);

    always_comb begin
        n_enq = '0;
        n_com = '0;
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            n_enq += enq_fire[i];
            n_com += com_valid[i];
        end
    end

    assign n_keep = ROB_ADDR_W'(brupdate.rob_idx - rob_head) + 1'b1;

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            rob_head  <= '0;
            rob_tail  <= '0;
            rob_count <= '0;
        end else begin
            rob_head <= rob_head + ROB_ADDR_W'(n_com);

            // Everything younger than the branch is killed
            if (mispredict) begin
                rob_tail  <= brupdate.rob_idx + 1'b1;
                rob_count <= n_keep - n_com;
            end else begin
                rob_tail  <= rob_tail + ROB_ADDR_W'(n_enq);
                rob_count <= rob_count + n_enq - n_com;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            for (int i = 0; i < ROB_SIZE; i++)
                rob[i].val <= 1'b0;
        end else begin
            // Commit
            for (int w = 0; w < ISSUE_WIDTH; w++) begin
                if (com_valid[w])
                    rob[head_ptr[w]].val <= 1'b0;
            end

            if (mispredict) begin
                // Kill everything that depends on the mispredicted branch
                for (int i = 0; i < ROB_SIZE; i++) begin
                    if (rob[i].rob_uop.br_mask[brupdate.tag])
                        rob[i].val <= 1'b0;
                end
            end else begin
                if (brupdate.valid) begin
                    for (int i = 0; i < ROB_SIZE; i++)
                        rob[i].rob_uop.br_mask[brupdate.tag] <= 1'b0;
                end

                // Enqueue: dispatch only sends what ready_count allows
                for (int w = 0; w < ISSUE_WIDTH; w++) begin
                    if (enq_fire[w]) begin
                        rob[tail_ptr[w]].val    <= 1'b1;
                        rob[tail_ptr[w]].bsy    <= enq_starts_bsy[w];
                        rob[tail_ptr[w]].unsafe <= enq_starts_unsafe[w];
                        rob[tail_ptr[w]].exc    <= 1'b0;

                        rob[tail_ptr[w]].rob_uop.uses_ldq  <= enq_uop[w].uses_ldq;
                        rob[tail_ptr[w]].rob_uop.uses_stq  <= enq_uop[w].uses_stq;
                        rob[tail_ptr[w]].rob_uop.lrd       <= enq_uop[w].lrd;
                        rob[tail_ptr[w]].rob_uop.prd       <= enq_uop[w].prd;
                        rob[tail_ptr[w]].rob_uop.stale_prd <= enq_uop[w].stale_prd;
                        rob[tail_ptr[w]].rob_uop.br_mask   <= enq_uop[w].br_mask;
                        rob[tail_ptr[w]].rob_uop.halt      <= enq_uop[w].halt;
                        rob[tail_ptr[w]].rob_uop.illegal   <= enq_uop[w].illegal;

                        // If clearing a mask this cycle, clear bit for dispatched uop
                        if (brupdate.valid)
                            rob[tail_ptr[w]].rob_uop.br_mask[brupdate.tag] <= 1'b0;
                    end
                end
            end

            // Writeback
            for (int i = 0; i < NUM_WB_PORTS; i++) begin
                if (wb_valid[i]) begin
                    rob[wb_idx[i]].bsy        <= 1'b0;
                    rob[wb_idx[i]].result     <= wb_data[i];
                    if (wb_exc[i])
                        rob[wb_idx[i]].exc <= 1'b1;
                end
            end

            // LSU clears
            if (lsu_clr_unsafe_valid)
                rob[lsu_clr_unsafe_idx].unsafe <= 1'b0;

            // STQ clear — a store is ready to commit once addr+data
            // are both known, independent of the LSU load-only port.
            if (stq_clr_bsy_valid)
                rob[stq_clr_bsy_idx].bsy <= 1'b0;
        end
    end
endmodule
