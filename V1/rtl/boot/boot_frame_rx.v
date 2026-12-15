`timescale 1ns / 1ps

// 下载帧接收器：缓存→头/长度校验→独立CRC扫描→整帧交付，不连接ROM写端口。
module boot_frame_rx #(
    parameter integer INTER_BYTE_TIMEOUT = 12_500_000, // 50MHz下250ms，至少2拍
    parameter integer FRAME_TIMEOUT      = 25_000_000  // 50MHz下500ms，至少2拍
) (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        byte_valid_i,
    input  wire [7:0]  byte_data_i,
    output wire        byte_ready_o,

    output wire        frame_valid_o,
    input  wire        frame_ready_i,             // 读完全部需要的载荷后，才允许握手释放缓冲
    output reg  [7:0]  frame_opcode_o,
    output reg  [15:0] frame_seq_o,
    output reg  [31:0] frame_offset_o,
    output reg  [8:0]  frame_payload_len_o,        // 0到256，不能裁成8位
    output reg  [31:0] frame_crc_o,
    input  wire [7:0]  payload_index_i,            // 随机读取已验证载荷的第0到255字节
    output reg  [7:0]  payload_data_o,

    output reg        frame_drop_o,               // 单周期诊断事件，不是协议NACK
    output reg  [3:0]  drop_reason_o
);

    localparam [2:0] WAIT_FLAG = 3'd0;
    localparam [2:0] RECEIVE   = 3'd1;
    localparam [2:0] DROP      = 3'd2;
    localparam [2:0] HEADER    = 3'd3;
    localparam [2:0] CRC_CLEAR = 3'd4;
    localparam [2:0] CRC_FEED  = 3'd5;
    localparam [2:0] CRC_CHECK = 3'd6;
    localparam [2:0] HOLD      = 3'd7;

    localparam [3:0] BAD_LENGTH   = 4'd1;
    localparam [3:0] BAD_VERSION  = 4'd2;
    localparam [3:0] BAD_RESERVED = 4'd3;
    localparam [3:0] BAD_CRC      = 4'd4;
    localparam [3:0] BAD_ESCAPE   = 4'd5;
    localparam [3:0] TOO_LONG     = 4'd6;
    localparam [3:0] BYTE_TIMEOUT = 4'd7;
    localparam [3:0] TOTAL_TIMEOUT = 4'd8;

    reg [7:0] buffer [0:271];
    reg [2:0] state_q;
    reg [2:0] state_next;
    reg [8:0] count_q;
    reg escape_q;
    reg [8:0] body_length_q;
    reg [8:0] scan_index_q;
    reg [31:0] idle_count_q;
    reg [31:0] frame_count_q;
    reg [3:0] drop_next;

    wire input_fire;
    wire active_frame;
    wire idle_expired;
    wire frame_expired;
    wire decoded_valid;
    reg [7:0] decoded_data;
    wire buffer_write;
    wire [15:0] header_length;
    wire [16:0] expected_count;
    wire header_ok;
    wire crc_clear;
    wire crc_valid;
    wire crc_ready;
    reg [7:0] crc_byte;
    wire [31:0] crc_value;
    wire [31:0] received_crc;

    // 1. 字节接收与转义：原始7E的边界优先，7D后一个非边界字节异或20。
    assign byte_ready_o = rst_ni && ((state_q == WAIT_FLAG) || (state_q == RECEIVE) || (state_q == DROP));
    assign input_fire = byte_valid_i && byte_ready_o;
    assign active_frame = (count_q != 0) || escape_q;
    assign idle_expired = active_frame && !input_fire && (idle_count_q >= INTER_BYTE_TIMEOUT - 1);
    assign frame_expired = active_frame && (frame_count_q >= FRAME_TIMEOUT - 1);
    assign decoded_valid = input_fire && (byte_data_i != 8'h7E) &&
                           (escape_q || (byte_data_i != 8'h7D));
    assign buffer_write = (state_q == RECEIVE) && decoded_valid && (count_q < 9'd272) &&
                          !idle_expired && !frame_expired;

    always @(*) begin
        decoded_data = byte_data_i;
        if (escape_q) begin
            decoded_data = byte_data_i ^ 8'h20;
        end
    end

    // 2. 头字段/CRC范围：HEADER时至少已有16字节，长度在16位上检查后才缩到9位。
    assign header_length = {buffer[9], buffer[8]};
    assign expected_count = 17'd16 + {1'b0, header_length};
    assign header_ok = (buffer[0] == 8'd1) && (buffer[10] == 0) && (buffer[11] == 0) &&
                       (header_length <= 16'd256) && ({8'd0, count_q} == expected_count);
    assign received_crc = {buffer[body_length_q + 9'd3], buffer[body_length_q + 9'd2],
                           buffer[body_length_q + 9'd1], buffer[body_length_q]};
    assign crc_clear = (state_q == CRC_CLEAR);
    assign crc_valid = (state_q == CRC_FEED);
    assign frame_valid_o = rst_ni && (state_q == HOLD);

    always @(*) begin
        crc_byte = 8'd0;
        if (state_q == CRC_FEED) begin
            crc_byte = buffer[scan_index_q];
        end
    end

    // 3. 状态转移及诊断组合条件：校验失败不暴露元数据，也不交付载荷。
    always @(*) begin
        state_next = state_q;
        drop_next = 4'd0;

        case (state_q)
            WAIT_FLAG, DROP: begin
                if (input_fire && byte_data_i == 8'h7E) begin
                    state_next = RECEIVE;
                end
            end

            RECEIVE: begin
                if (frame_expired) begin
                    state_next = DROP;
                    if (input_fire && byte_data_i == 8'h7E) begin
                        state_next = RECEIVE;
                    end
                    drop_next = TOTAL_TIMEOUT;
                end else if (idle_expired) begin
                    state_next = DROP;
                    drop_next = BYTE_TIMEOUT;
                end else if (input_fire) begin
                    if (byte_data_i == 8'h7E) begin
                        if (escape_q) begin
                            drop_next = BAD_ESCAPE;
                        end else if (count_q != 0) begin
                            if (count_q < 9'd16) begin
                                drop_next = BAD_LENGTH;
                            end else begin
                                state_next = HEADER;
                            end
                        end
                    end else if (decoded_valid && count_q == 9'd272) begin
                        state_next = DROP;
                        drop_next = TOO_LONG;
                    end
                end
            end

            HEADER: begin
                if (header_ok) begin
                    state_next = CRC_CLEAR;
                end else begin
                    state_next = RECEIVE;
                    if (buffer[0] != 8'd1) begin
                        drop_next = BAD_VERSION;
                    end else if (buffer[10] != 0 || buffer[11] != 0) begin
                        drop_next = BAD_RESERVED;
                    end else begin
                        drop_next = BAD_LENGTH;
                    end
                end
            end

            CRC_CLEAR: begin
                state_next = CRC_FEED;
            end

            CRC_FEED: begin
                if (crc_ready && (scan_index_q + 9'd1 == body_length_q)) begin
                    state_next = CRC_CHECK;
                end
            end

            CRC_CHECK: begin
                if (crc_value == received_crc) begin
                    state_next = HOLD;
                end else begin
                    state_next = RECEIVE;
                    drop_next = BAD_CRC;
                end
            end

            HOLD: begin
                if (frame_ready_i) begin
                    state_next = RECEIVE;
                end
            end
        endcase
    end

    // 4. 状态唯一驱动：关闭边界同时可作为下一帧起始边界，拒帧后不必多丢一帧。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q <= WAIT_FLAG;
        end else begin
            state_q <= state_next;
        end
    end

    // 5. 接收索引/转义归属：退出接收后由缓存保存数据，重新接收从0开始。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            count_q <= 9'd0;
            escape_q <= 1'b0;
        end else if (state_q != RECEIVE) begin
            count_q <= 9'd0;
            escape_q <= 1'b0;
        end else if (input_fire) begin
            if (byte_data_i == 8'h7E) begin
                escape_q <= 1'b0;
                if (state_next != HEADER) begin
                    count_q <= 9'd0;
                end
            end else if (escape_q) begin
                escape_q <= 1'b0;
                if (buffer_write) begin
                    count_q <= count_q + 9'd1;
                end
            end else if (byte_data_i == 8'h7D) begin
                escape_q <= 1'b1;
            end else if (buffer_write) begin
                count_q <= count_q + 9'd1;
            end
        end
    end

    // 6. 唯一缓存写端口：不复位数组，校验和HOLD阶段没有写入。
    always @(posedge clk_i) begin
        if (buffer_write) begin
            buffer[count_q] <= decoded_data;
        end
    end

    // 7. CRC扫描索引归属：最后正文在FEED沿更新CRC，下一CHECK周期才比较尾部。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            body_length_q <= 9'd0;
            scan_index_q <= 9'd0;
        end else begin
            if (state_q == HEADER && header_ok) begin
                body_length_q <= 9'd12 + header_length[8:0];
            end
            if (state_q == CRC_CLEAR) begin
                scan_index_q <= 9'd0;
            end else if (state_q == CRC_FEED && crc_ready) begin
                scan_index_q <= scan_index_q + 9'd1;
            end
        end
    end

    // 8. 超时计数归属：只针对不完整接收，处理中和下游阻塞时不计时。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            idle_count_q <= 32'd0;
            frame_count_q <= 32'd0;
        end else if (state_q != RECEIVE || !active_frame || (input_fire && byte_data_i == 8'h7E)) begin
            idle_count_q <= 32'd0;
            frame_count_q <= 32'd0;
        end else begin
            frame_count_q <= frame_count_q + 32'd1;
            if (input_fire) begin
                idle_count_q <= 32'd0;
            end else begin
                idle_count_q <= idle_count_q + 32'd1;
            end
        end
    end

    // 9. 诊断事件归属：仅一个周期，理由编码是本模块诊断，不直接当NACK协议码发送。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            frame_drop_o <= 1'b0;
            drop_reason_o <= 4'd0;
        end else begin
            frame_drop_o <= (drop_next != 0);
            drop_reason_o <= drop_next;
        end
    end

    // 10. 整帧输出：仅HOLD可见，载荷索引超出已验证长度时返回0。
    always @(*) begin
        frame_opcode_o = 8'd0;
        frame_seq_o = 16'd0;
        frame_offset_o = 32'd0;
        frame_payload_len_o = 9'd0;
        frame_crc_o = 32'd0;
        payload_data_o = 8'd0;
        if (frame_valid_o) begin
            frame_opcode_o = buffer[1];
            frame_seq_o = {buffer[3], buffer[2]};
            frame_offset_o = {buffer[7], buffer[6], buffer[5], buffer[4]};
            frame_payload_len_o = header_length[8:0];
            frame_crc_o = received_crc;
            if ({1'b0, payload_index_i} < header_length[8:0]) begin
                payload_data_o = buffer[9'd12 + {1'b0, payload_index_i}];
            end
        end
    end

    // 11. 复用已验收CRC，不复制另一份多项式逻辑。
    crc32_stream u_crc (
        .clk_i                        (clk_i),
        .rst_ni                       (rst_ni),
        .clear_i                      (crc_clear),
        .byte_valid_i                 (crc_valid),
        .byte_data_i                  (crc_byte),
        .byte_ready_o                 (crc_ready),
        .crc_value_o                  (crc_value)
    );

endmodule