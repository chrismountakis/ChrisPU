`ifdef SVA
// ChrisPU SystemVerilog assertions, attached with `bind` (the RTL is not edited).
//
// Enabled with +define+SVA and verilator --assert. Every simulation and regression run checks them;
// a failing assertion stops the run and is reported as ASSERTION by the regression runner.
//
// Style: concurrent SVA with inline clocking, restricted to what Verilator 5.046 supports:
//   |-> |=>  $past  $rose  $stable  $countones  disable iff  cover property
// NOT usable with Verilator here: ## delays inside implications, [*n] repetition, ##[m:n] ranges,
// sequence covers. Stock Yosys cannot read concurrent SVA at all, so these checkers run in
// simulation; the formal flow (riscv-formal) uses its own checks.
//
// Each group has `cover property` lines for the antecedents: a property whose antecedent is never
// true passes vacuously, so the cover counts are reported (make cov-report) and a zero is a finding.
import constants::*;

// =========================================================================================
// Free list: physical-register allocation. A wrong bit here silently corrupts registers.
// =========================================================================================
module free_list_sva (
    input logic clk,
    input logic rst,
    input logic [PREG_NUM-1:0]                       free_vector,
    input logic [PREG_NUM-1:0]                       com_free,
    input logic [ISSUE_WIDTH-1:0]                    prealloc_valid,
    input logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0]  prealloc_preg,
    input logic [ISSUE_WIDTH-1:0]                    com_en_q,
    input logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0]  com_stale_q,
    input logic                                      rollback
);
    // p0 is x0's register: it is never free and never handed out
    a_p0_never_free: assert property (@(posedge clk) disable iff (rst)
        !free_vector[0] && !com_free[0]);

    for (genvar w = 0; w < ISSUE_WIDTH; w++) begin : g_w
        // a preallocated register has been taken out of the free vector and is not p0
        a_prealloc_taken: assert property (@(posedge clk) disable iff (rst)
            prealloc_valid[w] |-> (!free_vector[prealloc_preg[w]] && prealloc_preg[w] != '0));

        // the register being freed at commit is not already free: no double free
        a_no_double_free: assert property (@(posedge clk) disable iff (rst)
            (com_en_q[w] && com_stale_q[w] != '0) |-> !free_vector[com_stale_q[w]]);

        // a freed register is not simultaneously preallocated
        a_free_not_prealloc: assert property (@(posedge clk) disable iff (rst)
            (com_en_q[w] && com_stale_q[w] != '0 && prealloc_valid[w]) |-> (prealloc_preg[w] != com_stale_q[w]));

        c_prealloc:  cover property (@(posedge clk) disable iff (rst) prealloc_valid[w]);
        c_free_lane: cover property (@(posedge clk) disable iff (rst) com_en_q[w] && com_stale_q[w] != '0);
    end

    // the two preallocation slots never hold the same register: no double allocation
    a_no_double_alloc: assert property (@(posedge clk) disable iff (rst)
        (prealloc_valid[0] && prealloc_valid[1]) |-> (prealloc_preg[0] != prealloc_preg[1]));

    // conservation: committed state always has exactly PREG_NUM-AREG_NUM free registers
    a_com_free_count: assert property (@(posedge clk) disable iff (rst)
        $countones(com_free) == (PREG_NUM - AREG_NUM));

    c_both_prealloc: cover property (@(posedge clk) disable iff (rst) prealloc_valid[0] && prealloc_valid[1]);
    c_rollback:      cover property (@(posedge clk) disable iff (rst) rollback);
endmodule
bind free_list free_list_sva u_free_list_sva (.*);

// =========================================================================================
// RAT: logical -> physical map (speculative, committed, one snapshot per branch tag)
// =========================================================================================
module rat_sva (
    input logic clk,
    input logic rst,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] spec_rat,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] com_rat,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] snapshots [MAX_BR-1:0],
    input brupdate_t                             brupdate,
    input logic                                  rollback
);
    a_x0_is_p0: assert property (@(posedge clk) disable iff (rst)
        spec_rat[0] == '0 && com_rat[0] == '0);

    // two logical registers never share a physical register (speculative or committed)
    logic dup_spec, dup_com;
    always_comb begin
        dup_spec = 1'b0;
        dup_com  = 1'b0;
        for (int i = 0; i < AREG_NUM; i++)
            for (int j = i + 1; j < AREG_NUM; j++) begin
                if (spec_rat[i] == spec_rat[j]) dup_spec = 1'b1;
                if (com_rat[i]  == com_rat[j])  dup_com  = 1'b1;
            end
    end
    a_spec_injective: assert property (@(posedge clk) disable iff (rst) !dup_spec);
    a_com_injective:  assert property (@(posedge clk) disable iff (rst) !dup_com);

    // after a mispredict the speculative map is exactly the branch's snapshot
    logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] snap_q;
    always_ff @(posedge clk) snap_q <= snapshots[brupdate.tag];
    a_mispredict_restores: assert property (@(posedge clk) disable iff (rst)
        (brupdate.mispredict && !rollback) |=> (spec_rat == snap_q));

    c_mispredict: cover property (@(posedge clk) disable iff (rst) brupdate.mispredict && !rollback);
    c_rollback:   cover property (@(posedge clk) disable iff (rst) rollback);
endmodule
bind rat rat_sva u_rat_sva (.*);

// =========================================================================================
// Register accounting across RAT and free list (bound at rename_unit, which owns both)
// every physical register is either architecturally mapped or free, never both, never neither
// =========================================================================================
module rename_acct_sva (
    input logic clk,
    input logic rst,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] com_rat,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] spec_rat,
    input logic [PREG_NUM-1:0]                   com_free,
    input logic [PREG_NUM-1:0]                   free_vector
);
    logic [PREG_NUM-1:0] com_mapped, spec_mapped, com_mapped_q;
    always_comb begin
        com_mapped  = '0;
        spec_mapped = '0;
        for (int i = 0; i < AREG_NUM; i++) begin
            com_mapped[com_rat[i]]   = 1'b1;
            spec_mapped[spec_rat[i]] = 1'b1;
        end
    end
    always_ff @(posedge clk) com_mapped_q <= com_mapped;

    // com_free is updated from the delayed commit (com_en_q), so it lags com_rat by one cycle:
    // com_free(t) matches com_rat(t-1)
    a_com_partition: assert property (@(posedge clk) disable iff (rst)
        $past(!rst) |-> (((com_mapped_q & com_free) == '0) && ((com_mapped_q | com_free) == '1)));

    // a register the speculative RAT points at is never in the speculative free vector
    a_spec_not_free: assert property (@(posedge clk) disable iff (rst)
        (spec_mapped & free_vector) == '0);
endmodule
bind rename_unit rename_acct_sva u_acct_sva (
    .clk(clk), .rst(rst),
    .com_rat(rat_inst.com_rat), .spec_rat(rat_inst.spec_rat),
    .com_free(free_list_inst.com_free), .free_vector(free_list_inst.free_vector));

// =========================================================================================
// Branch tags
// =========================================================================================
module branch_mask_sva (
    input logic clk,
    input logic rst,
    input logic [MAX_BR-1:0]     tags_in_use,
    input logic [BR_TAG_LEN-1:0] br_tag,
    input logic                  br_tag_full,
    input brupdate_t             brupdate,
    input logic                  rollback
);
    // a tag that is offered is free; "full" means every tag is in use
    a_offered_tag_free: assert property (@(posedge clk) disable iff (rst)
        !br_tag_full |-> !tags_in_use[br_tag]);
    a_full_all_used: assert property (@(posedge clk) disable iff (rst)
        br_tag_full |-> (&tags_in_use));

    // a mispredict keeps only the tags older than the branch
    a_mispredict_masks: assert property (@(posedge clk) disable iff (rst)
        (brupdate.mispredict && !rollback) |=> (tags_in_use == $past(brupdate.br_mask)));

    // a correctly predicted branch gives its tag back
    a_resolve_frees: assert property (@(posedge clk) disable iff (rst)
        (brupdate.valid && !brupdate.mispredict && !rollback) |=> !tags_in_use[$past(brupdate.tag)]);

    c_full:       cover property (@(posedge clk) disable iff (rst) br_tag_full);
    c_resolve:    cover property (@(posedge clk) disable iff (rst) brupdate.valid && !brupdate.mispredict);
    c_mispredict: cover property (@(posedge clk) disable iff (rst) brupdate.mispredict);
endmodule
bind branch_mask_gen branch_mask_sva u_br_sva (.*);

// =========================================================================================
// Busy table
// =========================================================================================
module busy_sva (input logic clk, input logic rst, input logic [PREG_NUM-1:0] busy);
    a_p0_never_busy: assert property (@(posedge clk) disable iff (rst) !busy[0]);
endmodule
bind busy_table busy_sva u_busy_sva (.*);

// =========================================================================================
// ROB
// =========================================================================================
module rob_sva (
    input logic clk,
    input logic rst,
    input logic [ROB_ADDR_W-1:0]  rob_head,
    input logic [ROB_ADDR_W-1:0]  rob_tail,
    input logic [ROB_ADDR_W:0]    rob_count,
    input logic [ROB_ADDR_W:0]    rob_free,
    input logic [ISSUE_WIDTH-1:0] enq_fire,
    input logic [ISSUE_WIDTH-1:0] com_valid,
    input logic                   head_halt,
    input logic                   flush,
    input logic                   rollback,
    input brupdate_t              brupdate
);
    // occupancy is within range and consistent with the pointers
    a_count_range: assert property (@(posedge clk) disable iff (rst) rob_count <= ROB_SIZE);
    a_count_ptrs:  assert property (@(posedge clk) disable iff (rst)
        rob_count[ROB_ADDR_W-1:0] == ROB_ADDR_W'(rob_tail - rob_head));

    // commit is in order and stops at a halt
    a_commit_in_order: assert property (@(posedge clk) disable iff (rst) com_valid[1] |-> com_valid[0]);
    a_halt_blocks:     assert property (@(posedge clk) disable iff (rst) head_halt |-> !com_valid[0]);

    // never enqueue more than the free slots
    a_no_overflow: assert property (@(posedge clk) disable iff (rst)
        $countones(enq_fire) <= rob_free);

    // a mispredict truncates the tail to just after the branch
    a_mispredict_tail: assert property (@(posedge clk) disable iff (rst)
        (brupdate.mispredict && !rollback && !flush) |=> (rob_tail == ROB_ADDR_W'($past(brupdate.rob_idx) + 1'b1)));

    c_full:       cover property (@(posedge clk) disable iff (rst) rob_count == ROB_SIZE);
    c_dual_commit: cover property (@(posedge clk) disable iff (rst) com_valid == 2'b11);
    c_mispredict: cover property (@(posedge clk) disable iff (rst) brupdate.mispredict && !rollback);
    c_commit_and_mispredict: cover property (@(posedge clk) disable iff (rst)
        brupdate.mispredict && !rollback && (|com_valid));
endmodule
bind rob rob_sva u_rob_sva (.*);

// =========================================================================================
// Decode/rename queue
// =========================================================================================
module decq_sva (
    input logic clk,
    input logic rst,
    input logic [$clog2(DEC_Q_SIZE+1)-1:0] count,
    input logic [$clog2(DEC_Q_SIZE)-1:0]   head,
    input logic [$clog2(DEC_Q_SIZE)-1:0]   tail,
    input logic                            q_ready,
    input logic [ISSUE_CNT_W-1:0]          ren_ready_count
);
    a_count_range: assert property (@(posedge clk) disable iff (rst) count <= DEC_Q_SIZE);
    // rename never takes more than is queued
    a_no_underflow: assert property (@(posedge clk) disable iff (rst) ren_ready_count <= count);
    // no enqueue while not ready
    a_no_overflow: assert property (@(posedge clk) disable iff (rst) !q_ready |=> count <= $past(count));
    a_ptrs_match: assert property (@(posedge clk) disable iff (rst)
        count[$clog2(DEC_Q_SIZE)-1:0] == ($clog2(DEC_Q_SIZE))'(tail - head));
    c_full: cover property (@(posedge clk) disable iff (rst) !q_ready);
endmodule
bind dec_rename_q decq_sva u_decq_sva (.*);

// =========================================================================================
// Divider: one divide at a time, results only when done, a squash always returns to idle
// =========================================================================================
module div_sva (
    input logic clk,
    input logic rst,
    input logic [1:0]            state,        // IDLE=0 BUSY=1 FIX=2 DONE=3
    input logic                  exe_valid,
    input uop_t                  exe_uop,
    input brupdate_t             brupdate,
    input logic                  rollback,
    input logic                  kill,
    input logic                  rob_wb_valid
);
    logic exe_killed;
    assign exe_killed = brupdate.mispredict && exe_uop.br_mask[brupdate.tag];

    // a divide is never handed to a busy divider (the issue queue's div_busy must prevent it)
    a_no_accept_busy: assert property (@(posedge clk) disable iff (rst)
        (exe_valid && !exe_killed) |-> (state == 2'd0));

    a_wb_only_done: assert property (@(posedge clk) disable iff (rst) rob_wb_valid |-> (state == 2'd3));

    a_kill_to_idle: assert property (@(posedge clk) disable iff (rst)
        (state != 2'd0 && kill) |=> (state == 2'd0));

    c_accept:      cover property (@(posedge clk) disable iff (rst) exe_valid && !exe_killed);
    c_kill_busy:   cover property (@(posedge clk) disable iff (rst) state == 2'd1 && kill);
    c_kill_fix:    cover property (@(posedge clk) disable iff (rst) state == 2'd2 && kill);
    c_kill_done:   cover property (@(posedge clk) disable iff (rst) state == 2'd3 && kill);
    c_wb:          cover property (@(posedge clk) disable iff (rst) rob_wb_valid);
endmodule
bind div_exu div_sva u_div_sva (.*, .state(state));

// =========================================================================================
// Execute: MUL and DIV share one writeback port and must never both drive it
// =========================================================================================
module int_exu_sva (
    input logic clk,
    input logic rst,
    input logic mul_cdb_valid,
    input logic div_cdb_valid,
    input logic mul_rob_valid,
    input logic div_rob_valid
);
    a_wb_exclusive: assert property (@(posedge clk) disable iff (rst)
        !(mul_cdb_valid && div_cdb_valid) && !(mul_rob_valid && div_rob_valid));
    c_mul_wb: cover property (@(posedge clk) disable iff (rst) mul_rob_valid);
    c_div_wb: cover property (@(posedge clk) disable iff (rst) div_rob_valid);
endmodule
bind int_exu_top int_exu_sva u_exu_sva (.*);

// =========================================================================================
// PRF: x0 reads as zero
// =========================================================================================
module prf_sva (
    input logic clk,
    input logic [PRF_READ_PORTS-1:0][PRF_ADDR_LEN-1:0] rd_addr,
    input logic [PRF_READ_PORTS-1:0][DATA_LEN-1:0]     rd_data
);
    for (genvar r = 0; r < PRF_READ_PORTS; r++) begin : g_r
        a_p0_reads_zero: assert property (@(posedge clk) rd_addr[r] == '0 |-> rd_data[r] == '0);
    end
endmodule
bind prf prf_sva u_prf_sva (.*);

// =========================================================================================
// Top: writeback and commit rules that cross modules
// =========================================================================================
module top_sva (
    input logic clk,
    input logic rst,
    input logic [NUM_WB_PORTS-1:0]                   cdb_valid,
    input logic [NUM_WB_PORTS-1:0][PRF_ADDR_LEN-1:0] cdb_prd,
    input wakeup_t [NUM_WB_PORTS-1:0]                wakeup,
    input logic [ISSUE_WIDTH-1:0]                    dis_rob_en,
    input logic [ISSUE_WIDTH-1:0]                    com_valid,
    input logic                                      done_flag
);
    for (genvar i = 0; i < NUM_WB_PORTS; i++) begin : g_wb
        // nothing ever writes or wakes p0
        a_cdb_not_p0: assert property (@(posedge clk) disable iff (rst) cdb_valid[i] |-> cdb_prd[i] != '0);
        a_wake_not_p0: assert property (@(posedge clk) disable iff (rst) wakeup[i].valid |-> wakeup[i].prd != '0);
        c_cdb: cover property (@(posedge clk) disable iff (rst) cdb_valid[i]);
    end
    a_dispatch_order: assert property (@(posedge clk) disable iff (rst) dis_rob_en[1] |-> dis_rob_en[0]);
    a_done_sticky:    assert property (@(posedge clk) disable iff (rst) done_flag |=> done_flag);
    a_done_no_commit: assert property (@(posedge clk) disable iff (rst) done_flag |-> !(|com_valid));
endmodule
bind ChrisPU top_sva u_top_sva (.*);

// =========================================================================================
// End of program: once the halt marker has reached the ROB head and the pipeline has settled,
// nothing may still be in flight, so the speculative state must equal the committed state.
// This is what catches slow leaks (lost physical registers, lost branch tags) that never change
// an instruction's result and so are invisible to the Spike comparison.
// =========================================================================================
module idle_sva (
    input logic clk,
    input logic rst,
    input logic done_flag,
    input logic illegal_flag,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] spec_rat,
    input logic [AREG_NUM-1:0][PRF_ADDR_LEN-1:0] com_rat,
    input logic [PREG_NUM-1:0]                   free_vector,
    input logic [PREG_NUM-1:0]                   com_free,
    input logic [ISSUE_WIDTH-1:0]                prealloc_valid,
    input logic [ISSUE_WIDTH-1:0][PRF_ADDR_LEN-1:0] prealloc_preg,
    input logic [PREG_NUM-1:0]                   busy,
    input logic [MAX_BR-1:0]                     tags_in_use
);
    // Only for a clean end (the all-zero marker). A halt on an unsupported instruction in the middle
    // of a program leaves younger instructions renamed and in flight behind it, so state differs
    // legitimately. done_flag must have been up for a few cycles so delayed commit frees have landed.
    logic [2:0] settled;
    always_ff @(posedge clk) begin
        if (rst || !done_flag || illegal_flag) settled <= '0;
        else if (settled != 3'd7) settled <= settled + 3'd1;
    end

    logic [PREG_NUM-1:0] prealloc_mask, spec_mapped;
    always_comb begin
        prealloc_mask = '0;
        spec_mapped   = '0;
        for (int w = 0; w < ISSUE_WIDTH; w++)
            if (prealloc_valid[w]) prealloc_mask[prealloc_preg[w]] = 1'b1;
        for (int i = 0; i < AREG_NUM; i++)
            spec_mapped[spec_rat[i]] = 1'b1;
    end

    a_end_rat: assert property (@(posedge clk) disable iff (rst)
        (settled == 3'd5) |-> (spec_rat == com_rat));
    a_end_no_leaked_pregs: assert property (@(posedge clk) disable iff (rst)
        (settled == 3'd5) |-> ((free_vector | prealloc_mask) == com_free));
    a_end_no_leaked_tags: assert property (@(posedge clk) disable iff (rst)
        (settled == 3'd5) |-> (tags_in_use == '0));
    a_end_not_busy: assert property (@(posedge clk) disable iff (rst)
        (settled == 3'd5) |-> ((busy & spec_mapped) == '0));
    c_end: cover property (@(posedge clk) disable iff (rst) settled == 3'd5);
endmodule
bind ChrisPU idle_sva u_idle_sva (
    .clk(clk), .rst(rst), .done_flag(done_flag), .illegal_flag(illegal_flag),
    .spec_rat(rename_inst.rat_inst.spec_rat), .com_rat(rename_inst.rat_inst.com_rat),
    .free_vector(rename_inst.free_list_inst.free_vector), .com_free(rename_inst.free_list_inst.com_free),
    .prealloc_valid(rename_inst.free_list_inst.prealloc_valid),
    .prealloc_preg(rename_inst.free_list_inst.prealloc_preg),
    .busy(rename_inst.busy_table_inst.busy), .tags_in_use(rename_inst.br_gen.tags_in_use));
`endif
