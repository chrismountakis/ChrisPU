import constants::*;

// Instruction cache: set associative, pseudo-LRU, blocking. A hit takes two cycles
//   F0  fetch presents f0_addr, the tags, valid bits and data of every way are read
//   F1  the tags are compared, the hit bits and every way's data are registered
//   F2  f2_hit and f2_data are valid, the way is picked here
module icache #(
    parameter int SETS       = ICACHE_SETS,
    parameter int WAYS       = ICACHE_WAYS,
    parameter int LINE_BYTES = ICACHE_LINE_BYTES
) (
    input  logic clk,
    input  logic rst,

    // Fetch
    input  logic                        f0_valid,
    input  logic [ADDR_LEN-1:0]         f0_addr,
    input  logic                        f1_kill,
    input  logic                        f2_en,
    output logic                        f2_hit,
    output logic [FETCH_PORT_WIDTH-1:0] f2_data,

    // Line refill, one beat per fetch word
    output logic                        mem_req_valid,
    input  logic                        mem_req_ready,
    output logic [ADDR_LEN-1:0]         mem_req_addr,   // line aligned
    input  logic                        mem_resp_valid,
    input  logic [FETCH_PORT_WIDTH-1:0] mem_resp_data,
    input  logic                        mem_resp_last
);

    if (WAYS < 2 || (WAYS & (WAYS - 1)) != 0) begin : g_ways_check
        $error("icache: WAYS must be a power of two, at least 2");
    end

    localparam WAY_W  = $clog2(WAYS);
    localparam OFF_W  = $clog2(LINE_BYTES);
    localparam BEATS  = LINE_BYTES / FETCH_BYTES;
    localparam BEAT_W = $clog2(BEATS);
    localparam IDX_W  = $clog2(SETS);
    localparam TAG_W  = ADDR_LEN - IDX_W - OFF_W;

    typedef struct packed {
        logic [TAG_W-1:0]       tag;
        logic [IDX_W-1:0]       set;
        logic [BEAT_W-1:0]      word;     // which fetch word of the line
        logic [FETCH_OFF_W-1:0] offset;
    } ic_addr_t;

    // The line being refilled
    typedef struct packed {
        logic [IDX_W-1:0] set;
        logic [WAY_W-1:0] way;
        logic [TAG_W-1:0] tag;
    } fill_t;

    typedef enum logic [2:0] {
        INIT,
        IDLE,
        REQ,
        FILL,
        DONE
    } state_e;

    state_e            state, next_state;
    fill_t             fill, next_fill;
    logic [BEAT_W-1:0] beat, next_beat;
    logic [IDX_W-1:0]  init_set, next_init_set;
    logic              init_wr, data_wr, tag_wr;

    assign init_wr = (state == INIT);
    assign data_wr = (state == FILL) && mem_resp_valid;
    assign tag_wr  = (state == FILL) && mem_resp_valid && mem_resp_last;

    // F0: read tag, valid bit and data of every way. Refills and the sweep write them
    logic                        f1_valid;
    ic_addr_t                    f0, f1_addr;
    logic [FETCH_PORT_WIDTH-1:0] f1_data       [WAYS];
    logic [TAG_W-1:0]            f1_tag        [WAYS];
    logic                        f1_line_valid [WAYS];   // stored with the tag, so it comes out of the same block RAM

    assign f0 = ic_addr_t'(f0_addr);

    for (genvar w = 0; w < WAYS; w++) begin : g_way
        logic [FETCH_PORT_WIDTH-1:0] data_mem  [SETS*BEATS];
        logic [TAG_W:0]              tag_mem   [SETS];   // {valid, tag}
        logic [TAG_W:0]              f1_tag_v;
        logic                        tag_we;
        logic [IDX_W-1:0]            tag_waddr;
        logic [TAG_W:0]              tag_wdata;

        // The sweep clears the line, a finished refill sets it
        assign tag_we    = init_wr || (tag_wr && fill.way == WAY_W'(w));
        assign tag_waddr = init_wr ? init_set : fill.set;
        assign tag_wdata = init_wr ? '0 : {1'b1, fill.tag};

        always_ff @(posedge clk) begin
            f1_data[w] <= data_mem[{f0.set, f0.word}];
            f1_tag_v   <= tag_mem[f0.set];

            if (data_wr && fill.way == WAY_W'(w)) data_mem[{fill.set, beat}] <= mem_resp_data;
            if (tag_we)                           tag_mem[tag_waddr]         <= tag_wdata;
        end

        assign f1_tag[w]        = f1_tag_v[TAG_W-1:0];
        assign f1_line_valid[w] = f1_tag_v[TAG_W];
    end

    always_ff @(posedge clk) begin
        f1_valid <= f0_valid && !rst;
        f1_addr  <= f0;
    end

    // F1: tag compare, nothing hits while a refill runs
    logic [WAYS-1:0]  f1_hit_way;
    logic [WAY_W-1:0] f1_hit_idx;

    always_comb begin
        f1_hit_idx = '0;
        for (int w = 0; w < WAYS; w++) begin
            f1_hit_way[w] = (state == IDLE) && f1_line_valid[w] && f1_tag[w] == f1_addr.tag;
            f1_hit_idx   |= WAY_W'(w) & {WAY_W{f1_hit_way[w]}};
        end
    end

    // F2: every way's data is registered, the way is picked after the register
    logic [WAYS-1:0]             f2_hit_way;
    logic [FETCH_PORT_WIDTH-1:0] f2_way_data [WAYS];

    always_ff @(posedge clk) begin
        if (f2_en) begin
            f2_hit_way <= f1_hit_way;
            for (int w = 0; w < WAYS; w++)
                f2_way_data[w] <= f1_data[w];
        end
    end

    always_comb begin
        f2_hit  = |f2_hit_way;
        f2_data = '0;
        for (int w = 0; w < WAYS; w++)
            f2_data |= f2_way_data[w] & {FETCH_PORT_WIDTH{f2_hit_way[w]}};
    end

    // Pseudo-LRU: the bits of every set. The sweep clears them, a hit or a fill marks its way as used.
    // The set is the one of the packet in F1, or the one being filled in DONE
    logic [WAYS-1:1]  plru_bits [SETS];
    logic [WAYS-1:1]  plru_next;
    logic [WAY_W-1:0] plru_way, plru_used;
    logic [IDX_W-1:0] plru_set;
    logic             plru_wr;

    assign plru_set  = (state == DONE) ? fill.set : f1_addr.set;
    assign plru_used = (state == DONE) ? fill.way : f1_hit_idx;
    assign plru_wr   = (state == DONE) || (|f1_hit_way && f1_valid && !f1_kill);

    plru #(.WAYS(WAYS)) plru_inst (
        .tree       (plru_bits[plru_set]),
        .used_way   (plru_used),
        .next_tree  (plru_next),
        .victim_way (plru_way)
    );

    always_ff @(posedge clk) begin
        if (init_wr)      plru_bits[init_set] <= '0;
        else if (plru_wr) plru_bits[plru_set] <= plru_next;
    end

    // Victim: the first empty way, else the pseudo-LRU way
    logic [WAY_W-1:0] victim;
    logic             start_refill;

    always_comb begin
        victim = plru_way;
        for (int w = WAYS - 1; w >= 0; w--)
            if (!f1_line_valid[w])
                victim = WAY_W'(w);
    end

    assign start_refill = (state == IDLE) && f1_valid && !f1_kill && !(|f1_hit_way);

    // Refill control
    always_comb begin
        next_state    = state;
        next_fill     = fill;
        next_beat     = beat;
        next_init_set = init_set;

        case (state)
            INIT: begin
                next_init_set = init_set + IDX_W'(1);
                if (init_set == IDX_W'(SETS - 1)) next_state = IDLE;
            end
            IDLE: if (start_refill) begin
                next_fill  = '{set: f1_addr.set, way: victim, tag: f1_addr.tag};
                next_beat  = '0;
                next_state = REQ;
            end
            REQ: if (mem_req_ready) next_state = FILL;
            FILL: begin
                if (mem_resp_valid) next_beat  = beat + BEAT_W'(1);
                if (tag_wr)         next_state = DONE;
            end
            DONE:    next_state = IDLE;
            default: next_state = IDLE;
        endcase
    end

    assign mem_req_valid = (state == REQ);
    assign mem_req_addr  = {fill.tag, fill.set, OFF_W'(0)};

    always_ff @(posedge clk) begin
        if (rst) begin
            state    <= INIT;
            init_set <= '0;
        end else begin
            state    <= next_state;
            init_set <= next_init_set;
            fill     <= next_fill;
            beat     <= next_beat;
        end
    end
endmodule
