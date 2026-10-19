import constants::*;

// Busy table: one bit per preg
// set when rename allocates it, cleared by wakeup
module busy_table (
    input  logic clk,
    input  logic rst,

    // Allocations (Rename)
    input  logic [ISSUE_WIDTH-1:0]                   prd_alloc,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prd,

    // Status Lookups
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prs1,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prs2,
    output logic [ISSUE_WIDTH-1:0]                   prs1_busy,
    output logic [ISSUE_WIDTH-1:0]                   prs2_busy,

    // Wakeups
    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup
);

    logic [PREG_NUM-1:0] busy;
    logic [PREG_NUM-1:0] next_busy;

    // a uop dispatching in the wakeup cycle 
    // is caught by the issue queue
    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            prs1_busy[w] = (prs1[w] != '0) && busy[prs1[w]];
            prs2_busy[w] = (prs2[w] != '0) && busy[prs2[w]];
        end
    end

    always_comb begin
        next_busy = busy;

        // Wakeups
        for (int i = 0; i < NUM_WB_PORTS; i++) begin
            if (wakeup[i].valid && (wakeup[i].prd != '0))
                next_busy[wakeup[i].prd] = 1'b0;
        end

        // Allocations
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (prd_alloc[w] && (prd[w] != '0))
                next_busy[prd[w]] = 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) 
            busy <= '0;
        else     
            busy <= next_busy;
    end
endmodule
