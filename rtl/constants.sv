package constants;

    localparam IQ_SZ   = 2;

    localparam IQ_MEM  = 0;
    localparam IQ_INT  = 1;

    localparam FC_SZ   = 6;

    localparam FC_ALU  = 0;
    localparam FC_BR   = 1;
    localparam FC_MUL  = 2;
    localparam FC_DIV  = 3;
    localparam FC_AGEN = 4;
    localparam FC_DGEN = 5;

    // RV32I opcodes
    localparam OP_LUI    = 7'b0110111;
    localparam OP_AUIPC  = 7'b0010111;
    localparam OP_JAL    = 7'b1101111;
    localparam OP_JALR   = 7'b1100111;
    localparam OP_BRANCH = 7'b1100011;
    localparam OP_LOAD   = 7'b0000011;
    localparam OP_STORE  = 7'b0100011;
    localparam OP_IMM    = 7'b0010011;
    localparam OP_REG    = 7'b0110011;
    localparam OP_FENCE  = 7'b0001111;

    // GENERAL CPU CONSTANTS
    localparam DATA_LEN    = 32;
    localparam INSTR_LEN   = 32;
    localparam ADDR_LEN    = 32;
    localparam ISSUE_WIDTH = 2;
    localparam INT_ISSUE_PORTS = 2;

    // Special Units using int_iq banks
    localparam BR_PORT  = 0;
    localparam MUL_PORT = 1;
    localparam DIV_PORT = MUL_PORT;   // must stay on MUL_PORT
    localparam DIV_UNROLL = 2;        // quotient bits per divide cycle

    // Fetch Architecture
    localparam NUM_FETCH_PORTS  = 1;
    localparam FETCH_PORT_WIDTH = ISSUE_WIDTH * INSTR_LEN;
    localparam FETCH_BYTES      = FETCH_PORT_WIDTH / 8;
    localparam FETCH_OFF_W      = $clog2(FETCH_BYTES);

    // Sizes
    localparam ENTRY_POINT = 32'h0;

    localparam BR_TAG_LEN = 2;
    localparam MAX_BR = 2**BR_TAG_LEN;

    // BRANCH PREDICTION
    localparam ISSUE_CNT_W = $clog2(ISSUE_WIDTH + 1);
    localparam SLOT_W      = $clog2(ISSUE_WIDTH);          // slot inside a fetch packet
    localparam GHR_LEN     = 8;
    localparam PHT_ENTRIES = 2**GHR_LEN;                   // gshare idx = pc[GHR_LEN+1:2] ^ ghr
    localparam BTB_SETS    = 1024;                         // direct-mapped, one entry per fetch packet
    localparam BTB_IDX_W   = $clog2(BTB_SETS);
    localparam BTB_TAG_W   = ADDR_LEN - BTB_IDX_W - FETCH_OFF_W;

    // Kind of control-flow instruction
    typedef enum logic [1:0] {
        CFI_NONE,
        CFI_BR,     // cond branch, bp picks direction
        CFI_JAL,    // always taken, target at fetch
        CFI_JALR    // always taken, target at exu
    } cfi_e;

    typedef struct packed {
        logic                 valid;
        logic [BTB_TAG_W-1:0] tag;
        logic [SLOT_W-1:0]    slot;     // which inst of packet jumps
        cfi_e                 cfi;      // CFI_BR: gshare decides; CFI_JAL: always taken
        logic [ADDR_LEN-3:0]  target;   // target[31:2]
    } btb_entry_t;

    // Fetch's prediction for a packet, carried to Decode
    typedef struct packed {
        logic                taken;     // fetch jumped to target after this packet
        logic [SLOT_W-1:0]   slot;
        logic [ADDR_LEN-1:0] target;
        logic [GHR_LEN-1:0]  ghr;       
        logic [GHR_LEN-1:0]  ghr_next;  // history after packet (restored on dec redirect)
    } fetch_pred_t;

    // REGFILE CONSTANTS
    localparam ARF_ADDR_LEN = 5;
    localparam AREG_NUM  = 2**ARF_ADDR_LEN; // 32 Architectural Registers

    localparam PRF_ADDR_LEN = 6;
    localparam PREG_NUM = 2**PRF_ADDR_LEN;  // 64 Physical Registers

    // PRF read ports (LSU will add 2)
    localparam PRF_READ_PORTS = 2 * INT_ISSUE_PORTS;

    // QUEUES
    localparam INT_Q_SIZE = 16;
    localparam LDQ_SIZE = 16;
    localparam LDQ_ADDR_W = $clog2(LDQ_SIZE);
    localparam STQ_SIZE = 16;
    localparam STQ_ADDR_W = $clog2(STQ_SIZE);

    // Decode/rename queue depth (uops)
    localparam DEC_Q_SIZE = 8;

    // ROB Constants
    localparam ROB_SIZE  = 32;
    localparam ROB_ADDR_W = $clog2(ROB_SIZE);
    localparam NUM_WB_PORTS = 4;

    // Writeback ports: 0 - INT_ISSUE_PORTS-1 are the ALUs
    localparam WB_MUL       = INT_ISSUE_PORTS;      // MUL and DIV
    localparam WB_LSU       = INT_ISSUE_PORTS + 1;  
    localparam INT_WB_PORTS = INT_ISSUE_PORTS + 1;  

    // A physical register becoming ready, one per writeback port (indexed by WB_*)
    typedef struct packed {
        logic                    valid;
        logic [PRF_ADDR_LEN-1:0] prd;
    } wakeup_t;

    typedef struct packed {
        //logic [ADDR_LEN-1:0]        pc;  64 entries * 64 bits = 4k ff

        logic                       uses_ldq;
        logic                       uses_stq;

        logic [ARF_ADDR_LEN-1:0]    lrd;
        logic [PRF_ADDR_LEN-1:0]    prd;
        logic [PRF_ADDR_LEN-1:0]    stale_prd;
        logic [MAX_BR-1:0]          br_mask;
        logic                       halt;      // stops commit when it reaches ROB head
        logic                       illegal;   // halt caused by an illegal encoding
    } rob_uop_t;

    typedef struct packed {
        logic                   val;
        logic                   bsy;
        logic                   exc;
        logic                   unsafe;
        logic [DATA_LEN-1:0]    result;      // trace only
        logic [15:0]            exec_cycle;  // trace only

        rob_uop_t               rob_uop;
    } rob_entry_t;

    // RV32I
    typedef enum logic [5:0] {
        ADD   = 6'b00_0000,
        SUB   = 6'b00_0001,
        SLL   = 6'b00_0010,
        SLT   = 6'b00_0011,
        SLTU  = 6'b00_0100,
        XOR   = 6'b00_0101,
        SRL   = 6'b00_0110,
        SRA   = 6'b00_0111,
        OR    = 6'b00_1000,
        AND   = 6'b00_1001,

        // Branch & Jump Operations
        BEQ   = 6'b01_0000,
        BNE   = 6'b01_0001,
        BLT   = 6'b01_0010,
        BGE   = 6'b01_0011,
        BLTU  = 6'b01_0100,
        BGEU  = 6'b01_0101,
        JAL   = 6'b01_0110,
        JALR  = 6'b01_0111,

        // Memory Load/Store Operations (Prefix 2'b10)
        LW    = 6'b10_0010,
        SW    = 6'b10_0111,

        // RV32M
        MUL    = 6'b11_0000,
        MULH   = 6'b11_0001,   // high half, signed x signed
        MULHSU = 6'b11_0010,   // high half, signed x unsigned
        MULHU  = 6'b11_0011,   // high half, unsigned x unsigned
        DIV    = 6'b11_0100,
        DIVU   = 6'b11_0101,
        REM    = 6'b11_0110,
        REMU   = 6'b11_0111
    } uop_code_t;

    typedef struct packed {
        logic [IQ_SZ-1:0] iq_type;
        logic [FC_SZ-1:0] fu_code;
        logic             fast_wakeup;  // 1-cycle result (alu)

        logic [DATA_LEN-1:0]   pc;
        uop_code_t             uop;
        logic [ROB_ADDR_W-1:0] rob_idx;

        // LOGICAL REG INFO
        logic [ARF_ADDR_LEN-1:0] lrd;
        logic [ARF_ADDR_LEN-1:0] lrs1;
        logic [ARF_ADDR_LEN-1:0] lrs2;

        // PHYSICAL REG INFO
        logic [PRF_ADDR_LEN-1:0] prd;
        logic [PRF_ADDR_LEN-1:0] prs1;
        logic [PRF_ADDR_LEN-1:0] prs2;

        logic prs1_busy;
        logic prs2_busy;

        logic [PRF_ADDR_LEN-1:0] stale_prd;

        logic [DATA_LEN-1:0] imm;
        logic  sel_opa_pc;
        logic  sel_opb_imm;
        logic  pred_taken;
        logic [GHR_LEN-1:0] ghr;   // history this branch was predicted with

        // QUEUE INDICES
        logic [LDQ_ADDR_W-1:0]     ldq_idx;
        logic [STQ_ADDR_W-1:0]     stq_idx;

        logic                  is_branch;   // Branch Tag alloc
        logic [MAX_BR-1:0]     br_mask;
        logic [BR_TAG_LEN-1:0] br_tag;

        // RESOURCES
        logic  uses_prf;

        logic  uses_ldq;
        logic  uses_stq;

        logic  halt;     
        logic  illegal;
    } uop_t;

    typedef struct packed {
        logic                  valid;
        logic                  mispredict;
        logic [BR_TAG_LEN-1:0] tag;
        logic [MAX_BR-1:0]     br_mask;
        logic [ROB_ADDR_W-1:0] rob_idx;
        logic [LDQ_ADDR_W-1:0] ldq_idx;     // LSU: queue tails to restore
        logic [STQ_ADDR_W-1:0] stq_idx;
        logic [ADDR_LEN-1:0]   target;      // where fetch restarts

        // Predictor training
        cfi_e                  cfi;         // CFI_BR or CFI_JALR
        logic                  taken;
        logic [ADDR_LEN-1:0]   pc;
        logic [GHR_LEN-1:0]    ghr;
    } brupdate_t;

    function automatic logic br_killed(input logic [MAX_BR-1:0] br_mask, input brupdate_t br);
        return br.mispredict && br_mask[br.tag];
    endfunction
endpackage