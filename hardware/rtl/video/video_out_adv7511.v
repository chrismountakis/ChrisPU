// Video output stage for the ADV7511 HDMI transmitter on the ZedBoard.
// The board wires 16 data bits to the chip, so the 24-bit RGB stream is converted to 16-bit YCbCr 4:2:2
// (ADV7511 input ID 1, separate syncs): Y on hd_data[7:0], Cb and Cr alternating on hd_data[15:8] (verified on the board).
// BT.601 limited range. Both chroma samples of a pair come from its even pixel.
// The pixel clock is forwarded to the chip through an ODDR
module video_out_adv7511 (
    input  wire        pix_clk,
    input  wire [23:0] rgb,        // {R, G, B}
    input  wire        hsync,
    input  wire        vsync,
    input  wire        de,

    (* X_INTERFACE_INFO = "xilinx.com:signal:clock:1.0 hd_clk CLK" *)
    (* X_INTERFACE_PARAMETER = "FREQ_HZ 27000000" *)
    output wire        hd_clk,
    output reg  [15:0] hd_data,
    output reg         hd_hsync,
    output reg         hd_vsync,
    output reg         hd_de
);

    wire [7:0] r = rgb[23:16];
    wire [7:0] g = rgb[15:8];
    wire [7:0] b = rgb[7:0];

    // Stage 1: weighted sums
    reg signed [17:0] y_sum, cb_sum, cr_sum;
    reg               hs1, vs1, de1;

    always @(posedge pix_clk) begin
        y_sum  <=  66 * $signed({1'b0, r}) + 129 * $signed({1'b0, g}) +  25 * $signed({1'b0, b}) + 18'sd128;
        cb_sum <= -38 * $signed({1'b0, r}) -  74 * $signed({1'b0, g}) + 112 * $signed({1'b0, b}) + 18'sd128;
        cr_sum <= 112 * $signed({1'b0, r}) -  94 * $signed({1'b0, g}) -  18 * $signed({1'b0, b}) + 18'sd128;
        hs1 <= hsync;
        vs1 <= vsync;
        de1 <= de;
    end

    // Stage 2: scale and offset (inputs in 0..255 keep the results in range)
    reg [7:0] y2, cb2, cr2;
    reg       hs2, vs2, de2;

    always @(posedge pix_clk) begin
        y2  <= 8'd16  + y_sum[15:8];
        cb2 <= 8'd128 + cb_sum[15:8];
        cr2 <= 8'd128 + cr_sum[15:8];
        hs2 <= hs1;
        vs2 <= vs1;
        de2 <= de1;
    end

    // Stage 3: 4:2:2 packing, Cb with the even pixel and Cr with the odd one
    reg odd;
    reg [7:0] cr_hold;

    always @(posedge pix_clk) begin
        odd      <= de2 ? !odd : 1'b0;
        cr_hold  <= cr2;
        hd_data  <= {odd ? cr_hold : cb2, y2};   // board test: the ADV7511 takes Y from D[7:0] and Cb/Cr from D[15:8]
        hd_hsync <= hs2;
        hd_vsync <= vs2;
        hd_de    <= de2;
    end

    ODDR #(.DDR_CLK_EDGE("SAME_EDGE"), .INIT(1'b0), .SRTYPE("SYNC")) clk_fwd (
        .Q(hd_clk), .C(pix_clk), .CE(1'b1), .D1(1'b1), .D2(1'b0), .R(1'b0), .S(1'b0)
    );
endmodule
