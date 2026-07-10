import constants::*;

module decode_stage (
    input  logic [31:0] inst,
    input  logic [31:0] pc,
    output uop_t        dec_uop,
    output logic        illegal_inst
);

    localparam OP_JAL    = 7'b1101111;
    localparam OP_JALR   = 7'b1100111;
    localparam OP_BRANCH = 7'b1100011;
    localparam OP_LOAD   = 7'b0000011;
    localparam OP_STORE  = 7'b0100011;
    localparam OP_IMM    = 7'b0010011;
    localparam OP_REG    = 7'b0110011;

    logic [6:0] opcode;
    logic [2:0] funct3;
    logic [6:0] funct7;

    assign opcode = inst[6:0];
    assign funct3 = inst[14:12];
    assign funct7 = inst[31:25];

    logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;

    assign imm_i = {{20{inst[31]}}, inst[31:20]};
    assign imm_s = {{20{inst[31]}}, inst[31:25], inst[11:7]};
    assign imm_b = {{20{inst[31]}}, inst[7], inst[30:25], inst[11:8], 1'b0};
    assign imm_u = {inst[31:12], 12'b0};
    assign imm_j = {{12{inst[31]}}, inst[19:12], inst[20], inst[30:21], 1'b0};

    always_comb begin
        dec_uop      = '0;
        dec_uop.pc   = pc;
        dec_uop.lrs1 = inst[19:15];
        dec_uop.lrs2 = inst[24:20];
        dec_uop.ldst = (opcode == OP_BRANCH || opcode == OP_STORE) ? 5'b0 : inst[11:7];
        illegal_inst = 1'b0;

        case (opcode)
            OP_JAL: begin
                dec_uop.uop             = JAL;
                dec_uop.imm             = imm_j;
                dec_uop.lrs1            = 5'b0;
                dec_uop.lrs2            = 5'b0;
                dec_uop.sel_opa_pc      = 1'b1;  
                dec_uop.sel_opb_imm     = 1'b1;
                dec_uop.is_branch       = 1'b1;
                dec_uop.uses_prf        = 1'b1; 
                dec_uop.uses_int_q      = 1'b1;
                dec_uop.iq_type[IQ_INT] = 1'b1;
                dec_uop.fu_code[FC_BR]  = 1'b1;
            end

            OP_JALR: begin
                dec_uop.uop             = JALR;
                dec_uop.imm             = imm_i;
                dec_uop.lrs2            = 5'b0;
                dec_uop.sel_opb_imm     = 1'b1;   
                dec_uop.is_branch       = 1'b1;
                dec_uop.uses_prf        = 1'b1;
                dec_uop.uses_int_q      = 1'b1;
                dec_uop.iq_type[IQ_INT] = 1'b1;
                dec_uop.fu_code[FC_BR]  = 1'b1;
            end

            OP_BRANCH: begin
                dec_uop.imm             = imm_b;
                dec_uop.is_branch       = 1'b1;
                dec_uop.uses_int_q      = 1'b1;
                dec_uop.iq_type[IQ_INT] = 1'b1;
                dec_uop.fu_code[FC_BR]  = 1'b1;

                case (funct3)
                    3'b000: dec_uop.uop = BEQ;
                    3'b001: dec_uop.uop = BNE;
                    3'b100: dec_uop.uop = BLT;
                    3'b101: dec_uop.uop = BGE;
                    3'b110: dec_uop.uop = BLTU;
                    3'b111: dec_uop.uop = BGEU;
                    default: illegal_inst = 1'b1;
                endcase
            end

            OP_LOAD: begin
                dec_uop.imm              = imm_i;
                dec_uop.lrs2             = 5'b0;  
                dec_uop.sel_opb_imm      = 1'b1;
                dec_uop.uses_prf         = 1'b1;
                dec_uop.uses_mem_q       = 1'b1;
                dec_uop.uses_ldq         = 1'b1;
                dec_uop.iq_type[IQ_MEM]  = 1'b1;
                dec_uop.fu_code[FC_AGEN] = 1'b1;

                case (funct3)
                    3'b010: dec_uop.uop = LW;
                    default: illegal_inst = 1'b1;
                endcase
            end

            OP_STORE: begin
                dec_uop.imm              = imm_s;
                dec_uop.sel_opb_imm      = 1'b1;
                dec_uop.uses_mem_q       = 1'b1;
                dec_uop.uses_stq         = 1'b1;
                dec_uop.iq_type[IQ_MEM]  = 1'b1;
                dec_uop.fu_code[FC_DGEN] = 1'b1;

                case (funct3)
                    3'b010: dec_uop.uop = SW;
                    default: illegal_inst = 1'b1;
                endcase
            end

            OP_IMM: begin
                dec_uop.imm             = imm_i;
                dec_uop.lrs2            = 5'b0;   
                dec_uop.sel_opb_imm     = 1'b1;
                dec_uop.uses_prf        = 1'b1;
                dec_uop.uses_int_q      = 1'b1;
                dec_uop.iq_type[IQ_INT] = 1'b1;
                dec_uop.fu_code[FC_ALU] = 1'b1;

                case (funct3)
                    3'b000: dec_uop.uop = ADD;   
                    3'b010: dec_uop.uop = SLT;   
                    3'b011: dec_uop.uop = SLTU;
                    3'b100: dec_uop.uop = XOR;   
                    3'b110: dec_uop.uop = OR;  
                    3'b111: dec_uop.uop = AND;   
                    3'b001: dec_uop.uop = SLL;   
                    3'b101: begin
                        if (funct7[5]) dec_uop.uop = SRA;  
                        else           dec_uop.uop = SRL; 
                    end
                    default: illegal_inst = 1'b1;
                endcase
            end

            OP_REG: begin
                dec_uop.uses_prf        = 1'b1;
                dec_uop.uses_int_q      = 1'b1;
                dec_uop.iq_type[IQ_INT] = 1'b1;
                dec_uop.fu_code[FC_ALU] = 1'b1;

                case ({funct7, funct3})
                    10'b0000000_000: dec_uop.uop = ADD;
                    10'b0100000_000: dec_uop.uop = SUB;
                    10'b0000000_001: dec_uop.uop = SLL;
                    10'b0000000_010: dec_uop.uop = SLT;
                    10'b0000000_011: dec_uop.uop = SLTU;
                    10'b0000000_100: dec_uop.uop = XOR;
                    10'b0000000_101: dec_uop.uop = SRL;
                    10'b0100000_101: dec_uop.uop = SRA;
                    10'b0000000_110: dec_uop.uop = OR;
                    10'b0000000_111: dec_uop.uop = AND;
                    10'b0000001_000: begin
                        dec_uop.uop = MUL;
                        dec_uop.fu_code[FC_ALU] = 1'b0;
                        dec_uop.fu_code[FC_MUL] = 1'b1;
                    end
                    default: illegal_inst = 1'b1;
                endcase
            end

            default: illegal_inst = 1'b1;
        endcase

        if (dec_uop.ldst == 5'b0)
            dec_uop.uses_prf = 1'b0;
    end
endmodule