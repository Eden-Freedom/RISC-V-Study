`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/22 16:52:07
// Design Name: 
// Module Name: id_ex
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

`include "cpu_op_defs.vh"
module id_ex(
    input wire clk_i,
    input wire rst_ni,
    input wire valid_idex_i,
    input wire flush_idex_i,
    input wire consume_idex_i,
    output wire ready_idex_o,
    input wire [31:0] pc_idex_i,
    input wire [31:0] pred_pc_idex_i,
    input wire [31:0] instr_idex_i, // 原始指令，与PC一起传递和保持
    input wire fault_idex_i,
    input wire [31:0] fault_addr_idex_i,
    input wire [31:0] rs1_data_idex_i,
    input wire [31:0] rs2_data_idex_i,
    input wire [31:0] imm_idex_i, // 选中的普通立即数
    input wire [4:0] csr_zimm_idex_i, // CSR五位立即数

    input wire [11:0] csr_addr_idex_i,
    input wire [4:0] rd_addr_idex_i,

    input wire [5:0] op_idex_i,

    input wire illegal_idex_i,

    output reg valid_idex_o,
    output reg [31:0] pc_idex_o,
    output reg [31:0] pred_pc_idex_o,
    output reg [31:0] instr_idex_o, // 原始指令，与PC一起传递和保持
    output reg fault_idex_o,
    output reg [31:0] fault_addr_idex_o,
    output reg [31:0] rs1_data_idex_o,
    output reg [31:0] rs2_data_idex_o,
    output reg [31:0] imm_idex_o, // 选中的普通立即数
    output reg [4:0] csr_zimm_idex_o, // CSR五位立即数
    output reg [11:0] csr_addr_idex_o,
    output reg [4:0] rd_addr_idex_o,

    output reg [5:0] op_idex_o,

    output reg illegal_idex_o
    );

    assign ready_idex_o = rst_ni && !flush_idex_i && (!valid_idex_o || consume_idex_i);
    always @(posedge clk_i) begin
        if (!rst_ni || flush_idex_i) begin
            valid_idex_o <= 1'd0;
            pc_idex_o <= 32'd0;
            pred_pc_idex_o <= 32'd0;
            instr_idex_o <= 32'd0; // 复位或清流水时清除原始指令
            fault_idex_o <= 1'd0;
            fault_addr_idex_o <= 32'd0;
            rs1_data_idex_o <= 32'd0;
            rs2_data_idex_o <= 32'd0;
            imm_idex_o <= 32'd0;
            csr_zimm_idex_o <= 5'd0;
            csr_addr_idex_o <= 12'd0;
            rd_addr_idex_o <= 5'd0;
            op_idex_o <= 6'd0;
            illegal_idex_o <= 1'd0;
        end else if (ready_idex_o) begin
            valid_idex_o <= valid_idex_i;
            if (valid_idex_i) begin
                pc_idex_o <= pc_idex_i;
                pred_pc_idex_o <= pred_pc_idex_i;  // 接收沿随指令锁存，暂停时保持
                instr_idex_o <= instr_idex_i; // 仅在接收有效指令时更新；等待时保持
                fault_idex_o <= fault_idex_i;
                fault_addr_idex_o <= fault_addr_idex_i;
                rs1_data_idex_o <= rs1_data_idex_i;
                rs2_data_idex_o <= rs2_data_idex_i;
                imm_idex_o <= imm_idex_i;
                csr_zimm_idex_o <= csr_zimm_idex_i;
                csr_addr_idex_o <= csr_addr_idex_i;
                rd_addr_idex_o <= rd_addr_idex_i;
                op_idex_o <= op_idex_i;
                illegal_idex_o <= illegal_idex_i;
            end
        end
    end
endmodule