import constants::*;

module fetch_stage (
    input  logic                clk,
    input  logic                rst,
    input  logic                en,          // Cortex-A9 ctrl via AXI4-Lite

    input  logic                brupdate_mispredict,
    input  logic [DATA_LEN-1:0] brtarget,

    input  logic                dec_stall,

    output logic [DATA_LEN-1:0] fetch_pc,
    output logic [DATA_LEN-1:0] fetch_inst,
    output logic                fetch_valid,

    // Instruction Memory (Port B of BRAM) 
    output logic [DATA_LEN-1:0] imem_addr,
    output logic                imem_en,
    input  logic [31:0]         imem_rdata
);

    logic [DATA_LEN-1:0] pc_reg;
    logic [DATA_LEN-1:0] next_pc;

    always_comb begin
        if      (!en)                 next_pc = pc_reg;   // wait until ARM enables
        else if (brupdate_mispredict) next_pc = brtarget;
        else if (!dec_stall)          next_pc = pc_reg + 4;
        else                          next_pc = pc_reg;
    end

    assign imem_addr = next_pc;  // Drive BRAM addr with next_pc 
    assign imem_en   = 1'b1; 

    always_ff @(posedge clk) begin
        if (rst) pc_reg <= ENTRY_POINT;
        else     pc_reg <= next_pc;
    end

    // IF/ID pipeline register
    always_ff @(posedge clk) begin
        if (rst || !en || brupdate_mispredict) begin
            fetch_valid <= 1'b0;
            fetch_pc    <= '0;
            fetch_inst  <= '0;
        end else if (!dec_stall) begin
            fetch_valid <= 1'b1;
            fetch_pc    <= pc_reg;
            fetch_inst  <= imem_rdata; 
        end
    end
endmodule