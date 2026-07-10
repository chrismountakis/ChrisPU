import constants::*;

module alu (
    input  logic [DATA_LEN-1:0] port_a,     
    input  logic [DATA_LEN-1:0] port_b,     
    input  uop_type             uop,

    output logic [DATA_LEN-1:0] alu_result,   
    output logic                branch_taken  
);

    always_comb begin
        alu_result   = {DATA_LEN{1'b0}};
        branch_taken = 1'b0;

        case(uop)
            
            ADD:  alu_result = port_a + port_b;
            SUB:  alu_result = port_a - port_b;
            AND:  alu_result = port_a & port_b;
            OR:   alu_result = port_a | port_b;
            XOR:  alu_result = port_a ^ port_b;
            SLL:  alu_result = port_a <<  port_b[4:0];
            SRL:  alu_result = port_a >>  port_b[4:0];
            SRA:  alu_result = $signed(port_a) >>> port_b[4:0];
            
            SLT:  alu_result = ($signed(port_a) < $signed(port_b)) ? 32'b1 : 32'b0;
            SLTU: alu_result = (port_a < port_b) ? 32'b1 : 32'b0;
            
            BEQ:  branch_taken = (port_a == port_b);
            BNE:  branch_taken = (port_a != port_b);
            BLT:  branch_taken = ($signed(port_a) < $signed(port_b));
            BGE:  branch_taken = ($signed(port_a) >= $signed(port_b));
            BLTU: branch_taken = (port_a < port_b);
            BGEU: branch_taken = (port_a >= port_b);

            
            JAL, JALR: begin
                branch_taken = 1'b1;
                alu_result   = port_a + port_b;
            end

            default: begin
                alu_result   = {DATA_LEN{1'b0}};
                branch_taken = 1'b0;
            end
        endcase
    end

endmodule