import constants::*;

// Decode/rename queue:
// decode writes up to ISSUE_WIDTH uops
// rename takes up to ISSUE_WIDTH from head
module dec_rename_q (
    input  logic clk,
    input  logic rst,
    input  logic flush,

    // From Decode
    input  logic [ISSUE_CNT_W-1:0] dec_valid_count,
    input  uop_t [ISSUE_WIDTH-1:0] dec_uop,

    // Backpressure to Decode
    output logic                   q_ready,

    // To Rename
    output logic [ISSUE_WIDTH-1:0] q_valid,
    output uop_t [ISSUE_WIDTH-1:0] q_uop,

    // From Rename
    input  logic [ISSUE_CNT_W-1:0] ren_ready_count
);

    localparam PTR_W = $clog2(DEC_Q_SIZE);
    localparam CNT_W = $clog2(DEC_Q_SIZE + 1);

    uop_t queue [DEC_Q_SIZE-1:0];

    // FIFO Pointers
    logic [PTR_W-1:0] head, next_head;
    logic [PTR_W-1:0] tail, next_tail;
    logic [CNT_W-1:0] count, next_count;

    logic [ISSUE_WIDTH-1:0][PTR_W-1:0] head_ptr;
    logic [ISSUE_WIDTH-1:0][PTR_W-1:0] tail_ptr;

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            head_ptr[w] = PTR_W'(head + w);
            tail_ptr[w] = PTR_W'(tail + w);

            q_uop[w]   = queue[head_ptr[w]];
            q_valid[w] = (count > CNT_W'(w));
        end
    end

    assign q_ready = (count <= (DEC_Q_SIZE - ISSUE_WIDTH));

    always_comb begin
        next_head  = head + PTR_W'(ren_ready_count);
        next_tail  = q_ready ? tail + PTR_W'(dec_valid_count) : tail;
        next_count = count - CNT_W'(ren_ready_count) + (q_ready ? CNT_W'(dec_valid_count) : '0);
    end

    always_ff @(posedge clk) begin
        if (rst || flush) begin
            head  <= '0;
            tail  <= '0;
            count <= '0;
        end else begin
            head  <= next_head;
            tail  <= next_tail;
            count <= next_count;
        end
    end

    always_ff @(posedge clk) begin
        if (q_ready) begin
            for (int w = 0; w < ISSUE_WIDTH; w++) begin
                if (w < dec_valid_count)
                    queue[tail_ptr[w]] <= dec_uop[w];
            end
        end
    end
endmodule
