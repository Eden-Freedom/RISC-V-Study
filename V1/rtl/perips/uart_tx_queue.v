`timescale 1ns / 1ps

// UART发送通路：16字节FIFO与唯一串行发送器，禁止在帧中途执行清队列交接。
module uart_tx_queue #(
    parameter integer CLKS_PER_BIT = 434
) (
    input  wire       clk_i,
    input  wire       rst_ni,
    input  wire       enable_i,                  // 0禁止接收新字节和启动下一帧，不中断当前帧
    input  wire       clear_valid_i,             // 清空请求，保持到clear_ready_o有效
    output wire       clear_ready_o,             // 发送移位器空闲时允许交接

    input  wire       producer2tx_valid_i,
    input  wire [7:0] producer2tx_data_i,
    output wire       tx2producer_ready_o,

    output wire [4:0] tx_level_o,                 // 只计队列，不含正在发送的字节
    output wire       tx_idle_o,                  // 队列空且完整停止位已经发完
    output wire       uart_tx_o
);

    wire       fifo_input_valid;
    wire       fifo_input_ready;
    wire       fifo_output_valid;
    wire [7:0] fifo_output_data;
    wire       start_transmitter;
    wire       transmitter_busy;
    wire       clear_fifo;

    // 1. 接收与清空归属：清空请求期间停止接收，等待当前完整帧结束。
    assign clear_ready_o        = rst_ni && !transmitter_busy;
    assign clear_fifo           = clear_valid_i && clear_ready_o;
    assign fifo_input_valid     = producer2tx_valid_i && enable_i && !clear_valid_i;
    assign tx2producer_ready_o  = fifo_input_ready && enable_i && !clear_valid_i;

    // 2. 启动与出队共用一根条件，保证发送器取字节的沿就是FIFO消费沿。
    // uart_tx在此沿由IDLE进入START，busy随后变1，下一拍不能再弹出队首。
    assign start_transmitter = rst_ni && enable_i && !clear_valid_i &&
                               fifo_output_valid && !transmitter_busy;
    assign tx_idle_o          = rst_ni && (tx_level_o == 5'd0) && !transmitter_busy;

    // 3. FIFO实例：所有字节必须由生产者握手写入，清空不复位发送移位器。
    uart_byte_fifo u_fifo (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .clear_i                     (clear_fifo),
        .producer2fifo_valid_i        (fifo_input_valid),
        .producer2fifo_data_i         (producer2tx_data_i),
        .fifo2producer_ready_o        (fifo_input_ready),
        .fifo2consumer_valid_o        (fifo_output_valid),
        .fifo2consumer_data_o         (fifo_output_data),
        .consumer2fifo_ready_i        (start_transmitter),
        .level_o                     (tx_level_o)
    );

    // 4. 复用已验收uart_tx：当前帧不依赖enable/clear，始终发满一个停止位。
    uart_tx #(
        .CLKS_PER_BIT (CLKS_PER_BIT)
    ) u_transmitter (
        .clk_i              (clk_i),
        .rst_ni             (rst_ni),
        .start_uarttx_i     (start_transmitter),
        .data_uarttx_i      (fifo_output_data),
        .busy_uarttx_o      (transmitter_busy),
        .uart_tx_o          (uart_tx_o)
    );

endmodule