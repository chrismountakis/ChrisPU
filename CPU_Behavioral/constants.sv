package constants;

    localparam IQ_SZ   = 2;

    localparam IQ_MEM  = 0;
    localparam IQ_INT  = 1;
    //localparam IQ_FP  = 2 later

    localparam FC_SZ   = 5;

    localparam FC_ALU  = 0;
    localparam FC_AGEN = 1;
    localparam FC_DGEN = 2;
    localparam FC_MUL  = 3;
    localparam FC_BR   = 4;
    
    // GENERAL CPU CONSTANTS
    localparam DATA_LEN    = 32;
    localparam INSTR_LEN   = 32;
    localparam ADDR_LEN    = 32;
    localparam ISSUE_LEN   = 1; 
    localparam ENTRY_POINT = 32'h0;

    localparam BR_TAG_LEN = 1;    
    localparam MAX_BR = 2**BR_TAG_LEN; 

    // REGFILE CONSTANTS 
    localparam ARF_ADDR_LEN  = 5;
    localparam AREG_NUM  = 2**ARF_ADDR_LEN; // 32 Architectural Registers
    
    localparam PRF_ADDR_LEN = 6;
    localparam PREG_NUM = 2**PRF_ADDR_LEN; // 64 Physical Registers

    // QUEUES
    localparam INT_Q_SIZE = 16;
    localparam INT_MEM_SIZE = 16;
    localparam LDQ_SIZE = 16;
    localparam STQ_SIZE = 16;

    // BUFFER CONSTANTS 
    localparam INTER_STAGE_BUF_LEN = 8;
   
    
    // ROB
    localparam IMM_TYPE_WIDTH = 2;
    typedef enum logic [IMM_TYPE_WIDTH-1:0] {
        IMM_I = 2'd0,
        IMM_S = 2'd1,
        IMM_U = 2'd2,
        IMM_J = 2'd3
    } imm_type_e;

    // ROB Constants
    localparam ROB_SIZE  = 32;
    localparam ROB_ADDR_W = $clog2(ROB_SIZE); 
    localparam NUM_WB_PORTS = 2; 

    typedef struct packed {
        //logic [ADDR_LEN-1:0]        pc;  64 entries * 64 bits = 4k ff

        logic                       uses_ldq;     
        logic                       uses_stq;    
    
        logic [ARF_ADDR_LEN-1:0]    ldst;         
        logic [PRF_ADDR_LEN-1:0]    pdst;    
        logic [PRF_ADDR_LEN-1:0]    stale_pdst;
        logic [MAX_BR-1:0]          br_mask;
    } rob_uop_t;
    
    typedef struct packed {
        logic                   val;
        logic                   bsy;
        logic                   exc;
        logic                   unsafe;
        logic [DATA_LEN-1:0]    result;      // CDB result stored at writeback
        logic [15:0]            exec_cycle;  // Global cycle when execution completed

        rob_uop_t               rob_uop;
    } rob_entry_t;

    
    // DECODE  
    localparam DECO_RENAME_QUEUE_LEN = 1;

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
//        UOP_LUI   = 6'b00_1010, // Load Upper Immediate (Often treated as ADD with x0)
           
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
        MUL   = 6'b11_0000
        
    } uop_type;

   
    typedef struct packed {
        logic [IQ_SZ-1:0] iq_type; 
        logic [FC_SZ-1:0] fu_code; 

        logic [DATA_LEN-1:0]   pc;
        uop_type               uop;
        logic [ROB_ADDR_W-1:0] rob_idx;

        // LOGICAL REG INFO
        logic [ARF_ADDR_LEN-1:0] ldst;         
        logic [ARF_ADDR_LEN-1:0] lrs1;         
        logic [ARF_ADDR_LEN-1:0] lrs2;         

        // PHYSICAL REG INFO
        logic [PRF_ADDR_LEN-1:0] pdst;        
        logic [PRF_ADDR_LEN-1:0] prs1;
        logic [PRF_ADDR_LEN-1:0] prs2;

        logic prs1_busy;
        logic prs2_busy;

        logic [PRF_ADDR_LEN-1:0] stale_pdst;   

        logic [DATA_LEN-1:0] imm;
        logic  sel_opa_pc;
        logic  sel_opb_imm;
        logic  pred_taken;  // always 0 (no branch predictor)

        // NEEDED BY RENAME STAGE
        //logic                is_jal;          // Jump and Link (Direct)
        //logic                is_jalr;         // Jump and Link Register (Indirect)

        // QUEUE INDICES
        logic [INT_Q_SIZE-1:0] intq_idx;
        logic [INT_MEM_SIZE-1:0] memeq_idx;
        logic [LDQ_SIZE-1:0] ldq_idx;
        logic [STQ_SIZE-1:0] stq_idx;

        logic                  is_branch;   // Branch Tag allocation
        logic [MAX_BR-1:0]     br_mask;                          
        logic [BR_TAG_LEN-1:0] br_tag;            

        // RESOURCES
        logic  uses_prf;
        logic  uses_int_q;
        logic  uses_mem_q;
        logic  uses_ldq;
        logic  uses_stq;
    } uop_t;



endpackage