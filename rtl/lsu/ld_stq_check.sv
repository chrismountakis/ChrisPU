import constants::*;

module ld_stq_check (
    input  logic [ADDR_LEN-1:0]  ld_addr,
    input  logic [1:0]           ld_size,
    input  logic [STQ_PTR_W-1:0] ld_snap,
    input  logic [STQ_PTR_W-1:0] stq_free_idx,

    input  logic                 cam_valid      [STQ_SIZE-1:0],
    input  logic                 cam_addr_valid [STQ_SIZE-1:0],
    input  logic [ADDR_LEN-1:0]  cam_addr       [STQ_SIZE-1:0],
    input  logic [1:0]           cam_size       [STQ_SIZE-1:0],
    input  logic                 cam_data_valid [STQ_SIZE-1:0],

    output logic                  clear,   // no older store in the way
    output logic                  fwd,     // forward from slot
    output logic [STQ_ADDR_W-1:0] slot,
    output blk_kind_e             kind
);

    function automatic logic [3:0] byte_lanes(logic [1:0] off, logic [1:0] sz);
        case (sz)
            2'd0:    return 4'b0001 << off; // LB / SB (1 byte)
            2'd1:    return 4'b0011 << off; // LH / SH (2 bytes)
            default: return 4'b1111;        // LW / SW (4 bytes)
        endcase
    endfunction

    logic [STQ_ADDR_W-1:0] age          [STQ_SIZE];
    logic [STQ_SIZE-1:0]   blocking;
    logic [STQ_SIZE-1:0]   slot_can_fwd;
    blk_kind_e             slot_kind    [STQ_SIZE];

    always_comb begin
        logic [3:0]           ld_lanes;
        logic [STQ_PTR_W-1:0] older_cnt;

        ld_lanes  = byte_lanes(ld_addr[1:0], ld_size);
        older_cnt = ld_snap - stq_free_idx;

        for (int j = 0; j < STQ_SIZE; j++) begin
            logic [3:0] st_lanes;
            logic       same_word, overlap, exact_lanes, is_older;

            st_lanes    = byte_lanes(cam_addr[j][1:0], cam_size[j]);
            same_word   = cam_addr_valid[j] && (ld_addr[ADDR_LEN-1:2] == cam_addr[j][ADDR_LEN-1:2]);
            overlap     = same_word && |(ld_lanes & st_lanes);
            exact_lanes = (ld_lanes == st_lanes);

            age[j]      = STQ_ADDR_W'(j) - stq_free_idx[STQ_ADDR_W-1:0];
            is_older    = cam_valid[j] && (STQ_PTR_W'(age[j]) < older_cnt);

            blocking[j]     = is_older && (!cam_addr_valid[j] || overlap);
            slot_can_fwd[j] = cam_addr_valid[j] && exact_lanes && cam_data_valid[j];
            slot_kind[j]    = !cam_addr_valid[j]                     ? BLK_ADDR :
                              (exact_lanes && !cam_data_valid[j])    ? BLK_DATA : BLK_FREE;
        end
    end

    // Youngest Blocker Selection (One-Hot AND-OR)
    always_comb begin
        logic [STQ_SIZE-1:0] youngest;

        for (int j = 0; j < STQ_SIZE; j++) begin
            logic any_younger;
            any_younger = 1'b0;
            for (int k = 0; k < STQ_SIZE; k++) begin
                if (blocking[k] && (age[k] > age[j])) any_younger = 1'b1;
            end
            youngest[j] = blocking[j] && !any_younger;
        end

        clear = (blocking == '0);
        fwd   = |(youngest & slot_can_fwd);
        slot  = '0;
        kind  = blk_kind_e'('0);

        for (int j = 0; j < STQ_SIZE; j++) begin
            if (youngest[j]) begin
                slot |= STQ_ADDR_W'(j);
                kind  = blk_kind_e'(kind | slot_kind[j]);
            end
        end
    end
endmodule
