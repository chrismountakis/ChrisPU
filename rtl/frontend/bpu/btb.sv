import constants::*;

// BTB: direct-mapped, one entry per fetch packet.
module btb (
    input  logic clk,

    // F0 read, F1 lookup
    input  logic [ADDR_LEN-1:0] f0_pc,
    input  logic [ADDR_LEN-1:0] f1_pc,
    output logic                f1_hit,
    output btb_entry_t          f1_entry,

    input  logic                wr_valid,
    input  logic [ADDR_LEN-1:0] wr_pc,
    input  btb_entry_t          wr_entry
);

    function automatic logic [BTB_IDX_W-1:0] btb_idx(input logic [ADDR_LEN-1:0] pc);
        return pc[BTB_IDX_W+FETCH_OFF_W-1:FETCH_OFF_W];
    endfunction

    function automatic logic [BTB_TAG_W-1:0] btb_tag(input logic [ADDR_LEN-1:0] pc);
        return pc[ADDR_LEN-1:BTB_IDX_W+FETCH_OFF_W];
    endfunction

    btb_entry_t mem [BTB_SETS-1:0];

    initial begin
        for (int i = 0; i < BTB_SETS; i++) 
            mem[i] = '0;
    end

    btb_entry_t wr_data;

    always_comb begin
        wr_data     = wr_entry;
        wr_data.tag = btb_tag(wr_pc);
    end

    // One read port (fetch) and one write port: maps to a dual-port BRAM
    always_ff @(posedge clk) begin
        f1_entry <= mem[btb_idx(f0_pc)];
        if (wr_valid)
            mem[btb_idx(wr_pc)] <= wr_data;
    end

    assign f1_hit = f1_entry.valid && (f1_entry.tag == btb_tag(f1_pc));
endmodule
