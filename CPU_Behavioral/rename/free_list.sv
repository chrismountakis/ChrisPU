import constants::*;

module free_list (
    input  logic clk,
    input  logic rst,

    // Rename
    input  logic                    reg_request,  
    output logic [PRF_ADDR_LEN-1:0] reg_allocated,
    output logic                    prf_full,     

    // Interface with Commit (ROB)
    input  logic                    reg_commit,   
    input  logic [PRF_ADDR_LEN-1:0] reg_freed,

    // Branches and Mispredictions
    input  logic                  ren_br_valid,   
    input  logic [BR_TAG_LEN-1:0] ren_br_tag,

    input  logic                  brupdate_mispredict, 
    input  logic [BR_TAG_LEN-1:0] brupdate_tag        
);

    logic [PREG_NUM-1:0] free_vector;
    logic [PREG_NUM-1:0] snapshots [MAX_BR-1:0];   

    logic [PRF_ADDR_LEN-1:0] first_free_idx;
    logic                    valid; 

    logic [PREG_NUM-1:0] next_free;
    logic [PREG_NUM-1:0] next_snapshots [MAX_BR-1:0];

    assign reg_allocated = first_free_idx;
    assign prf_full      = ~valid;

    always_comb begin
        first_free_idx = '0; 
        valid          = 1'b0;

        for (int i = 1; i < PREG_NUM; i++) begin
            if (free_vector[i] == 1'b1) begin
                first_free_idx = i[PRF_ADDR_LEN-1:0];
                valid          = 1'b1;
                break;
            end
        end
    end

    always_comb begin
        next_free = brupdate_mispredict ? snapshots[brupdate_tag] : free_vector;
        next_snapshots = snapshots;

        if (reg_commit && (reg_freed != '0)) begin
            next_free[reg_freed] = 1'b1;

            for (int i = 0; i < MAX_BR; i++) begin
                next_snapshots[i][reg_freed] = 1'b1; 
            end
        end

        if (reg_request && valid && !brupdate_mispredict) begin
            next_free[first_free_idx] = 1'b0;
        end

        if (ren_br_valid && !brupdate_mispredict) begin
            next_snapshots[ren_br_tag] = next_free;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            free_vector <= { {(PREG_NUM-32){1'b1}}, 32'h0 }; 
        end else begin
            free_vector <= next_free;
            snapshots   <= next_snapshots;
        end
    end
endmodule