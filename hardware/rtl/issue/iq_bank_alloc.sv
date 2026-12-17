import constants::*;

// Free-slot allocation for an issue queue that takes up to ISSUE_WIDTH uops per cycle.
// The queue is split into ISSUE_WIDTH banks and each bank offers its lowest free slot.
// The free banks are packed onto dispatch lanes 0, 1, ..., so the first uop of a
// bundle goes to the first free bank and the second uop to the next one.
// Each bank takes the uop of its lane once, so a queue entry only chooses between holding and its bank's uop.
module iq_bank_alloc #(
    parameter int Q_SIZE = 16,
    localparam int LANE_W = $clog2(ISSUE_WIDTH)        
) (
    input  logic [Q_SIZE-1:0]      valid,
    input  logic [ISSUE_WIDTH-1:0] bank_free,                
    input  logic [ISSUE_WIDTH-1:0] dis_valid,
    output logic [Q_SIZE-1:0]      alloc,                   // entries that take a uop this cycle
    output logic [ISSUE_WIDTH-1:0][LANE_W-1:0] bank_lane,   // dispatch lane that feeds each bank
    output logic [ISSUE_CNT_W-1:0] ready_count               
);

    localparam BANK_SIZE = Q_SIZE / ISSUE_WIDTH;

    // Free banks are packed onto lanes in bank order
    always_comb begin
        int free_banks;
        free_banks = 0;
        for (int b = 0; b < ISSUE_WIDTH; b++) begin
            bank_lane[b] = LANE_W'(free_banks);
            if (bank_free[b]) free_banks++;
        end
        ready_count = ISSUE_CNT_W'(free_banks);
    end

    // Each bank allocates its lowest free slot if its lane has a uop
    always_comb begin
        logic [ISSUE_WIDTH-1:0] found;
        alloc = '0;
        found = '0;
        for (int b = 0; b < ISSUE_WIDTH; b++) begin
            for (int i = 0; i < BANK_SIZE; i++) begin
                int idx;
                idx = b * BANK_SIZE + i;
                if (!valid[idx] && !found[b]) begin
                    alloc[idx] = dis_valid[bank_lane[b]];
                    found[b]   = 1'b1;
                end
            end
        end
    end

endmodule
