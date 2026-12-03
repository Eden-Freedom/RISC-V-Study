`timescale 1ns/1ps
// 32 KiB单地址数据阵列；地址是字索引，无复位清数组。
module data_ram (
    input wire clk_i,
    input wire en_ram_i,
    input wire we_ram_i,
    input wire [12:0] addr_ram_i,
    input wire [31:0] wdata_ram_i,
    input wire [3:0] wstrb_ram_i,
    output wire [31:0] rdata_ram_o
);
    sp_mem #(.ADDR_WIDTH(13)) u_mem (
        .clk_i(clk_i),
        .en_spmem_i(en_ram_i),
        .we_spmem_i(we_ram_i),
        .addr_spmem_i(addr_ram_i),
        .wstrb_spmem_i(wstrb_ram_i),
        .wdata_spmem_i(wdata_ram_i),
        .rdata_spmem_o(rdata_ram_o)
    );
endmodule