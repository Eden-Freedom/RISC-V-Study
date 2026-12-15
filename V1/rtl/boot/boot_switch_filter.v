`timescale 1ns / 1ps

// 下载开关资格：原始引脚只驱动第一级；连续稳定N次采样后才改变启动门控。
module boot_switch_filter #(
    parameter integer STABLE_CYCLES = 500000
) (
    input  wire clk_i,
    input  wire rst_ni,
    input  wire download_en_i,       // 异步开关：1禁止启动，0允许检查其他启动条件
    output reg  download_hold_o      // 本时钟域消抖结果；复位为1，避免未经确认就启动
);

    localparam integer COUNT_WIDTH = (STABLE_CYCLES <= 1) ? 1 : $clog2(STABLE_CYCLES);
    (* ASYNC_REG = "TRUE" *) reg download_meta_q;
    (* ASYNC_REG = "TRUE" *) reg download_sync_q;
    reg [COUNT_WIDTH-1:0] stable_count_q;

    // 1. 两级同步：消抖计数只读取第二级，不读取原始引脚或第一级。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            download_meta_q <= 1'b1;
            download_sync_q <= 1'b1;
        end else begin
            download_meta_q <= download_en_i;
            download_sync_q <= download_meta_q;
        end
    end

    // 2. 与当前结果不同的连续采样累计；一旦回到当前结果，立即清除累计值。
    // N=1时第一次不同采样就接受；N=500000在50MHz下对应10ms资格窗口。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            stable_count_q  <= {COUNT_WIDTH{1'b0}};
            download_hold_o <= 1'b1;
        end else if (download_sync_q == download_hold_o) begin
            stable_count_q <= {COUNT_WIDTH{1'b0}};
        end else if (stable_count_q == STABLE_CYCLES - 1) begin
            stable_count_q  <= {COUNT_WIDTH{1'b0}};
            download_hold_o <= download_sync_q;
        end else begin
            stable_count_q <= stable_count_q + 1'b1;
        end
    end

endmodule