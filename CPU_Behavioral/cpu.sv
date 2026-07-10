import constants::*;

module ChrisPU (
    input logic clk,
    input logic rst
);
 
    // Global Flush 
    logic rollback;
    logic kill;

    // CDB
    logic [NUM_WB_PORTS-1:0]                   cdb_valid;
    logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] cdb_pdst;
    logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]     cdb_data;

    // Branch Update
    logic                  brupdate_valid;
    logic                  brupdate_mispredict;
    logic [BR_TAG_LEN-1:0] brupdate_tag;
    logic [MAX_BR-1:0]     brupdate_uop_mask;
    logic [ROB_ADDR_W-1:0] brupdate_rob_idx;
    logic [DATA_LEN-1:0]   brtarget;

    // PHYSICAL REGISTER FILE (PRF)
    logic [PRF_ADDR_LEN-1:0] prf_rs1_addr;
    logic [PRF_ADDR_LEN-1:0] prf_rs2_addr;
    logic [DATA_LEN-1:0]     prf_rs1_data;
    logic [DATA_LEN-1:0]     prf_rs2_data;

    prf prf_inst (
        .clk      (clk),
        .rs1_addr (prf_rs1_addr),
        .rs2_addr (prf_rs2_addr),
        .wen      (cdb_valid),
        .wr_addr  (cdb_pdst),
        .wr_data  (cdb_data),
        .rs1_data (prf_rs1_data),
        .rs2_data (prf_rs2_data)
    );

    // REORDER BUFFER (ROB)
    logic [ROB_ADDR_W-1:0] rob_tail_idx;
    logic [ROB_ADDR_W-1:0] rob_head_idx;
    logic                  rob_full;
    logic                  rob_empty;

    logic     dis_rob_en;
    uop_t     dis_rob_uop;

    logic                com_valid;
    rob_uop_t            com_uop;
    logic                com_exc;
    
    logic [15:0]         com_exec_cycle;
    logic [DATA_LEN-1:0] com_result;

    logic [NUM_WB_PORTS-1:0]                  rob_wb_valid;
    logic [NUM_WB_PORTS-1:0][ROB_ADDR_W-1:0]  rob_wb_idx;
    logic [NUM_WB_PORTS-1:0]                  rob_wb_exc;

    assign rollback = com_exc;
    assign kill     = com_exc | brupdate_mispredict;

    rob rob_inst (
        .clk                  (clk),
        .rst                  (rst),

        .enq_valid            (dis_rob_en),
        .enq_uop              (dis_rob_uop),
        .enq_starts_bsy       (1'b1),
        .enq_starts_unsafe    (1'b0),
        .enq_exc              (1'b0),

        .rob_tail_idx         (rob_tail_idx),
        .rob_head_idx         (rob_head_idx),
        .full                 (rob_full),
        .empty                (rob_empty),

        .wb_valid             (rob_wb_valid),
        .wb_idx               (rob_wb_idx),
        .wb_exc               (rob_wb_exc),
        .wb_data              (cdb_data),

        .lsu_clr_bsy_valid    (1'b0),
        .lsu_clr_bsy_idx      ('0),
        .lsu_clr_unsafe_valid (1'b0),
        .lsu_clr_unsafe_idx   ('0),

        .brupdate_valid       (brupdate_valid),
        .brupdate_mispredict  (brupdate_mispredict),
        .brupdate_idx         (brupdate_rob_idx),
        .brupdate_tag         (brupdate_tag),

        .com_valid            (com_valid),
        .com_uop              (com_uop),
        .com_exc              (com_exc),
        .com_exec_cycle       (com_exec_cycle),
        .com_result           (com_result)
    );
 
    // FETCH STAGE
    logic [DATA_LEN-1:0] fetch_pc;
    logic [DATA_LEN-1:0] fetch_inst;
    logic                fetch_valid;

    logic dec_stall;

    fetch_stage fetch_inst_stage (
        .clk                 (clk),
        .rst                 (rst),
        .brupdate_mispredict (brupdate_mispredict),
        .brtarget            (brtarget),
        .dec_stall           (dec_stall),
        .fetch_pc            (fetch_pc),
        .fetch_inst          (fetch_inst),
        .fetch_valid         (fetch_valid)
    );

    
    // DECODE STAGE
    logic dec_valid;
    uop_t dec_uop_in;
    logic illegal_inst;

    decode_stage decode_inst (
        .inst        (fetch_inst),
        .pc          (fetch_pc),
        .dec_uop     (dec_uop_in),
        .illegal_inst(illegal_inst)
    );

    assign dec_valid = fetch_valid;

    logic dec_q_empty;
    logic dec_ready;
    logic rename_valid;
    uop_t rename_uop;

    dec_rename_q dec_rename_q_inst (
        .clk         (clk),
        .rst         (rst),
        .kill        (kill),
        .dec_request (dec_valid),
        .dec_instr   (dec_uop_in),
        .dec_stall   (dec_stall),
        .empty       (dec_q_empty),
        .ren_request (dec_ready),
        .rename_instr(rename_uop)
    );

    assign rename_valid = !dec_q_empty;

    // RENAME STAGE
    logic dispatch_stall;
    logic dispatch_fire;
    logic ren_valid;
    uop_t ren_uop;

    rename_unit rename_inst (
        .clk                 (clk),
        .rst                 (rst),

        .rename_valid        (rename_valid),
        .dec_uop             (rename_uop),
        .dec_ready           (dec_ready),

        .dispatch_stall      (dispatch_stall),
        .dispatch_fire       (dispatch_fire),

        .ren_valid           (ren_valid),
        .ren_uop             (ren_uop),

        .cdb_valid           (cdb_valid),
        .cdb_pdst            (cdb_pdst),

        .rollback            (rollback),
        .brupdate_valid      (brupdate_valid),
        .brupdate_mispredict (brupdate_mispredict),
        .brupdate_tag        (brupdate_tag),
        .brupdate_uop_mask   (brupdate_uop_mask),

        .com_en              (com_valid),
        .com_ldst            (com_uop.ldst),
        .com_pdst            (com_uop.pdst),
        .com_stale_pdst      (com_uop.stale_pdst)
    );

    // DISPATCH STAGE
    logic intq_full;
    logic memeq_full;

    logic dis_intq_en;
    uop_t dis_intq_uop;
    logic dis_memq_en;
    uop_t dis_memq_uop;
    logic dis_ldq_en;
    logic dis_stq_en;

    dispatch_unit dispatch_inst (
        .ren_valid      (ren_valid),
        .ren_uop        (ren_uop),

        .dispatch_stall (dispatch_stall),
        .dispatch_fire  (dispatch_fire),

        .rob_tail_idx   (rob_tail_idx),

        .rob_full       (rob_full),
        .intq_full      (intq_full),
        .memeq_full     (memeq_full),
        .ldq_full       (1'b0),
        .stq_full       (1'b0),

        .dis_rob_en     (dis_rob_en),
        .dis_rob_uop    (dis_rob_uop),

        .dis_intq_en    (dis_intq_en),
        .dis_intq_uop   (dis_intq_uop),

        .dis_memq_en    (dis_memq_en),
        .dis_memq_uop   (dis_memq_uop),

        .dis_ldq_en     (dis_ldq_en),
        .dis_stq_en     (dis_stq_en)
    );

    // ISSUE STAGE
    logic [1:0] iss_int_valid;
    uop_t [1:0] iss_int_uop;
    logic       iss_agen_valid;
    uop_t       iss_agen_uop;
    logic       iss_dgen_valid;
    uop_t       iss_dgen_uop;

    issue_unit issue_inst (
        .clk                 (clk),
        .rst                 (rst),
        .kill                (kill),

        .dis_intq_en         (dis_intq_en),
        .dis_intq_uop        (dis_intq_uop),
        .dis_memq_en         (dis_memq_en),
        .dis_memq_uop        (dis_memq_uop),

        .intq_full           (intq_full),
        .memeq_full          (memeq_full),

        .wakeup_en           (cdb_valid),
        .wakeup_tag          (cdb_pdst),

        .brupdate_valid      (brupdate_valid),
        .brupdate_mispredict (brupdate_mispredict),
        .brupdate_tag        (brupdate_tag),
        .brupdate_uop_mask   (brupdate_uop_mask),

        .iss_int_valid       (iss_int_valid),
        .iss_int_uop         (iss_int_uop),

        .iss_agen_valid      (iss_agen_valid),
        .iss_agen_uop        (iss_agen_uop),
        .iss_dgen_valid      (iss_dgen_valid),
        .iss_dgen_uop        (iss_dgen_uop)
    );

   
    // INT EXU
    int_exu int_exu_inst (
        .clk                 (clk),
        .rst                 (rst),
        .kill                (kill),

        .iss_valid           (iss_int_valid[0]),
        .iss_uop             (iss_int_uop[0]),

        .prf_rs1_addr        (prf_rs1_addr),
        .prf_rs2_addr        (prf_rs2_addr),
        .prf_rs1_data        (prf_rs1_data),
        .prf_rs2_data        (prf_rs2_data),

        .cdb_valid           (cdb_valid[0]),
        .cdb_pdst            (cdb_pdst[0]),
        .cdb_data            (cdb_data[0]),
        
        .cdb_valid_1         (cdb_valid[1]),
        .cdb_pdst_1          (cdb_pdst[1]),
        .cdb_data_1          (cdb_data[1]),

        .rob_wb_valid        (rob_wb_valid[0]),
        .rob_wb_idx          (rob_wb_idx[0]),
        .rob_wb_exc          (rob_wb_exc[0]),

        .rob_wb_valid_1      (rob_wb_valid[1]),
        .rob_wb_idx_1        (rob_wb_idx[1]),
        .rob_wb_exc_1        (rob_wb_exc[1]),

        .brupdate_valid      (brupdate_valid),
        .brupdate_mispredict (brupdate_mispredict),
        .brupdate_tag        (brupdate_tag),
        .brupdate_uop_mask   (brupdate_uop_mask),
        .brupdate_rob_idx    (brupdate_rob_idx),
        .brtarget            (brtarget)
    );
endmodule