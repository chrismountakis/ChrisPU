import constants::*;

// Predecode: finds the jump that ends each fetch packet and checks fetch's prediction
module predecode (
    input  logic clk,
    input  logic rst,
    input  logic flush,

    // Fetch packet
    input  logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] inst,
    input  logic [ADDR_LEN-1:0]                   pc,
    input  fetch_pred_t                           pred,
    input  logic                                  valid,
    input  logic                                  q_ready,

    // To decode
    output logic [ISSUE_WIDTH-1:0]                inst_valid,        // in the packet, up to the first jump
    output logic [ISSUE_WIDTH-1:0]                inst_pred_taken,   // the jump fetch follows

    // To fetch: redirect, one cycle after the packet, with the BTB entry for the packet
    output logic                                  redirect,
    output logic [ADDR_LEN-1:0]                   redirect_pc,
    output logic [GHR_LEN-1:0]                    redirect_ghr,
    output logic [ADDR_LEN-1:0]                   btb_pc,
    output btb_entry_t                            btb_entry
);

    logic [SLOT_W-1:0]   start_slot;     
    logic [ADDR_LEN-1:0] packet_pc;      
    logic [ADDR_LEN-1:0] next_packet_pc; 
    logic [ADDR_LEN-1:0] pred_next_pc;

    assign start_slot     = pc[FETCH_OFF_W-1:2];
    assign packet_pc      = {pc[ADDR_LEN-1:FETCH_OFF_W], FETCH_OFF_W'(0)};
    assign next_packet_pc = packet_pc + ADDR_LEN'(FETCH_BYTES);
    assign pred_next_pc   = pred.taken ? pred.target : next_packet_pc;

    // JAL always jumps
    // JALR target is known at exe, so it never jumps here
    // branch only where fetch predicted it taken
    cfi_e [ISSUE_WIDTH-1:0]               cfi;
    logic [ISSUE_WIDTH-1:0][ADDR_LEN-1:0] imm_j;
    logic [ISSUE_WIDTH-1:0][ADDR_LEN-1:0] imm_b;
    logic [ISSUE_WIDTH-1:0]               jumps;
    logic [ISSUE_WIDTH-1:0][ADDR_LEN-1:0] target;
    logic [ISSUE_WIDTH-1:0]               target_miss;

    always_comb begin
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            case (inst[i][6:0])
                OP_JAL:    cfi[i] = CFI_JAL;
                OP_JALR:   cfi[i] = CFI_JALR;
                OP_BRANCH: cfi[i] = CFI_BR;
                default:   cfi[i] = CFI_NONE;
            endcase

            imm_j[i] = {{12{inst[i][31]}}, inst[i][19:12], inst[i][20], inst[i][30:21], 1'b0};
            imm_b[i] = {{20{inst[i][31]}}, inst[i][7], inst[i][30:25], inst[i][11:8], 1'b0};

            jumps[i]  = i >= start_slot
                     && (cfi[i] == CFI_JAL || (cfi[i] == CFI_BR && pred.taken && pred.slot == SLOT_W'(i)));

            target[i] = packet_pc + ADDR_LEN'(4 * i)
                      + (cfi[i] == CFI_JAL ? imm_j[i] : imm_b[i]);

            target_miss[i] = target[i] != pred_next_pc;
        end
    end

    // First jump in packet
    logic              any_jump;
    logic [SLOT_W-1:0] jump_slot;

    always_comb begin
        any_jump  = |jumps;
        jump_slot = '0;
        for (int i = ISSUE_WIDTH-1; i >= 0; i--)
            if (jumps[i]) 
                jump_slot = SLOT_W'(i);
    end

    logic [ADDR_LEN-1:0] actual_next_pc;
    logic                pred_miss;

    assign actual_next_pc = any_jump ? target[jump_slot]      : next_packet_pc;
    assign pred_miss      = any_jump ? target_miss[jump_slot] : next_packet_pc != pred_next_pc;

    logic packet_live;
    assign packet_live = valid && !redirect;

    // Mask out slots before start_slot and after the first jump
    always_comb begin
        logic jumped;
        jumped = 1'b0;
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            inst_valid[i]      = packet_live && i >= start_slot && !jumped;
            inst_pred_taken[i] = inst_valid[i] && jumps[i];
            jumped            |= jumps[i];
        end
    end

    always_ff @(posedge clk) begin
        if (rst || flush) redirect <= 1'b0;
        else              redirect <= packet_live && q_ready && pred_miss;
    end

    // Redirect payload and BTB entry: read only with redirect.
    always_ff @(posedge clk) begin
        redirect_pc  <= actual_next_pc;
        redirect_ghr <= pred.ghr_next;
        btb_pc       <= packet_pc;

        btb_entry        <= '0;
        btb_entry.valid  <= any_jump;
        btb_entry.slot   <= jump_slot;
        btb_entry.cfi    <= cfi[jump_slot];
        btb_entry.target <= target[jump_slot][ADDR_LEN-1:2];
    end
endmodule
