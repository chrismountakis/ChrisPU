import constants::*;

// uBTB direction table: a small bimodal table, one per slot of the fetch packet.
// It is read in F1 beside the BTB, which gives the target, so fetch can follow a branch at once.
// The tournament checks the direction in F2.
module ubtb (
    input  logic clk,

    // F1 lookup
    input  logic [ADDR_LEN-1:0]    f1_pc,
    output logic [ISSUE_WIDTH-1:0] f1_taken,

    // Training
    input  logic                upd_valid,
    input  logic [ADDR_LEN-1:0] upd_pc,
    input  logic                upd_taken
);

    localparam DEPTH = 2**UBTB_IDX_W;

    function automatic logic [UBTB_IDX_W-1:0] pc_idx(input logic [ADDR_LEN-1:0] pc);
        return pc[UBTB_IDX_W+FETCH_OFF_W-1:FETCH_OFF_W];
    endfunction

    logic [SLOT_W-1:0] upd_slot;
    assign upd_slot = upd_pc[FETCH_OFF_W-1:2];

    // A table per slot, so each one is its own small RAM
    for (genvar w = 0; w < ISSUE_WIDTH; w++) begin : g_slot
        logic [1:0] ctr [DEPTH-1:0];

        initial begin
            for (int i = 0; i < DEPTH; i++)
                ctr[i] = 2'b01;  // weakly not taken
        end

        assign f1_taken[w] = ctr[pc_idx(f1_pc)][1];

        always_ff @(posedge clk) begin
            if (upd_valid && upd_slot == SLOT_W'(w))
                ctr[pc_idx(upd_pc)] <= ctr_bump(ctr[pc_idx(upd_pc)], upd_taken);
        end
    end
endmodule
