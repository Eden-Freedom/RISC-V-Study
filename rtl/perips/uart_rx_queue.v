`timescale 1ns / 1ps

// UART接收通路：唯一两级同步器、8N1采样器、16字节队列和硬件优先的错误状态。
module uart_rx_queue #(
    parameter integer CLKS_PER_BIT = 434
) (
    input  wire       clk_i,
    input  wire       rst_ni,
    input  wire       enable_i,                  // 关闭时放弃在途帧，保留队列和错误
    input  wire       clear_i,                   // 同步取消帧、清队列和错误，高有效
    input  wire [1:0] clear_errors_i,            // bit0清OVERRUN，bit1清FRAME_ERR
    input  wire       uart_rx_i,                 // 异步引脚，仅在本模块同步

    output wire       rx2consumer_valid_o,
    output wire [7:0] rx2consumer_data_o,
    input  wire       consumer2rx_ready_i,
    output wire [4:0] rx_level_o,
    output wire [1:0] rx_errors_o,               // bit0溢出，bit1坏停止位，保持至清除
    output wire       rx_idle_o                  // 唯一同步点连续高至少一个8N1字符；不表示FIFO空
);

    localparam [2:0] WAIT_HIGH = 3'd0;
    localparam [2:0] IDLE      = 3'd1;
    localparam [2:0] START     = 3'd2;
    localparam [2:0] DATA      = 3'd3;
    localparam [2:0] STOP      = 3'd4;

    (* ASYNC_REG = "TRUE" *) reg rx_meta_q;
    (* ASYNC_REG = "TRUE" *) reg rx_sync_q;
    reg [2:0]  state_q;
    reg [2:0]  state_next;
    reg [31:0] sample_count_q;
    reg [2:0]  bit_index_q;
    reg [7:0]  received_data_q;
    reg [1:0]  errors_q;

    // 8N1字符包含1起始位、8数据位和1停止位；默认434分频需4340个连续高采样。
    localparam integer RX_IDLE_CYCLES = 10 * CLKS_PER_BIT;
    localparam integer IDLE_COUNT_WIDTH = $clog2(RX_IDLE_CYCLES + 1);
    reg [IDLE_COUNT_WIDTH-1:0] idle_high_count_q;

    wire start_sample;
    wire bit_sample;
    wire good_byte;
    wire frame_error_event;
    wire overrun_event;
    wire fifo_ready;

    // 1. 异步输入归属：只用第二级信号采样，不能在上层再串接一个同步器。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            rx_meta_q <= 1'b1;
            rx_sync_q <= 1'b1;
        end else begin
            rx_meta_q <= uart_rx_i;
            rx_sync_q <= rx_meta_q;
        end
    end

    // 1a. 线路空闲资格：只读既有第二级，不新增RX同步器。
    // clear取消旧资格；enable关闭采样器时仍观察真实线路，不将关闭当成空闲。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            idle_high_count_q <= {IDLE_COUNT_WIDTH{1'b0}};
        end else if (clear_i || !rx_sync_q) begin
            idle_high_count_q <= {IDLE_COUNT_WIDTH{1'b0}};
        end else if (idle_high_count_q < RX_IDLE_CYCLES) begin
            idle_high_count_q <= idle_high_count_q + 1'b1;
        end
    end

    // 第二级一旦变低就撤销输出，不额外等待计数寄存器在下一沿清零。
    assign rx_idle_o = rst_ni && !clear_i && rx_sync_q &&
                       (idle_high_count_q == RX_IDLE_CYCLES);

    // 2. 采样与事件条件：所有事件属于当前完成沿，不额外延后一拍入队。
    assign start_sample = (state_q == START) && (sample_count_q == CLKS_PER_BIT / 2 - 1);
    assign bit_sample   = ((state_q == DATA) || (state_q == STOP)) &&
                          (sample_count_q == CLKS_PER_BIT - 1);
    assign good_byte = rst_ni && enable_i && !clear_i &&
                       (state_q == STOP) && bit_sample && rx_sync_q;
    assign frame_error_event = rst_ni && enable_i && !clear_i &&
                               (state_q == STOP) && bit_sample && !rx_sync_q;
    assign overrun_event = good_byte && !fifo_ready;
    assign rx_errors_o   = errors_q;

    // 3. 状态转移只驱动state_next：坏停止位后等待线路真正回高，避免低电平连报假帧。
    always @(*) begin
        state_next = state_q;

        case (state_q)
            WAIT_HIGH: begin
                if (rx_sync_q) begin
                    state_next = IDLE;
                end
            end

            IDLE: begin
                if (!rx_sync_q) begin
                    state_next = START;
                end
            end

            START: begin
                if (start_sample) begin
                    if (!rx_sync_q) begin
                        state_next = DATA;
                    end else begin
                        state_next = IDLE;
                    end
                end
            end

            DATA: begin
                if (bit_sample && (bit_index_q == 3'd7)) begin
                    state_next = STOP;
                end
            end

            STOP: begin
                if (bit_sample) begin
                    if (rx_sync_q) begin
                        state_next = IDLE;
                    end else begin
                        state_next = WAIT_HIGH;
                    end
                end
            end

            default: begin
                state_next = WAIT_HIGH;
            end
        endcase
    end

    // 4. 状态寄存归属：清空或关闭都放弃未完成帧，重新看到高电平后才接收新起始位。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q <= WAIT_HIGH;
        end else if (clear_i || !enable_i) begin
            state_q <= WAIT_HIGH;
        end else begin
            state_q <= state_next;
        end
    end

    // 5. 位周期计数归属：起始位半周期确认，之后每完整位周期采样一次。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            sample_count_q <= 32'd0;
        end else if (clear_i || !enable_i || (state_q == IDLE) || (state_q == WAIT_HIGH)) begin
            sample_count_q <= 32'd0;
        end else if (start_sample || bit_sample) begin
            sample_count_q <= 32'd0;
        end else begin
            sample_count_q <= sample_count_q + 32'd1;
        end
    end

    // 6. 数据位索引归属：DATA状态每次采样移动一位，STOP不再写数据寄存器。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            bit_index_q <= 3'd0;
        end else if (clear_i || !enable_i || (state_q != DATA)) begin
            bit_index_q <= 3'd0;
        end else if (bit_sample) begin
            bit_index_q <= bit_index_q + 3'd1;
        end
    end

    // 7. 接收数据归属：LSB先到，直接写入对应位；仅完整且停止位正确的字节进入FIFO。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            received_data_q <= 8'd0;
        end else if (clear_i || !enable_i) begin
            received_data_q <= 8'd0;
        end else if ((state_q == DATA) && bit_sample) begin
            received_data_q[bit_index_q] <= rx_sync_q;
        end
    end

    // 8. 错误状态归属：软件清除与新事件同沿时，硬件事件置位优先。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            errors_q <= 2'b00;
        end else if (clear_i) begin
            errors_q <= 2'b00;
        end else begin
            errors_q <= (errors_q & ~clear_errors_i) | {frame_error_event, overrun_event};
        end
    end

    // 9. 队列连接：满且本沿有消费时允许新字节入队，否则仅丢弃新字节并报溢出。
    // enable只控制采样器，不禁止消费者取走关闭前已排队的完整字节。
    uart_byte_fifo u_fifo (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .clear_i                     (clear_i),
        .producer2fifo_valid_i        (good_byte),
        .producer2fifo_data_i         (received_data_q),
        .fifo2producer_ready_o        (fifo_ready),
        .fifo2consumer_valid_o        (rx2consumer_valid_o),
        .fifo2consumer_data_o         (rx2consumer_data_o),
        .consumer2fifo_ready_i        (consumer2rx_ready_i),
        .level_o                     (rx_level_o)
    );

endmodule