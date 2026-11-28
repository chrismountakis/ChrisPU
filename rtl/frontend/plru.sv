// Tree pseudo-LRU for one set of a WAYS-way cache
module plru #(
    parameter int WAYS = 2,
    localparam int WAY_W = $clog2(WAYS)
) (
    input  logic [WAYS-1:1]  tree,
    input  logic [WAY_W-1:0] used_way,
    output logic [WAYS-1:1]  next_tree,     // the bits once used_way has been used
    output logic [WAY_W-1:0] victim_way
);

    always_comb begin
        int node;
        node = 1;
        for (int level = WAY_W - 1; level >= 0; level--) begin
            victim_way[level] = tree[node];
            node              = (node << 1) | int'(tree[node]);
        end
    end

    always_comb begin
        int node;
        next_tree = tree;
        node      = 1;
        for (int level = WAY_W - 1; level >= 0; level--) begin
            next_tree[node] = !used_way[level];
            node            = (node << 1) | int'(used_way[level]);
        end
    end
endmodule
