import constants::*;

// Iterative radix-2 restoring divider; writes back on WB_MUL in cycles the MUL leaves free
module div_exu #(
    parameter DIV_UNROLL = 1  // DATA_LEN/DIV_UNROLL cycles per divide
)(
    input  logic clk,
    input  logic rst,
    input  logic rollback,

    // From RRD (DIV_PORT)
    input  logic                  exe_valid,
    input  uop_t                  exe_uop,
    input  logic [DATA_LEN-1:0]   exe_op_a,
    input  logic [DATA_LEN-1:0]   exe_op_b,

    // Branch Broadcast
    input  brupdate_t             brupdate,

    // WB_MUL and its wakeup slot are unused by the MUL this cycle
    input  logic                  port_free,
    output logic                  busy,

    // Wakes dependents in the cycle of the CDB write
    output wakeup_t                 wakeup,

    // To CDB
    output logic                    cdb_valid,
    output logic [PRF_ADDR_LEN-1:0] cdb_prd,
    output logic [DATA_LEN-1:0]     cdb_data,

    // To ROB Writeback
    output logic                  rob_wb_valid,
    output logic [ROB_ADDR_W-1:0] rob_wb_idx,
    output logic                  rob_wb_exc,
    output logic [DATA_LEN-1:0]   rob_wb_data
);

    if (DATA_LEN % DIV_UNROLL != 0) begin : g_unroll_check
        $error("div_exu: DIV_UNROLL must divide DATA_LEN");
    end

    localparam DIV_CYCLES = DATA_LEN / DIV_UNROLL;
    localparam CNT_W      = (DIV_CYCLES > 1) ? $clog2(DIV_CYCLES) : 1;

    typedef enum logic [1:0] {
        IDLE,   // waiting for a divide
        BUSY,   // DIV_UNROLL quotient bits per cycle
        FIX,    // select quotient/remainder and apply the sign
        DONE    // hold the result until the MUL leaves WB_MUL free
    } div_state_t;

    div_state_t            state, next_state;
    uop_t                  uop;
    logic [CNT_W-1:0]      count;
    logic [DATA_LEN-1:0]   rem;       // partial remainder
    logic [DATA_LEN-1:0]   quo;       // dividend bits still to shift in, quotient bits shifted out
    logic [DATA_LEN-1:0]   dvs;       // |divisor|
    logic                  neg_out;   // negate the selected result
    logic                  is_rem;
    logic [DATA_LEN-1:0]   result;

    // One restoring step: shift the next dividend bit into the remainder and
    // subtract the divisor if it fits. Returns {rem, quo}
    function automatic logic [2*DATA_LEN-1:0] div_step(
        input logic [DATA_LEN-1:0] rem_in,
        input logic [DATA_LEN-1:0] quo_in,
        input logic [DATA_LEN-1:0] dvs_in
    );
        logic [DATA_LEN:0] shifted, diff;
        shifted = {rem_in, quo_in[DATA_LEN-1]};
        diff    = shifted - {1'b0, dvs_in};
        if (diff[DATA_LEN])   // borrow: the divisor did not fit
            return {shifted[DATA_LEN-1:0], quo_in[DATA_LEN-2:0], 1'b0};
        else
            return {diff[DATA_LEN-1:0], quo_in[DATA_LEN-2:0], 1'b1};
    endfunction

    // Signs are handled outside the loop: divide the magnitudes, fix up in FIX.
    // Divide by zero gives quotient all ones and remainder = dividend, as RISC-V asks,
    // as long as the quotient is not negated. -2^31 / -1 needs no special case
    logic                is_signed, want_rem, a_neg, b_neg;
    logic [DATA_LEN-1:0] a_abs, b_abs;

    always_comb begin
        is_signed = (exe_uop.uop == DIV) || (exe_uop.uop == REM);
        want_rem  = (exe_uop.uop == REM) || (exe_uop.uop == REMU);
        a_neg     = is_signed && exe_op_a[DATA_LEN-1];
        b_neg     = is_signed && exe_op_b[DATA_LEN-1];
        a_abs     = a_neg ? -exe_op_a : exe_op_a;
        b_abs     = b_neg ? -exe_op_b : exe_op_b;
    end

    logic kill;
    logic wb_grant;   // the port is ours this cycle
    logic wb_valid;   // and the divide is still live

    assign kill     = br_killed(uop.br_mask, brupdate);
    assign wb_grant = (state == DONE) && port_free;
    assign wb_valid = wb_grant && !kill;

    always_comb begin
        next_state = state;
        case (state)
            IDLE: if (exe_valid && !br_killed(exe_uop.br_mask, brupdate))
                      next_state = BUSY;
            BUSY: if (count == CNT_W'(DIV_CYCLES-1))
                      next_state = FIX;
            FIX:      next_state = DONE;
            DONE: if (port_free)
                      next_state = IDLE;
        endcase

        // A mispredict kills the divide wherever it is
        if (state != IDLE && kill)
            next_state = IDLE;
    end

    always_ff @(posedge clk) begin
        if (rst || rollback) state <= IDLE;
        else                 state <= next_state;
    end

    always_ff @(posedge clk) begin
        case (state)
            // Latched every idle cycle; only the one leaving IDLE matters
            IDLE: begin
                uop     <= exe_uop;
                count   <= '0;
                rem     <= '0;
                quo     <= a_abs;
                dvs     <= b_abs;
                is_rem  <= want_rem;
                // REM takes the dividend's sign; DIV takes a^b, unless dividing by zero
                neg_out <= want_rem ? a_neg : (a_neg ^ b_neg) && (exe_op_b != '0);
            end
            BUSY: begin
                logic [DATA_LEN-1:0] r, q;
                r = rem;
                q = quo;
                for (int u = 0; u < DIV_UNROLL; u++)
                    {r, q} = div_step(r, q, dvs);
                rem   <= r;
                quo   <= q;
                count <= count + 1'b1;
            end
            FIX: begin
                logic [DATA_LEN-1:0] sel;
                sel    = is_rem ? rem : quo;
                result <= neg_out ? -sel : sel;
            end
            default: ;
        endcase

        if (brupdate.valid)
            uop.br_mask[brupdate.tag] <= 1'b0;
    end

    assign busy = (state != IDLE);

    // Kill is left out of the wakeup to keep brupdate off that path;
    // waking a killed divide's tag is harmless, as for the MUL
    assign wakeup.valid = wb_grant && uop.uses_prf;
    assign wakeup.prd   = uop.prd;

    assign cdb_valid = wb_valid && uop.uses_prf;
    assign cdb_prd   = uop.prd;
    assign cdb_data  = result;

    assign rob_wb_valid = wb_valid;
    assign rob_wb_idx   = uop.rob_idx;
    assign rob_wb_data  = result;
    assign rob_wb_exc   = 1'b0;
endmodule
