// The scaler: indexed frame in, RGB frame out. Palette and settings come from scaler_regs.
//   input  : lines of the frame go into a two line buffer (line k in buffer k mod 2), synchronized to the start of a frame
//   output : counters over the OUT_W x OUT_H frame, each source pixel and line repeated SCALE times, centered, black
//            around it; line buffer read, palette read, output register
module scaler_core #(
    parameter OUT_W = 640,
    parameter OUT_H = 480
) (
    input  wire        aclk,
    input  wire        aresetn,

    input  wire        run_en,
    input  wire [10:0] src_w,
    input  wire [9:0]  src_h,
    input  wire [2:0]  scale,
    input  wire        resync,

    input  wire        pal_we,
    input  wire [7:0]  pal_addr,
    input  wire [23:0] pal_data,

    output wire [15:0] frame_cnt_o,
    output wire        in_sync_o,
    output wire        locked_o,

    input  wire [7:0]  s_axis_tdata,
    input  wire        s_axis_tvalid,
    output wire        s_axis_tready,
    input  wire        s_axis_tuser,
    input  wire        s_axis_tlast,

    output wire [23:0] m_axis_tdata,
    output wire        m_axis_tvalid,
    input  wire        m_axis_tready,
    output wire        m_axis_tuser,
    output wire        m_axis_tlast
);

    reg [23:0] pal [0:255];
    always @(posedge aclk) if (pal_we) pal[pal_addr] <= pal_data;

    reg [15:0] frame_cnt;
    assign frame_cnt_o = frame_cnt;

    // Size of the scaled picture and where it starts. Static while the registers are, a write restarts everything
    reg [13:0] sc_w, sc_h;
    reg [10:0] x0;
    reg [9:0]  y0;
    reg [13:0] x_end, y_end;
    reg        cfg_valid;
    always @(posedge aclk) begin
        sc_w  <= src_w * scale;
        sc_h  <= src_h * scale;
        x0    <= (OUT_W - sc_w) >> 1;
        y0    <= (OUT_H - sc_h) >> 1;
        x_end <= x0 + sc_w;
        y_end <= y0 + sc_h;
        cfg_valid <= run_en && scale >= 3'd1 && scale <= 3'd4 && src_w != 0 && src_h != 0 && src_w <= 11'd1024 &&
                     sc_w <= OUT_W && sc_h <= OUT_H;
    end

    // ------------------------------------------------------------------------------------------------------------
    // Input: two line buffers of 1024 pixels. Line k of a frame goes to buffer k mod 2 and every frame starts in 0
    reg [7:0]  lb [0:2047];
    reg [1:0]  full;                        // a whole line is in the buffer and the output has not finished with it
    reg        in_sync;                     // the input is at a line boundary of a frame we are following
    reg        wr_buf;
    reg [10:0] wr_x;
    reg [9:0]  wr_line;
    reg        rd_free;                     // output side: it has finished the line of buffer rd_free_buf
    reg        rd_free_buf;
    reg        abort_sync;                  // output side gave up waiting
    reg        lock_frame;                  // this output frame shows the picture

    // out of sync pixels are thrown away until the first pixel of a frame, which is where we start
    assign s_axis_tready = in_sync ? !full[wr_buf] : 1'b1;
    wire        in_take    = s_axis_tvalid && s_axis_tready;
    wire        in_write   = in_take && (in_sync || s_axis_tuser) && cfg_valid;
    wire        eff_buf    = in_sync ? wr_buf : 1'b0;
    wire [10:0] eff_x      = in_sync ? wr_x : 11'd0;
    wire [9:0]  eff_line   = in_sync ? wr_line : 10'd0;
    wire        last_line  = (eff_line == src_h - 10'd1);

    always @(posedge aclk) begin
        if (in_write && eff_x < 11'd1024) lb[{eff_buf, eff_x[9:0]}] <= s_axis_tdata;
    end

    always @(posedge aclk) begin
        if (!aresetn || resync || abort_sync || !cfg_valid) begin
            in_sync <= 1'b0; full <= 2'b00; wr_buf <= 1'b0; wr_x <= 11'd0; wr_line <= 10'd0;
        end else begin
            if (rd_free) full[rd_free_buf] <= 1'b0;
            if (in_write) begin
                in_sync <= 1'b1;
                if (s_axis_tlast) begin                     // the line is complete
                    full[eff_buf] <= 1'b1;
                    wr_x    <= 11'd0;
                    wr_line <= last_line ? 10'd0 : eff_line + 10'd1;
                    wr_buf  <= last_line ? 1'b0  : !eff_buf;
                end else begin
                    wr_x    <= eff_x + 11'd1;
                    wr_line <= eff_line;
                    wr_buf  <= eff_buf;
                end
            end
        end
    end

    // ------------------------------------------------------------------------------------------------------------
    // Output. Stage A holds the counters and issues one output pixel per cycle. The pixel then goes through the line
    // buffer read (B), the palette read (C) and the output register (O). A stalled output holds the whole pipeline.
    reg [10:0] ox;
    reg [9:0]  oy;
    reg [2:0]  row_rep;                     // which repetition of the source line this output row is
    reg [9:0]  row_line;                    // source line of this row
    reg        rd_buf;                      // buffer that holds that line
    reg [2:0]  xrep;
    reg [10:0] sx;
    reg [21:0] wait_cnt;

    reg        o_valid, o_user, o_last;
    reg [23:0] o_data;
    wire       adv = !o_valid || m_axis_tready;

    wire in_row  = lock_frame && oy >= y0 && oy < y_end;
    wire in_col  = ox >= x0 && ox < x_end;
    wire last_px = (ox == OUT_W - 1);
    wire last_row = (oy == OUT_H - 1);
    wire waiting = in_row && ox == 11'd0 && row_rep == 3'd0 && !full[rd_buf];

    reg        b_valid, b_pic, b_user, b_last;      // token in stage B
    reg [10:0] b_addr;
    reg        c_valid, c_pic, c_user, c_last;      // stage C, b_idx is its line buffer data
    reg [7:0]  b_idx;
    reg        d_valid, d_pic, d_user, d_last;      // stage D, c_rgb is its palette data
    reg [23:0] c_rgb;

    assign locked_o  = lock_frame;
    assign in_sync_o = in_sync;

    always @(posedge aclk) begin
        abort_sync <= 1'b0;
        rd_free    <= 1'b0;
        if (!aresetn) begin
            ox <= 11'd0; oy <= 10'd0; lock_frame <= 1'b0; row_rep <= 3'd0; row_line <= 10'd0; rd_buf <= 1'b0;
            xrep <= 3'd0; sx <= 11'd0; wait_cnt <= 22'd0; frame_cnt <= 16'd0;
            b_valid <= 1'b0; c_valid <= 1'b0; d_valid <= 1'b0; o_valid <= 1'b0;
        end else begin
            if (resync || !cfg_valid) lock_frame <= 1'b0;

            if (adv) begin
                // stage A
                if (waiting) begin                  // the line this row needs has not arrived: a gap in the stream
                    b_valid  <= 1'b0;
                    wait_cnt <= wait_cnt + 22'd1;
                    if (&wait_cnt) begin lock_frame <= 1'b0; abort_sync <= 1'b1; wait_cnt <= 22'd0; end
                end else begin
                    wait_cnt <= 22'd0;
                    b_valid  <= 1'b1;
                    b_pic    <= in_row && in_col;
                    b_addr   <= {rd_buf, sx[9:0]};
                    b_user   <= (ox == 11'd0 && oy == 10'd0);
                    b_last   <= last_px;

                    if (in_row && in_col) begin
                        if (xrep == scale - 3'd1) begin xrep <= 3'd0; sx <= sx + 11'd1; end
                        else xrep <= xrep + 3'd1;
                    end
                    if (last_px) begin
                        ox <= 11'd0; xrep <= 3'd0; sx <= 11'd0;
                        if (in_row) begin
                            if (row_rep == scale - 3'd1) begin      // last repetition: the line is done
                                row_rep     <= 3'd0;
                                rd_free     <= 1'b1;
                                rd_free_buf <= rd_buf;
                                row_line    <= row_line + 10'd1;
                                rd_buf      <= (row_line == src_h - 10'd1) ? 1'b0 : !rd_buf;
                            end else row_rep <= row_rep + 3'd1;
                        end
                        if (last_row) begin                          // next frame
                            oy <= 10'd0; row_rep <= 3'd0; row_line <= 10'd0; rd_buf <= 1'b0;
                            lock_frame <= cfg_valid && in_sync && !resync;
                            frame_cnt  <= frame_cnt + 16'd1;
                        end else oy <= oy + 10'd1;
                    end else ox <= ox + 11'd1;
                end

                // stages B, C, D, output register
                c_valid <= b_valid; c_pic <= b_pic; c_user <= b_user; c_last <= b_last;
                b_idx   <= lb[b_addr];
                d_valid <= c_valid; d_pic <= c_pic; d_user <= c_user; d_last <= c_last;
                c_rgb   <= pal[b_idx];
                o_valid <= d_valid; o_user <= d_user; o_last <= d_last;
                o_data  <= d_pic ? c_rgb : 24'h000000;
            end
        end
    end

    assign m_axis_tdata  = o_data;
    assign m_axis_tvalid = o_valid;
    assign m_axis_tuser  = o_user;
    assign m_axis_tlast  = o_last;
endmodule
