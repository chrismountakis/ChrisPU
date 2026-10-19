import constants::*;

// Integer ALU 
module alu (
    input  logic [DATA_LEN-1:0] port_a,
    input  logic [DATA_LEN-1:0] port_b,
    input  uop_code_t           uop,

    output logic [DATA_LEN-1:0] alu_result,
    output logic                branch_taken
);

    always_comb begin
        alu_result   = '0;
        branch_taken = 1'b0;

        case (uop)
            ADD:  alu_result = port_a + port_b;
            SUB:  alu_result = port_a - port_b;
            AND:  alu_result = port_a & port_b;
            OR:   alu_result = port_a | port_b;
            XOR:  alu_result = port_a ^ port_b;
            SLL:  alu_result = port_a << port_b[4:0];
            SRL:  alu_result = port_a >> port_b[4:0];
            SRA:  alu_result = $signed(port_a) >>> port_b[4:0];
            SLT:  alu_result = DATA_LEN'($signed(port_a) < $signed(port_b));
            SLTU: alu_result = DATA_LEN'(port_a < port_b);

            BEQ:  branch_taken = (port_a == port_b);
            BNE:  branch_taken = (port_a != port_b);
            BLT:  branch_taken = ($signed(port_a) <  $signed(port_b));
            BGE:  branch_taken = ($signed(port_a) >= $signed(port_b));
            BLTU: branch_taken = (port_a <  port_b);
            BGEU: branch_taken = (port_a >= port_b);

            JAL, JALR: begin
                branch_taken = 1'b1;
                alu_result   = port_a + port_b;   // JALR target, JAL -> predecode
            end

            default: ;
        endcase
    end
endmodule
