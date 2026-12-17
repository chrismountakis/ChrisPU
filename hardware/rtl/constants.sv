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
    localparam OP_SYSTEM = 7'b1110011;

    // Read-only counters (Zicntr): the only CSRs that can be read
    localparam CSR_CYCLE  = 12'hC00;
    localparam CSR_TIME   = 12'hC01;
    localparam CSR_CYCLEH = 12'hC80;
    localparam CSR_TIMEH  = 12'hC81;

    // GENERAL CPU CONSTANTS
    localparam DATA_LEN    = 32;
    localparam INSTR_LEN   = 32;
    localparam ADDR_LEN    = 32;
    localparam ISSUE_WIDTH = 2;
    localparam INT_ISSUE_PORTS = 2;

    // Special Units using int_iq banks
    localparam BR_PORT  = 0;
    localparam MUL_PORT = 1;
    localparam DIV_PORT = MUL_PORT;  // must stay on MUL_PORT
    localparam DIV_UNROLL = 2;       // quotient bits per divide cycle

    // Fetch Architecture
    localparam NUM_FETCH_PORTS  = 1;
    localparam FETCH_PORT_WIDTH = ISSUE_WIDTH * INSTR_LEN;
    localparam FETCH_BYTES      = FETCH_PORT_WIDTH / 8;
    localparam FETCH_OFF_W      = $clog2(FETCH_BYTES);

    // Sizes
`ifdef CHRISPU_ENTRY
    localparam ENTRY_POINT = `CHRISPU_ENTRY;   // verification only: run programs linked elsewhere
`else
    localparam ENTRY_POINT = 32'h10000000;   // board: first word of the core's DDR region, see software/common/boardmap.h
`endif

    localparam BR_TAG_LEN = 2;
    localparam MAX_BR = 2**BR_TAG_LEN;

    // BRANCH PREDICTION
    localparam ISSUE_CNT_W = $clog2(ISSUE_WIDTH + 1);
    localparam SLOT_W      = $clog2(ISSUE_WIDTH);          // slot inside a fetch packet
    localparam GHR_LEN     = 16;                           // folded into the tournament index
    localparam TOUR_IDX_W  = 12;                           // tournament words per slot, per table
    localparam UBTB_IDX_W  = 7;                            // uBTB direction table words per slot
    localparam RAS_SIZE    = 8;                            // return address stack entries
    localparam RAS_PTR_W   = $clog2(RAS_SIZE);
    localparam BTB_SETS    = 1024;                         // main BTB, direct-mapped, a bank per slot: its answer is used in F2
    localparam FBTB_SETS   = 64;                           // fast BTB, same entries, a small copy: its answer is used in F1
    localparam BTB_IDX_W   = $clog2(BTB_SETS);
    localparam BTB_TAG_W   = ADDR_LEN - BTB_IDX_W - FETCH_OFF_W;

    // INSTRUCTION CACHE
    localparam ICACHE_SETS       = 256;
    localparam ICACHE_WAYS       = 2;
    localparam ICACHE_LINE_BYTES = 64;                     // 256 x 2 x 64 B = 32 KB

    // Kind of control-flow instruction
    typedef enum logic [1:0] {
        CFI_NONE,
        CFI_BR,     // cond branch, bp picks direction
        CFI_JAL,    // always taken, target at fetch
        CFI_JALR    // always taken, target at exu
    } cfi_e;

    // What a BTB entry predicts. A valid entry is never "no jump", so the four kinds fit in two bits.
    // BTB_JAL: target at fetch. BTB_JALR: an indirect jump, the target is the last one it went to.
    // BTB_RET: a return, the target is the return stack top and the stored target is not used
    typedef enum logic [1:0] {
        BTB_BR,
        BTB_JAL,
        BTB_JALR,
        BTB_RET
    } btb_type_e;

    typedef struct packed {
        logic                 valid;
        logic [BTB_TAG_W-1:0] tag;
        logic [SLOT_W-1:0]    slot;     // which inst of packet jumps
        btb_type_e            typ;      // BTB_BR: the predictor decides; the others are always taken
        logic [ADDR_LEN-3:0]  target;   // target[31:2]
    } btb_entry_t;

    // 2-bit saturating counter: up when taken, down when not
    function automatic logic [1:0] ctr_bump(input logic [1:0] c, input logic taken);
        if (taken) return c == 2'b11 ? c : c + 2'd1;
        else       return c == 2'b00 ? c : c - 2'd1;
    endfunction

    // 2-bit counters of the three tournament tables for one slot, read at prediction time
    typedef struct packed {
        logic [1:0] bim;
        logic [1:0] gsh;
        logic [1:0] chs;    // chs[1]: use gshare
    } tour_ctr_t;

    // Fetch's prediction for a packet, carried to Decode
    typedef struct packed {
        logic                taken;     // fetch jumped to target after this packet
        logic [SLOT_W-1:0]   slot;
        logic [ADDR_LEN-1:0] target;
        logic [GHR_LEN-1:0]  ghr;       
        logic [GHR_LEN-1:0]  ghr_next;  // history after packet (restored on dec redirect)
        tour_ctr_t [ISSUE_WIDTH-1:0] ctr;   // per slot, for training
    } fetch_pred_t;

    // REGFILE CONSTANTS
    localparam ARF_ADDR_LEN = 5;
    localparam AREG_NUM  = 2**ARF_ADDR_LEN; // 32 Architectural Registers

    localparam PRF_ADDR_LEN = 6;
    localparam PREG_NUM = 2**PRF_ADDR_LEN;  // 64 Physical Registers

    // PRF read ports: 2 per int issue port (rs1/rs2), +2 for the LSU's
    // AGU base-reg read and STQ store-data read (M6)
    localparam PRF_READ_PORTS = 2 * INT_ISSUE_PORTS + 2;

    // D-cache stand-in (BRAM) size
    localparam DMEM_BYTES  = 16384;
    localparam DMEM_WORDS  = DMEM_BYTES / (DATA_LEN / 8);
    localparam DMEM_ADDR_W = $clog2(DMEM_WORDS);

    // QUEUES
    localparam INT_Q_SIZE   = 16;
    localparam LDSTA_Q_SIZE = 16;
    localparam STD_Q_SIZE   = 8;              // store-data queue: an entry lives until its data half issues
    localparam LDQ_SIZE = 8;   

    localparam LDQ_ADDR_W = $clog2(LDQ_SIZE);
    localparam STQ_SIZE = 8;   

    localparam STQ_ADDR_W = $clog2(STQ_SIZE);
    localparam STQ_PTR_W  = STQ_ADDR_W + 1;   // extra wrap bit tells a full queue from an empty one

    typedef enum logic [2:0] {
        LDQ_FREE,
        LDQ_ALLOCATED,
        LDQ_ADDR_KNOWN,
        LDQ_SENT,
        LDQ_WAIT_MISS,
        LDQ_WAIT_NACK,
        LDQ_SQUASHED_PENDING
    } ldq_state_e;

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
        logic [DATA_LEN-1:0]    result;      // RVFI only

        rob_uop_t               rob_uop;
    } rob_entry_t;

    // Store queue entry. Freed only on st_s1_ack/st_done (never on send),
    // so the cam_* forwarding export keeps covering younger loads through
    // the send->ack handoff.
    typedef struct packed {
        logic                    valid;
        logic [ADDR_LEN-1:0]     addr;
        logic                    addr_valid;
        logic [1:0]              size;
        logic [DATA_LEN-1:0]     data;
        logic                    data_valid;
        logic [ROB_ADDR_W-1:0]   rob_idx;
        logic [MAX_BR-1:0]       br_mask;
        logic                    bsy_cleared; // already reported ready to the ROB, don't re-report
    } stq_entry_t;

    // What a load blocked by a store waits for
    typedef enum logic [1:0] {
        BLK_ADDR,   // the store's address (it may not overlap)
        BLK_DATA,   // the store's data (exact match, forwardable once it arrives)
        BLK_FREE    // the store to leave the queue (partial overlap)
    } blk_kind_e;

    // A store queue event and the slot it is for
    typedef struct packed {
        logic                  valid;
        logic [STQ_ADDR_W-1:0] slot;
    } stq_event_t;

    // A load found blocked by an older store, and what it waits for
    typedef struct packed {
        logic                  valid;
        logic [LDQ_ADDR_W-1:0] idx;
        logic [STQ_ADDR_W-1:0] slot;
        blk_kind_e             kind;
    } blk_set_t;

    // A load result for the writeback port
    typedef struct packed {
        logic                    valid;
        logic [PRF_ADDR_LEN-1:0] prd;
        logic [ROB_ADDR_W-1:0]   rob_idx;
        logic [DATA_LEN-1:0]     data;
        logic                    err;
    } wb_pkt_t;

    // Load queue entry. Unlike the STQ, loads fire speculatively and can
    // complete out of order, so each entry tracks its own lifecycle state
    // (ldq_state_e) rather than sharing one queue-wide pointer.
    typedef struct packed {
        ldq_state_e               state;
        logic                     blocked;        // waits for blk_slot to do blk_kind
        logic [STQ_ADDR_W-1:0]    blk_slot;
        blk_kind_e                blk_kind;
        logic [ADDR_LEN-1:0]      addr;
        logic [1:0]               size;
        logic                     is_signed;
        logic [PRF_ADDR_LEN-1:0]  prd;
        logic [ROB_ADDR_W-1:0]    rob_idx;
        logic [MAX_BR-1:0]        br_mask;
        logic [STQ_PTR_W-1:0]     stq_snap;       // STQ tail at this load's dispatch
    } ldq_entry_t;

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
        LB    = 6'b10_0000,
        LH    = 6'b10_0001,
        LW    = 6'b10_0010,
        LBU   = 6'b10_0011,
        LHU   = 6'b10_0100,
        SB    = 6'b10_0101,
        SH    = 6'b10_0110,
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
        logic [1:0] sel_opa_csr;   // operand A is the cycle counter: 1 = low word, 2 = high word
        logic  sel_opb_imm;
        logic  pred_taken;
        logic [GHR_LEN-1:0] ghr;   // history this branch was predicted with
        tour_ctr_t          ctr;   // counters it was predicted with
        logic [RAS_PTR_W-1:0] ras_ptr;   // return stack pointer after this instruction

        // QUEUE INDICES
        logic [LDQ_ADDR_W-1:0]     ldq_idx;
        logic [STQ_PTR_W-1:0]      stq_idx;

        logic                  is_branch;   // Branch Tag alloc
        logic [MAX_BR-1:0]     br_mask;
        logic [BR_TAG_LEN-1:0] br_tag;

        // RESOURCES
        logic  uses_prf;

        logic  uses_ldq;
        logic  uses_stq;

        logic  halt;     
        logic  illegal;
        logic  is_ret;     // JALR that returns (x1/x5 as base, offset 0)
`ifdef RVFI
        logic [INSTR_LEN-1:0] insn;   // verification only: raw instruction word
`endif
    } uop_t;

    typedef struct packed {
        logic                  valid;
        logic                  mispredict;
        logic [BR_TAG_LEN-1:0] tag;
        logic [MAX_BR-1:0]     br_mask;
        logic [ROB_ADDR_W-1:0] rob_idx;
        logic [LDQ_ADDR_W-1:0] ldq_idx;     // LSU: queue tails to restore
        logic [STQ_PTR_W-1:0]  stq_idx;
        logic [ADDR_LEN-1:0]   target;      // where fetch restarts

        // Predictor training
        cfi_e                  cfi;         // CFI_BR or CFI_JALR
        logic                  taken;
        logic [ADDR_LEN-1:0]   pc;
        logic [GHR_LEN-1:0]    ghr;
        tour_ctr_t             ctr;
        logic [RAS_PTR_W-1:0]  ras_ptr;   // restored on a mispredict
        logic                  btb_ind;   // an indirect jump (not a return, offset 0): its target trains the BTB
    } brupdate_t;

    // A return: jalr x0, 0(x1) or jalr x0, 0(x5). Decoded in F2, so the skid buffer carries it as one bit
    function automatic logic is_ret_inst(input logic [INSTR_LEN-1:0] inst);
        return inst[6:0] == OP_JALR && inst[11:7] == 5'd0 && (inst[19:15] == 5'd1 || inst[19:15] == 5'd5)
            && inst[31:20] == '0;
    endfunction

    // An op waiting on preg is woken by any valid writeback port that writes it
    function automatic logic woken(input wakeup_t [NUM_WB_PORTS-1:0] wakeups,
                                   input logic [PRF_ADDR_LEN-1:0]    preg);
        woken = 1'b0;
        for (int p = 0; p < NUM_WB_PORTS; p++)
            if (wakeups[p].valid && wakeups[p].prd == preg) woken = 1'b1;
    endfunction

    function automatic logic br_killed(input logic [MAX_BR-1:0] br_mask, input brupdate_t br);
        return br.mispredict && br_mask[br.tag];
    endfunction
endpackage