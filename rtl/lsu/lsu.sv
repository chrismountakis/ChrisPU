import constants::*;

// LSU top: owns the LDQ, STQ, and D-cache interface.
//   - Store issue: driven directly by STQ in program order
//   - Load issue:  3-stage pipeline (Pick -> Send and Check -> Act)
//   - Writeback:   arbitrates cache responses and STQ forwards onto the CDB/ROB port
module lsu (
    input logic clk,
    input logic rst,
    input logic rollback,

    // Dispatch: both queues get it, filtered by uses_ldq/uses_stq
    input logic [ISSUE_WIDTH-1:0] dis_valid,
    input uop_t [ISSUE_WIDTH-1:0] dis_uop,

    output logic [LDQ_ADDR_W-1:0]  ldq_tail_idx,
    output logic [STQ_PTR_W-1:0]   stq_tail_idx,
    output logic [ISSUE_CNT_W-1:0] ldq_ready_count,
    output logic [ISSUE_CNT_W-1:0] stq_ready_count,

    // AGU
    input logic                  agen_valid,
    input logic                  agen_uses_ldq,
    input logic                  agen_uses_stq,
    input logic [LDQ_ADDR_W-1:0] agen_ldq_idx,
    input logic [STQ_ADDR_W-1:0] agen_stq_idx,
    input logic [ADDR_LEN-1:0]   agen_addr,

    // Store data from the DGEN lane
    input  logic                  dgen_valid,
    input  logic [STQ_ADDR_W-1:0] dgen_stq_idx,
    input  logic [DATA_LEN-1:0]   dgen_data,

    // Commit (STQ uses it)
    input logic [ISSUE_WIDTH-1:0]     com_valid,
    input rob_uop_t [ISSUE_WIDTH-1:0] com_uop,

    // Writeback: the one spare CDB/ROB port, loads only
    output logic                    wb_valid,
    output logic [PRF_ADDR_LEN-1:0] wb_prd,
    output logic [ROB_ADDR_W-1:0]   wb_rob_idx,
    output logic [DATA_LEN-1:0]     wb_data,
    output logic                    wb_err,

    // Wakeup for load completions
    output wakeup_t wakeup,

    // Store ready to commit, straight from the STQ. Separate from wb_* because
    // a load and a store can clear different ROB entries in the same cycle
    output logic                  stq_clr_bsy_valid,
    output logic [ROB_ADDR_W-1:0] stq_clr_bsy_idx,

    // Branch Recovery
    input brupdate_t brupdate,

    // D-cache: load request
    output logic                ld_req_valid,
    input  logic                ld_req_ready,
    output logic [ADDR_LEN-1:0] ld_req_addr,
    output logic [1:0]          ld_req_size,
    output logic                ld_req_signed,
    output logic [5:0]          ld_req_id,
    output logic                ld_s1_kill,
    output logic [23:0]         dbg,

    // D-cache: load S1 outcome and response
    input logic                 ld_s1_valid,
    input logic [5:0]           ld_s1_idx,
    input logic                 ld_s1_miss,
    input logic                 ld_s1_nack,

    input logic                 ld_resp_valid,
    input logic [5:0]           ld_resp_id,
    input logic [DATA_LEN-1:0]  ld_resp_data,
    input logic                 ld_resp_err,

    // D-cache: store request, S1 outcome, completion
    output logic                  st_req_valid,
    input  logic                  st_req_ready,
    output logic [ADDR_LEN-1:0]   st_req_addr,
    output logic [1:0]            st_req_size,
    output logic [DATA_LEN-1:0]   st_req_wdata,
    output logic [STQ_ADDR_W-1:0] st_req_id,

    input logic                  st_s1_valid,
    input logic [STQ_ADDR_W-1:0] st_s1_id,
    input logic                  st_s1_ack,
    input logic                  st_s1_nack,
    input logic                  st_s1_pending,

    input logic                  st_done_valid,
    input logic [STQ_ADDR_W-1:0] st_done_id,

    // D-cache: retry hints for nacked requests
    input logic dc_refill_done_valid,
    input logic dc_mshr_free
);

    // A forward needs an exact address and size match, so the bytes line up.
    // The store's register is full width: cut it to the load's size and
    // sign/zero-extend it, as the cache does for ld_resp_data
    function automatic logic [DATA_LEN-1:0] extend_by_size(
        logic [DATA_LEN-1:0] data, logic [1:0] sz, logic is_signed
    );
        case (sz)
            2'd0:    return is_signed ? {{24{data[7]}},  data[7:0]}  : {24'd0, data[7:0]};
            2'd1:    return is_signed ? {{16{data[15]}}, data[15:0]} : {16'd0, data[15:0]};
            default: return data;
        endcase
    endfunction

    logic [STQ_PTR_W-1:0]  stq_free_idx;
    logic [1:0]            dbg_send_state;
    logic [STQ_PTR_W-1:0]  dbg_commit_depth;
    logic [LDQ_SIZE-1:0]   dbg_blocked;
    logic [2:0]            dbg_inflight, dbg_waiting;
    logic                  stq_freed;
    logic                  cam_valid      [STQ_SIZE-1:0];
    logic                  cam_addr_valid [STQ_SIZE-1:0];
    logic [ADDR_LEN-1:0]   cam_addr       [STQ_SIZE-1:0];
    logic [1:0]            cam_size       [STQ_SIZE-1:0];
    logic                  cam_data_valid [STQ_SIZE-1:0];
    logic [DATA_LEN-1:0]   cam_data       [STQ_SIZE-1:0];

    logic                  entry_ready    [LDQ_SIZE-1:0];
    logic                  entry_sent     [LDQ_SIZE-1:0];
    logic [ADDR_LEN-1:0]   entry_addr     [LDQ_SIZE-1:0];
    logic [1:0]            entry_size     [LDQ_SIZE-1:0];
    logic                  entry_signed   [LDQ_SIZE-1:0];
    logic [STQ_PTR_W-1:0]  entry_stq_snap [LDQ_SIZE-1:0];
    logic                  pickable       [LDQ_SIZE-1:0];

    blk_set_t              blk_set;

    stq_event_t            st_agen, st_dgen, st_free;
    assign st_agen = '{valid: agen_valid && agen_uses_stq, slot: agen_stq_idx};
    assign st_dgen = '{valid: dgen_valid,                  slot: dgen_stq_idx};
    assign st_free = '{valid: stq_freed,                   slot: stq_free_idx[STQ_ADDR_W-1:0]};

    logic                  ld_cancel;       // a sent load whose check says it must not go
    logic                  ldq_s1_kill;
    logic                  ldq_send_fire;
    logic [LDQ_ADDR_W-1:0] ldq_send_idx;
    logic                  ldq_fwd_fire;
    logic [LDQ_ADDR_W-1:0] ldq_fwd_idx;
    logic [DATA_LEN-1:0]   ldq_fwd_data;

    wb_pkt_t                 resp_wb, fwd_wb;

    stq stq_inst (
        .clk                  (clk),
        .rst                  (rst),
        .rollback             (rollback),
        .dis_valid            (dis_valid),
        .dis_uop              (dis_uop),
        .stq_free_idx         (stq_free_idx),
        .stq_tail_idx         (stq_tail_idx),
        .stq_ready_count      (stq_ready_count),
        .stq_freed            (stq_freed),
        .dbg_send_state       (dbg_send_state),
        .dbg_commit_depth     (dbg_commit_depth),
        .agen_valid           (agen_valid),
        .agen_uses_stq        (agen_uses_stq),
        .agen_stq_idx         (agen_stq_idx),
        .agen_addr            (agen_addr),
        .dgen_valid           (dgen_valid),
        .dgen_stq_idx         (dgen_stq_idx),
        .dgen_data            (dgen_data),
        .stq_clr_bsy_valid    (stq_clr_bsy_valid),
        .stq_clr_bsy_idx      (stq_clr_bsy_idx),
        .com_valid            (com_valid),
        .com_uop              (com_uop),
        .send_valid           (st_req_valid),
        .send_addr            (st_req_addr),
        .send_data            (st_req_wdata),
        .send_size            (st_req_size),
        .send_id              (st_req_id),
        .send_fire            (st_req_valid && st_req_ready),
        .st_s1_valid          (st_s1_valid),
        .st_s1_id             (st_s1_id),
        .st_s1_ack            (st_s1_ack),
        .st_s1_nack           (st_s1_nack),
        .st_s1_pending        (st_s1_pending),
        .st_done_valid        (st_done_valid),
        .st_done_id           (st_done_id),
        .dc_refill_done_valid (dc_refill_done_valid),
        .dc_mshr_free         (dc_mshr_free),
        .brupdate             (brupdate),
        .cam_valid            (cam_valid),
        .cam_addr_valid       (cam_addr_valid),
        .cam_addr             (cam_addr),
        .cam_size             (cam_size),
        .cam_data_valid       (cam_data_valid),
        .cam_data             (cam_data)
    );

    ldq ldq_inst (
        .clk                  (clk),
        .rst                  (rst),
        .rollback             (rollback),
        .dis_valid            (dis_valid),
        .dis_uop              (dis_uop),
        .ldq_tail_idx         (ldq_tail_idx),
        .ldq_ready_count      (ldq_ready_count),
        .agen_valid           (agen_valid),
        .agen_uses_ldq        (agen_uses_ldq),
        .agen_ldq_idx         (agen_ldq_idx),
        .agen_addr            (agen_addr),
        .entry_ready          (entry_ready),
        .entry_sent           (entry_sent),
        .entry_addr           (entry_addr),
        .entry_size           (entry_size),
        .entry_signed         (entry_signed),
        .entry_stq_snap       (entry_stq_snap),
        .pickable             (pickable),
        .blk_set              (blk_set),
        .dbg_blocked          (dbg_blocked),
        .dbg_inflight         (dbg_inflight),
        .dbg_waiting          (dbg_waiting),
        .st_agen              (st_agen),
        .st_dgen              (st_dgen),
        .st_free              (st_free),
        .send_fire            (ldq_send_fire),
        .send_idx             (ldq_send_idx),
        .fwd_fire             (ldq_fwd_fire),
        .fwd_idx              (ldq_fwd_idx),
        .fwd_data             (ldq_fwd_data),
        .cancel_fire          (ld_cancel),
        .cancel_idx           (ck.idx),
        .ld_s1_valid          (ld_s1_valid),
        .ld_s1_idx            (ld_s1_idx[LDQ_ADDR_W-1:0]),
        .ld_s1_miss           (ld_s1_miss),
        .ld_s1_nack           (ld_s1_nack),
        .ld_resp_valid        (ld_resp_valid),
        .ld_resp_idx          (ld_resp_id[LDQ_ADDR_W-1:0]),
        .ld_resp_data         (ld_resp_data),
        .ld_resp_err          (ld_resp_err),
        .dc_refill_done_valid (dc_refill_done_valid),
        .dc_mshr_free         (dc_mshr_free),
        .resp_wb              (resp_wb),
        .fwd_wb               (fwd_wb),
        .ld_s1_kill           (ldq_s1_kill),
        .brupdate             (brupdate)
    );

    
    // Load Issue Pipeline (Stage 1: Pick -> Stage 2: Send and Check -> Stage 3: Act)
    // The request goes to the D-cache in stage 2, while the STQ check of the same load runs.
    // Stage 3 has the result: a load that is not clear is killed in the cache (its S1 cycle) and
    // goes back to waiting, unless it forwards. A load that is neither clear nor forwardable is
    // blocked until the store in its way changes

    // Stage 1 -> Stage 2 register (Pick to Check)
    typedef struct packed {
        logic                  valid;
        logic [LDQ_ADDR_W-1:0] idx;
        logic [ADDR_LEN-1:0]   addr;
        logic [1:0]            size;
        logic                  is_signed;
        logic [STQ_PTR_W-1:0]  snap;
    } ld_pick_t;

    // Stage 2 -> Stage 3 register (the check result, to Act)
    typedef struct packed {
        logic                  valid;
        logic                  sent;    // the request went to the cache in the cycle before
        logic [LDQ_ADDR_W-1:0] idx;
        logic [1:0]            size;
        logic                  is_signed;
        logic                  clear;   // no older store in the way
        logic                  fwd;     // forward from slot
        logic [STQ_ADDR_W-1:0] slot;
    } ld_check_t;

    ld_pick_t  pk, next_pk;
    ld_check_t ck, next_ck;

    // Pick oldest ready load (or AGU bypass)
    // Skips the loads still in the check and act steps
    always_comb begin
        logic [LDQ_SIZE-1:0]   pick_ok;
        logic [LDQ_SIZE-1:0]   winner;
        logic [LDQ_ADDR_W-1:0] age [LDQ_SIZE];

        for (int i = 0; i < LDQ_SIZE; i++) begin
            age[i]     = ldq_tail_idx - LDQ_ADDR_W'(i);
            pick_ok[i] = pickable[i] &&
                         !(pk.valid && pk.idx == LDQ_ADDR_W'(i)) &&
                         !(ck.valid && ck.idx == LDQ_ADDR_W'(i));
        end

        // Oldest pick_ok entry wins (AND-OR, no priority chain)
        for (int i = 0; i < LDQ_SIZE; i++) begin
            logic any_older;
            any_older = 1'b0;
            for (int k = 0; k < LDQ_SIZE; k++) begin
                if (pick_ok[k] && (age[k] > age[i])) any_older = 1'b1;
            end
            winner[i] = pick_ok[i] && !any_older;
        end

        next_pk = '0;
        for (int i = 0; i < LDQ_SIZE; i++) begin
            if (winner[i]) begin
                ld_pick_t cand;
                cand.valid     = 1'b1;
                cand.idx       = LDQ_ADDR_W'(i);
                cand.addr      = entry_addr[i];
                cand.size      = entry_size[i];
                cand.is_signed = entry_signed[i];
                cand.snap      = entry_stq_snap[i];
                next_pk |= cand;
            end
        end

        // Bypass: a load whose address was just generated goes 
        // into the pick register when no other load is pickable,
        if (!(|winner) && agen_valid && agen_uses_ldq) begin
            next_pk.valid     = 1'b1;
            next_pk.idx       = agen_ldq_idx;
            next_pk.addr      = agen_addr;
            next_pk.size      = entry_size[agen_ldq_idx];
            next_pk.is_signed = entry_signed[agen_ldq_idx];
            next_pk.snap      = entry_stq_snap[agen_ldq_idx];
        end
    end

    logic pk_ok;
    assign pk_ok = pk.valid && entry_ready[pk.idx];

    // Check picked load against older stores in STQ
    logic                  chk_clear, chk_fwd;
    logic [STQ_ADDR_W-1:0] chk_slot;
    blk_kind_e             chk_kind;

    ld_stq_check check_inst (
        .ld_addr        (pk.addr),
        .ld_size        (pk.size),
        .ld_snap        (pk.snap),
        .stq_free_idx   (stq_free_idx),
        .cam_valid      (cam_valid),
        .cam_addr_valid (cam_addr_valid),
        .cam_addr       (cam_addr),
        .cam_size       (cam_size),
        .cam_data_valid (cam_data_valid),
        .clear          (chk_clear),
        .fwd            (chk_fwd),
        .slot           (chk_slot),
        .kind           (chk_kind)
    );

    always_comb begin
        next_ck.valid     = pk_ok;
        next_ck.sent      = ldq_send_fire;
        next_ck.idx       = pk.idx;
        next_ck.size      = pk.size;
        next_ck.is_signed = pk.is_signed;
        next_ck.clear     = chk_clear;
        next_ck.fwd       = chk_fwd;
        next_ck.slot      = chk_slot;

        // A load that isnt clear nor forwardable waits for the store that blocks it
        blk_set.valid = pk_ok && !chk_clear && !chk_fwd;
        blk_set.idx   = pk.idx;
        blk_set.slot  = chk_slot;
        blk_set.kind  = chk_kind;
    end

    // Send (stage 2): the request leaves with the picked load, the check result is not waited for
    // The cache gets its own copy of the address register, so the STQ check has pk.addr to itself
    (* dont_touch = "true" *) logic [ADDR_LEN-1:0] cache_addr_q;

    always_comb begin
        ld_req_valid  = pk_ok;
        ld_req_addr   = cache_addr_q;
        ld_req_size   = pk.size;
        ld_req_signed = pk.is_signed;
        ld_req_id     = {{(6-LDQ_ADDR_W){1'b0}}, pk.idx};

        ldq_send_idx  = pk.idx;
        ldq_send_fire = pk_ok && ld_req_ready;
    end

    // Act (stage 3): the check of the load sent last cycle.
    // The result stays valid for this cycle: a load's older stores are fixed at dispatch, a known
    // address never goes back to unknown, and a store cannot be freed and its slot reused within
    // one cycle. Act still checks that the load is addr-known (or sent) and that the forwarding
    // store still holds its data.
    // A forward is held back while a cache response is using the writeback port, the load is
    // then picked again
    logic ck_ok, ck_fwd_ok;

    always_comb begin
        ck_ok      = ck.valid && (entry_ready[ck.idx] || (ck.sent && entry_sent[ck.idx]));
        ck_fwd_ok  = ck_ok && ck.fwd && cam_valid[ck.slot] && cam_data_valid[ck.slot];

        ldq_fwd_idx   = ck.idx;
        ldq_fwd_data  = extend_by_size(cam_data[ck.slot], ck.size, ck.is_signed);
        ldq_fwd_fire  = ck_fwd_ok && !resp_wb.valid;

        // Not clear: kill the request in its S1 cycle. Unless the load forwards now, it goes back to ADDR_KNOWN
        ld_s1_kill    = ldq_s1_kill || (ck.sent && !ck.clear);
        ld_cancel     = ck.sent && !ck.clear && !ldq_fwd_fire;
    end
    
    // Writeback Arbitration & Sequential Registers
    wb_pkt_t next_wb;

    assign next_wb = resp_wb.valid ? resp_wb : fwd_wb;

    // Early wakeup: dependents wake the cycle before the result is in the wb_* register
    assign wakeup.valid    = next_wb.valid;
    assign wakeup.prd      = next_wb.prd;

    always_ff @(posedge clk) begin
        pk           <= next_pk;
        ck           <= next_ck;
        cache_addr_q <= next_pk.addr;

        wb_prd     <= next_wb.prd;
        wb_rob_idx <= next_wb.rob_idx;
        wb_data    <= next_wb.data;
        wb_err     <= next_wb.err;

        if (rst || rollback) begin
            pk.valid <= 1'b0;
            ck.valid <= 1'b0;
            ck.sent  <= 1'b0;
            wb_valid <= 1'b0;
        end else begin
            wb_valid <= next_wb.valid;
        end
    end

    // Debug word: blocked loads, store queue depth and committed depth, store send state, loads in flight and waiting
    assign dbg = {dbg_waiting, dbg_inflight, dbg_send_state, dbg_commit_depth, STQ_PTR_W'(stq_tail_idx - stq_free_idx), dbg_blocked};
endmodule
