import constants::*;

module agu (
    input  logic [DATA_LEN-1:0] port_a,
    input  logic [DATA_LEN-1:0] port_b,

    output logic [DATA_LEN-1:0] result
);

    assign result = port_a + port_b;
endmodule
