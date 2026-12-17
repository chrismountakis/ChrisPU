import constants::*;

// Decode: Turns each instruction of the fetch packet into a uop
module decode_stage (
    // Fetch packet
    input  logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] fetch_inst,
    input  logic [ADDR_LEN-1:0]                   fetch_pc,
    input  fetch_pred_t                           fetch_pred,

    // From predecode
    input  logic [ISSUE_WIDTH-1:0]                inst_valid,
    input  logic [ISSUE_WIDTH-1:0]                inst_pred_taken,
    input  logic [ISSUE_WIDTH-1:0][RAS_PTR_W-1:0] inst_ras_ptr,
    input  logic [ISSUE_WIDTH-1:0]                fetch_is_ret,
    input  logic [ADDR_LEN-1:0]                   ret_target,

    // To Dec/Ren Queue
    output logic [ISSUE_CNT_W-1:0] dec_valid_count,
    output uop_t [ISSUE_WIDTH-1:0] dec_uop
);

    logic [ISSUE_WIDTH-1:0][6:0]  opcode;
    logic [ISSUE_WIDTH-1:0][2:0]  funct3;
    logic [ISSUE_WIDTH-1:0][6:0]  funct7;
    logic [ISSUE_WIDTH-1:0][31:0] imm_i, imm_s, imm_b, imm_u, imm_j;
    logic [ADDR_LEN-1:0]          packet_pc;

    uop_t [ISSUE_WIDTH-1:0] raw_uop;
    logic [ISSUE_WIDTH-1:0] raw_illegal;

    assign packet_pc = {fetch_pc[ADDR_LEN-1:FETCH_OFF_W], FETCH_OFF_W'(0)};

    always_comb begin
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            opcode[i] = fetch_inst[i][6:0];
            funct3[i] = fetch_inst[i][14:12];
            funct7[i] = fetch_inst[i][31:25];

            imm_i[i] = {{20{fetch_inst[i][31]}}, fetch_inst[i][31:20]};
            imm_s[i] = {{20{fetch_inst[i][31]}}, fetch_inst[i][31:25], fetch_inst[i][11:7]};
            imm_b[i] = {{20{fetch_inst[i][31]}}, fetch_inst[i][7], fetch_inst[i][30:25], fetch_inst[i][11:8], 1'b0};
            imm_u[i] = {fetch_inst[i][31:12], 12'b0};
            imm_j[i] = {{12{fetch_inst[i][31]}}, fetch_inst[i][19:12], fetch_inst[i][20], fetch_inst[i][30:21], 1'b0};

            raw_uop[i]      = '0;
            raw_uop[i].pc   = packet_pc + ADDR_LEN'(4 * i);
        `ifdef RVFI
            raw_uop[i].insn = fetch_inst[i];
        `endif
            raw_uop[i].lrs1 = fetch_inst[i][19:15];
            raw_uop[i].lrs2 = fetch_inst[i][24:20];
            raw_uop[i].lrd  = (opcode[i] == OP_BRANCH || opcode[i] == OP_STORE) ? '0 : fetch_inst[i][11:7];
            raw_illegal[i]  = 1'b0;

            case (opcode[i])
                OP_JAL: begin
                    raw_uop[i].uop             = JAL;
                    raw_uop[i].imm             = imm_j[i];
                    raw_uop[i].lrs1            = '0;
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opa_pc      = 1'b1;
                    raw_uop[i].sel_opb_imm     = 1'b1;
                    raw_uop[i].uses_prf        = 1'b1;  

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_ALU] = 1'b1;
                end

                OP_JALR: begin
                    raw_uop[i].uop             = JALR;
                    raw_uop[i].imm             = imm_i[i];
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opb_imm     = 1'b1;
                    raw_uop[i].is_branch       = 1'b1;
                    raw_uop[i].uses_prf        = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_BR]  = 1'b1;
                end

                OP_BRANCH: begin
                    raw_uop[i].imm             = imm_b[i];
                    raw_uop[i].is_branch       = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_BR]  = 1'b1;

                    case (funct3[i])
                        3'b000: raw_uop[i].uop = BEQ;
                        3'b001: raw_uop[i].uop = BNE;
                        3'b100: raw_uop[i].uop = BLT;
                        3'b101: raw_uop[i].uop = BGE;
                        3'b110: raw_uop[i].uop = BLTU;
                        3'b111: raw_uop[i].uop = BGEU;
                        default: raw_illegal[i] = 1'b1;
                    endcase
                end

                OP_LOAD: begin
                    raw_uop[i].imm              = imm_i[i];
                    raw_uop[i].lrs2             = '0;
                    raw_uop[i].sel_opb_imm      = 1'b1;
                    raw_uop[i].uses_prf         = 1'b1;

                    raw_uop[i].uses_ldq         = 1'b1;
                    raw_uop[i].iq_type[IQ_MEM]  = 1'b1;
                    raw_uop[i].fu_code[FC_AGEN] = 1'b1;

                    case (funct3[i])
                        3'b000: raw_uop[i].uop = LB;
                        3'b001: raw_uop[i].uop = LH;
                        3'b010: raw_uop[i].uop = LW;
                        3'b100: raw_uop[i].uop = LBU;
                        3'b101: raw_uop[i].uop = LHU;
                        default: raw_illegal[i] = 1'b1;
                    endcase
                end

                OP_STORE: begin
                    raw_uop[i].imm              = imm_s[i];
                    raw_uop[i].sel_opb_imm      = 1'b1;

                    raw_uop[i].uses_stq         = 1'b1;
                    raw_uop[i].iq_type[IQ_MEM]  = 1'b1;
                    raw_uop[i].fu_code[FC_DGEN] = 1'b1;

                    case (funct3[i])
                        3'b000: raw_uop[i].uop = SB;
                        3'b001: raw_uop[i].uop = SH;
                        3'b010: raw_uop[i].uop = SW;
                        default: raw_illegal[i] = 1'b1;
                    endcase
                end

                OP_IMM: begin
                    raw_uop[i].imm             = imm_i[i];
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opb_imm     = 1'b1;
                    raw_uop[i].uses_prf        = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_ALU] = 1'b1;

                    case (funct3[i])
                        3'b000: raw_uop[i].uop = ADD;
                        3'b010: raw_uop[i].uop = SLT;
                        3'b011: raw_uop[i].uop = SLTU;
                        3'b100: raw_uop[i].uop = XOR;
                        3'b110: raw_uop[i].uop = OR;
                        3'b111: raw_uop[i].uop = AND;
                        3'b001: if (funct7[i] == 7'b0000000) raw_uop[i].uop = SLL;
                                else                         raw_illegal[i] = 1'b1;
                        3'b101: case (funct7[i])
                                    7'b0000000: raw_uop[i].uop = SRL;
                                    7'b0100000: raw_uop[i].uop = SRA;
                                    default:    raw_illegal[i] = 1'b1;
                                endcase
                        default: raw_illegal[i] = 1'b1;
                    endcase
                end

                OP_LUI: begin
                    // rd = 0 + imm_u  (lrs1 = x0 reads as zero)
                    raw_uop[i].uop             = ADD;
                    raw_uop[i].imm             = imm_u[i];
                    raw_uop[i].lrs1            = '0;
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opb_imm     = 1'b1;
                    raw_uop[i].uses_prf        = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_ALU] = 1'b1;
                end

                OP_AUIPC: begin
                    // rd = pc + imm_u
                    raw_uop[i].uop             = ADD;
                    raw_uop[i].imm             = imm_u[i];
                    raw_uop[i].lrs1            = '0;
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opa_pc      = 1'b1;
                    raw_uop[i].sel_opb_imm     = 1'b1;
                    raw_uop[i].uses_prf        = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_ALU] = 1'b1;
                end

                // FENCE runs as an ALU no-op (add x0, x0, 0)
                OP_FENCE: begin
                    raw_uop[i].uop             = ADD;
                    raw_uop[i].lrd             = '0;
                    raw_uop[i].lrs1            = '0;
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opb_imm     = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_ALU] = 1'b1;

                    if (funct3[i] != 3'b000)
                        raw_illegal[i] = 1'b1;
                end

                // rdcycle / rdtime (csrrs rd, counter, x0) run as add rd, counter, 0. Any other CSR access is illegal
                OP_SYSTEM: begin
                    raw_uop[i].uop             = ADD;
                    raw_uop[i].imm             = '0;
                    raw_uop[i].lrs1            = '0;
                    raw_uop[i].lrs2            = '0;
                    raw_uop[i].sel_opb_imm     = 1'b1;
                    raw_uop[i].uses_prf        = 1'b1;

                    raw_uop[i].iq_type[IQ_INT] = 1'b1;
                    raw_uop[i].fu_code[FC_ALU] = 1'b1;

                    if (funct3[i] != 3'b010 || fetch_inst[i][19:15] != '0)
                        raw_illegal[i] = 1'b1;
                    else begin
                        case (fetch_inst[i][31:20])
                            CSR_CYCLE, CSR_TIME:   raw_uop[i].sel_opa_csr = 2'd1;
                            CSR_CYCLEH, CSR_TIMEH: raw_uop[i].sel_opa_csr = 2'd2;
                            default:               raw_illegal[i] = 1'b1;
                        endcase
                    end
                end

                OP_REG: begin
                    raw_uop[i].uses_prf        = 1'b1;
                    raw_uop[i].iq_type[IQ_INT] = 1'b1;

                    if (funct7[i] == 7'b0000001) begin
                        // RV32M: funct3 picks the op, bit 2 splits mul-div
                        case (funct3[i])
                            3'b000: raw_uop[i].uop = MUL;
                            3'b001: raw_uop[i].uop = MULH;
                            3'b010: raw_uop[i].uop = MULHSU;
                            3'b011: raw_uop[i].uop = MULHU;
                            3'b100: raw_uop[i].uop = DIV;
                            3'b101: raw_uop[i].uop = DIVU;
                            3'b110: raw_uop[i].uop = REM;
                            3'b111: raw_uop[i].uop = REMU;
                        endcase

                        if (funct3[i][2]) raw_uop[i].fu_code[FC_DIV] = 1'b1;
                        else              raw_uop[i].fu_code[FC_MUL] = 1'b1;
                    end else begin
                        raw_uop[i].fu_code[FC_ALU] = 1'b1;

                        case ({funct7[i], funct3[i]})
                            10'b0000000_000: raw_uop[i].uop = ADD;
                            10'b0100000_000: raw_uop[i].uop = SUB;
                            10'b0000000_001: raw_uop[i].uop = SLL;
                            10'b0000000_010: raw_uop[i].uop = SLT;
                            10'b0000000_011: raw_uop[i].uop = SLTU;
                            10'b0000000_100: raw_uop[i].uop = XOR;
                            10'b0000000_101: raw_uop[i].uop = SRL;
                            10'b0100000_101: raw_uop[i].uop = SRA;
                            10'b0000000_110: raw_uop[i].uop = OR;
                            10'b0000000_111: raw_uop[i].uop = AND;
                            default: raw_illegal[i] = 1'b1;
                        endcase
                    end
                end

                default: raw_illegal[i] = 1'b1;
            endcase

            // illegal instruction halts at the ROB head
            // all-zero word is the end-of-program 
            if (raw_illegal[i]) begin
                raw_uop[i].uses_prf  = 1'b0;
                raw_uop[i].is_branch = 1'b0;
                raw_uop[i].iq_type   = '0;
                raw_uop[i].uses_ldq  = 1'b0;
                raw_uop[i].uses_stq  = 1'b0;
                raw_uop[i].halt      = 1'b1;
                raw_uop[i].illegal   = (fetch_inst[i] != '0);
            end

            // X0 guard
            if (raw_uop[i].lrd == '0)
                raw_uop[i].uses_prf = 1'b0;

            raw_uop[i].fast_wakeup = !raw_uop[i].fu_code[FC_MUL] && !raw_uop[i].fu_code[FC_DIV];
        end
    end

    // Pack valid instructions into lanes from 0
    always_comb begin
        int lane;
        lane    = 0;
        dec_uop = '0;
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            if (inst_valid[i]) begin
                dec_uop[lane]            = raw_uop[i];
                dec_uop[lane].pred_taken = inst_pred_taken[i];
                dec_uop[lane].ghr        = fetch_pred.ghr;
                dec_uop[lane].ctr        = fetch_pred.ctr[i];
                dec_uop[lane].ras_ptr    = inst_ras_ptr[i];
                // a predicted JALR has offset 0: its imm holds the target fetch followed. A return follows the stack
                // top (checked by predecode), any other jump the BTB's target
                dec_uop[lane].is_ret = fetch_is_ret[i];
                if (inst_pred_taken[i] && raw_uop[i].uop == JALR)
                    dec_uop[lane].imm    = dec_uop[lane].is_ret ? ret_target : fetch_pred.target;
                lane++;
            end
        end
        dec_valid_count = ISSUE_CNT_W'(lane);
    end
endmodule