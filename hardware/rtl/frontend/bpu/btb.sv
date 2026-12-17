import constants::*;

// BTB: direct-mapped, one entry per slot of fetch packet
module btb #(
    parameter int SETS     = BTB_SETS,
    parameter bit ASYNC_RD = 1'b0   // 1: async read, 0: sync read
) (
    input  logic clk,

    // F0 read, F1 lookup
    input  logic [ADDR_LEN-1:0]          f0_pc,
    input  logic [ADDR_LEN-1:0]          f1_pc,
    output logic [ISSUE_WIDTH-1:0]       f1_hit,
    output btb_entry_t [ISSUE_WIDTH-1:0] f1_entry,

    input  logic                wr_valid,
    input  logic [ADDR_LEN-1:0] wr_pc,
    input  btb_entry_t          wr_entry
);

    localparam ENTRY_W = $bits(btb_entry_t);
    localparam IDX_W   = $clog2(SETS);

    function automatic logic [IDX_W-1:0] btb_idx(input logic [ADDR_LEN-1:0] pc);
        return pc[IDX_W+FETCH_OFF_W-1:FETCH_OFF_W];
    endfunction

    function automatic logic [BTB_TAG_W-1:0] btb_tag(input logic [ADDR_LEN-1:0] pc);
        return pc[IDX_W+FETCH_OFF_W+BTB_TAG_W-1:IDX_W+FETCH_OFF_W];
    endfunction

    btb_entry_t wr_data;

    always_comb begin
        wr_data     = wr_entry;
        wr_data.tag = btb_tag(wr_pc);
    end

    // One read port (fetch) and one write port per bank: maps to a dual-port BRAM
    for (genvar w = 0; w < ISSUE_WIDTH; w++) begin : g_slot
        logic [ENTRY_W-1:0] mem [SETS-1:0];
        logic [ENTRY_W-1:0] rd_q;

        initial begin
            for (int i = 0; i < SETS; i++)
                mem[i] = '0;
        end

        if (ASYNC_RD) begin : g_async
            assign rd_q = mem[btb_idx(f1_pc)];
            always_ff @(posedge clk)
                if (wr_valid && wr_entry.slot == SLOT_W'(w)) 
                    mem[btb_idx(wr_pc)] <= wr_data;

        end else begin : g_sync
            always_ff @(posedge clk) begin
                rd_q <= mem[btb_idx(f0_pc)];
                if (wr_valid && wr_entry.slot == SLOT_W'(w))
                    mem[btb_idx(wr_pc)] <= wr_data;
            end
        end

        assign f1_entry[w] = btb_entry_t'(rd_q);
        assign f1_hit[w]   = f1_entry[w].valid && (f1_entry[w].tag == btb_tag(f1_pc));
    end
endmodule
