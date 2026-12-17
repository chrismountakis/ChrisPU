import constants::*;

// Return address stack: circular, at most one push or pop per fetch packet (at predecode).
// A mispredict restores the pointer saved with the branch, which undoes wrong-path pushes and pops.
module ras (
    input  logic clk,
    input  logic rst,

    input  logic                 restore_valid,
    input  logic [RAS_PTR_W-1:0] restore_ptr,

    input  logic                 push_valid,
    input  logic [ADDR_LEN-1:0]  push_addr,
    input  logic                 pop_valid,

    output logic [RAS_PTR_W-1:0] ptr,    // top entry
    output logic [ADDR_LEN-1:0]  top
);

    logic [ADDR_LEN-1:0] stack [RAS_SIZE-1:0];

    initial begin
        for (int i = 0; i < RAS_SIZE; i++)
            stack[i] = ENTRY_POINT;
    end

    assign top = stack[ptr];

    always_ff @(posedge clk) begin
        if (rst)                ptr <= '0;
        else if (restore_valid) ptr <= restore_ptr;
        else if (push_valid)    ptr <= ptr + RAS_PTR_W'(1);
        else if (pop_valid)     ptr <= ptr - RAS_PTR_W'(1);

        if (push_valid && !restore_valid)
            stack[ptr + RAS_PTR_W'(1)] <= push_addr;
    end
endmodule
