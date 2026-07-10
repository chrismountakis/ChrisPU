import constants::*;

module dec_rename_q (
    input  logic              clk,
    input  logic              rst,
    input  logic              kill,

    input  logic              dec_request,
    input  uop_t              dec_instr,

    output logic              dec_stall,
    output logic              empty,

    input  logic              ren_request,
    output uop_t              rename_instr
);

    localparam Q_SIZE = INTER_STAGE_BUF_LEN;

    uop_t queue [Q_SIZE-1:0];
    logic [$clog2(Q_SIZE):0]  head, tail;

    assign rename_instr = queue[head[$clog2(Q_SIZE)-1:0]];
    assign empty = (head == tail);

    assign dec_stall = (head[$clog2(Q_SIZE)] != tail[$clog2(Q_SIZE)]) && 
                       (head[$clog2(Q_SIZE)-1:0] == tail[$clog2(Q_SIZE)-1:0]);

    always_ff @(posedge clk or posedge rst) begin
        if (rst || kill) begin
            head <= '0;
            tail <= '0;
        end else begin
            if (dec_request && !dec_stall) begin
                tail <= tail + 1'b1;
                queue[tail[$clog2(Q_SIZE)-1:0]] <= dec_instr;
            end

            if (ren_request && !empty) begin
                head <= head + 1'b1;                     
            end
        end
    end
endmodule