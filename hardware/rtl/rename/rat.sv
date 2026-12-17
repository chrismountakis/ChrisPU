import constants::*;

module rat (
    input  logic clk,
    input  logic rst,

    // Read Ports
    input  logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] lrs1,
    input  logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] lrs2,
    input  logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] lrd,

    output logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prs1,
    output logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prs2,
    output logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] stale_prd,

    // Write Ports (Allocations)
    input  logic [ISSUE_WIDTH-1:0]                   lrd_valid,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] new_prd,

    // Branch Snapshots
    input  logic [ISSUE_WIDTH-1:0]                   ren_br_alloc,
    input  logic [ISSUE_WIDTH-1:0][BR_TAG_LEN-1:0]   ren_br_tag,

    // Branch Recovery
    input  brupdate_t brupdate,

    // From ROB
    input  logic rollback,

    // Commit Ports
    input  logic [ISSUE_WIDTH-1:0]                   com_en,
    input  logic [ISSUE_WIDTH-1:0][ARF_ADDR_LEN-1:0] com_lrd,
    input  logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] com_prd
);

    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] spec_rat;
    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] com_rat;
    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] snapshots [MAX_BR-1:0];

    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] next_spec_rat;
    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] next_com_rat;
    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] next_snapshots [MAX_BR-1:0];

    // Intermediate states within the bundle
    logic [ISSUE_WIDTH:0][AREG_NUM-1:0][PRF_ADDR_LEN-1:0] rat_state;

    always_comb begin
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            prs1[w] = (lrs1[w] == '0) ? '0 : spec_rat[lrs1[w]];
            prs2[w] = (lrs2[w] == '0) ? '0 : spec_rat[lrs2[w]];
            stale_prd[w] = (lrd[w] == '0) ? '0 : spec_rat[lrd[w]];

            for (int k = 0; k < w; k++) begin
                if (lrd_valid[k]) begin
                    // RAW Hazard Detection
                    if (lrs1[w] != '0 && lrs1[w] == lrd[k]) prs1[w] = new_prd[k];
                    if (lrs2[w] != '0 && lrs2[w] == lrd[k]) prs2[w] = new_prd[k];
                    // WAW Hazard Detection
                    if (lrd[w] != '0 && lrd[w] == lrd[k]) stale_prd[w] = new_prd[k];
                end
            end
        end
    end

    always_comb begin
        if (rollback) begin
            rat_state[0] = com_rat;
        end else if (brupdate.mispredict) begin
            rat_state[0] = snapshots[brupdate.tag];
        end else begin
            rat_state[0] = spec_rat;
        end

        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            rat_state[w+1] = rat_state[w];

            if (lrd_valid[w] && (lrd[w] != '0)) begin
                rat_state[w+1][lrd[w]] = new_prd[w];
            end
        end
    end

    always_comb begin
        next_spec_rat = rat_state[ISSUE_WIDTH];

        // Architectural RAT Updates
        next_com_rat = com_rat;
        for (int w = 0; w < ISSUE_WIDTH; w++) begin
            if (com_en[w] && (com_lrd[w] != '0)) begin
                next_com_rat[com_lrd[w]] = com_prd[w];
            end
        end

        // Snapshots Updates
        next_snapshots = snapshots;
        if (!brupdate.mispredict && !rollback) begin
            for (int w = 0; w < ISSUE_WIDTH; w++) begin
                if (ren_br_alloc[w]) begin
                    next_snapshots[ren_br_tag[w]] = rat_state[w+1];
                end
            end
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            for (int i = 0; i < AREG_NUM; i++) begin
                spec_rat[i] <= i[PRF_ADDR_LEN-1:0];
                com_rat[i]  <= i[PRF_ADDR_LEN-1:0];
            end
        end else begin
            spec_rat  <= next_spec_rat;
            com_rat   <= next_com_rat;
            snapshots <= next_snapshots;
        end
    end
endmodule