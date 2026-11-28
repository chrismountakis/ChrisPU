import constants::*;

module fetch_skid_buffer (
    input  logic clk,
    input  logic rst,
    input  logic flush,

    // from Fetch
    input  logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] f_inst,
    input  logic [ADDR_LEN-1:0]                   f_pc,
    input  fetch_pred_t                           f_pred,
    input  logic [ISSUE_WIDTH-1:0]                f_is_ret,
    input  logic                                  f_valid,

    output logic                                  skid_ready,

    // to Decode
    output logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] d_inst,
    output logic [ADDR_LEN-1:0]                   d_pc,
    output fetch_pred_t                           d_pred,
    output logic [ISSUE_WIDTH-1:0]                d_is_ret,
    output logic                                  skid_valid,

    input  logic q_ready  // From Decode combinational logic / dec_rename_q
);

    // Pack inst1 + inst0 + pc + prediction
    localparam DATA_WIDTH = FETCH_PORT_WIDTH + ADDR_LEN + $bits(fetch_pred_t) + ISSUE_WIDTH;

    logic [DATA_WIDTH-1:0] i_data;
    logic [DATA_WIDTH-1:0] o_data;

    assign i_data = {f_inst, f_pc, f_pred, f_is_ret};
    assign {d_inst, d_pc, d_pred, d_is_ret} = o_data;

    logic i_input_valid, o_input_ready;
    logic o_output_valid, i_output_ready;

    assign i_input_valid = f_valid;
    assign skid_ready    = o_input_ready;

    assign skid_valid     = o_output_valid;
    assign i_output_ready = q_ready;

    typedef enum logic [2:0] {
        EMPTY = 3'b001,
        BUSY  = 3'b010,
        FULL  = 3'b100
    } state_t;

    state_t state, next_state;
    logic accept, transmit;
    logic [DATA_WIDTH-1:0] buffer;

    always_comb begin : next_state_logic
        accept     = i_input_valid && o_input_ready;
        transmit   = o_output_valid && i_output_ready;

        next_state = EMPTY;
        unique case (state)
            EMPTY: begin
                next_state = EMPTY;
                if (accept) next_state = BUSY;
            end
            BUSY: begin
                next_state = BUSY;
                if (accept && !transmit) next_state = FULL;
                else if (!accept && transmit) next_state = EMPTY;
            end
            FULL: begin
                next_state = FULL;
                if (transmit) next_state = BUSY;
            end
            default: next_state = EMPTY;
        endcase
    end

    always_ff @(posedge clk) begin : update_state_logic
        if (rst || flush) begin
            state          <= EMPTY;
            o_input_ready  <= 1'b1; // Accept data immediately after reset/flush
            o_output_valid <= 1'b0; // Don't emit valid data while flushing
        end else begin
            state          <= next_state;
            o_input_ready  <= (next_state != FULL);
            o_output_valid <= (next_state != EMPTY);
        end
    end

    logic buffer_write_en, o_data_write_en;
    always_comb begin : write_en_logic
        buffer_write_en = (state == BUSY && accept && !transmit);
        o_data_write_en = (state == EMPTY && accept && !transmit)
                       || (state == BUSY && accept && transmit)
                       || (state == FULL && !accept && transmit);
    end

    // Data is only read while the state says it is valid, so it needs no reset;
    // resetting it would put every data bit on the flush net
    always_ff @(posedge clk) begin : o_data_and_buffer_logic
        // Update the primary output register
        if (o_data_write_en) begin
            if (state == FULL) o_data <= buffer;
            else               o_data <= i_data;
        end

        // Update the spare "skid" slot if Decode stalled but Fetch sent data
        if (buffer_write_en)
            buffer <= i_data;
    end
endmodule