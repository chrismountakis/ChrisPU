import constants::*;

// Store queue
// allocates in program order at dispatch, sends one committed store per cycle to the D-cache
// an entry is freed on ack or done, never on send, so forwarding covers the send to ack handoff
module stq (
    input logic clk,
    input logic rst,
    input logic rollback,

    // Dispatch
    input  logic [ISSUE_WIDTH-1:0] dis_valid,
    input  uop_t [ISSUE_WIDTH-1:0] dis_uop,

    output logic [STQ_PTR_W-1:0]   stq_free_idx,   // oldest entry not freed yet
    output logic [STQ_PTR_W-1:0]   stq_tail_idx,   // advances on dispatch
    output logic [ISSUE_CNT_W-1:0] stq_ready_count,
    output logic                   stq_freed,      // an entry is freed this cycle
    output logic [1:0]             dbg_send_state,
    output logic [STQ_PTR_W-1:0]   dbg_commit_depth,

    // Address write (AGU)
    input  logic                  agen_valid,
    input  logic                  agen_uses_stq,
    input  logic [STQ_ADDR_W-1:0] agen_stq_idx,
    input  logic [ADDR_LEN-1:0]   agen_addr,

    // Store data write (DGEN)
    input  logic                  dgen_valid,
    input  logic [STQ_ADDR_W-1:0] dgen_stq_idx,
    input  logic [DATA_LEN-1:0]   dgen_data,

    // ROB ready to commit: address and data are both known
    output logic                  stq_clr_bsy_valid,
    output logic [ROB_ADDR_W-1:0] stq_clr_bsy_idx,

    // Commit
    input  logic [ISSUE_WIDTH-1:0]     com_valid,
    input  rob_uop_t [ISSUE_WIDTH-1:0] com_uop,

    // Send to the D-cache, one store per cycle in program order
    output logic                  send_valid,
    output logic [ADDR_LEN-1:0]   send_addr,
    output logic [DATA_LEN-1:0]   send_data,
    output logic [1:0]            send_size,
    output logic [STQ_ADDR_W-1:0] send_id,
    input  logic                  send_fire,   // send_valid and the cache's st_req_ready

    // S1 outcome, one cycle after send_fire
    input  logic                  st_s1_valid,
    input  logic [STQ_ADDR_W-1:0] st_s1_id,
    input  logic                  st_s1_ack,
    input  logic                  st_s1_nack,
    input  logic                  st_s1_pending,

    // Completion of a pending (uncached) store
    input  logic                  st_done_valid,
    input  logic [STQ_ADDR_W-1:0] st_done_id,

    // Retry hints for a nacked store
    input  logic dc_refill_done_valid,
    input  logic dc_mshr_free,

    // Branch Recovery
    input  brupdate_t brupdate,

    // CAM export for the LSU forwarding check
    output logic                cam_valid      [STQ_SIZE-1:0],
    output logic                cam_addr_valid [STQ_SIZE-1:0],
    output logic [ADDR_LEN-1:0] cam_addr       [STQ_SIZE-1:0],
    output logic [1:0]          cam_size       [STQ_SIZE-1:0],
    output logic                cam_data_valid [STQ_SIZE-1:0],
    output logic [DATA_LEN-1:0] cam_data       [STQ_SIZE-1:0]
);

    // One cache transaction at a time, so one state register tracks it
    typedef enum logic [1:0] {
        SEND_IDLE,        // nothing in flight
        SEND_AWAIT_S1,    // sent last cycle, S1 outcome due this cycle
        SEND_AWAIT_DONE,  // pending, waiting for st_done
        SEND_NACK_WAIT    // nacked, waiting for a retry hint
    } send_state_e;

    stq_entry_t [STQ_SIZE-1:0] queue, next_queue;

    logic [STQ_PTR_W-1:0] stq_send_idx, next_send;
    logic [STQ_PTR_W-1:0] stq_commit_idx, next_commit;
    logic [STQ_PTR_W-1:0] next_free, next_tail;
    logic [ISSUE_CNT_W-1:0] next_ready_count;

    send_state_e           send_state,  next_send_state;
    logic [STQ_ADDR_W-1:0] inflight_id, next_inflight_id;

    assign dbg_send_state   = send_state;
    assign dbg_commit_depth = stq_commit_idx - stq_free_idx;

    // CAM export
    always_comb begin
        for (int i = 0; i < STQ_SIZE; i++) begin
            cam_valid[i]      = queue[i].valid;
            cam_addr_valid[i] = queue[i].addr_valid;
            cam_addr[i]       = queue[i].addr;
            cam_size[i]       = queue[i].size;
            cam_data_valid[i] = queue[i].data_valid;
            cam_data[i]       = queue[i].data;
        end
    end

    // Outcome of the one outstanding cache transaction
    logic s1_here, s1_ack, s1_nack, s1_pending, done, retry, send_go;

    assign s1_here    = (send_state == SEND_AWAIT_S1) && st_s1_valid && (st_s1_id == inflight_id);
    assign s1_ack     = s1_here && st_s1_ack;
    assign s1_nack    = s1_here && !st_s1_ack && st_s1_nack;
    assign s1_pending = s1_here && !st_s1_ack && !st_s1_nack && st_s1_pending;
    assign done       = (send_state == SEND_AWAIT_DONE) && st_done_valid && (st_done_id == inflight_id);
    assign retry      = (send_state == SEND_NACK_WAIT) && (dc_refill_done_valid || dc_mshr_free);
    assign send_go    = send_valid && send_fire;

    // The in-flight store leaves the queue when acked or done
    assign stq_freed = s1_ack || done;

    // Send request, from registered state only: st_req_* never waits on this cycle's
    // CDB snoop, AGU write, dispatch or S1 result
    assign send_id = stq_send_idx[STQ_ADDR_W-1:0];

    always_comb begin
        stq_entry_t           send_ent;
        logic [STQ_PTR_W-1:0] send_depth, committed_depth;

        send_ent        = queue[send_id];
        send_depth      = stq_send_idx   - stq_free_idx;
        committed_depth = stq_commit_idx - stq_free_idx;

        send_valid = (send_state == SEND_IDLE) && send_ent.valid && send_ent.addr_valid
                     && send_ent.data_valid && (send_depth < committed_depth);
        send_addr  = send_ent.addr;
        send_data  = send_ent.data;
        send_size  = send_ent.size;
    end

    // Send state machine
    always_comb begin
        next_send_state  = send_state;
        next_inflight_id = inflight_id;

        case (send_state)
            SEND_IDLE: begin
                if (send_go) begin
                    next_send_state  = SEND_AWAIT_S1;
                    next_inflight_id = send_id;
                end
            end
            SEND_AWAIT_S1: begin
                if (s1_ack)          next_send_state = SEND_IDLE;
                else if (s1_nack)    next_send_state = SEND_NACK_WAIT;
                else if (s1_pending) next_send_state = SEND_AWAIT_DONE;
            end
            SEND_AWAIT_DONE: begin
                if (done) next_send_state = SEND_IDLE;
            end
            SEND_NACK_WAIT: begin
                if (retry) next_send_state = SEND_IDLE;
            end
        endcase
    end

    // ROB ready to commit: the oldest entry with address and data not reported yet.
    // bsy_cleared stops one entry winning every cycle, it stays valid until acked
    logic [STQ_ADDR_W-1:0] clr_bsy_entry;

    always_comb begin
        logic [STQ_SIZE-1:0]   eligible;
        logic [STQ_SIZE-1:0]   winner;
        logic [STQ_ADDR_W-1:0] age [STQ_SIZE];

        for (int i = 0; i < STQ_SIZE; i++) begin
            eligible[i] = queue[i].valid && queue[i].addr_valid &&
                          queue[i].data_valid && !queue[i].bsy_cleared;
            age[i] = STQ_ADDR_W'(i) - stq_free_idx[STQ_ADDR_W-1:0];
        end

        // Winner: eligible, with no older eligible entry (AND-OR, no priority chain)
        for (int i = 0; i < STQ_SIZE; i++) begin
            logic any_older;
            any_older = 1'b0;
            for (int k = 0; k < STQ_SIZE; k++) begin
                if (eligible[k] && (age[k] < age[i])) any_older = 1'b1;
            end
            winner[i] = eligible[i] && !any_older;
        end

        stq_clr_bsy_valid = |winner;
        stq_clr_bsy_idx   = '0;
        clr_bsy_entry     = '0;
        for (int i = 0; i < STQ_SIZE; i++) begin
            stq_clr_bsy_idx |= queue[i].rob_idx & {ROB_ADDR_W{winner[i]}};
            clr_bsy_entry   |= STQ_ADDR_W'(i)   & {STQ_ADDR_W{winner[i]}};
        end
    end

    // Stores committing and allocating this cycle
    logic [ISSUE_CNT_W-1:0] com_cnt, alloc_cnt;

    always_comb begin
        com_cnt   = '0;
        alloc_cnt = '0;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (com_valid[w] && com_uop[w].uses_stq)
                com_cnt = com_cnt + ISSUE_CNT_W'(1);
            if (dis_valid[w] && dis_uop[w].uses_stq)
                alloc_cnt = alloc_cnt + ISSUE_CNT_W'(1);
        end
    end

    // Pointers
    always_comb begin
        next_free   = stq_free_idx + STQ_PTR_W'(stq_freed);
        next_commit = stq_commit_idx + STQ_PTR_W'(com_cnt);

        // A nacked store is sent again
        next_send = stq_send_idx;
        if (send_go)       next_send = stq_send_idx + STQ_PTR_W'(1);
        else if (s1_nack)  next_send = stq_send_idx - STQ_PTR_W'(1);

        // Dispatch: no allocation on a mispredict cycle, the tail restores
        if (brupdate.mispredict) next_tail = brupdate.stq_idx;
        else                     next_tail = stq_tail_idx + STQ_PTR_W'(alloc_cnt);
    end

    always_comb begin
        logic [STQ_PTR_W-1:0] next_used;   // occupied entries [next_free, next_tail)

        next_used = next_tail - next_free;
        if (next_used <= STQ_PTR_W'(STQ_SIZE - ISSUE_WIDTH))
            next_ready_count = ISSUE_CNT_W'(ISSUE_WIDTH);
        else
            next_ready_count = ISSUE_CNT_W'(STQ_SIZE - next_used);
    end

    // Entries
    always_comb begin
        next_queue = queue;

        // address known
        if (agen_valid && agen_uses_stq) begin
            next_queue[agen_stq_idx].addr = agen_addr;
            next_queue[agen_stq_idx].addr_valid = 1'b1;
        end

        // data known
        if (dgen_valid) begin
            next_queue[dgen_stq_idx].data = dgen_data;
            next_queue[dgen_stq_idx].data_valid = 1'b1;
        end

        // Acked or done
        if (stq_freed)
            next_queue[inflight_id].valid = 1'b0;

        // Squash on mispredict. These entries are never sent: a store sends only once
        // committed, and a committed store is never under a mispredicted branch
        for (int i = 0; i < STQ_SIZE; i++) begin
            if (queue[i].valid && br_killed(queue[i].br_mask, brupdate))
                next_queue[i].valid = 1'b0;
        end

        // Dispatch
        if (!brupdate.mispredict) begin
            for (int w = 0; w < ISSUE_WIDTH; w++) begin
                if (dis_valid[w] && dis_uop[w].uses_stq) begin
                    logic [STQ_ADDR_W-1:0] idx;
                    idx = dis_uop[w].stq_idx[STQ_ADDR_W-1:0];

                    next_queue[idx].valid       = 1'b1;
                    next_queue[idx].addr_valid  = 1'b0;
                    next_queue[idx].bsy_cleared = 1'b0;
                    next_queue[idx].br_mask     = dis_uop[w].br_mask;
                    next_queue[idx].rob_idx     = dis_uop[w].rob_idx;
                    case (dis_uop[w].uop)
                        SB:      next_queue[idx].size = 2'd0;
                        SH:      next_queue[idx].size = 2'd1;
                        default: next_queue[idx].size = 2'd2;
                    endcase

                    // A store of x0 has its data now, any other waits for its DGEN write
                    if (dis_uop[w].prs2 == '0) begin
                        next_queue[idx].data_valid = 1'b1;
                        next_queue[idx].data       = '0;
                    end else begin
                        next_queue[idx].data_valid = 1'b0;
                    end
                end
            end
        end

        // Report the picked entry to the ROB once
        if (stq_clr_bsy_valid)
            next_queue[clr_bsy_entry].bsy_cleared = 1'b1;

        // Branch resolved: clear its tag from every entry
        if (brupdate.valid && !brupdate.mispredict) begin
            for (int i = 0; i < STQ_SIZE; i++)
                next_queue[i].br_mask[brupdate.tag] = 1'b0;
        end
    end

    // Only valid and the pointers need a reset: an entry's payload is written at allocation
    always_ff @(posedge clk) begin
        queue <= next_queue;

        if (rst || rollback) begin
            for (int i = 0; i < STQ_SIZE; i++)
                queue[i].valid <= 1'b0;

            stq_free_idx    <= '0;
            stq_send_idx    <= '0;
            stq_commit_idx  <= '0;
            stq_tail_idx    <= '0;
            stq_ready_count <= ISSUE_CNT_W'(ISSUE_WIDTH);
            send_state      <= SEND_IDLE;
            inflight_id     <= '0;
        end else begin
            stq_free_idx    <= next_free;
            stq_send_idx    <= next_send;
            stq_commit_idx  <= next_commit;
            stq_tail_idx    <= next_tail;
            stq_ready_count <= next_ready_count;
            send_state      <= next_send_state;
            inflight_id     <= next_inflight_id;
        end
    end
endmodule
