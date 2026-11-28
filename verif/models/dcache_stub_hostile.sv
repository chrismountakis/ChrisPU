import constants::*;

// HARNESS-ONLY hostile D-cache stand-in (not part of the project RTL).
// Same word memory as dcache_stub, but loads can also miss (response a few cycles later),
// be NACKed (retry on a hint), and the request port is sometimes not ready.
// Knobs (plusargs): +HIT_PCT=60 +MISS_PCT=25 (rest are NACKs) +LAT_MAX=8 +RDY_LOW_PCT=6 +HINT_PCT=12 +SEED=1
// Stores behave exactly like the plain stub (always ready, written on acceptance, acked in S1).
module dcache_stub (
    input  logic clk,

    input  logic                ld_req_valid,
    output logic                ld_req_ready,
    input  logic [ADDR_LEN-1:0] ld_req_addr,
    input  logic [1:0]          ld_req_size,
    input  logic                ld_req_signed,
    input  logic [5:0]          ld_req_id,
    input  logic                ld_s1_kill,

    output logic               ld_s1_valid,
    output logic [5:0]         ld_s1_id,
    output logic               ld_s1_hit,
    output logic               ld_s1_miss,
    output logic               ld_s1_nack,
    output logic               ld_resp_valid,
    output logic [5:0]         ld_resp_id,
    output logic [DATA_LEN-1:0] ld_resp_data,
    output logic               ld_resp_err,

    input  logic                  st_req_valid,
    output logic                  st_req_ready,
    input  logic [ADDR_LEN-1:0]   st_req_addr,
    input  logic [1:0]            st_req_size,
    input  logic [DATA_LEN-1:0]   st_req_wdata,
    input  logic [STQ_ADDR_W-1:0] st_req_id,

    output logic                  st_s1_valid,
    output logic [STQ_ADDR_W-1:0] st_s1_id,
    output logic                  st_s1_ack,
    output logic                  st_s1_nack,
    output logic                  st_s1_pending,

    // Retry hints (the plain stub's users tie these to 0)
    output logic dc_refill_done_valid,
    output logic dc_mshr_free
);

    localparam BYTES_PER_WORD = DATA_LEN / 8;
    localparam BYTE_OFF_W     = $clog2(BYTES_PER_WORD);
    localparam NPEND          = 4;

    int hit_pct, miss_pct, lat_max, rdy_low_pct, hint_pct;
    logic [31:0] rng;

    // statistics, read by the test
    int n_req = 0, n_hit = 0, n_miss = 0, n_nack = 0, n_nack_full = 0, n_miss_resp = 0, n_killed_s1 = 0, n_notready = 0;

    initial begin
        int seed;
        hit_pct = 60; miss_pct = 25; lat_max = 8; rdy_low_pct = 6; hint_pct = 12; seed = 1;
        void'($value$plusargs("HIT_PCT=%d", hit_pct));
        void'($value$plusargs("MISS_PCT=%d", miss_pct));
        void'($value$plusargs("LAT_MAX=%d", lat_max));
        void'($value$plusargs("RDY_LOW_PCT=%d", rdy_low_pct));
        void'($value$plusargs("HINT_PCT=%d", hint_pct));
        void'($value$plusargs("SEED=%d", seed));
        rng = 32'h9E3779B9 ^ (32'(seed) * 32'h85EBCA6B);
        if (rng == 0) rng = 32'h1;
    end

    function automatic logic [31:0] xorshift(input logic [31:0] x);
        logic [31:0] y;
        y = x;
        y = y ^ (y << 13);
        y = y ^ (y >> 17);
        y = y ^ (y << 5);
        return y;
    endfunction

    always_ff @(posedge clk) rng <= xorshift(rng);

    logic [DATA_LEN-1:0] mem [DMEM_WORDS-1:0];
    initial begin
        for (int i = 0; i < DMEM_WORDS; i++) mem[i] = '0;
`ifdef RVFI
        // verification only: the program image holds the data section
        begin
            string f;
            if ($value$plusargs("dmem=%s", f)) $readmemh(f, mem);
        end
`endif
    end

    assign st_req_ready = 1'b1;
    // Back-pressure on loads: sometimes not ready
    assign ld_req_ready = (int'(rng[15:8] % 100) >= rdy_low_pct);

    // ---------------- stores: same as the plain stub ----------------
    logic [DMEM_ADDR_W-1:0]    st_word;
    logic [BYTE_OFF_W-1:0]     st_off;
    logic [BYTES_PER_WORD-1:0] st_be;
    logic [DATA_LEN-1:0]       st_data;

    always_comb begin
        st_word = st_req_addr[BYTE_OFF_W +: DMEM_ADDR_W];
        st_off  = st_req_addr[BYTE_OFF_W-1:0];
        case (st_req_size)
            2'd0:    st_be = BYTES_PER_WORD'(4'b0001) << st_off;
            2'd1:    st_be = BYTES_PER_WORD'(4'b0011) << st_off;
            default: st_be = '1;
        endcase
        st_data = st_req_wdata << (st_off * 8);
    end

    always_ff @(posedge clk) begin
        if (st_req_valid) begin
            for (int b = 0; b < BYTES_PER_WORD; b++) begin
                if (st_be[b]) mem[st_word][b*8 +: 8] <= st_data[b*8 +: 8];
            end
        end
    end

    always_ff @(posedge clk) begin
        st_s1_valid <= st_req_valid;
        st_s1_id    <= st_req_id;
    end

    assign st_s1_ack     = st_s1_valid;
    assign st_s1_nack    = 1'b0;
    assign st_s1_pending = 1'b0;

    // ---------------- loads ----------------
    logic                  s1_q;
    logic [5:0]            s1_id_q;
    logic [BYTE_OFF_W-1:0] s1_off_q;
    logic [1:0]            s1_size_q;
    logic                  s1_signed_q;
    logic [DATA_LEN-1:0]   s1_word_q;
    logic [31:0]           s1_rnd_q;

    always_ff @(posedge clk) begin
        s1_q        <= ld_req_valid && ld_req_ready;
        s1_id_q     <= ld_req_id;
        s1_off_q    <= ld_req_addr[BYTE_OFF_W-1:0];
        s1_size_q   <= ld_req_size;
        s1_signed_q <= ld_req_signed;
        s1_word_q   <= mem[ld_req_addr[BYTE_OFF_W +: DMEM_ADDR_W]];
        s1_rnd_q    <= rng;
    end

    function automatic logic [DATA_LEN-1:0] align_ext(
        input logic [DATA_LEN-1:0] word, input logic [BYTE_OFF_W-1:0] off,
        input logic [1:0] size, input logic sgn);
        logic [DATA_LEN-1:0] sh;
        sh = word >> (off * 8);
        case (size)
            2'd0:    return sgn ? {{(DATA_LEN-8){sh[7]}},   sh[7:0]}  : {{(DATA_LEN-8){1'b0}},  sh[7:0]};
            2'd1:    return sgn ? {{(DATA_LEN-16){sh[15]}}, sh[15:0]} : {{(DATA_LEN-16){1'b0}}, sh[15:0]};
            default: return sh;
        endcase
    endfunction

    // pending misses
    logic [NPEND-1:0]           pend_valid;
    logic [5:0]                 pend_id     [NPEND];
    logic [DATA_LEN-1:0]        pend_word   [NPEND];
    logic [BYTE_OFF_W-1:0]      pend_off    [NPEND];
    logic [1:0]                 pend_size   [NPEND];
    logic                       pend_signed [NPEND];
    int                         pend_timer  [NPEND];

    logic s1_ok, slot_free, want_miss, is_hit, is_miss, is_nack;
    int   rpct;
    always_comb begin
        rpct      = int'(s1_rnd_q[23:16] % 100);
        s1_ok     = s1_q && !ld_s1_kill;                 // a kill in the S1 cycle cancels everything
        slot_free = !(&pend_valid);
        want_miss = (rpct >= hit_pct) && (rpct < hit_pct + miss_pct);
        is_miss   = s1_ok && want_miss && slot_free;
        is_nack   = s1_ok && ((rpct >= hit_pct + miss_pct) || (want_miss && !slot_free));
        is_hit    = s1_ok && !is_miss && !is_nack;
    end

    // a finished miss answers on the shared response port when no hit is using it
    logic            fire;
    int              fire_idx;
    always_comb begin
        fire     = 1'b0;
        fire_idx = 0;
        for (int i = NPEND-1; i >= 0; i--) begin
            if (pend_valid[i] && pend_timer[i] == 0) begin fire = !is_hit; fire_idx = i; end
        end
        if (is_hit) fire = 1'b0;
    end

    int free_idx;
    always_comb begin
        free_idx = 0;
        for (int i = NPEND-1; i >= 0; i--) if (!pend_valid[i]) free_idx = i;
    end

    always_ff @(posedge clk) begin
        for (int i = 0; i < NPEND; i++) begin
            if (pend_valid[i] && pend_timer[i] > 0) pend_timer[i] <= pend_timer[i] - 1;
        end
        if (fire) pend_valid[fire_idx] <= 1'b0;
        if (is_miss) begin
            pend_valid[free_idx]  <= 1'b1;
            pend_id[free_idx]     <= s1_id_q;
            pend_word[free_idx]   <= s1_word_q;
            pend_off[free_idx]    <= s1_off_q;
            pend_size[free_idx]   <= s1_size_q;
            pend_signed[free_idx] <= s1_signed_q;
            pend_timer[free_idx]  <= 2 + int'(s1_rnd_q[31:24] % lat_max);
        end
    end

    initial pend_valid = '0;

    assign ld_s1_valid = s1_ok;
    assign ld_s1_id    = s1_id_q;
    assign ld_s1_hit   = is_hit;
    assign ld_s1_miss  = is_miss;
    assign ld_s1_nack  = is_nack;

    assign ld_resp_valid = is_hit || fire;
    assign ld_resp_id    = is_hit ? s1_id_q : pend_id[fire_idx];
    assign ld_resp_data  = is_hit ? align_ext(s1_word_q, s1_off_q, s1_size_q, s1_signed_q)
                                  : align_ext(pend_word[fire_idx], pend_off[fire_idx], pend_size[fire_idx], pend_signed[fire_idx]);
    assign ld_resp_err   = 1'b0;

    // Retry hints: one when a miss is answered, plus random spurious ones
    assign dc_refill_done_valid = fire;
    assign dc_mshr_free         = (int'(rng[7:0] % 100) < hint_pct) && 1'b1;

    always_ff @(posedge clk) begin
        if (s1_q) begin
            n_req <= n_req + 1;
            if (ld_s1_kill) n_killed_s1 <= n_killed_s1 + 1;
        end
        if (ld_req_valid && !ld_req_ready) n_notready <= n_notready + 1;
        if (is_hit)  n_hit  <= n_hit + 1;
        if (is_miss) n_miss <= n_miss + 1;
        if (is_nack) n_nack <= n_nack + 1;
        if (is_nack && want_miss && !slot_free) n_nack_full <= n_nack_full + 1;
        if (fire)    n_miss_resp <= n_miss_resp + 1;
    end

endmodule
