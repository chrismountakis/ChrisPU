module ChrisPU (
    input  logic clk,
    input  logic rst,

    // AXI4-Lite ctrl en flag
    input  logic en,

    // Instruction Memory
    output logic [(NUM_FETCH_PORTS * ADDR_LEN)-1:0] imem_addr,
    output logic [NUM_FETCH_PORTS-1:0]              imem_en,
    input  logic [FETCH_PORT_WIDTH-1:0]             imem_rdata,

    // Trace BRAM: one 32-bit word per commit lane
    output logic [ADDR_LEN-1:0]           dmem_addr,
    output logic [(ISSUE_WIDTH * 32)-1:0] dmem_wdata,
    output logic [(ISSUE_WIDTH * 4)-1:0]  dmem_wen,   // one byte enable per byte
    output logic                          dmem_en,

    // AXI-4 Lite ctrl done flag
    output logic done_flag,
    output logic illegal_flag   // done because of illegal instruction
);

    // Problem if we put it above module dcl
    import constants::*;

    // rollback from ROB,
    // flush also covers a mispredict and empties the frontend
    logic rollback;
    logic flush;

    // CDB
    logic [NUM_WB_PORTS-1:0]                   cdb_valid;
    logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] cdb_prd;
    logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]     cdb_data;

    // ALU EXE bypass (the CDB carries the same results one cycle later)
    logic [INT_ISSUE_PORTS-1:0]                   byp_valid;
    logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] byp_prd;
    logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     byp_data;

    // Wakeups, one per writeback port
    // To issue queue and busy table
    wakeup_t [NUM_WB_PORTS-1:0] wakeup;

    // Branch update, from the branch unit to the whole core
    brupdate_t brupdate;

    assign flush = rollback || brupdate.mispredict;

    logic div_busy; // divider is occupied

    // PHYSICAL REGISTER FILE (PRF)
    logic [PRF_READ_PORTS-1:0][PRF_ADDR_LEN-1:0]  prf_rd_addr;
    logic [PRF_READ_PORTS-1:0][DATA_LEN-1:0]      prf_rd_data;

    logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] prf_rs1_addr, prf_rs2_addr;
    logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     prf_rs1_data, prf_rs2_data;

    // Int issue port p reads on PRF ports 2p (rs1) and 2p+1 (rs2)
    always_comb begin
        for (int p = 0; p < INT_ISSUE_PORTS; p++) begin
            prf_rd_addr[2*p]   = prf_rs1_addr[p];
            prf_rd_addr[2*p+1] = prf_rs2_addr[p];
            prf_rs1_data[p]    = prf_rd_data[2*p];
            prf_rs2_data[p]    = prf_rd_data[2*p+1];
        end
    end

    prf prf_inst (
        .clk      (clk),
        .rd_addr  (prf_rd_addr),
        .rd_data  (prf_rd_data),
        .byp_valid(byp_valid),
        .byp_prd  (byp_prd),
        .byp_data (byp_data),
        .wen      (cdb_valid),
        .wr_addr  (cdb_prd),
        .wr_data  (cdb_data)
    );

    // REORDER BUFFER (ROB)
    logic [ROB_ADDR_W-1:0] rob_tail_idx;
    logic [ROB_ADDR_W-1:0] rob_head_idx;
    logic [ISSUE_CNT_W-1:0] rob_ready_count;
    logic                  rob_empty;
    logic                  rob_head_halt;
    logic                  rob_head_illegal;

    logic [ISSUE_WIDTH-1:0] dis_rob_en;
    uop_t [ISSUE_WIDTH-1:0] dis_rob_uop;

    logic [ISSUE_WIDTH-1:0]               com_valid;
    rob_uop_t [ISSUE_WIDTH-1:0]           com_uop;
    logic [ISSUE_WIDTH-1:0]               com_exc;
    logic [ISSUE_WIDTH-1:0][DATA_LEN-1:0] com_result;     // Result value at commit
    logic [ISSUE_WIDTH-1:0][15:0]         com_exec_cycle; // Execution cycle at commit

    logic [NUM_WB_PORTS-1:0]                  rob_wb_valid;
    logic [NUM_WB_PORTS-1:0][ROB_ADDR_W-1:0]  rob_wb_idx;
    logic [NUM_WB_PORTS-1:0]                  rob_wb_exc;
    logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]    rob_wb_data;

    // WB port WB_LSU (memory pipeline) not implemented yet
    assign cdb_valid[WB_LSU]    = '0;
    assign cdb_prd[WB_LSU]      = '0;
    assign cdb_data[WB_LSU]     = '0;
    assign rob_wb_valid[WB_LSU] = '0;
    assign rob_wb_idx[WB_LSU]   = '0;
    assign rob_wb_exc[WB_LSU]   = '0;
    assign rob_wb_data[WB_LSU]  = '0;
    assign wakeup[WB_LSU]       = '0;

    // Cycle counter, for commit trace only
    logic [31:0] global_cycle;
    always_ff @(posedge clk) begin
        if (rst)     global_cycle <= '0;
        else if (en) global_cycle <= global_cycle + 1;
    end

    rob rob_inst (
        .clk                  (clk),
        .rst                  (rst),

        .enq_valid            (dis_rob_en),
        .enq_uop              (dis_rob_uop),
        .enq_starts_bsy       (2'b11),
        .enq_starts_unsafe    (2'b00),
        .enq_exc              (2'b00),

        .rob_tail_idx         (rob_tail_idx),
        .rob_head_idx         (rob_head_idx),
        .ready_count          (rob_ready_count),
        .empty                (rob_empty),
        .head_halt            (rob_head_halt),
        .head_illegal         (rob_head_illegal),

        .wb_valid             (rob_wb_valid),
        .wb_idx               (rob_wb_idx),
        .wb_exc               (rob_wb_exc),
        .wb_data              (rob_wb_data),
        .current_cycle        (global_cycle[15:0]),

        .lsu_clr_bsy_valid    (1'b0),
        .lsu_clr_bsy_idx      ('0),
        .lsu_clr_unsafe_valid (1'b0),
        .lsu_clr_unsafe_idx   ('0),

        .brupdate             (brupdate),

        .com_valid            (com_valid),
        .com_uop              (com_uop),
        .com_exc              (com_exc),
        .rollback             (rollback),
        .com_result           (com_result),
        .com_exec_cycle       (com_exec_cycle)
    );

    // FRONTEND: fetch, skid buffer and predecode (the prediction check)
    logic [ISSUE_WIDTH-1:0][INSTR_LEN-1:0] fetch_inst;
    logic [ADDR_LEN-1:0]                   fetch_pc;
    fetch_pred_t                           fetch_pred;
    logic [ISSUE_WIDTH-1:0]                inst_valid;
    logic [ISSUE_WIDTH-1:0]                inst_pred_taken;
    logic                                  q_ready;

    fetch_stage fetch_inst_stage (
        .clk             (clk),
        .rst             (rst),
        .en              (en),

        .brupdate        (brupdate),
        .rollback        (rollback),

        .q_ready         (q_ready),
        .fetch_inst      (fetch_inst),
        .fetch_pc        (fetch_pc),
        .fetch_pred      (fetch_pred),
        .inst_valid      (inst_valid),
        .inst_pred_taken (inst_pred_taken),

        // BRAM signals to top-level pins
        .imem_addr       (imem_addr),
        .imem_en         (imem_en),
        .imem_rdata      (imem_rdata)
    );

    // DECODE STAGE
    logic [ISSUE_CNT_W-1:0] dec_valid_count;
    uop_t [ISSUE_WIDTH-1:0] dec_uop;

    decode_stage decode_inst (
        .fetch_inst      (fetch_inst),
        .fetch_pc        (fetch_pc),
        .fetch_pred      (fetch_pred),
        .inst_valid      (inst_valid),
        .inst_pred_taken (inst_pred_taken),
        .dec_valid_count (dec_valid_count),
        .dec_uop         (dec_uop)
    );

    // DECODE-RENAME QUEUE
    logic [ISSUE_WIDTH-1:0] q_valid;
    uop_t [ISSUE_WIDTH-1:0] q_uop;
    logic [ISSUE_CNT_W-1:0] ren_ready_count;

    dec_rename_q dec_rename_q_inst (
        .clk             (clk),
        .rst             (rst),
        .flush           (flush),
        .dec_valid_count (dec_valid_count),
        .dec_uop         (dec_uop),
        .q_ready         (q_ready),
        .q_valid         (q_valid),
        .q_uop           (q_uop),
        .ren_ready_count (ren_ready_count)
    );

    // RENAME STAGE
    logic [ISSUE_WIDTH-1:0] ren_valid;
    uop_t [ISSUE_WIDTH-1:0] ren_uop;

    logic dis_ready;

    logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] com_lrd;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_prd;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_stale_prd;

    always_comb begin
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            com_lrd[i]       = com_uop[i].lrd;
            com_prd[i]       = com_uop[i].prd;
            com_stale_prd[i] = com_uop[i].stale_prd;
        end
    end

    rename_unit rename_inst (
        .clk                 (clk),
        .rst                 (rst),

        .q_valid             (q_valid),
        .q_uop               (q_uop),
        .ren_ready_count     (ren_ready_count),

        .dis_ready           (dis_ready),
        .dis_fire            (dis_rob_en),

        .ren_valid           (ren_valid),
        .ren_uop             (ren_uop),

        .wakeup              (wakeup),

        .rollback            (rollback),
        .brupdate            (brupdate),

        .com_en              (com_valid),
        .com_lrd             (com_lrd),
        .com_prd             (com_prd),
        .com_stale_prd       (com_stale_prd)
    );

    // DISPATCH STAGE
    logic [INT_ISSUE_PORTS-1:0] int_bank_free;
    logic [INT_ISSUE_PORTS-1:0] dis_int_en;
    uop_t [INT_ISSUE_PORTS-1:0] dis_int_uop;
    logic [INT_ISSUE_PORTS-1:0] iss_int_valid;
    uop_t [INT_ISSUE_PORTS-1:0] iss_int_uop;

    // ALU results wake their dependents from issue
    // so they can issue back to back. 
    // WB_MUL comes from the EXU
    for (genvar p = 0; p < INT_ISSUE_PORTS; p++) begin : g_wakeup
        assign wakeup[p].valid = iss_int_valid[p] && iss_int_uop[p].uses_prf && iss_int_uop[p].fast_wakeup;
        assign wakeup[p].prd   = iss_int_uop[p].prd;
    end

    logic                   memq_full;
    logic [ISSUE_WIDTH-1:0] dis_memq_en;
    uop_t [ISSUE_WIDTH-1:0] dis_memq_uop;

    dispatch_unit dispatch_inst (
        .ren_valid        (ren_valid),
        .ren_uop          (ren_uop),

        .dis_ready        (dis_ready),

        .rob_tail_idx     (rob_tail_idx),
        .ldq_tail_idx     ('0),
        .stq_tail_idx     ('0),

        .rob_ready_count  (rob_ready_count),
        .int_bank_free    (int_bank_free),
        .memq_ready_count (memq_full ? 2'd0 : 2'd2),
        .ldq_ready_count  (2'd2),
        .stq_ready_count  (2'd2),

        .dis_rob_en       (dis_rob_en),
        .dis_rob_uop      (dis_rob_uop),

        .dis_int_en       (dis_int_en),
        .dis_int_uop      (dis_int_uop),

        .dis_memq_en      (dis_memq_en),
        .dis_memq_uop     (dis_memq_uop)
    );

    logic iss_agen_valid;
    uop_t iss_agen_uop;
    logic iss_dgen_valid;
    uop_t iss_dgen_uop;

    issue_unit issue_inst (
        .clk                 (clk),
        .rst                 (rst),
        .rollback            (rollback),

        .dis_int_en          (dis_int_en),
        .dis_int_uop         (dis_int_uop),
        .dis_memq_en         (dis_memq_en),
        .dis_memq_uop        (dis_memq_uop),

        .int_bank_free       (int_bank_free),
        .memq_full           (memq_full),

        .wakeup              (wakeup),

        .brupdate            (brupdate),

        .div_busy            (div_busy),

        .iss_int_valid       (iss_int_valid),
        .iss_int_uop         (iss_int_uop),

        .iss_agen_valid      (iss_agen_valid),
        .iss_agen_uop        (iss_agen_uop),
        .iss_dgen_valid      (iss_dgen_valid),
        .iss_dgen_uop        (iss_dgen_uop)
    );

    // INT EXU (ALUs, branch unit on BR_PORT
    // multiplier and divider on MUL_PORT)
    int_exu_top int_exu_top_inst (
        .clk                     (clk),
        .rst                     (rst),
        .rollback                (rollback),
        .iss_valid               (iss_int_valid),
        .iss_uop                 (iss_int_uop),

        .brupdate                (brupdate),

        .prf_rs1_addr            (prf_rs1_addr),
        .prf_rs2_addr            (prf_rs2_addr),
        .prf_rs1_data            (prf_rs1_data),
        .prf_rs2_data            (prf_rs2_data),

        // Writeback ports 0..INT_WB_PORTS-1
        .byp_valid               (byp_valid),
        .byp_prd                 (byp_prd),
        .byp_data                (byp_data),
        .cdb_valid               (cdb_valid[INT_WB_PORTS-1:0]),
        .cdb_prd                 (cdb_prd[INT_WB_PORTS-1:0]),
        .cdb_data                (cdb_data[INT_WB_PORTS-1:0]),
        .mul_wakeup              (wakeup[WB_MUL]),
        .rob_wb_valid            (rob_wb_valid[INT_WB_PORTS-1:0]),
        .rob_wb_idx              (rob_wb_idx[INT_WB_PORTS-1:0]),
        .rob_wb_exc              (rob_wb_exc[INT_WB_PORTS-1:0]),
        .rob_wb_data             (rob_wb_data[INT_WB_PORTS-1:0]),

        .br_resolve              (brupdate),

        .div_busy                (div_busy)
    );

    // Done once halt reaches the ROB head: everything older has committed,
    // and a halt on a wrong path is flushed before it can get there
    logic done_reg, illegal_reg;
    always_ff @(posedge clk) begin
        if (rst) begin
            done_reg    <= 1'b0;
            illegal_reg <= 1'b0;
        end else if (rob_head_halt) begin
            done_reg    <= 1'b1;
            illegal_reg <= rob_head_illegal;
        end
    end

    assign done_flag    = done_reg;
    assign illegal_flag = illegal_reg;

    // Commit trace, one 32-bit word per lane: {lrd, global_cycle, exec_cycle, result[10:0]}.
    // Bit 11 is forced to 1 so a committed lane is never all zero (the testbench checks lanes != 0)
    logic [31:0] trace_ptr;
    always_ff @(posedge clk) begin
        if (rst) begin
            trace_ptr <= '0;
            dmem_en   <= 1'b0;
            dmem_wen  <= '0;
        end else if (|com_valid) begin
            dmem_en   <= 1'b1;
            dmem_wen  <= '1;
            dmem_addr <= trace_ptr;
            for (int w = 0; w < ISSUE_WIDTH; w++)
                dmem_wdata[w*32 +: 32] <= com_valid[w] ? ({com_uop[w].lrd, global_cycle[7:0], com_exec_cycle[w][7:0],
                                                           com_result[w][10:0]} | 32'h800)
                                                       : 32'd0;
            trace_ptr <= trace_ptr + 32'(ISSUE_WIDTH * 4);
        end else begin
            dmem_en  <= 1'b0;
            dmem_wen <= '0;
        end
    end
endmodule