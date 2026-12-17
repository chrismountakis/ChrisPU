// AXI4-Lite registers of the scaler. Holds the settings and passes palette writes
//   0x000..0x3FF palette, entry i at 4*i, bits [23:0] = {R,G,B}
//   0x400 CTRL    bit 0 enable (reset 1)
//   0x404 SRC_W   source width in pixels  (reset 320)
//   0x408 SRC_H   source height in lines  (reset 200)
//   0x40C SCALE   integer 1..4            (reset 2)
//   0x410 STATUS  read only, comes from the scaler
// Writing CTRL, SRC_W, SRC_H or SCALE gives a one cycle pulse on restart.
module scaler_regs (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire [11:0] s_axi_awaddr,
    input  wire        s_axi_awvalid,
    output wire        s_axi_awready,
    input  wire [31:0] s_axi_wdata,
    input  wire [3:0]  s_axi_wstrb,
    input  wire        s_axi_wvalid,
    output wire        s_axi_wready,
    output wire [1:0]  s_axi_bresp,
    output wire        s_axi_bvalid,
    input  wire        s_axi_bready,
    input  wire [11:0] s_axi_araddr,
    input  wire        s_axi_arvalid,
    output wire        s_axi_arready,
    output wire [31:0] s_axi_rdata,
    output wire [1:0]  s_axi_rresp,
    output wire        s_axi_rvalid,
    input  wire        s_axi_rready,

    // settings
    output reg         run_en,
    output reg  [10:0] src_w,
    output reg  [9:0]  src_h,
    output reg  [2:0]  scale,
    output reg         resync,

    // palette write
    output wire        pal_we,
    output wire [7:0]  pal_addr,
    output wire [23:0] pal_data,

    input  wire [31:0] status
);

    reg        aw_have, w_have, bvalid_r;
    reg [11:0] aw_addr;
    reg [31:0] w_data;

    assign s_axi_awready = !aw_have && !bvalid_r;
    assign s_axi_wready  = !w_have  && !bvalid_r;
    assign s_axi_bresp   = 2'b00;
    assign s_axi_bvalid  = bvalid_r;

    wire do_write = aw_have && w_have && !bvalid_r;

    assign pal_we   = do_write && aw_addr[11:10] == 2'b00;
    assign pal_addr = aw_addr[9:2];
    assign pal_data = w_data[23:0];

    always @(posedge aclk) begin
        resync <= 1'b0;
        if (!aresetn) begin
            aw_have <= 1'b0; w_have <= 1'b0; bvalid_r <= 1'b0;
            run_en <= 1'b1; src_w <= 11'd320; src_h <= 10'd200; scale <= 3'd2;
        end else begin
            if (s_axi_awvalid && s_axi_awready) begin aw_have <= 1'b1; aw_addr <= s_axi_awaddr; end
            if (s_axi_wvalid  && s_axi_wready)  begin w_have  <= 1'b1; w_data  <= s_axi_wdata; end
            if (s_axi_bvalid && s_axi_bready) bvalid_r <= 1'b0;
            if (do_write) begin
                aw_have <= 1'b0; w_have <= 1'b0; bvalid_r <= 1'b1;
                if (aw_addr[11:10] != 2'b00) begin
                    case (aw_addr[4:2])
                        3'd0: begin run_en <= w_data[0];    resync <= 1'b1; end
                        3'd1: begin src_w  <= w_data[10:0]; resync <= 1'b1; end
                        3'd2: begin src_h  <= w_data[9:0];  resync <= 1'b1; end
                        3'd3: begin scale  <= w_data[2:0];  resync <= 1'b1; end
                        default: ;
                    endcase
                end
            end
        end
    end

    reg        rvalid_r;
    reg [31:0] rdata_r;
    assign s_axi_arready = !rvalid_r;
    assign s_axi_rvalid  = rvalid_r;
    assign s_axi_rdata   = rdata_r;
    assign s_axi_rresp   = 2'b00;

    always @(posedge aclk) begin
        if (!aresetn) rvalid_r <= 1'b0;
        else begin
            if (s_axi_rvalid && s_axi_rready) rvalid_r <= 1'b0;
            if (s_axi_arvalid && s_axi_arready) begin
                rvalid_r <= 1'b1;
                case (s_axi_araddr[11:2])
                    10'h100: rdata_r <= {31'b0, run_en};
                    10'h101: rdata_r <= {21'b0, src_w};
                    10'h102: rdata_r <= {22'b0, src_h};
                    10'h103: rdata_r <= {29'b0, scale};
                    10'h104: rdata_r <= status;
                    default: rdata_r <= 32'b0;
                endcase
            end
        end
    end
endmodule
