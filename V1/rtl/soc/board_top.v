`timescale 1ns / 1ps

// 板级壳：只负责系统复位释放和GPIO三态；原始RX/开关直接进入SoC。
module board_top #(
    parameter integer CLK_HZ = 50000000,
    parameter integer UART_BAUD = 115200,
    parameter integer CLKS_PER_BIT = (CLK_HZ + UART_BAUD/2) / UART_BAUD,
    parameter integer DOWNLOAD_STABLE_CYCLES = CLK_HZ / 100,
    parameter integer INTER_BYTE_TIMEOUT = CLK_HZ / 4,
    parameter integer FRAME_TIMEOUT = CLK_HZ / 2
) (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        uart_rx_i,
    input  wire        download_en_i,
    inout  wire [35:0] gpio_io,
    output wire        uart_tx_o
);
    (* ASYNC_REG = "TRUE" *) reg rst_meta_q;
    (* ASYNC_REG = "TRUE" *) reg rst_sync_q;
    wire [35:0] gpio_pad_in;
    wire [35:0] gpio_out;
    wire [35:0] gpio_oe;

    // 1. 系统复位异步断言、两沿同步释放，下载链和总线使用此复位。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rst_meta_q <= 1'b0;
            rst_sync_q <= 1'b0;
        end else begin
            rst_meta_q <= 1'b1;
            rst_sync_q <= rst_meta_q;
        end
    end

    // 2. 仅板级生成三态。OE=0时高阻，IN取真实引脚，由GPIO内部完成同步。
    genvar pin;
    generate
        for (pin = 0; pin < 36; pin = pin+1) begin : gpio_pads
            assign gpio_io[pin] = gpio_oe[pin] ? gpio_out[pin] : 1'bz;
            assign gpio_pad_in[pin] = gpio_io[pin];
        end
    endgenerate

    // 3. 禁止在此再次同步RX或开关；唯一处理点分别在queue和boot_switch_filter。
    soc_top #(
        .CLK_HZ                 (CLK_HZ),
        .UART_BAUD              (UART_BAUD),
        .CLKS_PER_BIT           (CLKS_PER_BIT),
        .DOWNLOAD_STABLE_CYCLES (DOWNLOAD_STABLE_CYCLES),
        .INTER_BYTE_TIMEOUT     (INTER_BYTE_TIMEOUT),
        .FRAME_TIMEOUT          (FRAME_TIMEOUT)
    ) soc_top_inst (
        .clk_i          (clk_i),
        .rst_ni         (rst_sync_q),
        .irq_external_i (1'b0),
        .uart_rx_i      (uart_rx_i),
        .download_en_i  (download_en_i),
        .gpio_in_i      (gpio_pad_in),
        .gpio_out_o     (gpio_out),
        .gpio_oe_o      (gpio_oe),
        .uart_tx_o      (uart_tx_o)
    );
endmodule