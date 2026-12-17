import constants::*;

// Tournament predictor: a bimodal table, a gshare table and a chooser, all 2-bit counters.
// Block RAMs, a set per slot. Indexed in F1, counters out in F2 (read only when a packet moves on,
// so they hold while F2 stalls). Training uses the counters read at prediction time, so the
// tables need no second read port.
module tournament (
    input  logic clk,

    // F1 index, F2 counters
    input  logic                         f1_en,
    input  logic [ADDR_LEN-1:0]          f1_pc,
    input  logic [GHR_LEN-1:0]           f1_ghr,
    output tour_ctr_t [ISSUE_WIDTH-1:0]  f2_ctr,
    output logic      [ISSUE_WIDTH-1:0]  f2_taken,

    // Training
    input  logic                upd_valid,
    input  logic [ADDR_LEN-1:0] upd_pc,
    input  logic [GHR_LEN-1:0]  upd_ghr,
    input  logic                upd_taken,
    input  tour_ctr_t           upd_ctr
);

    localparam DEPTH = 2**TOUR_IDX_W;

    function automatic logic [TOUR_IDX_W-1:0] pc_idx(input logic [ADDR_LEN-1:0] pc);
        return pc[TOUR_IDX_W+FETCH_OFF_W-1:FETCH_OFF_W];
    endfunction

    // The history is longer than the index: its bits are XORed down to the index width
    function automatic logic [TOUR_IDX_W-1:0] fold(input logic [GHR_LEN-1:0] ghr);
        logic [TOUR_IDX_W-1:0] folded;
        folded = '0;
        for (int b = 0; b < GHR_LEN; b++)
            folded[b % TOUR_IDX_W] ^= ghr[b];
        return folded;
    endfunction

    // Table indexes: bimodal by pc, chooser by history, gshare by both
    logic [TOUR_IDX_W-1:0] f1_bim_idx,  f1_chs_idx,  f1_gsh_idx;
    logic [TOUR_IDX_W-1:0] upd_bim_idx, upd_chs_idx, upd_gsh_idx;

    assign f1_bim_idx  = pc_idx(f1_pc);
    assign f1_chs_idx  = fold(f1_ghr);
    assign f1_gsh_idx  = f1_bim_idx ^ f1_chs_idx;

    assign upd_bim_idx = pc_idx(upd_pc);
    assign upd_chs_idx = fold(upd_ghr);
    assign upd_gsh_idx = upd_bim_idx ^ upd_chs_idx;

    logic [SLOT_W-1:0] upd_slot;
    assign upd_slot = upd_pc[FETCH_OFF_W-1:2];

    // The chooser learns only when the two tables disagree, towards the one that was right
    logic upd_chs_en;
    assign upd_chs_en = upd_ctr.bim[1] != upd_ctr.gsh[1];

    for (genvar w = 0; w < ISSUE_WIDTH; w++) begin : g_slot
        logic [1:0] bim [DEPTH-1:0];   // indexed by pc
        logic [1:0] gsh [DEPTH-1:0];   // pc ^ history
        logic [1:0] chs [DEPTH-1:0];   // history, chs[1]: use gshare

        initial begin
            for (int i = 0; i < DEPTH; i++) begin
                bim[i] = 2'b01;
                gsh[i] = 2'b01;
                chs[i] = 2'b01;  // starts on bimodal
            end
        end

        always_ff @(posedge clk) begin
            if (f1_en) begin
                f2_ctr[w].bim <= bim[f1_bim_idx];
                f2_ctr[w].gsh <= gsh[f1_gsh_idx];
                f2_ctr[w].chs <= chs[f1_chs_idx];
            end

            if (upd_valid && upd_slot == SLOT_W'(w)) begin
                bim[upd_bim_idx]     <= ctr_bump(upd_ctr.bim, upd_taken);
                gsh[upd_gsh_idx]     <= ctr_bump(upd_ctr.gsh, upd_taken);
                if (upd_chs_en)
                    chs[upd_chs_idx] <= ctr_bump(upd_ctr.chs, upd_taken == upd_ctr.gsh[1]);
            end
        end

        assign f2_taken[w] = f2_ctr[w].chs[1] ? f2_ctr[w].gsh[1] : f2_ctr[w].bim[1];
    end
endmodule
