import constants::*;

// Physical register file 
// one LUTRAM bank per write port, 
// Live value table records which bank last wrote each preg
// Same-cycle writes and ALU results are forwarded
module prf (
    input  logic clk,

    // Read Ports
    input  logic [PRF_READ_PORTS-1:0][PRF_ADDR_LEN-1:0] rd_addr,
    output logic [PRF_READ_PORTS-1:0][DATA_LEN-1:0]     rd_data,

    // EXE bypass
    input  logic [INT_ISSUE_PORTS-1:0]                   byp_valid,
    input  logic [INT_ISSUE_PORTS-1:0][PRF_ADDR_LEN-1:0] byp_prd,
    input  logic [INT_ISSUE_PORTS-1:0][DATA_LEN-1:0]     byp_data,

    // Write Ports (CDB)
    input  logic [NUM_WB_PORTS-1:0]                   wen,
    input  logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] wr_addr,
    input  logic [NUM_WB_PORTS-1:0][DATA_LEN-1:0]     wr_data
);

    localparam LVT_W = $clog2(NUM_WB_PORTS);

    // Every bank value at every read address
    logic [NUM_WB_PORTS-1:0][PRF_READ_PORTS-1:0][DATA_LEN-1:0] bank_rd;

    for (genvar b = 0; b < NUM_WB_PORTS; b++) begin : g_bank
        logic [DATA_LEN-1:0] mem [PREG_NUM-1:0];

        initial begin
            for (int i = 0; i < PREG_NUM; i++)
                mem[i] = '0;
        end

        // Port B writes to bank B
        always_ff @(posedge clk) begin
            if (wen[b] && (wr_addr[b] != '0))
                mem[wr_addr[b]] <= wr_data[b];
        end

        // One read per read port: synthesis replicates the LUTRAM
        for (genvar r = 0; r < PRF_READ_PORTS; r++) begin : g_rd
            assign bank_rd[b][r] = mem[rd_addr[r]];
        end
    end

    // Live Value Table
    logic [LVT_W-1:0] lvt [PREG_NUM-1:0];

    initial begin
        for (int i = 0; i < PREG_NUM; i++)
            lvt[i] = '0;
    end

    always_ff @(posedge clk) begin
        for (int b = 0; b < NUM_WB_PORTS; b++) begin
            if (wen[b] && (wr_addr[b] != '0))
                lvt[wr_addr[b]] <= LVT_W'(b);
        end
    end

    // Forwarding of same-cycle writes
    always_comb begin
        for (int r = 0; r < PRF_READ_PORTS; r++) begin
            logic [DATA_LEN-1:0] fwd_data;
            logic                fwd_hit;
            logic [LVT_W-1:0]    live_bank;

            fwd_data = '0;
            fwd_hit  = 1'b0;
            live_bank = lvt[rd_addr[r]];

            for (int b = 0; b < NUM_WB_PORTS; b++) begin
                if (wen[b] && (wr_addr[b] == rd_addr[r])) begin
                    fwd_data |= wr_data[b];
                    fwd_hit   = 1'b1;
                end
            end

            for (int b = 0; b < INT_ISSUE_PORTS; b++) begin
                if (byp_valid[b] && (byp_prd[b] == rd_addr[r])) begin
                    fwd_data |= byp_data[b];
                    fwd_hit   = 1'b1;
                end
            end

            if (rd_addr[r] == '0)
                rd_data[r] = '0;
            else if (fwd_hit)
                rd_data[r] = fwd_data;
            else
                rd_data[r] = bank_rd[live_bank][r];
        end
    end
endmodule
