import constants::*;

module rat (
    input logic clk,
    input logic rst,
    input logic rename_stall,

    input  logic [ARF_ADDR_LEN-1:0]  lrs1,
    input  logic [ARF_ADDR_LEN-1:0]  lrs2,
    input  logic [ARF_ADDR_LEN-1:0]  rd,

    // From free list
    input  logic                     rd_valid,
    input  logic [PRF_ADDR_LEN-1:0]  new_prd,

    output logic [PRF_ADDR_LEN-1:0]  prs1,
    output logic [PRF_ADDR_LEN-1:0]  prs2,
    output logic [PRF_ADDR_LEN-1:0]  stale_prd,

    input  logic                     ren_br_valid,
    input  logic [BR_TAG_LEN-1:0]    ren_br_tag,
    input  logic                     brupdate_mispredict,
    input  logic [BR_TAG_LEN-1:0]    brupdate_tag,

    input  logic                     com_en,
    input  logic [ARF_ADDR_LEN-1:0]  com_ldst,
    input  logic [PRF_ADDR_LEN-1:0]  com_pdst,
    input  logic                     rollback
);

    logic [PRF_ADDR_LEN-1:0] spec_rat [AREG_NUM-1:0];
    logic [PRF_ADDR_LEN-1:0] comm_rat [AREG_NUM-1:0];    
    logic [PRF_ADDR_LEN-1:0] snapshots [MAX_BR-1:0][AREG_NUM-1:0];

    // Next-state variable for the speculative RAT
    logic [PRF_ADDR_LEN-1:0] next_spec_rat [AREG_NUM-1:0];

    assign prs1      = spec_rat[lrs1];
    assign prs2      = spec_rat[lrs2];
    assign stale_prd = spec_rat[rd];

    always_comb begin
        next_spec_rat = spec_rat;

        if (!rename_stall && rd_valid && (rd != '0)) begin
            next_spec_rat[rd] = new_prd;
        end
    end

    always_ff @(posedge clk) begin
        if(rst) begin
            for(int i = 0; i < AREG_NUM; i++) begin
                spec_rat[i] <= i[PRF_ADDR_LEN-1:0];
                comm_rat[i] <= i[PRF_ADDR_LEN-1:0];
            end
        end else begin
            if (com_en && (com_ldst != 0)) begin
                comm_rat[com_ldst] <= com_pdst;
            end

            if (rollback) begin
                spec_rat <= comm_rat; 
            end else if (brupdate_mispredict) begin
                spec_rat <= snapshots[brupdate_tag]; 
            end else if(!rename_stall) begin 
                spec_rat <= next_spec_rat; 

                if (ren_br_valid) begin
                    snapshots[ren_br_tag] <= next_spec_rat; 
                end   
            end
        end 
    end
endmodule