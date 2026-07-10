import constants::*;

module dispatch_unit (
    // from Rename
    input  logic         ren_valid,
    input  uop_t         ren_uop,

    // Backpressure to Rename
    output logic         dispatch_stall,
    output logic         dispatch_fire,

    input  logic [ROB_ADDR_W-1:0] rob_tail_idx,

    // Resource Status 
    input  logic         rob_full,
    input  logic         intq_full,
    input  logic         memeq_full,
    input  logic         ldq_full,
    input  logic         stq_full,

    // Allocation (to Queues/ROB)
    output logic         dis_rob_en,
    output uop_t         dis_rob_uop,

    output logic         dis_intq_en,
    output uop_t         dis_intq_uop,

    output logic         dis_memq_en,
    output uop_t         dis_memq_uop,

    output logic         dis_ldq_en,
    output logic         dis_stq_en
);

    logic stall_rob;
    logic stall_intq;
    logic stall_memq;
    logic stall_ldq;
    logic stall_stq;

    assign stall_rob  = rob_full;
    assign stall_intq = ren_uop.uses_int_q & intq_full;
    assign stall_memq = ren_uop.uses_mem_q & memeq_full;
    assign stall_ldq  = ren_uop.uses_ldq   & ldq_full;
    assign stall_stq  = ren_uop.uses_stq   & stq_full;

    logic dispatch_hazard;
    assign dispatch_hazard = stall_rob | stall_intq | stall_memq | stall_ldq | stall_stq;

    assign dispatch_stall = ren_valid & dispatch_hazard;

    assign dispatch_fire = ren_valid & ~dispatch_hazard;

    // Assign rob_idx and route to queues
    uop_t stamped_uop;
    always_comb begin
        stamped_uop         = ren_uop;
        stamped_uop.rob_idx = rob_tail_idx;
    end

    assign dis_rob_en  = dispatch_fire;
    assign dis_rob_uop = stamped_uop;

    assign dis_intq_en  = dispatch_fire & ren_uop.uses_int_q;
    assign dis_intq_uop = stamped_uop;

    assign dis_memq_en  = dispatch_fire & ren_uop.uses_mem_q;
    assign dis_memq_uop = stamped_uop;

    assign dis_ldq_en = dispatch_fire & ren_uop.uses_ldq;
    assign dis_stq_en = dispatch_fire & ren_uop.uses_stq;
endmodule