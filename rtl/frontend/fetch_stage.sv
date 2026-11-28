import constants::*;

// Fetch: F0 picks next_pc and starts the I-cache and BTB reads
// F1 follows the BTB and the uBTB direction table, and indexes the tournament tables
// F2 gets the instructions from the I-cache and the tournament's answer, which overrides F1's direction
// if they differ. A packet that missed in the I-cache is fetched again
// The skid buffer holds the packet for decode
module fetch_stage (
    input  logic clk,
    input  logic rst,
    input  logic en,

    // Branch resolution
    input  brupdate_t brupdate,

    // from ROB
    input  logic rollback,

    // To decode: the packet, the slots that run and the one that jumps
    input  logic                                  q_ready,
    output logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] fetch_inst,
    output logic [ADDR_LEN-1:0]                   fetch_pc,
    output fetch_pred_t                           fetch_pred,
    output logic [ISSUE_WIDTH-1:0]                inst_valid,
    output logic [ISSUE_WIDTH-1:0]                inst_pred_taken,
    output logic [ISSUE_WIDTH-1:0][RAS_PTR_W-1:0] inst_ras_ptr,
    output logic [ISSUE_WIDTH-1:0]                fetch_is_ret,
    output logic [ADDR_LEN-1:0]                   ret_target,

    // I-cache line refill
    output logic                        ic_req_valid,
    input  logic                        ic_req_ready,
    output logic [ADDR_LEN-1:0]         ic_req_addr,
    input  logic                        ic_resp_valid,
    input  logic [FETCH_PORT_WIDTH-1:0] ic_resp_data,
    input  logic                        ic_resp_last
);

    function automatic logic [ADDR_LEN-1:0] next_packet_pc(input logic [ADDR_LEN-1:0] pc);
        return {pc[ADDR_LEN-1:FETCH_OFF_W] + 1'b1, FETCH_OFF_W'(0)};
    endfunction

    // history after a packet: only conditional branches shift in
    function automatic logic [GHR_LEN-1:0] ghr_push(
        input logic [GHR_LEN-1:0] h, input logic is_br, input logic taken
    );
        return is_br ? {h[GHR_LEN-2:0], taken} : h;
    endfunction

    logic                valid_q;   // the I-cache read for pc_reg has been issued
    logic                skid_ready;

    // Predecode's redirect and BTB fix
    logic                pd_redirect;
    logic [ADDR_LEN-1:0] pd_redirect_pc;
    logic [GHR_LEN-1:0]  pd_redirect_ghr;
    logic [ADDR_LEN-1:0] pd_btb_pc;
    btb_entry_t          pd_btb_entry;

    logic redirect;
    logic f1_go;     // F1 packet ready to move to F2
    logic f1_fire;   // F2 did not override or drop it
    logic f2_ovr;    // main predictor disagrees: refetch from F2's next pc
    logic f2_miss;   // F2 packet missed in the I-cache: fetch it again

    assign redirect = rollback || brupdate.mispredict || pd_redirect;
    assign f1_go    = en && skid_ready && valid_q;
    assign f1_fire  = f1_go && !f2_ovr && !f2_miss;

    // F0: NEXT PC AND HISTORY (oldest redirect wins)
    logic [ADDR_LEN-1:0] pc_reg, next_pc;
    logic [ADDR_LEN-1:0] pred_next_pc, f2_next_pc;
    logic [GHR_LEN-1:0]  ghr, ghr_next;
    logic [GHR_LEN-1:0]  pred_ghr, f2_ghr_next;
    logic [ADDR_LEN-1:0] f2_pc;
    fetch_pred_t         f2_pred;

    always_comb begin
        if (rollback) begin
            next_pc  = ENTRY_POINT;
            ghr_next = '0;
        end else if (brupdate.mispredict) begin
            next_pc  = brupdate.target;
            ghr_next = ghr_push(brupdate.ghr, brupdate.cfi == CFI_BR, brupdate.taken);
        end else if (pd_redirect) begin
            next_pc  = pd_redirect_pc;
            ghr_next = pd_redirect_ghr;
        end else if (f2_miss) begin
            next_pc  = f2_pc;
            ghr_next = f2_pred.ghr;
        end else if (f2_ovr) begin
            next_pc  = f2_next_pc;
            ghr_next = f2_ghr_next;
        end else if (f1_fire) begin
            next_pc  = pred_next_pc;
            ghr_next = pred_ghr;
        end else begin
            next_pc  = pc_reg;
            ghr_next = ghr;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            pc_reg <= ENTRY_POINT;
            ghr    <= '0;
        end else begin
            pc_reg <= next_pc;
            ghr    <= ghr_next;
        end
    end

    // The I-cache read for pc_reg is valid once it has been issued (held while stalled)
    always_ff @(posedge clk) begin
        if (rst)                         
            valid_q <= 1'b0;
        else if (redirect || skid_ready) 
            valid_q <= en;   // an override also needs skid_ready
    end

    // PREDICTORS
    logic                        bp_upd;
    logic                        btb_hit;
    btb_entry_t                  btb_entry;
    logic [ISSUE_WIDTH-1:0]      ubtb_taken;
    tour_ctr_t [ISSUE_WIDTH-1:0] tour_ctr;
    logic      [ISSUE_WIDTH-1:0] tour_taken;

    assign bp_upd = brupdate.valid && brupdate.cfi == CFI_BR;

    ubtb ubtb_inst (
        .clk       (clk),
        .f1_pc     (pc_reg),
        .f1_taken  (ubtb_taken),
        .upd_valid (bp_upd),
        .upd_pc    (brupdate.pc),
        .upd_taken (brupdate.taken)
    );

    tournament tournament_inst (
        .clk       (clk),
        .f1_en     (f1_go),
        .f1_pc     (pc_reg),
        .f1_ghr    (ghr),
        .f2_ctr    (tour_ctr),
        .f2_taken  (tour_taken),
        .upd_valid (bp_upd),
        .upd_pc    (brupdate.pc),
        .upd_ghr   (brupdate.ghr),
        .upd_taken (brupdate.taken),
        .upd_ctr   (brupdate.ctr)
    );

    // BTB write
    // if predecode and exu both write, exu wins
    logic                btb_wr_valid;
    logic [ADDR_LEN-1:0] btb_wr_pc;
    btb_entry_t          btb_wr_entry;

    always_comb begin
        btb_wr_valid = pd_redirect;
        btb_wr_pc    = pd_btb_pc;
        btb_wr_entry = pd_btb_entry;

        if (bp_upd && brupdate.taken) begin
            btb_wr_valid        = 1'b1;
            btb_wr_pc           = brupdate.pc;
            btb_wr_entry        = '0;
            btb_wr_entry.valid  = 1'b1;
            btb_wr_entry.slot   = brupdate.pc[FETCH_OFF_W-1:2];
            btb_wr_entry.typ    = BTB_BR;
            btb_wr_entry.target = brupdate.target[ADDR_LEN-1:2];
        end

        // Indirect jump (not ret) trains the BTB
        if (brupdate.valid && brupdate.btb_ind) begin
            btb_wr_valid        = 1'b1;
            btb_wr_pc           = brupdate.pc;
            btb_wr_entry        = '0;
            btb_wr_entry.valid  = 1'b1;
            btb_wr_entry.slot   = brupdate.pc[FETCH_OFF_W-1:2];
            btb_wr_entry.typ    = BTB_JALR;
            btb_wr_entry.target = brupdate.target[ADDR_LEN-1:2];
        end
    end

    // Two BTBs with same entries and same writes
    // The fast (small) reponds in F1
    // The main (large) responds in F2
    logic       [ISSUE_WIDTH-1:0] fbtb_hits, mbtb_hits;
    btb_entry_t [ISSUE_WIDTH-1:0] fbtb_ents, mbtb_ents;

    btb #(.SETS(FBTB_SETS), .ASYNC_RD(1'b1)) fbtb_inst (
        .clk      (clk),
        .f0_pc    (next_pc),
        .f1_pc    (pc_reg),
        .f1_hit   (fbtb_hits),
        .f1_entry (fbtb_ents),
        .wr_valid (btb_wr_valid),
        .wr_pc    (btb_wr_pc),
        .wr_entry (btb_wr_entry)
    );

    btb #(.SETS(BTB_SETS)) btb_inst (
        .clk      (clk),
        .f0_pc    (next_pc),
        .f1_pc    (pc_reg),
        .f1_hit   (mbtb_hits),
        .f1_entry (mbtb_ents),
        .wr_valid (btb_wr_valid),
        .wr_pc    (btb_wr_pc),
        .wr_entry (btb_wr_entry)
    );

    logic       mbtb_hit, mbtb_taken;
    btb_entry_t mbtb_entry;

    btb_select fbtb_select (
        .hits       (fbtb_hits),
        .ents       (fbtb_ents),
        .ubtb_taken (ubtb_taken),
        .start      (pc_reg[FETCH_OFF_W-1:2]),
        .hit        (btb_hit),
        .taken      (),
        .entry      (btb_entry)
    );

    btb_select mbtb_select (
        .hits       (mbtb_hits),
        .ents       (mbtb_ents),
        .ubtb_taken (ubtb_taken),
        .start      (pc_reg[FETCH_OFF_W-1:2]),
        .hit        (mbtb_hit),
        .taken      (mbtb_taken),
        .entry      (mbtb_entry)
    );

    // F1: FOLLOW THE BTB, TAKE THE uBTB's DIRECTION
    logic                pred_br;
    logic                pred_taken;
    logic [ADDR_LEN-1:0] pred_target;
    fetch_pred_t         f1_pred;

    always_comb begin
        pred_br      = btb_hit && btb_entry.typ == BTB_BR;
        pred_taken   = btb_hit && (btb_entry.typ != BTB_BR || ubtb_taken[btb_entry.slot]);
        pred_target  = btb_entry.typ == BTB_RET ? ret_target : {btb_entry.target, 2'b00};   // a return follows the stack top
        pred_next_pc = pred_taken ? pred_target : next_packet_pc(pc_reg);
        pred_ghr     = ghr_push(ghr, pred_br, pred_taken);

        f1_pred.taken    = pred_taken;
        f1_pred.slot     = btb_entry.slot;
        f1_pred.target   = pred_target;
        f1_pred.ghr      = ghr;
        f1_pred.ghr_next = pred_ghr;
        f1_pred.ctr      = '0;
    end

    // F2: packet of the last cycle, 
    // patched with the main BTB and the tournament's direction
    logic                                  f2_valid;
    logic                                  f2_hit;
    logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] f2_inst;
    logic                                  f2_br;
    logic                                  f2_taken;
    fetch_pred_t                           f2_final;

    // The main BTB's choice for the packet, as it was in F1
    logic                f2_fast_hit;
    logic                f2_m_hit, f2_m_taken, f2_m_br, f2_m_ret;
    logic [SLOT_W-1:0]   f2_m_slot;
    logic [ADDR_LEN-3:0] f2_m_target;

    logic                m_use;          // the main BTB knows a jump the fast BTB missed
    logic                eff_br, eff_taken;
    logic [SLOT_W-1:0]   eff_slot;
    logic [ADDR_LEN-1:0] eff_target;

    assign f2_miss = f2_valid && !f2_hit;

    always_ff @(posedge clk) begin
        if (rst || redirect || f2_miss) f2_valid <= 1'b0;
        else if (skid_ready)            f2_valid <= f1_fire;

        if (f1_fire) begin
            f2_pc       <= pc_reg;
            f2_pred     <= f1_pred;
            f2_br       <= pred_br;
            f2_fast_hit <= btb_hit;
            f2_m_hit    <= mbtb_hit;
            f2_m_taken  <= mbtb_taken;
            f2_m_br     <= mbtb_entry.typ == BTB_BR;
            f2_m_ret    <= mbtb_entry.typ == BTB_RET;
            f2_m_slot   <= mbtb_entry.slot;
            f2_m_target <= mbtb_entry.target;
        end
    end

    always_comb begin
        // What F1 followed was sequential, since the fast BTB missed. If the main BTB has a jump here the packet is
        // refetched from its target. A branch it knows also goes through here when not taken, so the history is right
        m_use      = f2_m_hit && !f2_fast_hit;
        eff_br     = m_use ? f2_m_br   : f2_br;
        eff_taken  = m_use ? f2_m_taken : f2_pred.taken;
        eff_slot   = m_use ? f2_m_slot : f2_pred.slot;
        eff_target = !m_use ? f2_pred.target : f2_m_ret ? ret_target : {f2_m_target, 2'b00};

        f2_taken    = eff_br ? tour_taken[eff_slot] : eff_taken;
        f2_ovr      = f2_valid && skid_ready && f2_hit && ((eff_br && f2_taken != f2_pred.taken) || (m_use && (eff_br || f2_taken)));
        f2_next_pc  = f2_taken ? eff_target : next_packet_pc(f2_pc);
        f2_ghr_next = ghr_push(f2_pred.ghr, eff_br, f2_taken);

        f2_final          = f2_pred;
        f2_final.taken    = f2_taken;
        f2_final.slot     = eff_slot;
        f2_final.target   = eff_target;
        f2_final.ghr_next = f2_ghr_next;
        f2_final.ctr      = tour_ctr;
    end

    // INSTRUCTION CACHE:
    // Addres enters at F0, answer comes out at F2
    // A redirect or a miss in F2 kills the packet in F1
    logic f1_kill;

    assign f1_kill = redirect || f2_miss;

    icache icache_inst (
        .clk            (clk),
        .rst            (rst),
        .f0_valid       (en),
        .f0_addr        (next_pc),
        .f1_kill        (f1_kill),
        .f2_en          (skid_ready),
        .f2_hit         (f2_hit),
        .f2_data        (f2_inst),
        .mem_req_valid  (ic_req_valid),
        .mem_req_ready  (ic_req_ready),
        .mem_req_addr   (ic_req_addr),
        .mem_resp_valid (ic_resp_valid),
        .mem_resp_data  (ic_resp_data),
        .mem_resp_last  (ic_resp_last)
    );

    // SKID BUFFER: holds packet while decode/rename queue is full
    logic fetch_valid;
    logic [ISSUE_WIDTH-1:0] f2_is_ret;

    always_comb begin
        for (int i = 0; i < ISSUE_WIDTH; i++)
            f2_is_ret[i] = is_ret_inst(f2_inst[i]);
    end

    fetch_skid_buffer skid_buffer_inst (
        .clk        (clk),
        .rst        (rst),
        .flush      (redirect),
        .f_inst     (f2_inst),
        .f_pc       (f2_pc),
        .f_pred     (f2_final),
        .f_is_ret   (f2_is_ret),
        .f_valid    (f2_valid && !redirect && f2_hit),
        .skid_ready (skid_ready),
        .d_inst     (fetch_inst),
        .d_pc       (fetch_pc),
        .d_pred     (fetch_pred),
        .d_is_ret   (fetch_is_ret),
        .skid_valid (fetch_valid),
        .q_ready    (q_ready)
    );

    // RETURN ADDRESS STACK: upd by predecode
    // restored when a branch mispredicts
    logic [RAS_PTR_W-1:0] ras_ptr;
    logic                 ras_push, ras_pop;
    logic [ADDR_LEN-1:0]  ras_push_addr;

    ras ras_inst (
        .clk           (clk),
        .rst           (rst),
        .restore_valid (brupdate.mispredict),
        .restore_ptr   (brupdate.ras_ptr),
        .push_valid    (ras_push),
        .push_addr     (ras_push_addr),
        .pop_valid     (ras_pop),
        .ptr           (ras_ptr),
        .top           (ret_target)
    );

    // PREDECODE: same cycle as decode, checks the packet
    predecode predecode_inst (
        .clk             (clk),
        .rst             (rst),
        .flush           (rollback || brupdate.mispredict),
        .inst            (fetch_inst),
        .is_ret_in       (fetch_is_ret),
        .pc              (fetch_pc),
        .pred            (fetch_pred),
        .valid           (fetch_valid),
        .q_ready         (q_ready),
        .ras_ptr         (ras_ptr),
        .ras_top         (ret_target),
        .ras_push        (ras_push),
        .ras_push_addr   (ras_push_addr),
        .ras_pop         (ras_pop),
        .inst_valid      (inst_valid),
        .inst_pred_taken (inst_pred_taken),
        .inst_ras_ptr    (inst_ras_ptr),
        .redirect        (pd_redirect),
        .redirect_pc     (pd_redirect_pc),
        .redirect_ghr    (pd_redirect_ghr),
        .btb_pc          (pd_btb_pc),
        .btb_entry       (pd_btb_entry)
    );
endmodule
