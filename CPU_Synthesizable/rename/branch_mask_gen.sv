import constants::*;

module branch_mask_gen (
    input  logic                    clk,
    input  logic                    rst,

    // Dispatch 
    input  logic                    dispatch_valid,
    input  logic                    is_branch,      
    
    // Stamped onto the micro-op before it goes to ROB/Issue Queue
    output logic [BR_TAG_LEN-1:0]   br_tag,   
    output logic [MAX_BR-1:0]       br_mask,  
    output logic                    br_tag_full, 

    // EXU (Branch Unit)
    input  logic                    brupdate_valid,      
    input  logic                    brupdate_mispredict,
    input  logic [BR_TAG_LEN-1:0]   brupdate_tag,       
    
    // Mask that was stamped failing branch when it was decoded
    input  logic [MAX_BR-1:0]       brupdate_uop_mask    
);

    // 1 = tag in use, 0 = tag is free
    logic [MAX_BR-1:0] global_branch_mask;
    logic [MAX_BR-1:0] next_branch_mask;

    // Give Branch Tag
    always_comb begin
        br_tag = '0;
        br_tag_full  = 1'b1; 

        for (int i = 0; i < MAX_BR; i++) begin
            if (global_branch_mask[i] == 1'b0) begin
                br_tag = i[BR_TAG_LEN-1:0];
                br_tag_full  = 1'b0;
                break;
            end
        end
    end

    // Generate Branch Mask
    // clear if branch resolved in same cycle
    always_comb begin
        br_mask = global_branch_mask;
        
        if (brupdate_valid && !brupdate_mispredict) begin
            br_mask[brupdate_tag] = 1'b0; 
        end
    end

    always_comb begin
        next_branch_mask = global_branch_mask;

        if (brupdate_valid) begin
            if (brupdate_mispredict) begin
                // Overwrite global mask with old mask
                next_branch_mask = brupdate_uop_mask;
            end else begin
                next_branch_mask[brupdate_tag] = 1'b0;
            end
        end

        if (dispatch_valid && is_branch && !br_tag_full && !brupdate_mispredict) begin
            next_branch_mask[br_tag] = 1'b1;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            global_branch_mask <= '0;
        end else begin
            global_branch_mask <= next_branch_mask;
        end
    end
endmodule