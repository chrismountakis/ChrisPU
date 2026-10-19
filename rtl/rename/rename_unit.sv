import constants::*;

module rename_unit (
    input  logic clk,
    input  logic rst,

    // Dec/Ren Queue
    input  logic [ISSUE_WIDTH-1:0] q_valid,
    input  uop_t [ISSUE_WIDTH-1:0] q_uop,
    output logic [ISSUE_CNT_W-1:0] ren_ready_count,

    // Dispatch
    input  logic                   dis_ready,
    input  logic [ISSUE_WIDTH-1:0] dis_fire,
    output logic [ISSUE_WIDTH-1:0] ren_valid,
    output uop_t [ISSUE_WIDTH-1:0] ren_uop,

    // Wakeups (busy table)
    input  wakeup_t [NUM_WB_PORTS-1:0] wakeup,

    // Branch Recovery
    input  brupdate_t brupdate,

    // From ROB
    input  logic rollback,

    // Commit Ports
    input  logic [ISSUE_WIDTH-1:0]                   com_en,
    input  logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] com_lrd,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_prd,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_stale_prd
);

    // REN1: take a bundle from the queue
    // read the RAT, allocate prds and branch tags
    logic [ISSUE_WIDTH-1:0] rename_fire;
    logic [ISSUE_WIDTH-1:0] can_rename; 
    logic [ISSUE_WIDTH-1:0] free_list_valid;
    logic                   br_tag_full;

    always_comb begin
        ren_ready_count = '0;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            can_rename[w] = q_valid[w] && dis_ready
                         && (!q_uop[w].uses_prf  || free_list_valid[w])
                         && (!q_uop[w].is_branch || !br_tag_full);

            // In order, and one branch per cycle
            rename_fire[w] = can_rename[w] && !brupdate.mispredict && !rollback;
            for (int k = 0; k < w; k++) begin
                if (!rename_fire[k])                          
                    rename_fire[w] = 1'b0;
                if (q_uop[w].is_branch && q_uop[k].is_branch) 
                    rename_fire[w] = 1'b0;
            end

            if (rename_fire[w]) 
                ren_ready_count = ISSUE_CNT_W'(w + 1);
        end
    end

    logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] q_lrs1;
    logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] q_lrs2;
    logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] q_lrd;
    logic [ISSUE_WIDTH-1:0]                   alloc_req; 

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            q_lrs1[w]    = q_uop[w].lrs1;
            q_lrs2[w]    = q_uop[w].lrs2;
            q_lrd[w]     = q_uop[w].lrd;
            alloc_req[w] = q_uop[w].uses_prf && rename_fire[w];
        end
    end

    // Branch Tags
    logic [BR_TAG_LEN-1:0]                  br_tag;
    logic [MAX_BR-1:0]                      br_mask;
    logic                                   ren_br_valid;
    logic [ISSUE_WIDTH-1:0]                 ren_br_alloc;
    logic [ISSUE_WIDTH-1:0][BR_TAG_LEN-1:0] ren_br_tag;

    always_comb begin
        ren_br_alloc = '0;
        ren_br_tag   = '0;
        ren_br_valid = 1'b0;

        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (rename_fire[w] && q_uop[w].is_branch) begin
                ren_br_alloc[w] = 1'b1;
                ren_br_tag[w]   = br_tag;
                ren_br_valid    = 1'b1;
                break;
            end
        end
    end

    // RAT, Free List, Branch Mask
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] rat_prs1;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] rat_prs2;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] rat_stale_prd;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] alloc_prd;

    rat rat_inst (
        .clk                 (clk),
        .rst                 (rst),
        .lrs1                (q_lrs1),
        .lrs2                (q_lrs2),
        .lrd                 (q_lrd),
        .prs1                (rat_prs1),
        .prs2                (rat_prs2),
        .stale_prd           (rat_stale_prd),
        .lrd_valid           (alloc_req),
        .new_prd             (alloc_prd),
        .ren_br_alloc        (ren_br_alloc),
        .ren_br_tag          (ren_br_tag),
        .brupdate            (brupdate),
        .com_en              (com_en),
        .com_lrd             (com_lrd),
        .com_prd             (com_prd),
        .rollback            (rollback)
    );

    free_list free_list_inst (
        .clk                 (clk),
        .rst                 (rst),
        .alloc_req           (alloc_req),
        .alloc_preg          (alloc_prd),
        .alloc_valid         (free_list_valid),
        .com_en              (com_en),
        .com_prd             (com_prd),
        .com_stale_prd       (com_stale_prd),
        .ren_br_alloc        (ren_br_alloc),
        .ren_br_tag          (ren_br_tag),
        .brupdate            (brupdate),
        .rollback            (rollback)
    );

    branch_mask_gen br_gen (
        .clk                 (clk),
        .rst                 (rst),
        .ren_br_valid        (ren_br_valid),
        .br_tag              (br_tag),
        .br_mask             (br_mask),
        .br_tag_full         (br_tag_full),
        .brupdate            (brupdate),
        .rollback            (rollback)
    );

    // Renamed Uops, and Intra-bundle Dependencies
    uop_t [ISSUE_WIDTH-1:0] next_ren_uop;
    logic [ISSUE_WIDTH-1:0] next_match_prs1;
    logic [ISSUE_WIDTH-1:0] next_match_prs2;

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            next_ren_uop[w]           = q_uop[w];
            next_ren_uop[w].prs1      = rat_prs1[w];
            next_ren_uop[w].prs2      = rat_prs2[w];
            next_ren_uop[w].stale_prd = rat_stale_prd[w];
            next_ren_uop[w].prd       = q_uop[w].uses_prf ? alloc_prd[w] : '0;
            next_ren_uop[w].br_tag    = q_uop[w].is_branch ? ren_br_tag[w] : '0;

            next_match_prs1[w] = 1'b0;
            next_match_prs2[w] = 1'b0;

            for (int k = 0; k < w; k++) begin
                if (q_uop[k].uses_prf) begin
                    if (q_uop[w].lrs1 == q_uop[k].lrd) 
                        next_match_prs1[w] = 1'b1;
                    if (q_uop[w].lrs2 == q_uop[k].lrd) 
                        next_match_prs2[w] = 1'b1;
                end
            end

            next_ren_uop[w].br_mask = br_mask;
            for (int k = 0; k < w; k++) begin
                if (ren_br_alloc[k]) begin
                    next_ren_uop[w].br_mask[ren_br_tag[k]] = 1'b1;
                end
            end
        end
    end

    // REN1 -> REN2 REGISTER
    // Holds the lanes dispatch didn't take, shifted down to lane 0
    uop_t [ISSUE_WIDTH-1:0] ren2_uop;
    logic [ISSUE_WIDTH-1:0] ren2_match_prs1;
    logic [ISSUE_WIDTH-1:0] ren2_match_prs2;

    logic [ISSUE_CNT_W-1:0] n_dis;
    logic [ISSUE_WIDTH-1:0] held_valid;
    uop_t [ISSUE_WIDTH-1:0] held_uop;

    always_comb begin
        n_dis = '0;
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            n_dis += ISSUE_CNT_W'(dis_fire[i]);
        end
    end

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            int src_lane;
            src_lane = w + n_dis;

            if (src_lane < ISSUE_WIDTH) begin
                held_valid[w] = ren_valid[src_lane];
                held_uop[w]   = ren2_uop[src_lane];
            end else begin
                held_valid[w] = 1'b0;
                held_uop[w]   = ren2_uop[w];
            end

            if (brupdate.valid) begin
                held_uop[w].br_mask[brupdate.tag] = 1'b0;
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst || rollback || brupdate.mispredict) begin
            ren_valid       <= '0;
            ren2_match_prs1 <= '0;
            ren2_match_prs2 <= '0;
        end else if (dis_ready) begin
            ren_valid       <= rename_fire;
            ren2_uop        <= next_ren_uop;
            ren2_match_prs1 <= next_match_prs1;
            ren2_match_prs2 <= next_match_prs2;
        end else begin
            ren_valid       <= held_valid;
            ren2_uop        <= held_uop;
            // Older lanes of the bundle have dispatched; the busy table tracks them now
            ren2_match_prs1 <= '0;
            ren2_match_prs2 <= '0;
        end
    end

    // REN2: read the busy table
    logic [ISSUE_WIDTH-1:0]                   prs1_busy;
    logic [ISSUE_WIDTH-1:0]                   prs2_busy;
    logic [ISSUE_WIDTH-1:0]                   prd_alloc;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prd;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prs1;
    logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prs2;

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            prd_alloc[w] = ren_valid[w] && ren2_uop[w].uses_prf;
            prd[w]       = ren2_uop[w].prd;
            prs1[w]      = ren2_uop[w].prs1;
            prs2[w]      = ren2_uop[w].prs2;
        end
    end

    busy_table busy_table_inst (
        .clk        (clk),
        .rst        (rst),
        .prd_alloc  (prd_alloc),
        .prd        (prd),
        .prs1       (prs1),
        .prs2       (prs2),
        .prs1_busy  (prs1_busy),
        .prs2_busy  (prs2_busy),
        .wakeup     (wakeup)
    );

    always_comb begin
        ren_uop = ren2_uop;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            ren_uop[w].prs1_busy = prs1_busy[w] || ren2_match_prs1[w];
            ren_uop[w].prs2_busy = prs2_busy[w] || ren2_match_prs2[w];
        end
    end
endmodule
