`timescale 1ns / 1ps
// 单个同步存储端口；地址是字索引，不是总线字节地址。
//sp:single port memory
module sp_mem #(
    parameter ADDR_WIDTH = 14
) (
    input wire clk_i,
    input wire en_spmem_i,
    input wire we_spmem_i,
    input wire [ADDR_WIDTH-1:0] addr_spmem_i,
    input wire [3:0] wstrb_spmem_i,
    input wire [31:0] wdata_spmem_i,
    output reg [31:0] rdata_spmem_o
);
    // 14位字索引对应16384个32位字，即64 KiB；不以复位循环清数组。
    (* ram_style = "block" *) reg [31:0] mem [0:(1 << ADDR_WIDTH)-1];

    always @(posedge clk_i) begin
        if (en_spmem_i) begin
            if (we_spmem_i) begin
                // 写拍不更新读输出；四个字节位置分别由选通位控制。
                if (wstrb_spmem_i[0]) mem[addr_spmem_i][7:0] <= wdata_spmem_i[7:0];
                if (wstrb_spmem_i[1]) mem[addr_spmem_i][15:8] <= wdata_spmem_i[15:8];
                if (wstrb_spmem_i[2]) mem[addr_spmem_i][23:16] <= wdata_spmem_i[23:16];
                if (wstrb_spmem_i[3]) mem[addr_spmem_i][31:24] <= wdata_spmem_i[31:24];
            end else begin
                // 读拍只更新输出寄存器，读数据在本沿之后可见。
                rdata_spmem_o <= mem[addr_spmem_i];
            end
        end
    end
endmodule