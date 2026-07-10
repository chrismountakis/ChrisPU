import constants::*;

module busy_table (
    input  logic clk,
    input  logic rst,

    input  logic                    prd_alloc,
    input  logic [PRF_ADDR_LEN-1:0] prd,

    input  logic [PRF_ADDR_LEN-1:0] prs1,
    input  logic [PRF_ADDR_LEN-1:0] prs2,
    output logic                    prs1_busy,
    output logic                    prs2_busy,

    input  logic [NUM_WB_PORTS-1:0]                   result_en,
    input  logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] result_prd
);

    logic [PREG_NUM-1:0] busy_array;
    logic [PREG_NUM-1:0] next_busy;

    always_comb begin
        logic prs1_wb_match, prs2_wb_match;  
        prs1_wb_match = 1'b0;
        prs2_wb_match = 1'b0;

        for (int i = 0; i < NUM_WB_PORTS; i++) begin
            if (result_en[i] && (result_prd[i] == prs1) && (prs1 != '0)) 
                prs1_wb_match = 1'b1;
            if (result_en[i] && (result_prd[i] == prs2) && (prs2 != '0)) 
                prs2_wb_match = 1'b1;
        end

        // If waking up this cycle, bypass and report as NOT busy.
        prs1_busy = (prs1 == '0) ? 1'b0 : (busy_array[prs1] && !prs1_wb_match);
        prs2_busy = (prs2 == '0) ? 1'b0 : (busy_array[prs2] && !prs2_wb_match);
    end

    always_comb begin
        next_busy = busy_array;
        
        // Wakeups (EXU finished)
        for (int i = 0; i < NUM_WB_PORTS; i++) begin
            if (result_en[i] && (result_prd[i] != '0)) begin
                next_busy[result_prd[i]] = 1'b0; 
            end
        end

        if (prd_alloc && (prd != '0)) begin 
            next_busy[prd] = 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            busy_array <= '0; 
        end else begin
            busy_array <= next_busy;
        end
    end
endmodule 