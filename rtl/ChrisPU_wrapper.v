module ChrisPU_wrapper (
    input  wire clk,
    input  wire rst,
    input  wire en,

    // Instruction Memory (64-bit Read)
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 IMEM CLK" *)
    (* X_INTERFACE_PARAMETER = "MASTER_TYPE BRAM_CTRL, MEM_WIDTH 64, READ_WRITE_MODE READ_ONLY" *)
    output wire        imem_clk,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 IMEM RST" *)
    output wire        imem_rst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 IMEM ADDR" *)
    output wire [31:0] imem_addr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 IMEM EN" *)
    output wire        imem_en,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 IMEM DOUT" *)
    input  wire [63:0] imem_rdata,

    // Trace Data Memory (64-bit Write for dual commits)
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 DMEM CLK" *)
    (* X_INTERFACE_PARAMETER = "MASTER_TYPE BRAM_CTRL, MEM_WIDTH 64, READ_WRITE_MODE WRITE_ONLY" *)
    output wire        dmem_clk,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 DMEM RST" *)
    output wire        dmem_rst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 DMEM ADDR" *)
    output wire [31:0] dmem_addr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 DMEM DIN" *)
    output wire [63:0] dmem_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 DMEM WE" *)
    output wire [7:0]  dmem_wen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:bram:1.0 DMEM EN" *)
    output wire        dmem_en,

    // Status Flags
    output wire        done_flag,
    output wire        illegal_flag   // done because of illegal instruction
);

    // Forward the system clock and reset down the BRAM cables
    assign imem_clk = clk;
    assign imem_rst = rst;
    assign dmem_clk = clk;
    assign dmem_rst = rst;

    // Re-register the GPIO reset next to the core. The ~5k-fanout reset net then
    // starts from a local flop (which phys_opt can replicate) instead of the GPIO across the chip.
    reg rst_meta, rst_core;
    always @(posedge clk) begin
        rst_meta <= rst;
        rst_core <= rst_meta;
    end

    ChrisPU my_cpu_inst (
        .clk(clk),
        .rst(rst_core),
        .en(en),

        .imem_addr(imem_addr),
        .imem_en(imem_en),
        .imem_rdata(imem_rdata),

        // Trace Connections
        .dmem_addr(dmem_addr),
        .dmem_wdata(dmem_wdata),
        .dmem_wen(dmem_wen),
        .dmem_en(dmem_en),
        .done_flag(done_flag),
        .illegal_flag(illegal_flag)
    );

endmodule
