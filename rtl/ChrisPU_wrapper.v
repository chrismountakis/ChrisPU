module ChrisPU_wrapper (
    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 clk CLK" *)
    (* X_INTERFACE_PARAMETER = "ASSOCIATED_BUSIF M_AXI_I:M_AXI_D, FREQ_HZ 100000000" *)
    input  wire clk,
    input  wire rst,
    input  wire en,

    // Instruction cache refills: AXI3 read master, to S_AXI_HP0
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARID" *)
    (* X_INTERFACE_PARAMETER = "PROTOCOL AXI3, DATA_WIDTH 64, ADDR_WIDTH 32, ID_WIDTH 6, READ_WRITE_MODE READ_ONLY, MAX_BURST_LENGTH 16, SUPPORTS_NARROW_BURST 0, NUM_READ_OUTSTANDING 8, NUM_WRITE_OUTSTANDING 1" *)
    output wire [5:0] m_axi_i_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARADDR" *)
    output wire [31:0] m_axi_i_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARLEN" *)
    output wire [3:0] m_axi_i_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARSIZE" *)
    output wire [2:0] m_axi_i_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARBURST" *)
    output wire [1:0] m_axi_i_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARLOCK" *)
    output wire [1:0] m_axi_i_arlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARCACHE" *)
    output wire [3:0] m_axi_i_arcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARPROT" *)
    output wire [2:0] m_axi_i_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARQOS" *)
    output wire [3:0] m_axi_i_arqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARVALID" *)
    output wire m_axi_i_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I ARREADY" *)
    input  wire m_axi_i_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I RID" *)
    input  wire [5:0] m_axi_i_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I RDATA" *)
    input  wire [63:0] m_axi_i_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I RRESP" *)
    input  wire [1:0] m_axi_i_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I RLAST" *)
    input  wire m_axi_i_rlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I RVALID" *)
    input  wire m_axi_i_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_I RREADY" *)
    output wire m_axi_i_rready,

    // Uncached data port: AXI3 master, to S_AXI_HP1
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARID" *)
    (* X_INTERFACE_PARAMETER = "PROTOCOL AXI3, DATA_WIDTH 64, ADDR_WIDTH 32, ID_WIDTH 6, READ_WRITE_MODE READ_WRITE, MAX_BURST_LENGTH 16, SUPPORTS_NARROW_BURST 0, NUM_READ_OUTSTANDING 8, NUM_WRITE_OUTSTANDING 1" *)
    output wire [5:0] m_axi_d_arid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARADDR" *)
    output wire [31:0] m_axi_d_araddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARLEN" *)
    output wire [3:0] m_axi_d_arlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARSIZE" *)
    output wire [2:0] m_axi_d_arsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARBURST" *)
    output wire [1:0] m_axi_d_arburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARLOCK" *)
    output wire [1:0] m_axi_d_arlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARCACHE" *)
    output wire [3:0] m_axi_d_arcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARPROT" *)
    output wire [2:0] m_axi_d_arprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARQOS" *)
    output wire [3:0] m_axi_d_arqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARVALID" *)
    output wire m_axi_d_arvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D ARREADY" *)
    input  wire m_axi_d_arready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D RID" *)
    input  wire [5:0] m_axi_d_rid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D RDATA" *)
    input  wire [63:0] m_axi_d_rdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D RRESP" *)
    input  wire [1:0] m_axi_d_rresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D RLAST" *)
    input  wire m_axi_d_rlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D RVALID" *)
    input  wire m_axi_d_rvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D RREADY" *)
    output wire m_axi_d_rready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWID" *)
    output wire [5:0] m_axi_d_awid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWADDR" *)
    output wire [31:0] m_axi_d_awaddr,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWLEN" *)
    output wire [3:0] m_axi_d_awlen,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWSIZE" *)
    output wire [2:0] m_axi_d_awsize,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWBURST" *)
    output wire [1:0] m_axi_d_awburst,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWLOCK" *)
    output wire [1:0] m_axi_d_awlock,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWCACHE" *)
    output wire [3:0] m_axi_d_awcache,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWPROT" *)
    output wire [2:0] m_axi_d_awprot,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWQOS" *)
    output wire [3:0] m_axi_d_awqos,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWVALID" *)
    output wire m_axi_d_awvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D AWREADY" *)
    input  wire m_axi_d_awready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D WID" *)
    output wire [5:0] m_axi_d_wid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D WDATA" *)
    output wire [63:0] m_axi_d_wdata,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D WSTRB" *)
    output wire [7:0] m_axi_d_wstrb,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D WLAST" *)
    output wire m_axi_d_wlast,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D WVALID" *)
    output wire m_axi_d_wvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D WREADY" *)
    input  wire m_axi_d_wready,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D BID" *)
    input  wire [5:0] m_axi_d_bid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D BRESP" *)
    input  wire [1:0] m_axi_d_bresp,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D BVALID" *)
    input  wire m_axi_d_bvalid,
    (* X_INTERFACE_INFO = "xilinx.com:interface:aximm:1.0 M_AXI_D BREADY" *)
    output wire m_axi_d_bready,

    // debug word, the low 4 bits are {dc_error, ic_error, illegal_flag, done_flag} (see cpu.sv)
    output wire [31:0] status
);

    // Re-register the GPIO reset next to the core. The ~5k-fanout reset net then
    // starts from a local flop (which phys_opt can replicate) instead of the GPIO across the chip.
    reg rst_meta, rst_core;
    always @(posedge clk) begin
        rst_meta <= rst;
        rst_core <= rst_meta;
    end

    wire done_flag, illegal_flag, ic_error, dc_error;
    wire [31:0] dbg;
    assign status = dbg;

    // The I port is read only, the core has no RID input for it
    wire unused_i_rid = &{1'b0, m_axi_i_rid};

    ChrisPU my_cpu_inst (
        .clk(clk),
        .rst(rst_core),
        .en(en),

        .m_axi_i_arid(m_axi_i_arid),
        .m_axi_i_araddr(m_axi_i_araddr),
        .m_axi_i_arlen(m_axi_i_arlen),
        .m_axi_i_arsize(m_axi_i_arsize),
        .m_axi_i_arburst(m_axi_i_arburst),
        .m_axi_i_arlock(m_axi_i_arlock),
        .m_axi_i_arcache(m_axi_i_arcache),
        .m_axi_i_arprot(m_axi_i_arprot),
        .m_axi_i_arqos(m_axi_i_arqos),
        .m_axi_i_arvalid(m_axi_i_arvalid),
        .m_axi_i_arready(m_axi_i_arready),
        .m_axi_i_rdata(m_axi_i_rdata),
        .m_axi_i_rresp(m_axi_i_rresp),
        .m_axi_i_rlast(m_axi_i_rlast),
        .m_axi_i_rvalid(m_axi_i_rvalid),
        .m_axi_i_rready(m_axi_i_rready),
        .m_axi_d_arid(m_axi_d_arid),
        .m_axi_d_araddr(m_axi_d_araddr),
        .m_axi_d_arlen(m_axi_d_arlen),
        .m_axi_d_arsize(m_axi_d_arsize),
        .m_axi_d_arburst(m_axi_d_arburst),
        .m_axi_d_arlock(m_axi_d_arlock),
        .m_axi_d_arcache(m_axi_d_arcache),
        .m_axi_d_arprot(m_axi_d_arprot),
        .m_axi_d_arqos(m_axi_d_arqos),
        .m_axi_d_arvalid(m_axi_d_arvalid),
        .m_axi_d_arready(m_axi_d_arready),
        .m_axi_d_rid(m_axi_d_rid),
        .m_axi_d_rdata(m_axi_d_rdata),
        .m_axi_d_rresp(m_axi_d_rresp),
        .m_axi_d_rlast(m_axi_d_rlast),
        .m_axi_d_rvalid(m_axi_d_rvalid),
        .m_axi_d_rready(m_axi_d_rready),
        .m_axi_d_awid(m_axi_d_awid),
        .m_axi_d_awaddr(m_axi_d_awaddr),
        .m_axi_d_awlen(m_axi_d_awlen),
        .m_axi_d_awsize(m_axi_d_awsize),
        .m_axi_d_awburst(m_axi_d_awburst),
        .m_axi_d_awlock(m_axi_d_awlock),
        .m_axi_d_awcache(m_axi_d_awcache),
        .m_axi_d_awprot(m_axi_d_awprot),
        .m_axi_d_awqos(m_axi_d_awqos),
        .m_axi_d_awvalid(m_axi_d_awvalid),
        .m_axi_d_awready(m_axi_d_awready),
        .m_axi_d_wid(m_axi_d_wid),
        .m_axi_d_wdata(m_axi_d_wdata),
        .m_axi_d_wstrb(m_axi_d_wstrb),
        .m_axi_d_wlast(m_axi_d_wlast),
        .m_axi_d_wvalid(m_axi_d_wvalid),
        .m_axi_d_wready(m_axi_d_wready),
        .m_axi_d_bid(m_axi_d_bid),
        .m_axi_d_bresp(m_axi_d_bresp),
        .m_axi_d_bvalid(m_axi_d_bvalid),
        .m_axi_d_bready(m_axi_d_bready),

        .ic_error(ic_error),
        .dc_error(dc_error),
        .dbg(dbg),
        .done_flag(done_flag),
        .illegal_flag(illegal_flag)
    );

endmodule
