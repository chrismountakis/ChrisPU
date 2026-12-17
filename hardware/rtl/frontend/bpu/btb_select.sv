import constants::*;

module btb_select (
    input  logic [ISSUE_WIDTH-1:0]       hits,
    input  btb_entry_t [ISSUE_WIDTH-1:0] ents,
    input  logic [ISSUE_WIDTH-1:0]       ubtb_taken,
    input  logic [SLOT_W-1:0]            start,        // the slot fetch enters the packet at

    output logic                         hit,
    output logic                         taken,  
    output btb_entry_t                   entry
);

    logic [ISSUE_WIDTH-1:0] e, t;
    logic [SLOT_W-1:0]      first_e, first_t, sel;

    always_comb begin
        for (int i = 0; i < ISSUE_WIDTH; i++) begin
            e[i] = hits[i] && (SLOT_W'(i) >= start);
            t[i] = e[i] && (ents[i].typ != BTB_BR || ubtb_taken[i]);
        end

        // the lowest slot wins: scan from the last slot down, so the lowest is written last
        first_e = '0;
        first_t = '0;
        for (int i = ISSUE_WIDTH-1; i >= 0; i--) begin
            if (e[i]) first_e = SLOT_W'(i);
            if (t[i]) first_t = SLOT_W'(i);
        end
        sel = (|t) ? first_t : first_e;

        hit   = |e;
        taken = |t;
        entry = '0;
        if (hit) begin
            entry      = ents[sel];
            entry.slot = sel;
        end
    end
endmodule
