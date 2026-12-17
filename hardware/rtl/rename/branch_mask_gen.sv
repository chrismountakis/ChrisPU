import constants::*;

module branch_mask_gen (
    input  logic clk,
    input  logic rst,

    // Rename
    input  logic                  ren_br_valid,
    output logic [BR_TAG_LEN-1:0] br_tag,
    output logic [MAX_BR-1:0]     br_mask,
    output logic                  br_tag_full,

    // Branch Recovery
    input  brupdate_t             brupdate,

    // From ROB
    input  logic                  rollback
);

    logic [MAX_BR-1:0] tags_in_use;
    logic [MAX_BR-1:0] next_tags_in_use;

    // Give Branch Tag
    always_comb begin
        br_tag      = '0;
        br_tag_full = 1'b1;

        for (int i = 0; i < MAX_BR; i++) begin
            if (!tags_in_use[i]) begin
                br_tag      = i[BR_TAG_LEN-1:0];
                br_tag_full = 1'b0;
                break;
            end
        end
    end

    always_comb begin
        br_mask = tags_in_use;
        if (brupdate.valid && !brupdate.mispredict)
            br_mask[brupdate.tag] = 1'b0;

        // On Mispredict only branches older than it stay
        if (brupdate.mispredict) begin
            next_tags_in_use = brupdate.br_mask;
        end else begin
            next_tags_in_use = br_mask;
            if (ren_br_valid && !br_tag_full)
                next_tags_in_use[br_tag] = 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst || rollback) 
            tags_in_use <= '0;
        else                 
            tags_in_use <= next_tags_in_use;
    end
endmodule
