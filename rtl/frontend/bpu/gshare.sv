import constants::*;

// Gshare branch-predictor: 2-bit counters indexed by pc ^ ghr.
module gshare (
    input  logic clk,

    input  logic [ADDR_LEN-1:0] f1_pc,
    input  logic [GHR_LEN-1:0]  f1_ghr,

    // Prediction per slot
    output logic [ISSUE_WIDTH-1:0] f1_taken,

    input  logic                upd_valid,
    input  logic [ADDR_LEN-1:0] upd_pc,
    input  logic [GHR_LEN-1:0]  upd_ghr,
    input  logic                upd_taken
);

    localparam IDX_W = $clog2(PHT_ENTRIES);

    function automatic logic [IDX_W-1:0] pht_idx(input logic [ADDR_LEN-1:0] pc,
                                                 input logic [GHR_LEN-1:0]  ghr);
        return pc[IDX_W+1:2] ^ IDX_W'(ghr);
    endfunction

    // Pattern History Table: 2-bit counters
    logic [1:0] pht [PHT_ENTRIES-1:0];

    initial begin
        for (int i = 0; i < PHT_ENTRIES; i++) 
            pht[i] = 2'b01;  // init at WNT
    end

    logic [ADDR_LEN-1:0]               f1_base;
    logic [ISSUE_WIDTH-1:0][IDX_W-1:0] f1_idx;

    assign f1_base = {f1_pc[ADDR_LEN-1:FETCH_OFF_W], FETCH_OFF_W'(0)};

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            f1_idx[w]   = pht_idx(f1_base + ADDR_LEN'(4 * w), f1_ghr);
            f1_taken[w] = pht[f1_idx[w]][1];
        end
    end

    // Training: saturating counter at the index the branch was predicted with
    logic [IDX_W-1:0] upd_idx;
    logic [1:0]       upd_counter;

    assign upd_idx = pht_idx(upd_pc, upd_ghr);
    assign upd_counter = pht[upd_idx];

    always_ff @(posedge clk) begin
        if (upd_valid) begin
            if (upd_taken && upd_counter != 2'b11)
                pht[upd_idx] <= upd_counter + 2'd1;
            else if (!upd_taken && upd_counter != 2'b00)
                pht[upd_idx] <= upd_counter - 2'd1;
        end
    end
endmodule
