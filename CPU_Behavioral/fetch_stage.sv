import constants::*;

module fetch_stage (
    input  logic clk,
    input  logic rst,

    input  logic                brupdate_mispredict,
    input  logic [DATA_LEN-1:0] brtarget,

    input  logic                dec_stall,

    output logic [DATA_LEN-1:0] fetch_pc,
    output logic [DATA_LEN-1:0] fetch_inst,
    output logic                fetch_valid
);

    localparam IMEM_DEPTH  = 1024;
    localparam IMEM_ADDR_W = $clog2(IMEM_DEPTH);

    logic [31:0] imem [0:IMEM_DEPTH-1];
    initial $readmemh("program.hex", imem);

    logic [DATA_LEN-1:0] pc_reg;
    logic [DATA_LEN-1:0] next_pc;

    always_comb begin
        if      (brupdate_mispredict) next_pc = brtarget;
        else if (!dec_stall)          next_pc = pc_reg + 4;
        else                          next_pc = pc_reg;
    end

    always_ff @(posedge clk) begin
        if (rst) pc_reg <= ENTRY_POINT;
        else     pc_reg <= next_pc;
    end

    // IF/ID pipeline register
    always_ff @(posedge clk) begin
        if (rst || brupdate_mispredict) begin
            fetch_valid <= 1'b0;
            fetch_pc    <= '0;
            fetch_inst  <= '0;
        end else if (!dec_stall) begin
            fetch_valid <= 1'b1;
            fetch_pc    <= pc_reg;
            fetch_inst  <= imem[pc_reg[IMEM_ADDR_W+1:2]];
        end
    end
endmodule