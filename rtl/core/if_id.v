`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/22 15:55:22
// Design Name: 
// Module Name: if_id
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


`timescale 1ns / 1ps
module if_id (
    input wire clk_i,
    input wire rst_ni,
    input wire valid_ifid_i,
    output wire ready_ifid_o,
    input wire ready_down_ifid_i,
    input wire flush_ifid_i,
    input wire [31:0] pc_ifid_i,
    input wire [31:0] instr_ifid_i,
    input wire fault_ifid_i,
    input wire [31:0] fault_addr_ifid_i,
    output reg valid_ifid_o,
    output reg [31:0] pc_ifid_o,
    output reg [31:0] instr_ifid_o,
    output reg fault_ifid_o,
    output reg [31:0] fault_addr_ifid_o
);
    assign ready_ifid_o = rst_ni && !flush_ifid_i && (!valid_ifid_o || ready_down_ifid_i);
    always @(posedge clk_i) begin
        if (!rst_ni || flush_ifid_i) begin
            valid_ifid_o <= 1'b0;
            pc_ifid_o <= 32'd0;
            instr_ifid_o <= 32'd0;
            fault_ifid_o <= 1'b0;
            fault_addr_ifid_o <= 32'd0;
        end else if (ready_ifid_o) begin
            valid_ifid_o <= valid_ifid_i;
            if (valid_ifid_i) begin
                pc_ifid_o <= pc_ifid_i;
                instr_ifid_o <= instr_ifid_i;
                fault_ifid_o <= fault_ifid_i;
                fault_addr_ifid_o <= fault_addr_ifid_i;
            end
        end
    end
endmodule
