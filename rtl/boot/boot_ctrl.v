`timescale 1ns / 1ps

// 启动交接控制：下载开关在内部同步消抖，rx_idle接UART唯一同步点的连续高资格。
module boot_ctrl #(
    parameter integer DOWNLOAD_STABLE_CYCLES = 500000
)(
    input  wire clk_i,
    input  wire rst_ni,
    input  wire image_valid_i,
    input  wire run_ack_done_i,       // RUN成功应答的关闭7E已被TX消费者接收
    input  wire downloader_idle_i,    // 无已验证命令或应答待处理
    input  wire uart_tx_idle_i,       // FIFO空且实际停止位发完
    input  wire bus_idle_i,           // 唯一主机已排空
    input  wire download_en_i,        // 原始异步下载开关；1禁止启动
    input  wire rx_idle_i,            // 已同步RX连续高至少一个字符时间
    output wire uart_run_valid_o,
    input  wire uart_run_ready_i,
    output wire mode_boot_o,
    output wire cpu_rst_no
);

    localparam [1:0] WAIT_ACK = 2'd0;
    localparam [1:0] DRAIN    = 2'd1;
    localparam [1:0] SWITCH   = 2'd2;
    localparam [1:0] RUN      = 2'd3;

    reg [1:0] state_q;
    reg [1:0] state_next;
    reg [1:0] cpu_release_q;
    wire      download_hold;

    // 开关产生、传递、使用都位于此路径；禁止直接用原始引脚控制状态转移。
    boot_switch_filter #(
        .STABLE_CYCLES (DOWNLOAD_STABLE_CYCLES)
    ) u_download_switch (
        .clk_i           (clk_i),
        .rst_ni          (rst_ni),
        .download_en_i   (download_en_i),
        .download_hold_o (download_hold)
    );

    // SWITCH提出交接后保持valid直到ready；此前所有资格只在DRAIN接受沿检查。
    assign uart_run_valid_o = rst_ni && (state_q == SWITCH);
    assign mode_boot_o = (state_q != RUN);
    assign cpu_rst_no = cpu_release_q[1];

    always @(*) begin
        state_next = state_q;
        case (state_q)
            WAIT_ACK: begin
                if (run_ack_done_i) begin
                    state_next = DRAIN;
                end
            end
            DRAIN: begin
                if (image_valid_i && downloader_idle_i && uart_tx_idle_i && bus_idle_i &&
                    !download_hold && rx_idle_i) begin
                    state_next = SWITCH;
                end
            end
            SWITCH: begin
                if (uart_run_ready_i) begin
                    state_next = RUN;
                end
            end
            RUN: state_next = RUN;
            default: state_next = WAIT_ACK;
        endcase
    end

    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q <= WAIT_ACK;
        end else begin
            state_q <= state_next;
        end
    end

    // 异步断言CPU复位；UART交接完成、总线改RUN后，再经两个上升沿释放。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            cpu_release_q <= 2'b00;
        end else if (state_q != RUN) begin
            cpu_release_q <= 2'b00;
        end else begin
            cpu_release_q <= {cpu_release_q[0], 1'b1};
        end
    end

endmodule