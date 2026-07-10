module ChrisPU_wrapper (
    input  wire clk,
    input  wire rst,
    input  wire en,
    
    // Instruction Memory
    output wire [31:0] imem_addr,
    output wire        imem_en,
    input  wire [31:0] imem_rdata,

    // Trace Data Memory (32-bit Data, 4-bit Write Enable)
    output wire [31:0] dmem_addr,
    output wire [31:0] dmem_wdata,
    output wire [3:0]  dmem_wen,
    output wire        dmem_en,
    
    // Status Flags
    output wire        done_flag
);

    ChrisPU my_cpu_inst (
        .clk(clk),
        .rst(rst),
        .en(en),
        
        .imem_addr(imem_addr),
        .imem_en(imem_en),
        .imem_rdata(imem_rdata),
        
        // Trace Connections
        .dmem_addr(dmem_addr),
        .dmem_wdata(dmem_wdata),
        .dmem_wen(dmem_wen),
        .dmem_en(dmem_en),
        .done_flag(done_flag)
    );

endmodule
