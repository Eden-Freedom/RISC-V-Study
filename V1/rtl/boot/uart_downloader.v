`timescale 1ns / 1ps

// UART下载通路：三个子模块保存事务状态，本层仅额外保存当前应答是否为RUN成功ACK。
module uart_downloader #(
    parameter integer INTER_BYTE_TIMEOUT = 12500000,
    parameter integer FRAME_TIMEOUT = 25000000
) (
    input  wire        clk_i,
    input  wire        rst_ni,

    input  wire        uart2boot_rx_valid_i,
    input  wire [7:0]  uart2boot_rx_data_i,
    output wire        boot2uart_rx_ready_o,
    output wire        boot2uart_tx_valid_o,
    output wire [7:0]  boot2uart_tx_data_o,
    input  wire        uart2boot_tx_ready_i,

    output wire        boot2bus_req_valid_o,
    output wire        boot2bus_req_write_o,
    output wire [31:0] boot2bus_req_addr_o,
    output wire [2:0]  boot2bus_req_size_o,
    output wire [31:0] boot2bus_req_wdata_o,
    input  wire        bus2boot_req_ready_i,
    input  wire        bus2boot_rsp_valid_i,
    input  wire [31:0] bus2boot_rsp_data_i,
    input  wire        bus2boot_rsp_err_i,
    output wire        boot2bus_rsp_ready_o,

    output wire        image_valid_o,         // 唯一镜像有效结果，不连接CPU复位
    output wire [2:0]  session_state_o,       // 下载过程状态，RUN命令后为ARMED4
    output wire        run_ack_done_o,        // 仅当前编码帧是RUN成功ACK时的完成事件
    output wire        idle_o                 // 无已验证命令或编码应答在途，不表示RX引脚空闲
);

    // 通道网络：帧缓存、载荷反向索引、应答五字段及两端握手完整连接。
    wire         frame_valid;
    wire         frame_ready;
    wire [7:0]   frame_opcode;
    wire [15:0]  frame_seq;
    wire [31:0]  frame_offset;
    wire [8:0]   frame_payload_len;
    wire [31:0]  frame_crc;
    wire [7:0]   payload_index;
    wire [7:0]   payload_data;
    wire         frame_drop;
    wire [3:0]   drop_reason;
    wire         reply_valid;
    wire         reply_ready;
    wire [7:0]   reply_opcode;
    wire [15:0]  reply_seq;
    wire [31:0]  reply_offset;
    wire [7:0]   reply_code;
    wire [2:0]   reply_state;
    wire [31:0]  committed_bytes;
    wire [15:0]  expected_seq;
    wire [31:0]  image_length;
    wire [31:0]  expected_image_crc;
    wire         reply_frame_done;
    reg          reply_is_run_q;             // 当前编码帧的类别，不是镜像有效标志

    assign run_ack_done_o = reply_frame_done && reply_is_run_q;
    assign idle_o = rst_ni && !frame_valid && reply_ready;

    // 编码器锁存元数据时同步保存类别；不能用已经开始处理下一命令的reply字段回推。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            reply_is_run_q <= 1'b0;
        end else if (reply_valid && reply_ready) begin
            reply_is_run_q <= (reply_opcode == 8'h80) && (reply_state == 3'd4);
        end
    end


    // RX字节来自真实UART FIFO，ready原路返回同一消费者。
    boot_frame_rx #(
        .INTER_BYTE_TIMEOUT (INTER_BYTE_TIMEOUT),
        .FRAME_TIMEOUT      (FRAME_TIMEOUT)
    ) u_frame_rx (
        .clk_i                         (clk_i),
        .rst_ni                        (rst_ni),
        .byte_valid_i                  (uart2boot_rx_valid_i),
        .byte_data_i                   (uart2boot_rx_data_i),
        .byte_ready_o                  (boot2uart_rx_ready_o),
        .frame_valid_o                 (frame_valid),
        .frame_ready_i                 (frame_ready),
        .frame_opcode_o                (frame_opcode),
        .frame_seq_o                   (frame_seq),
        .frame_offset_o                (frame_offset),
        .frame_payload_len_o           (frame_payload_len),
        .frame_crc_o                   (frame_crc),
        .payload_index_i               (payload_index),
        .payload_data_o                (payload_data),
        .frame_drop_o                  (frame_drop),
        .drop_reason_o                 (drop_reason)
    );

    // 命令执行器使用完整BOOT请求/响应通道，image_valid只透传一份。
    boot_command_exec u_command (
        .clk_i                         (clk_i),
        .rst_ni                        (rst_ni),
        .frame_valid_i                 (frame_valid),
        .frame_ready_o                 (frame_ready),
        .frame_opcode_i                (frame_opcode),
        .frame_seq_i                   (frame_seq),
        .frame_offset_i                (frame_offset),
        .frame_payload_len_i           (frame_payload_len),
        .frame_crc_i                   (frame_crc),
        .payload_index_o               (payload_index),
        .payload_data_i                (payload_data),
        .boot2bus_req_valid_o          (boot2bus_req_valid_o),
        .boot2bus_req_write_o          (boot2bus_req_write_o),
        .boot2bus_req_addr_o           (boot2bus_req_addr_o),
        .boot2bus_req_size_o           (boot2bus_req_size_o),
        .boot2bus_req_wdata_o          (boot2bus_req_wdata_o),
        .bus2boot_req_ready_i          (bus2boot_req_ready_i),
        .bus2boot_rsp_valid_i          (bus2boot_rsp_valid_i),
        .bus2boot_rsp_data_i           (bus2boot_rsp_data_i),
        .bus2boot_rsp_err_i            (bus2boot_rsp_err_i),
        .boot2bus_rsp_ready_o          (boot2bus_rsp_ready_o),
        .reply_valid_o                 (reply_valid),
        .reply_ready_i                 (reply_ready),
        .reply_opcode_o                (reply_opcode),
        .reply_seq_o                   (reply_seq),
        .reply_offset_o                (reply_offset),
        .reply_code_o                  (reply_code),
        .reply_state_o                 (reply_state),
        .session_state_o               (session_state_o),
        .committed_bytes_o             (committed_bytes),
        .expected_seq_o                (expected_seq),
        .image_length_o                (image_length),
        .expected_image_crc_o          (expected_image_crc),
        .image_valid_o                 (image_valid_o)
    );

    // 应答字节直接交给UART TX FIFO；内部完成事件不作为启动许可输出。
    boot_reply_tx u_reply_tx (
        .clk_i                         (clk_i),
        .rst_ni                        (rst_ni),
        .reply_valid_i                 (reply_valid),
        .reply_ready_o                 (reply_ready),
        .reply_opcode_i                (reply_opcode),
        .reply_seq_i                   (reply_seq),
        .reply_offset_i                (reply_offset),
        .reply_code_i                  (reply_code),
        .reply_state_i                 (reply_state),
        .byte_valid_o                  (boot2uart_tx_valid_o),
        .byte_data_o                   (boot2uart_tx_data_o),
        .byte_ready_i                  (uart2boot_tx_ready_i),
        .frame_done_o                  (reply_frame_done)
    );

endmodule