import constants::*;

module rename_unit (
    input  logic clk,
    input  logic rst,

    // Decode 
    input  logic         rename_valid,
    input  uop_t         dec_uop,
    output logic         dec_ready,

    // Dispatch 
    input  logic         dispatch_stall,
    input  logic         dispatch_fire,  
    output logic         ren_valid,
    output uop_t         ren_uop,       

    // CDB Wakeup (for busy table)
    input  logic [NUM_WB_PORTS-1:0]                   cdb_valid,
    input  logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] cdb_pdst,

    input  logic                  rollback,
    input  logic                  brupdate_valid,
    input  logic                  brupdate_mispredict,
    input  logic [BR_TAG_LEN-1:0] brupdate_tag,
    input  logic [MAX_BR-1:0]     brupdate_uop_mask,

    // Commit (from ROB)
    input  logic                    com_en,
    input  logic [ARF_ADDR_LEN-1:0] com_ldst,
    input  logic [PRF_ADDR_LEN-1:0] com_pdst,
    input  logic [PRF_ADDR_LEN-1:0] com_stale_pdst
);

    logic prf_full;
    logic br_tag_full;

    assign dec_ready = !(dec_uop.uses_prf  && prf_full)
                    && !(dec_uop.is_branch && br_tag_full)
                    && !dispatch_stall;

    logic rename_fire;
    assign rename_fire = rename_valid && dec_ready;

    // Ren1 combinational outputs from RAT / free list / br_mask_gen
    logic [PRF_ADDR_LEN-1:0] next_pdst;
    logic [PRF_ADDR_LEN-1:0] next_prs1;
    logic [PRF_ADDR_LEN-1:0] next_prs2;
    logic [PRF_ADDR_LEN-1:0] next_stale_pdst;
    logic [BR_TAG_LEN-1:0]   next_br_tag;
    logic [MAX_BR-1:0]       next_br_mask;

    rat rat_inst (
        .clk                (clk),
        .rst                (rst),
        .rename_stall       (!rename_fire),
        .lrs1               (dec_uop.lrs1),
        .lrs2               (dec_uop.lrs2),
        .rd                 (dec_uop.ldst),
        .rd_valid           (dec_uop.uses_prf),
        .new_prd            (next_pdst),
        .prs1               (next_prs1),
        .prs2               (next_prs2),
        .stale_prd          (next_stale_pdst),
        .ren_br_valid       (rename_fire && dec_uop.is_branch),
        .ren_br_tag         (next_br_tag),
        .brupdate_mispredict(brupdate_mispredict),
        .brupdate_tag       (brupdate_tag),
        .com_en             (com_en),
        .com_ldst           (com_ldst),
        .com_pdst           (com_pdst),
        .rollback           (rollback)
    );

    free_list free_list_inst (
        .clk                (clk),
        .rst                (rst),
        .reg_request        (rename_fire && dec_uop.uses_prf),
        .reg_allocated      (next_pdst),
        .prf_full           (prf_full),
        .reg_commit         (com_en),
        .reg_freed          (com_stale_pdst),
        .ren_br_valid       (rename_fire && dec_uop.is_branch),
        .ren_br_tag         (next_br_tag),
        .brupdate_mispredict(brupdate_mispredict),
        .brupdate_tag       (brupdate_tag)
    );

    branch_mask_gen br_gen (
        .clk                (clk),
        .rst                (rst),
        .dispatch_valid     (rename_fire),
        .is_branch          (dec_uop.is_branch),
        .br_tag             (next_br_tag),
        .br_mask            (next_br_mask),
        .br_tag_full        (br_tag_full),
        .brupdate_valid     (brupdate_valid),
        .brupdate_mispredict(brupdate_mispredict),
        .brupdate_tag       (brupdate_tag),
        .brupdate_uop_mask  (brupdate_uop_mask)
    );

    // Ren1/Ren2 Pipeline Register
    uop_t ren_uop_q;

    always_ff @(posedge clk) begin
        if (rst || rollback || brupdate_mispredict) begin
            ren_valid <= 1'b0;
        end else if (!dispatch_stall) begin
            ren_valid <= rename_fire;

            ren_uop_q            <= dec_uop;
            ren_uop_q.prs1       <= next_prs1;
            ren_uop_q.prs2       <= next_prs2;
            ren_uop_q.stale_pdst <= next_stale_pdst;
            ren_uop_q.br_mask    <= next_br_mask;
            ren_uop_q.pdst       <= (dec_uop.uses_prf && dec_uop.ldst != '0) ? next_pdst : '0;
            ren_uop_q.br_tag     <= dec_uop.is_branch ? next_br_tag : '0;
        end
    end

    // Ren2: Busy Table (reads post-FF prs1/prs2)
    logic prs1_busy;
    logic prs2_busy;

    busy_table busy_table_inst (
        .clk        (clk),
        .rst        (rst),
        .prd_alloc  (dispatch_fire && ren_uop_q.uses_prf),
        .prd        (ren_uop_q.pdst),
        .prs1       (ren_uop_q.prs1),
        .prs2       (ren_uop_q.prs2),
        .prs1_busy  (prs1_busy),
        .prs2_busy  (prs2_busy),
        .result_en  (cdb_valid),
        .result_prd (cdb_pdst)
    );

    // Ren2 Output: registered uop + combinational busy bits
    always_comb begin
        ren_uop           = ren_uop_q;
        ren_uop.prs1_busy = prs1_busy;
        ren_uop.prs2_busy = prs2_busy;
    end

endmodule
