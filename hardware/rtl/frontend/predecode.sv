import constants::*;

// Predecode: finds the jump that ends each fetch packet and checks fetch's prediction
// Calls push the return address stack and returns jump to its top
module predecode (
    input  logic clk,
    input  logic rst,
    input  logic flush,

    // Fetch packet
    input  logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] inst,
    input  logic [ISSUE_WIDTH-1:0]                is_ret_in,         // decoded in F2
    input  logic [ADDR_LEN-1:0]                   pc,
    input  fetch_pred_t                           pred,
    input  logic                                  valid,
    input  logic                                  q_ready,

    // Return address stack
    input  logic [RAS_PTR_W-1:0]                  ras_ptr,
    input  logic [ADDR_LEN-1:0]                   ras_top,
    output logic                                  ras_push,
    output logic [ADDR_LEN-1:0]                   ras_push_addr,
    output logic                                  ras_pop,

    // To decode
    output logic [ISSUE_WIDTH-1:0]                inst_valid,        // in the packet, up to the first jump
    output logic [ISSUE_WIDTH-1:0]                inst_pred_taken,   // the jump fetch follows
    output logic [ISSUE_WIDTH-1:0][RAS_PTR_W-1:0] inst_ras_ptr,      // stack pointer after each instruction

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
    // a return jumps to the top of the return stack, any other JALR target is known at exe so it never jumps here
    // branch only where fetch predicted it taken
    cfi_e [ISSUE_WIDTH-1:0]               cfi;
    logic [ISSUE_WIDTH-1:0]               is_call;
    logic [ISSUE_WIDTH-1:0]               is_ret;
    logic [ISSUE_WIDTH-1:0]               ind_pred;    // an indirect jump (not a return, offset 0) that fetch followed from the BTB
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

            // x1 and x5 are the link registers. A return has offset 0 (its target is then rs1)
            is_call[i] = (cfi[i] == CFI_JAL || cfi[i] == CFI_JALR) && (inst[i][11:7] == 5'd1 || inst[i][11:7] == 5'd5);
            is_ret[i]  = is_ret_in[i];

            ind_pred[i] = cfi[i] == CFI_JALR && !is_ret[i] && inst[i][31:20] == '0 && pred.taken && pred.slot == SLOT_W'(i);

            imm_j[i] = {{12{inst[i][31]}}, inst[i][19:12], inst[i][20], inst[i][30:21], 1'b0};
            imm_b[i] = {{20{inst[i][31]}}, inst[i][7], inst[i][30:25], inst[i][11:8], 1'b0};

            jumps[i]  = i >= start_slot
                     && (cfi[i] == CFI_JAL || is_ret[i] || ind_pred[i] || (cfi[i] == CFI_BR && pred.taken && pred.slot == SLOT_W'(i)));

            target[i] = is_ret[i]   ? ras_top
                      : ind_pred[i] ? pred.target       // its target is only known at execute: accept fetch's
                      : packet_pc + ADDR_LEN'(4 * i) + (cfi[i] == CFI_JAL ? imm_j[i] : imm_b[i]);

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

    // Stack update: the first call or return that runs, once per packet that moves on
    // A call that is not a JAL ends the packet's useful instructions too: execute redirects after it
    logic                      ras_do_push, ras_do_pop;
    logic                      ras_fire;

    assign ras_fire = packet_live && q_ready && !flush;

    always_comb begin
        logic done;
        done          = 1'b0;
        ras_do_push   = 1'b0;
        ras_do_pop    = 1'b0;
        ras_push_addr = '0;

        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            if (i >= start_slot && !done) begin
                if (is_call[i]) begin
                    ras_do_push   = 1'b1;
                    ras_push_addr = packet_pc + ADDR_LEN'(4 * i + 4);
                    done          = 1'b1;
                end else if (is_ret[i]) begin
                    ras_do_pop = 1'b1;
                    done       = 1'b1;
                end else if (jumps[i]) begin
                    done = 1'b1;
                end
            end
            inst_ras_ptr[i] = ras_do_push ? ras_ptr + RAS_PTR_W'(1)
                            : ras_do_pop  ? ras_ptr - RAS_PTR_W'(1) : ras_ptr;
        end
    end

    assign ras_push = ras_do_push && ras_fire;
    assign ras_pop  = ras_do_pop  && ras_fire;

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
        btb_entry.valid  <= any_jump && (cfi[jump_slot] != CFI_JALR || is_ret[jump_slot]);   // an indirect jump is written by execute
        btb_entry.slot   <= any_jump ? jump_slot : pred.slot;   // no jump: drop the entry fetch followed
        btb_entry.typ    <= is_ret[jump_slot]            ? BTB_RET
                          : cfi[jump_slot] == CFI_JAL  ? BTB_JAL
                          : cfi[jump_slot] == CFI_JALR ? BTB_JALR : BTB_BR;
        btb_entry.target <= target[jump_slot][ADDR_LEN-1:2];
    end
endmodule
