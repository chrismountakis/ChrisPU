import constants::*;

module rob (
    input logic clk,
    input logic rst,

    // (write instruction to ROB).
    input logic     enq_valid,

    // could be merged in uops 
    input  uop_t    enq_uop,
    input  logic    enq_starts_bsy,    
    input  logic    enq_starts_unsafe, 
    input  logic    enq_exc,      

    output logic [ROB_ADDR_W-1:0]       rob_tail_idx, 
    output logic [ROB_ADDR_W-1:0]       rob_head_idx, 
    output logic                        full,        
    output logic                        empty, 
 
    input  logic [NUM_WB_PORTS-1:0]                 wb_valid,
    input  logic [NUM_WB_PORTS-1:0][ROB_ADDR_W-1:0] wb_idx,
    input  logic [NUM_WB_PORTS-1:0]                 wb_exc,
    input  logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]   wb_data,       // CDB result data
    input  logic [15:0]                             current_cycle, // exec_cycle 

    // LSU (not implemented)
    input  logic                  lsu_clr_bsy_valid, 
    input  logic [ROB_ADDR_W-1:0] lsu_clr_bsy_idx,     
    input  logic                  lsu_clr_unsafe_valid,
    input  logic [ROB_ADDR_W-1:0] lsu_clr_unsafe_idx,

    input  logic                  brupdate_valid,
    input  logic                  brupdate_mispredict,
    input  logic [ROB_ADDR_W-1:0] brupdate_idx,
    input  logic [BR_TAG_LEN-1:0] brupdate_tag,

    output logic                com_valid,
    output rob_uop_t            com_uop,
    output logic                com_exc,
    output logic [DATA_LEN-1:0] com_result,     // committed instr result
    output logic [15:0]         com_exec_cycle  // cycle committed instr executed
);

    // Reorder Buffer
    rob_entry_t [ROB_SIZE-1:0]  rob;
    logic [ROB_ADDR_W-1:0]      rob_tail;
    logic [ROB_ADDR_W-1:0]      rob_head;
    logic                       head_is_ready;

    assign rob_tail_idx = rob_tail;
    assign rob_head_idx = rob_head;

    assign full = rob[rob_tail].val;
    assign empty = (rob_head == rob_tail) && ~rob[rob_head].val;

    assign head_is_ready = rob[rob_head].val && !rob[rob_head].bsy && !rob[rob_head].unsafe;

    assign com_valid      = head_is_ready && !rob[rob_head].exc;
    assign com_uop        = rob[rob_head].rob_uop;
    assign com_exc        = head_is_ready && rob[rob_head].exc;
    assign com_result     = rob[rob_head].result;
    assign com_exec_cycle = rob[rob_head].exec_cycle;

    always_ff @(posedge clk or posedge rst) begin
        if (rst) begin
            rob_head <= '0;
            rob_tail <= '0;
            for (int i = 0; i < ROB_SIZE; i++) 
                rob[i].val <= 1'b0;
        end 
        else begin
            // exc (Highest Priority)
            if (com_exc) begin
                rob_head <= '0;
                rob_tail <= '0;
                for (int i = 0; i < ROB_SIZE; i++)
                    rob[i].val <= 1'b0;
            end 
            else begin

                if (com_valid) begin
                    rob[rob_head].val <= 1'b0; 
                    rob_head          <= rob_head + 1'b1;
                end

                if (brupdate_valid && brupdate_mispredict) begin
                    for (int i = 0; i < ROB_SIZE; i++) begin
                        if (rob[i].rob_uop.br_mask[brupdate_tag])
                            rob[i].val <= 1'b0;
                    end
                    rob_tail <= brupdate_idx + 1'b1;
                end
                else begin
                    // clear mask on branch success
                    if (brupdate_valid && !brupdate_mispredict) begin
                        for (int i = 0; i < ROB_SIZE; i++) begin
                            rob[i].rob_uop.br_mask[brupdate_tag] <= 1'b0;
                        end
                    end

                    if (enq_valid && !full) begin
                        rob[rob_tail].val    <= 1'b1;
                        rob[rob_tail].bsy    <= enq_starts_bsy;
                        rob[rob_tail].unsafe <= enq_starts_unsafe;
                        rob[rob_tail].exc    <= 1'b0;

                        rob[rob_tail].rob_uop.uses_ldq   <= enq_uop.uses_ldq;
                        rob[rob_tail].rob_uop.uses_stq   <= enq_uop.uses_stq;
                        rob[rob_tail].rob_uop.ldst       <= enq_uop.ldst;
                        rob[rob_tail].rob_uop.pdst       <= enq_uop.pdst;
                        rob[rob_tail].rob_uop.stale_pdst <= enq_uop.stale_pdst;
                        rob[rob_tail].rob_uop.br_mask    <= enq_uop.br_mask;
                        
                        // If clearing a mask this cycle, clear bit for dispatched uop
                        if (brupdate_valid && !brupdate_mispredict) begin
                            rob[rob_tail].rob_uop.br_mask[brupdate_tag] <= 1'b0;
                        end

                        rob_tail <= rob_tail + 1'b1;
                    end
                end

                // wb (Parallel)
                for (int i = 0; i < NUM_WB_PORTS; i++) begin
                    if (wb_valid[i]) begin
                        rob[wb_idx[i]].bsy        <= 1'b0;
                        rob[wb_idx[i]].result     <= wb_data[i];
                        rob[wb_idx[i]].exec_cycle <= current_cycle;
                        if (wb_exc[i]) 
                            rob[wb_idx[i]].exc <= 1'b1; 
                    end
                end

                // lsu clr (Parallel)
                if (lsu_clr_bsy_valid)    
                    rob[lsu_clr_bsy_idx].bsy <= 1'b0;

                if (lsu_clr_unsafe_valid) 
                    rob[lsu_clr_unsafe_idx].unsafe <= 1'b0;
            end
        end
    end
endmodule