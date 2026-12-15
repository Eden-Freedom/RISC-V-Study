`timescale 1ns/1ps

module if_id (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        valid_ifid_i,
    output wire        ready_ifid_o,
    output wire        held_clean_o,  // 暂存项有效且无取指故障，高有效
    input  wire        ready_down_ifid_i,
    input  wire        flush_ifid_i,

    input  wire [31:0] pc_ifid_i,
    input  wire [31:0] pred_pc_ifid_i,
    input  wire [31:0] instr_ifid_i,
    input  wire        fault_ifid_i,
    input  wire [31:0] fault_addr_ifid_i,

    output wire        valid_ifid_o,
    output reg  [31:0] pc_ifid_o,
    output reg  [31:0] pred_pc_ifid_o,
    output reg  [31:0] instr_ifid_o,
    output reg         fault_ifid_o,
    output reg  [31:0] fault_addr_ifid_o
);
    // 1. 单项暂存。正常时旁路，只有 ID 接不走时才把整条记录存下。
    reg         held_q;
    reg  [31:0] held_pc_q;
    reg  [31:0] held_pred_pc_q;  // 只在 held_q 为 1 时使用
    reg  [31:0] held_instr_q;
    reg         held_fault_q;
    reg  [31:0] held_fault_addr_q;
    wire        save_item;

    // 满时不向上游借用本拍的下游 ready，切断 EX 到 BRAM 使能的组合路径。
    assign ready_ifid_o = !held_q;
    // 暂存时只信这一项自己的故障位，不能用后面一条 ROM 响应的状态。
    assign held_clean_o = held_q && !held_fault_q;
    assign save_item    = !held_q && valid_ifid_i && !ready_down_ifid_i &&
                          rst_ni && !flush_ifid_i;
    assign valid_ifid_o = rst_ni && !flush_ifid_i && (held_q || valid_ifid_i);

    // 2. 暂存有效位。冲刷优先，已有内容交给 ID/EX 后再腾空。
    always @(posedge clk_i) begin
        if (!rst_ni || flush_ifid_i) begin
            held_q <= 1'b0;
        end else if (save_item) begin
            held_q <= 1'b1;
        end else if (ready_down_ifid_i) begin
            held_q <= 1'b0;
        end
    end

    // 3. 暂存负载。只有 held_q 有效时才使用这些寄存器。
    always @(posedge clk_i) begin
        if (save_item) begin
            held_pc_q         <= pc_ifid_i;
            held_pred_pc_q    <= pred_pc_ifid_i;
            held_instr_q      <= instr_ifid_i;
            held_fault_q      <= fault_ifid_i;
            held_fault_addr_q <= fault_addr_ifid_i;
        end
    end

    // 4. ID 数据选择。没有暂存项时直接译码 ROM 的同步输出。
    always @(*) begin
        pc_ifid_o         = pc_ifid_i;
        pred_pc_ifid_o    = pred_pc_ifid_i;
        instr_ifid_o      = instr_ifid_i;
        fault_ifid_o      = fault_ifid_i;
        fault_addr_ifid_o = fault_addr_ifid_i;

        if (held_q) begin
            pc_ifid_o         = held_pc_q;
            pred_pc_ifid_o    = held_pred_pc_q;
            instr_ifid_o      = held_instr_q;
            fault_ifid_o      = held_fault_q;
            fault_addr_ifid_o = held_fault_addr_q;
        end
    end
endmodule
