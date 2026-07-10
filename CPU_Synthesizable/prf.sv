import constants::*;

module prf (
    input logic clk,
    
    input logic [PRF_ADDR_LEN-1:0] rs1_addr,
    input logic [PRF_ADDR_LEN-1:0] rs2_addr,

    input  logic [NUM_WB_PORTS-1:0]                   wen,
    input  logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] wr_addr,
    input  logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]     wr_data,
    
    output logic [DATA_LEN-1:0]     rs1_data,
    output logic [DATA_LEN-1:0]     rs2_data
);

    logic [DATA_LEN-1:0] prf [PREG_NUM-1:0];

    // sim only, regs should start undef
    initial begin
        for (int i = 0; i < PREG_NUM; i++) prf[i] = '0;
    end

    // Forwarding for same cycle reads/writes
    logic [DATA_LEN-1:0] rs1_fwd;
    logic [DATA_LEN-1:0] rs2_fwd;

    always_comb begin
        rs1_fwd = prf[rs1_addr];
        for (int i = 0; i < NUM_WB_PORTS; i++) begin
            if (wen[i] && (wr_addr[i] == rs1_addr) && (wr_addr[i] != '0)) begin
                rs1_fwd = wr_data[i];
            end
        end
    end

    always_comb begin
        rs2_fwd = prf[rs2_addr];
        for (int i = 0; i < NUM_WB_PORTS; i++) begin
            if (wen[i] && (wr_addr[i] == rs2_addr) && (wr_addr[i] != '0)) begin
                rs2_fwd = wr_data[i];
            end
        end
    end
    
    assign rs1_data = (rs1_addr == '0) ? 32'b0 : rs1_fwd;
    assign rs2_data = (rs2_addr == '0) ? 32'b0 : rs2_fwd;

    always_ff @(posedge clk) begin
        for (int i = 0; i < NUM_WB_PORTS; i++) begin
            if (wen[i] && (wr_addr[i] != '0)) begin
                prf[wr_addr[i]] <= wr_data[i];
            end
        end
    end 
endmodule