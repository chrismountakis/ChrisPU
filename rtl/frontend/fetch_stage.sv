import constants::*;

// Fetch: F0 picks next_pc and starts IMEM and BTB reads
// F1 reads gshare and predicts the next pc in the same cycle
// The skid buffer holds the packet for decode
module fetch_stage (
    input  logic                clk,
    input  logic                rst,
    input  logic                en,

    // Branch resolution
    input  brupdate_t           brupdate,

    // from ROB
    input  logic                rollback,

    // To decode: the packet, the slots that run and the one that jumps
    input  logic                                  q_ready,
    output logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] fetch_inst,
    output logic [ADDR_LEN-1:0]                   fetch_pc,
    output fetch_pred_t                           fetch_pred,
    output logic [ISSUE_WIDTH-1:0]                inst_valid,
    output logic [ISSUE_WIDTH-1:0]                inst_pred_taken,

    // IMEM interface
    output logic [(NUM_FETCH_PORTS * ADDR_LEN)-1:0] imem_addr,
    output logic [NUM_FETCH_PORTS-1:0]              imem_en,
    input  logic [FETCH_PORT_WIDTH-1:0]             imem_rdata
);

    if (NUM_FETCH_PORTS != 1) begin : g_fetch_check
        $error("fetch_stage: only one fetch port is supported (NUM_FETCH_PORTS == 1)");
    end

    logic [ADDR_LEN-1:0] pc_reg;
    logic [ADDR_LEN-1:0] next_pc;
    logic                valid_q;   // BRAM data for pc_reg is valid
    logic                f1_fire;   // F1 packet goes to skid buffer
    logic                skid_ready;

    // Predecode's redirect and BTB fix, a cycle after the packet
    logic                pd_redirect;
    logic [ADDR_LEN-1:0] pd_redirect_pc;
    logic [GHR_LEN-1:0]  pd_redirect_ghr;
    logic [ADDR_LEN-1:0] pd_btb_pc;
    btb_entry_t          pd_btb_entry;

    logic [GHR_LEN-1:0]  ghr;       // speculative global history
    logic [GHR_LEN-1:0]  ghr_next;

    assign f1_fire = en && skid_ready && valid_q;

    logic redirect;
    assign redirect = rollback || brupdate.mispredict || pd_redirect;

    // F1 PREDICTION
    logic                       btb_hit;
    btb_entry_t                 btb_entry;
    logic [ISSUE_WIDTH-1:0]     pht_taken;

    logic [ADDR_LEN-1:0] packet_end;     // next aligned packet after pc_reg
    logic [SLOT_W-1:0]   start_slot;     // first valid slot of the packet
    logic                slot_ok;        // BTB slot is at or after start_slot
    logic                pred_br;        // cond branch was predicted
    logic                pred_taken;
    logic [ADDR_LEN-1:0] pred_target;
    logic [ADDR_LEN-1:0] pred_next_pc;
    logic [GHR_LEN-1:0]  pred_ghr;       // history after this packet

    always_comb begin
        packet_end   = {pc_reg[ADDR_LEN-1:FETCH_OFF_W] + 1'b1, FETCH_OFF_W'(0)};
        start_slot   = pc_reg[FETCH_OFF_W-1:2];
        slot_ok      = (btb_entry.slot >= start_slot);
        pred_br      = btb_hit && slot_ok && btb_entry.cfi == CFI_BR;
        pred_taken   = btb_hit && slot_ok && (btb_entry.cfi != CFI_BR || pht_taken[btb_entry.slot]);
        pred_target  = {btb_entry.target, 2'b00};
        pred_next_pc = pred_taken ? pred_target : packet_end;
        pred_ghr     = pred_br ? {ghr[GHR_LEN-2:0], pred_taken} : ghr;
    end

    // F0: NEXT PC AND HISTORY (oldest redirect wins)
    always_comb begin
        if (rollback) begin
            next_pc  = ENTRY_POINT;
            ghr_next = '0;
        end else if (brupdate.mispredict) begin
            next_pc  = brupdate.target;
            ghr_next = brupdate.cfi == CFI_BR ? {brupdate.ghr[GHR_LEN-2:0], brupdate.taken} : brupdate.ghr;
        end else if (pd_redirect) begin
            next_pc  = pd_redirect_pc;
            ghr_next = pd_redirect_ghr;
        end else if (f1_fire) begin
            next_pc  = pred_next_pc;
            ghr_next = pred_ghr;
        end else begin
            next_pc  = pc_reg;
            ghr_next = ghr;
        end
    end

    assign imem_addr = {next_pc[ADDR_LEN-1:FETCH_OFF_W], FETCH_OFF_W'(0)};
    assign imem_en   = 1'b1;   // read every cycle: a stall re-reads pc_reg

    always_ff @(posedge clk) begin
        if (rst) begin
            pc_reg <= ENTRY_POINT;
            ghr    <= '0;
        end else begin
            pc_reg <= next_pc;
            ghr    <= ghr_next;
        end
    end

    // BRAM data for pc_reg is valid once its read has been issued (held while stalled)
    always_ff @(posedge clk) begin
        if (rst)                         valid_q <= 1'b0;
        else if (redirect || skid_ready) valid_q <= en;
    end

    // PREDICTORS
    gshare gshare_inst (
        .clk       (clk),
        .f1_pc     (pc_reg),
        .f1_ghr    (ghr),
        .f1_taken  (pht_taken),
        .upd_valid (brupdate.valid && brupdate.cfi == CFI_BR),
        .upd_pc    (brupdate.pc),
        .upd_ghr   (brupdate.ghr),
        .upd_taken (brupdate.taken)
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

        if (brupdate.valid && brupdate.cfi == CFI_BR && brupdate.taken) begin
            btb_wr_valid        = 1'b1;
            btb_wr_pc           = brupdate.pc;
            btb_wr_entry        = '0;
            btb_wr_entry.valid  = 1'b1;
            btb_wr_entry.slot   = brupdate.pc[FETCH_OFF_W-1:2];
            btb_wr_entry.cfi    = CFI_BR;
            btb_wr_entry.target = brupdate.target[ADDR_LEN-1:2];
        end
    end

    btb btb_inst (
        .clk      (clk),
        .f0_pc    (next_pc),
        .f1_pc    (pc_reg),
        .f1_hit   (btb_hit),
        .f1_entry (btb_entry),
        .wr_valid (btb_wr_valid),
        .wr_pc    (btb_wr_pc),
        .wr_entry (btb_wr_entry)
    );

    // F1 PACKET
    logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] f1_inst;
    fetch_pred_t                           f1_pred;

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++)
            f1_inst[w] = imem_rdata[(w * INSTR_LEN) +: INSTR_LEN];

        f1_pred.taken    = pred_taken;
        f1_pred.slot     = btb_entry.slot;
        f1_pred.target   = pred_target;
        f1_pred.ghr      = ghr;
        f1_pred.ghr_next = pred_ghr;
    end

    // SKID BUFFER: holds the packet while the decode/rename queue is full
    logic fetch_valid;

    fetch_skid_buffer skid_buffer_inst (
        .clk        (clk),
        .rst        (rst),
        .flush      (redirect),
        .f_inst     (f1_inst),
        .f_pc       (pc_reg),
        .f_pred     (f1_pred),
        .f_valid    (valid_q && !redirect),
        .skid_ready (skid_ready),
        .d_inst     (fetch_inst),
        .d_pc       (fetch_pc),
        .d_pred     (fetch_pred),
        .skid_valid (fetch_valid),
        .q_ready    (q_ready)
    );

    // PREDECODE: same cycle as decode, checks the packet
    predecode predecode_inst (
        .clk             (clk),
        .rst             (rst),
        .flush           (rollback || brupdate.mispredict),
        .inst            (fetch_inst),
        .pc              (fetch_pc),
        .pred            (fetch_pred),
        .valid           (fetch_valid),
        .q_ready         (q_ready),
        .inst_valid      (inst_valid),
        .inst_pred_taken (inst_pred_taken),
        .redirect        (pd_redirect),
        .redirect_pc     (pd_redirect_pc),
        .redirect_ghr    (pd_redirect_ghr),
        .btb_pc          (pd_btb_pc),
        .btb_entry       (pd_btb_entry)
    );
endmodule
