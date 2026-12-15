`timescale 1ns / 1ps
// 64 KiB程序存储包装：单个字地址入口，读写互斥，无复位清阵列。
module instr_rom (
    input wire clk_i,
    input wire en_rom_i,
    input wire we_rom_i,
    input wire [13:0] addr_rom_i,
    input wire [31:0] wdata_rom_i,
    output wire [31:0] instr_rom_o
);
    sp_mem #(.ADDR_WIDTH(14)) u_mem (
        .clk_i(clk_i),
        .en_spmem_i(en_rom_i),
        .we_spmem_i(we_rom_i),
        .addr_spmem_i(addr_rom_i),
        .wstrb_spmem_i(4'b1111),
        .wdata_spmem_i(wdata_rom_i),
        .rdata_spmem_o(instr_rom_o)
    );
endmodule