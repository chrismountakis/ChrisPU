import constants::*;

// Load queue: Entries allocate in program order at dispatch
// but free out of order, so there is a tail pointer and no head.
// LSU decides per entry whether to forward from the STQ, send to the
// D-cache, or wait, using the entry_* signals.
module ldq (
    input logic clk,
    input logic rst,
    input logic rollback,

    // Dispatch
    input  logic [ISSUE_WIDTH-1:0] dis_valid,
    input  uop_t [ISSUE_WIDTH-1:0] dis_uop,

    output logic [LDQ_ADDR_W-1:0]  ldq_tail_idx,
    output logic [ISSUE_CNT_W-1:0] ldq_ready_count,

    // Address write (AGU)
    input  logic                  agen_valid,
    input  logic                  agen_uses_ldq,
    input  logic [LDQ_ADDR_W-1:0] agen_ldq_idx,
    input  logic [ADDR_LEN-1:0]   agen_addr,

    // Entry views to the LSU
    output logic                  entry_ready    [LDQ_SIZE-1:0],
    output logic                  entry_sent     [LDQ_SIZE-1:0],
    output logic [ADDR_LEN-1:0]   entry_addr     [LDQ_SIZE-1:0],
    output logic [1:0]            entry_size     [LDQ_SIZE-1:0],
    output logic                  entry_signed   [LDQ_SIZE-1:0],
    output logic [STQ_PTR_W-1:0]  entry_stq_snap [LDQ_SIZE-1:0],
    output logic                  pickable       [LDQ_SIZE-1:0],

    // A load found blocked by an older store waits
    input blk_set_t              blk_set,
    output logic [LDQ_SIZE-1:0]  dbg_blocked,
    output logic [2:0]           dbg_inflight,
    output logic [2:0]           dbg_waiting,

    // Store queue events
    input stq_event_t            st_agen,   // address written
    input stq_event_t            st_dgen,   // data written
    input stq_event_t            st_free,   // entry freed

    // Send and forward decisions from the LSU
    input logic                  send_fire,
    input logic [LDQ_ADDR_W-1:0] send_idx,

    input logic                  fwd_fire,
    input logic [LDQ_ADDR_W-1:0] fwd_idx,
    input logic [DATA_LEN-1:0]   fwd_data,

    // A load sent before its STQ check has to cancel
    input logic                  cancel_fire,
    input logic [LDQ_ADDR_W-1:0] cancel_idx,

    // Cache S1 outcome, one cycle after send_fire
    input logic                  ld_s1_valid,
    input logic [LDQ_ADDR_W-1:0] ld_s1_idx,
    input logic                  ld_s1_miss,
    input logic                  ld_s1_nack,

    // Cache response: same cycle as S1 on a hit, later on a miss
    input logic                  ld_resp_valid,
    input logic [LDQ_ADDR_W-1:0] ld_resp_idx,
    input logic [DATA_LEN-1:0]   ld_resp_data,
    input logic                  ld_resp_err,

    // Retry hints for nacked loads
    input logic dc_refill_done_valid,
    input logic dc_mshr_free,

    // Writeback, from cache response and forwarding.
    // The LSU arbitrates the shared CDB/ROB port
    output wb_pkt_t resp_wb,
    output wb_pkt_t fwd_wb,

    // Cancels the request the cache accepted last cycle
    output logic ld_s1_kill,

    input brupdate_t brupdate
);

    ldq_entry_t [LDQ_SIZE-1:0] queue, next_queue;
    logic       [LDQ_SIZE-1:0] slot_free, next_slot_free;
    logic                      pending_kill, next_pending_kill;
    logic [LDQ_ADDR_W-1:0]     next_tail;

    ldq_entry_t resp_ent, fwd_ent;
    assign resp_ent = queue[ld_resp_idx];
    assign fwd_ent  = queue[fwd_idx];

    logic retry_nacked;
    assign retry_nacked = dc_refill_done_valid || dc_mshr_free;

    // The store queue event a blocked load waits for
    function automatic logic released(blk_kind_e kind, logic [STQ_ADDR_W-1:0] slot);
        case (kind)
            BLK_ADDR: return st_agen.valid && st_agen.slot == slot;
            BLK_DATA: return st_dgen.valid && st_dgen.slot == slot;
            default:  return st_free.valid && st_free.slot == slot;
        endcase
    endfunction

    // A blocked load is also let go every 16 cycles: it just checks the store queue again, so a missed
    // release event can never leave it waiting for good
    logic [3:0] recheck_cnt;
    always_ff @(posedge clk) recheck_cnt <= rst ? 4'd0 : recheck_cnt + 4'd1;

    // Debug view for the status register
    always_comb begin
        dbg_inflight = '0;
        dbg_waiting  = '0;
        for (int i = 0; i < LDQ_SIZE; i++) begin
            dbg_blocked[i] = queue[i].blocked;
            if ((queue[i].state == LDQ_SENT || queue[i].state == LDQ_WAIT_MISS) && dbg_inflight != 3'd7) dbg_inflight = dbg_inflight + 3'd1;
            if (queue[i].state == LDQ_ADDR_KNOWN && dbg_waiting != 3'd7) dbg_waiting = dbg_waiting + 3'd1;
        end
    end

    // Entry views
    always_comb begin
        for (int i = 0; i < LDQ_SIZE; i++) begin
            entry_ready[i]    = (queue[i].state == LDQ_ADDR_KNOWN);
            entry_sent[i]     = (queue[i].state == LDQ_SENT);
            entry_addr[i]     = queue[i].addr;
            entry_size[i]     = queue[i].size;
            entry_signed[i]   = queue[i].is_signed;
            entry_stq_snap[i] = queue[i].stq_snap;
            pickable[i]       = entry_ready[i] && !queue[i].blocked;
        end
    end

    // Free slots in a row from the tail
    always_comb begin
        logic [LDQ_ADDR_W-1:0] slot;
        ldq_ready_count = '0;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            slot = ldq_tail_idx + LDQ_ADDR_W'(w);
            if (ldq_ready_count == ISSUE_CNT_W'(w) && slot_free[slot])
                ldq_ready_count = ISSUE_CNT_W'(w + 1);
        end
    end

    // Writeback. A load squashed this cycle must not enter the writeback register
    assign resp_wb.valid   = ld_resp_valid
                             && (resp_ent.state == LDQ_SENT || resp_ent.state == LDQ_WAIT_MISS)
                             && !br_killed(resp_ent.br_mask, brupdate);
    assign resp_wb.prd     = resp_ent.prd;
    assign resp_wb.rob_idx = resp_ent.rob_idx;
    assign resp_wb.data    = ld_resp_data;
    assign resp_wb.err     = ld_resp_err;

    assign fwd_wb.valid    = fwd_fire && !br_killed(fwd_ent.br_mask, brupdate);
    assign fwd_wb.prd      = fwd_ent.prd;
    assign fwd_wb.rob_idx  = fwd_ent.rob_idx;
    assign fwd_wb.data     = fwd_data;
    assign fwd_wb.err      = 1'b0;

    // The cache kills only in the S1 cycle. A load squashed while SENT is in S1 now.
    // One sent in the cycle it was squashed is in S1 next cycle, so the kill is registered
    always_comb begin
        ld_s1_kill        = pending_kill;
        next_pending_kill = send_fire && br_killed(queue[send_idx].br_mask, brupdate);

        for (int i = 0; i < LDQ_SIZE; i++) begin
            if (queue[i].state == LDQ_SENT && br_killed(queue[i].br_mask, brupdate))
                ld_s1_kill = 1'b1;
        end
    end

    // Next state
    always_comb begin
        next_queue = queue;
        next_tail  = ldq_tail_idx;

        for (int i = 0; i < LDQ_SIZE; i++) begin
            if (queue[i].blocked && (released(queue[i].blk_kind, queue[i].blk_slot) || recheck_cnt == 4'd0))
                next_queue[i].blocked = 1'b0;
        end

        // The event of the cycle a load is blocked counts too: the check that blocked it did not see it
        if (blk_set.valid) begin
            next_queue[blk_set.idx].blocked  = !released(blk_set.kind, blk_set.slot);
            next_queue[blk_set.idx].blk_slot = blk_set.slot;
            next_queue[blk_set.idx].blk_kind = blk_set.kind;
        end

        for (int i = 0; i < LDQ_SIZE; i++) begin
            logic is_agen, is_send, is_fwd, is_cancel, is_s1, is_resp, is_killed;

            is_agen   = agen_valid && agen_uses_ldq && (agen_ldq_idx == LDQ_ADDR_W'(i));
            is_send   = send_fire     && (send_idx    == LDQ_ADDR_W'(i));
            is_fwd    = fwd_fire      && (fwd_idx     == LDQ_ADDR_W'(i));
            is_cancel = cancel_fire   && (cancel_idx  == LDQ_ADDR_W'(i));
            is_s1     = ld_s1_valid   && (ld_s1_idx   == LDQ_ADDR_W'(i));
            is_resp   = ld_resp_valid && (ld_resp_idx == LDQ_ADDR_W'(i));
            is_killed = br_killed(queue[i].br_mask, brupdate);

            // AGU: the entry becomes a send/forward candidate
            if (is_agen)
                next_queue[i].addr = agen_addr;

            if (queue[i].state != LDQ_FREE && is_killed) begin
                // Squash on mispredict: free loads the cache never saw, kill or drop the ones it did.
                // A load accepted by the cache this cycle is freed here too, and killed next cycle
                case (queue[i].state)
                    LDQ_WAIT_MISS,
                    LDQ_SQUASHED_PENDING: next_queue[i].state = is_resp ? LDQ_FREE : LDQ_SQUASHED_PENDING;
                    default:              next_queue[i].state = LDQ_FREE;
                endcase
            end else begin
                case (queue[i].state)
                    LDQ_ALLOCATED: begin
                        if (is_agen) next_queue[i].state = LDQ_ADDR_KNOWN;
                    end

                    // Forward from the STQ, or sent to the cache
                    LDQ_ADDR_KNOWN: begin
                        if (is_fwd)       next_queue[i].state = LDQ_FREE;
                        else if (is_send) next_queue[i].state = LDQ_SENT;
                    end

                    // A hit needs no change here, ld_resp frees it this cycle
                    // A sent load can still be forwarded (the cache request is killed) or cancelled
                    LDQ_SENT: begin
                        if (is_resp || is_fwd)        next_queue[i].state = LDQ_FREE;
                        else if (is_cancel)           next_queue[i].state = LDQ_ADDR_KNOWN;
                        else if (is_s1 && ld_s1_miss) next_queue[i].state = LDQ_WAIT_MISS;
                        else if (is_s1 && ld_s1_nack) next_queue[i].state = LDQ_WAIT_NACK;
                    end

                    // Cache response: a squashed load's late miss response is dropped
                    LDQ_WAIT_MISS,
                    LDQ_SQUASHED_PENDING: begin
                        if (is_resp) next_queue[i].state = LDQ_FREE;
                    end

                    // Retry every nacked load
                    LDQ_WAIT_NACK: begin
                        if (retry_nacked) next_queue[i].state = LDQ_ADDR_KNOWN;
                    end

                    default: ;
                endcase
            end
        end

        // Dispatch: no allocation on a mispredict cycle, tail restores
        if (brupdate.mispredict) begin
            next_tail = brupdate.ldq_idx;
        end else begin
            for (int w = 0; w < ISSUE_WIDTH; w++) begin
                if (dis_valid[w] && dis_uop[w].uses_ldq) begin
                    logic [LDQ_ADDR_W-1:0] idx;
                    idx = dis_uop[w].ldq_idx;

                    next_queue[idx].state     = LDQ_ALLOCATED;
                    next_queue[idx].prd       = dis_uop[w].prd;
                    next_queue[idx].rob_idx   = dis_uop[w].rob_idx;
                    next_queue[idx].br_mask   = dis_uop[w].br_mask;
                    next_queue[idx].stq_snap  = dis_uop[w].stq_idx;
                    next_queue[idx].is_signed = (dis_uop[w].uop == LB || dis_uop[w].uop == LH);
                    next_queue[idx].size      = (dis_uop[w].uop == LB || dis_uop[w].uop == LBU) ? 2'd0 :
                                                (dis_uop[w].uop == LH || dis_uop[w].uop == LHU) ? 2'd1 : 2'd2;

                    next_queue[idx].blocked = 1'b0;
                    next_tail         = next_tail + LDQ_ADDR_W'(1);
                end
            end
        end

        if (brupdate.valid && !brupdate.mispredict) begin
            for (int i = 0; i < LDQ_SIZE; i++)
                next_queue[i].br_mask[brupdate.tag] = 1'b0;
        end
    end

    always_comb begin
        for (int i = 0; i < LDQ_SIZE; i++)
            next_slot_free[i] = (next_queue[i].state == LDQ_FREE);
    end

    always_ff @(posedge clk) begin
        queue <= next_queue;

        if (rst || rollback) begin
            for (int i = 0; i < LDQ_SIZE; i++) begin
                queue[i].state   <= LDQ_FREE;
                queue[i].blocked <= 1'b0;
            end
            slot_free    <= '1;
            ldq_tail_idx <= '0;
            pending_kill <= 1'b0;
        end else begin
            slot_free    <= next_slot_free;
            ldq_tail_idx <= next_tail;
            pending_kill <= next_pending_kill;
        end
    end
endmodule
