`timescale 1ns / 1ps

// 固定ACK/NACK格式的应答编码器：只编码上游已决定的字段，不判断命令或启动条件。
module boot_reply_tx (
    input  wire        clk_i,
    input  wire        rst_ni,

    input  wire        reply_valid_i,
    output wire        reply_ready_o,       // 空闲沿接收整份应答元数据
    input  wire [7:0]  reply_opcode_i,
    input  wire [15:0] reply_seq_i,
    input  wire [31:0] reply_offset_i,
    input  wire [7:0]  reply_code_i,
    input  wire [2:0]  reply_state_i,

    output wire        byte_valid_o,
    output reg  [7:0]  byte_data_o,
    input  wire        byte_ready_i,
    output wire        frame_done_o         // 关闭边界字节被接受的沿，不表示串口发送结束
);

    localparam [2:0] IDLE   = 3'd0;
    localparam [2:0] CLEAR  = 3'd1;
    localparam [2:0] OPEN   = 3'd2;
    localparam [2:0] SEND   = 3'd3;
    localparam [2:0] ESCAPE = 3'd4;
    localparam [2:0] CLOSE  = 3'd5;

    reg [2:0] state_q;
    reg [2:0] state_next;
    reg [4:0] index_q;                     // 0..15正文，16..19小端CRC尾
    reg [7:0] opcode_q;
    reg [15:0] seq_q;
    reg [31:0] offset_q;
    reg [7:0] code_q;
    reg [2:0] reply_state_q;
    reg [7:0] raw_byte;

    wire reply_fire;
    wire byte_fire;
    wire needs_escape;
    wire raw_complete;
    wire crc_byte_valid;
    wire crc_ready;
    wire [31:0] crc_value;

    // 1. 握手归属：单份元数据槽；编码完前不再接收另一份。
    assign reply_ready_o = rst_ni && (state_q == IDLE);
    assign reply_fire = reply_valid_i && reply_ready_o;
    assign byte_valid_o = rst_ni && ((state_q == OPEN) || (state_q == SEND) ||
                                   (state_q == ESCAPE) || (state_q == CLOSE));
    assign byte_fire = byte_valid_o && byte_ready_i;
    assign needs_escape = (raw_byte == 8'h7D) || (raw_byte == 8'h7E);
    assign raw_complete = byte_fire && (((state_q == SEND) && !needs_escape) ||
                                        (state_q == ESCAPE));
    assign frame_done_o = byte_fire && (state_q == CLOSE);
    assign crc_byte_valid = raw_complete && (index_q < 5'd16);

    // 2. 原始字节选择：头12字节、载荷4字节、CRC4字节，字段均按小端放置。
    always @(*) begin
        raw_byte = 8'd0;
        case (index_q)
            5'd0:  raw_byte = 8'h01;
            5'd1:  raw_byte = opcode_q;
            5'd2:  raw_byte = seq_q[7:0];
            5'd3:  raw_byte = seq_q[15:8];
            5'd4:  raw_byte = offset_q[7:0];
            5'd5:  raw_byte = offset_q[15:8];
            5'd6:  raw_byte = offset_q[23:16];
            5'd7:  raw_byte = offset_q[31:24];
            5'd8:  raw_byte = 8'h04;
            5'd9:  raw_byte = 8'h00;
            5'd10: raw_byte = 8'h00;
            5'd11: raw_byte = 8'h00;
            5'd12: raw_byte = code_q;
            5'd13: raw_byte = {5'd0, reply_state_q};
            5'd14: raw_byte = 8'h00;
            5'd15: raw_byte = 8'h00;
            5'd16: raw_byte = crc_value[7:0];
            5'd17: raw_byte = crc_value[15:8];
            5'd18: raw_byte = crc_value[23:16];
            5'd19: raw_byte = crc_value[31:24];
        endcase
    end

    // 3. 线路字节选择：转义前缀接受后，原始字节仍留在同一个index。
    always @(*) begin
        byte_data_o = 8'h00;
        case (state_q)
            OPEN, CLOSE: byte_data_o = 8'h7E;
            SEND: begin
                if (needs_escape) begin
                    byte_data_o = 8'h7D;
                end else begin
                    byte_data_o = raw_byte;
                end
            end
            ESCAPE: byte_data_o = raw_byte ^ 8'h20;
        endcase
    end

    // 4. 只对正文的原始字节累计CRC，不计算边界、转义前缀或CRC尾本身。
    // 第15字节完成沿更新CRC；同沿index变16，随后周期读到最终CRC低字节。
    crc32_stream u_frame_crc (
        .clk_i        (clk_i),
        .rst_ni       (rst_ni),
        .clear_i      (state_q == CLEAR),
        .byte_valid_i (crc_byte_valid),
        .byte_data_i  (raw_byte),
        .byte_ready_o (crc_ready),
        .crc_value_o  (crc_value)
    );

    // 5. 状态转移归属：输出等待期间不改变状态，转义第二字节完成才前进。
    always @(*) begin
        state_next = state_q;
        case (state_q)
            IDLE: begin
                if (reply_fire) begin
                    state_next = CLEAR;
                end
            end
            CLEAR: state_next = OPEN;
            OPEN: begin
                if (byte_fire) begin
                    state_next = SEND;
                end
            end
            SEND: begin
                if (byte_fire) begin
                    if (needs_escape) begin
                        state_next = ESCAPE;
                    end else if (index_q == 5'd19) begin
                        state_next = CLOSE;
                    end
                end
            end
            ESCAPE: begin
                if (byte_fire) begin
                    if (index_q == 5'd19) begin
                        state_next = CLOSE;
                    end else begin
                        state_next = SEND;
                    end
                end
            end
            CLOSE: begin
                if (byte_fire) begin
                    state_next = IDLE;
                end
            end
            default: state_next = IDLE;
        endcase
    end

    // 6. 状态、字节索引、元数据分别保存；无需整帧数组或第二份镜像有效信号。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q <= IDLE;
        end else begin
            state_q <= state_next;
        end
    end

    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            index_q <= 0;
        end else if (reply_fire) begin
            index_q <= 0;
        end else if (raw_complete && index_q < 5'd19) begin
            index_q <= index_q + 5'd1;
        end
    end

    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            opcode_q <= 0;
            seq_q <= 0;
            offset_q <= 0;
            code_q <= 0;
            reply_state_q <= 0;
        end else if (reply_fire) begin
            opcode_q <= reply_opcode_i;
            seq_q <= reply_seq_i;
            offset_q <= reply_offset_i;
            code_q <= reply_code_i;
            reply_state_q <= reply_state_i;
        end
    end

endmodule