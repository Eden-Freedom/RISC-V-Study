`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/19 11:33:22
// Design Name: 
// Module Name: regs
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


module regs(
    input wire clk_i,
    input wire rst_ni,

    input wire we_reg_i,
    input wire [4:0] waddr_reg_i,
    input wire [31:0] wdata_reg_i,

    input wire [4:0] rs1_addr_reg_i,
    output reg [31:0] rs1_data_reg_o,
    
    input wire [4:0] rs2_addr_reg_i,
    output reg [31:0] rs2_data_reg_o
    );

    reg [31:0] reg_file [31:0];
    integer i;

    //写逻辑
    always@(posedge clk_i)begin
        if(!rst_ni)begin
            for(i = 1; i < 32; i = i + 1)begin
                reg_file[i] <= 32'h00000000;
            end
        end
        else if(we_reg_i && waddr_reg_i != 5'd0)begin
            reg_file[waddr_reg_i] <= wdata_reg_i;
        end
        end


    //读逻辑
    always@(*)begin
        if(rs1_addr_reg_i == 5'd0)//x0一定为0
            rs1_data_reg_o = 32'h0;
        else
            rs1_data_reg_o = reg_file[rs1_addr_reg_i];
    end

    always@(*)begin
        if(rs2_addr_reg_i == 5'd0)
            rs2_data_reg_o = 32'h0;
        else
            rs2_data_reg_o = reg_file[rs2_addr_reg_i];
    end

    
endmodule
