`timescale 1ns / 1ps

// CRC-32/ISO-HDLC字节累加器：反射多项式EDB88320，初值及最终异或均FFFFFFFF。
// crc_value_o始终给出当前已接受前缀的最终形式；长度/最后字节由调用者计数。
module crc32_stream (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        clear_i,                  // 同步开始新消息，高有效，优先于接收字节
    input  wire        byte_valid_i,
    input  wire [7:0]  byte_data_i,
    output wire        byte_ready_o,
    output wire [31:0] crc_value_o
);

    localparam [31:0] CRC_INITIAL = 32'hFFFF_FFFF;
    localparam [31:0] CRC_POLY    = 32'hEDB8_8320;
    localparam [31:0] CRC_XOROUT  = 32'hFFFF_FFFF;

    reg [31:0] crc_state_q;
    reg [31:0] crc_after_byte;
    wire [31:0] crc_input_xor;
    wire byte_fire;
    integer bit_number;

    // 1. 接收和结果归属：清除期间ready=0，此时有效字节没有被接受。
    assign byte_ready_o = rst_ni && !clear_i;
    assign byte_fire    = byte_valid_i && byte_ready_o;
    assign crc_input_xor = crc_state_q ^ {24'd0, byte_data_i};
    assign crc_value_o   = crc_state_q ^ CRC_XOROUT;

    // 2. 一个字节的组合计算：新字节先异或低8位，再从最低位开始处理8次。
    // 固定8次for展开为组合逻辑，不是接收一字节后再等待8个时钟。
    always @(*) begin
        crc_after_byte = crc_input_xor;

        for (bit_number = 0; bit_number < 8; bit_number = bit_number + 1) begin
            if (crc_after_byte[0]) begin
                crc_after_byte = (crc_after_byte >> 1) ^ CRC_POLY;
            end else begin
                crc_after_byte = crc_after_byte >> 1;
            end
        end
    end

    // 3. 唯一CRC状态驱动块：复位/clear恢复初值，只有真正握手才累计一次。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            crc_state_q <= CRC_INITIAL;
        end else if (clear_i) begin
            crc_state_q <= CRC_INITIAL;
        end else if (byte_fire) begin
            crc_state_q <= crc_after_byte;
        end
    end

endmodule