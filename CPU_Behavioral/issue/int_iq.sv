import constants::*;

module int_iq (
    input  logic clk,
    input  logic rst,

    input  logic  kill, // Global pipeline flush

    // Dispatch
    input  logic    dis_valid,
    input  uop_t    dis_uop,
    output logic    intq_full,

    // CDB Wakeup
    input  logic [NUM_WB_PORTS-1:0]                   wakeup_en,
    input  logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] wakeup_tag,

    // Branch Resolution
    input  logic                  brupdate_valid,
    input  logic                  brupdate_mispredict,
    input  logic [BR_TAG_LEN-1:0] brupdate_tag,
    input  logic [MAX_BR-1:0]     brupdate_uop_mask,

    // EXU 
    // Port 0: Basic ALU & Branch Unit
    // Port 1: Basic ALU & Multiplier
    output logic [1:0] issue_valid,
    output uop_t [1:0] issue_uop
);

    logic [INT_Q_SIZE-1:0] valid;
    uop_t [INT_Q_SIZE-1:0] uops;
    logic [$clog2(INT_Q_SIZE):0] count;

    assign intq_full = (count == INT_Q_SIZE);

    // Combinational logic for next state 
    logic [INT_Q_SIZE-1:0] next_valid;
    uop_t [INT_Q_SIZE-1:0] next_uops;
    logic [$clog2(INT_Q_SIZE):0] next_count;

    // Apply Wakeup and Branch Resolution
    uop_t [INT_Q_SIZE-1:0] ready_uops;
    logic [INT_Q_SIZE-1:0] ready_valid;

    always_comb begin
        for (int i = 0; i < INT_Q_SIZE; i++) begin
            ready_uops[i] = uops[i];
            ready_valid[i] = valid[i];

            if (valid[i]) begin
                // Wakeup
                for (int w = 0; w < NUM_WB_PORTS; w++) begin
                    if (wakeup_en[w] && (wakeup_tag[w] == uops[i].prs1) && (uops[i].prs1 != 0))
                        ready_uops[i].prs1_busy = 1'b0;
                    if (wakeup_en[w] && (wakeup_tag[w] == uops[i].prs2) && (uops[i].prs2 != 0))
                        ready_uops[i].prs2_busy = 1'b0;
                end

                // Branch Update
                if (brupdate_valid && !brupdate_mispredict) begin
                    ready_uops[i].br_mask[brupdate_tag] = 1'b0;
                end

                // Branch Mispredict Kill
                if (brupdate_mispredict && uops[i].br_mask[brupdate_tag]) begin
                    ready_valid[i] = 1'b0;
                end
            end
        end
    end

    // Count valid items after branch kill (killed items are at the tail)
    logic [$clog2(INT_Q_SIZE):0] count_after_kill;
    always_comb begin
        count_after_kill = 0;
        for (int i = 0; i < INT_Q_SIZE; i++) begin
            if (ready_valid[i]) begin
                count_after_kill = i + 1;
            end
        end
    end

    // Issue Selection (Top-Down Priority)
    logic [INT_Q_SIZE-1:0] req_port0;
    logic [INT_Q_SIZE-1:0] grant_port0;
    logic issuing;
    int issue_idx;

    always_comb begin
        req_port0 = '0;
        for (int i = 0; i < INT_Q_SIZE; i++) begin
            if (ready_valid[i] && !ready_uops[i].prs1_busy && !ready_uops[i].prs2_busy) begin
                if (ready_uops[i].fu_code[FC_ALU] || ready_uops[i].fu_code[FC_BR] || ready_uops[i].fu_code[FC_MUL]) begin
                    req_port0[i] = 1'b1;
                end
            end
        end

        grant_port0 = '0;
        issuing = 1'b0;
        issue_idx = 0;
        issue_valid[0] = 1'b0;
        issue_uop[0] = '0;

        for (int i = 0; i < INT_Q_SIZE; i++) begin
            if (req_port0[i]) begin
                grant_port0[i] = 1'b1;
                issuing = 1'b1;
                issue_idx = i;
                issue_valid[0] = 1'b1;
                issue_uop[0] = ready_uops[i];
                break; 
            end
        end
    end

    // Port 1 disabled until second EXU is connected
    always_comb begin
        issue_valid[1] = 1'b0;
        issue_uop[1]   = '0;
    end

    // Shift and Dispatch Logic
    logic [$clog2(INT_Q_SIZE):0] shifted_count;
    
    always_comb begin
        shifted_count = count_after_kill - issuing;

        next_valid = '0;
        next_uops  = '0;

        // Shift up if needed
        for (int i = 0; i < INT_Q_SIZE; i++) begin
            if (issuing && i >= issue_idx) begin
                if (i < INT_Q_SIZE - 1) begin
                    next_valid[i] = ready_valid[i+1];
                    next_uops[i]  = ready_uops[i+1];
                end else begin
                    next_valid[i] = 1'b0;
                    next_uops[i]  = '0;
                end
            end else begin
                next_valid[i] = ready_valid[i];
                next_uops[i]  = ready_uops[i];
            end
        end

        if (dis_valid && !intq_full) begin
            next_valid[shifted_count] = 1'b1;
            next_uops[shifted_count]  = dis_uop;
            next_count = shifted_count + 1;
        end else begin
            next_count = shifted_count;
        end
    end

    always_ff @(posedge clk) begin
        if (rst || kill) begin
            valid <= '0;
            count <= 0;
        end else begin
            valid <= next_valid;
            uops  <= next_uops;
            count <= next_count;
        end
    end
endmodule