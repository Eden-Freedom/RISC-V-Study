`timescale 1ns / 1ps

// S7.3c命令执行：BEGIN/DATA/END及RUN进入ARMED；UART排空与CPU释放后续接入。
module boot_command_exec (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        frame_valid_i,
    output wire        frame_ready_o,            // 应答元数据被消费的沿才释放接收缓存
    input  wire [7:0]  frame_opcode_i,
    input  wire [15:0] frame_seq_i,
    input  wire [31:0] frame_offset_i,
    input  wire [8:0]  frame_payload_len_i,
    input  wire [31:0] frame_crc_i,
    output wire [7:0]  payload_index_o,
    input  wire [7:0]  payload_data_i,

    output wire        boot2bus_req_valid_o,
    output wire        boot2bus_req_write_o,
    output wire [31:0] boot2bus_req_addr_o,
    output wire [2:0]  boot2bus_req_size_o,
    output wire [31:0] boot2bus_req_wdata_o,
    input  wire        bus2boot_req_ready_i,
    input  wire        bus2boot_rsp_valid_i,
    input  wire [31:0] bus2boot_rsp_data_i,       // END成功读响应锁存后逐字节送CRC
    input  wire        bus2boot_rsp_err_i,
    output wire        boot2bus_rsp_ready_o,

    output wire        reply_valid_o,
    input  wire        reply_ready_i,
    output wire [7:0]  reply_opcode_o,
    output wire [15:0] reply_seq_o,
    output wire [31:0] reply_offset_o,
    output wire [7:0]  reply_code_o,
    output wire [2:0]  reply_state_o,
    output wire [2:0]  session_state_o,
    output wire [31:0] committed_bytes_o,
    output wire [15:0] expected_seq_o,
    output wire [31:0] image_length_o,
    output wire [31:0] expected_image_crc_o,
    output wire        image_valid_o             // 唯一镜像有效输出，VERIFIED及ARMED期间为1
);

    localparam [3:0] IDLE = 4'd0;
    localparam [3:0] CLASSIFY = 4'd1;
    localparam [3:0] BEGIN_BYTES = 4'd2;
    localparam [3:0] BEGIN_CHECK = 4'd3;
    localparam [3:0] DATA_CHECK = 4'd4;
    localparam [3:0] WORD_BYTES = 4'd5;
    localparam [3:0] BUS_REQUEST = 4'd6;
    localparam [3:0] BUS_RESPONSE = 4'd7;
    localparam [3:0] COMMIT = 4'd8;
    localparam [3:0] REPLY = 4'd9;
    localparam [3:0] END_CHECK = 4'd10;
    localparam [3:0] CRC_CLEAR = 4'd11;
    localparam [3:0] READ_REQUEST = 4'd12;
    localparam [3:0] READ_RESPONSE = 4'd13;
    localparam [3:0] CRC_BYTES = 4'd14;
    localparam [3:0] CRC_CHECK = 4'd15;
    localparam [2:0] VERIFY = 3'd2;
    localparam [2:0] VERIFIED = 3'd3;
    localparam [2:0] ARMED = 3'd4;              // 已接受RUN，仍属于BOOT会话，未释放CPU
    localparam [7:0] IMAGE_CRC = 8'd7;
    localparam [2:0] WAIT_BEGIN = 3'd0;
    localparam [2:0] RECEIVE = 3'd1;
    localparam [2:0] ERROR = 3'd5;
    localparam [7:0] BAD_LENGTH = 8'd3;
    localparam [7:0] BAD_ORDER = 8'd4;
    localparam [7:0] OUT_OF_RANGE = 8'd5;
    localparam [7:0] BUS_ERROR = 8'd6;
    localparam [7:0] NOT_VERIFIED = 8'd8;
    localparam [7:0] BUSY = 8'd9;
    localparam [7:0] CONFLICT = 8'd10;

    reg [3:0] state_q;
    reg [3:0] state_next;
    reg [7:0] opcode_q;
    reg [15:0] seq_q;
    reg [31:0] offset_q;
    reg [8:0] length_q;
    reg [31:0] frame_crc_q;
    reg [8:0] cursor_q;
    reg [31:0] begin_length_q;
    reg [31:0] begin_entry_q;
    reg [31:0] begin_crc_q;
    reg [31:0] word_q;
    reg [2:0] session_q;
    reg [31:0] committed_q;
    reg [15:0] expected_seq_q;
    reg [31:0] image_length_q;
    reg [31:0] image_crc_q;
    reg cache_valid_q;
    reg [7:0] cache_opcode_q;
    reg [15:0] cache_seq_q;
    reg [31:0] cache_offset_q;
    reg [8:0] cache_length_q;
    reg [31:0] cache_crc_q;
    reg [31:0] cache_committed_q;
    reg [7:0] reply_code_q;
    reg [31:0] reply_offset_q;
    reg [2:0] reply_state_q;
    reg [7:0] classify_code;
    reg [7:0] begin_code;
    reg [7:0] data_code;
    wire duplicate_seq;
    wire duplicate_match;
    wire [32:0] packet_end;
    wire request_fire;
    wire response_fire;
    wire begin_commit;
    wire data_commit;
    wire write_failed;
    reg [7:0] end_code;
    reg [31:0] read_addr_q;
    reg [31:0] read_word_q;
    reg [1:0] read_lane_q;
    reg [7:0] crc_byte;
    wire crc_ready;
    wire [31:0] readback_crc;
    wire crc_fire;
    wire end_start;
    wire end_commit;
    wire run_commit;                           // 仅首次合法RUN分类成功的一拍，重放不再次提交
    wire read_failed;
    wire crc_failed;

    // 1. 接口归属：DATA写与END读均固定word，帧缓存保持到REPLY被消费。
    assign payload_index_o = cursor_q[7:0];
    assign boot2bus_req_valid_o = rst_ni &&
                                  ((state_q == BUS_REQUEST) || (state_q == READ_REQUEST));
    assign boot2bus_req_write_o = (state_q == BUS_REQUEST);
    assign boot2bus_req_size_o = 3'd2;
    assign boot2bus_req_addr_o = (state_q == READ_REQUEST) ? read_addr_q :
                                 offset_q + {23'd0, cursor_q[8:2], 2'b00};
    assign boot2bus_req_wdata_o = word_q;
    assign boot2bus_rsp_ready_o = rst_ni &&
                                  ((state_q == BUS_RESPONSE) || (state_q == READ_RESPONSE));
    assign request_fire = boot2bus_req_valid_o && bus2boot_req_ready_i;
    assign response_fire = boot2bus_rsp_ready_o && bus2boot_rsp_valid_i;
    assign reply_valid_o = rst_ni && (state_q == REPLY);
    assign frame_ready_o = reply_valid_o && reply_ready_i;
    assign reply_opcode_o = (reply_code_q == 0) ? 8'h80 : 8'h81;
    assign reply_seq_o = seq_q;
    assign reply_offset_o = reply_offset_q;
    assign reply_code_o = reply_code_q;
    assign reply_state_o = reply_state_q;
    assign session_state_o = session_q;
    assign committed_bytes_o = committed_q;
    assign expected_seq_o = expected_seq_q;
    assign image_length_o = image_length_q;
    assign expected_image_crc_o = image_crc_q;
    assign packet_end = {1'b0, offset_q} + {24'd0, length_q};
    assign duplicate_seq = cache_valid_q && (seq_q == cache_seq_q);
    assign duplicate_match = duplicate_seq && (opcode_q == cache_opcode_q) &&
                             (offset_q == cache_offset_q) && (length_q == cache_length_q) &&
                             (frame_crc_q == cache_crc_q);
    assign begin_commit = (state_q == BEGIN_CHECK) && (begin_code == 0);
    assign data_commit = (state_q == COMMIT);
    assign write_failed = (state_q == BUS_RESPONSE) && response_fire && bus2boot_rsp_err_i;

    // ARMED保留END已经证明的镜像有效性；不能因接受RUN而撤销授权。
    assign image_valid_o = rst_ni && ((session_q == VERIFIED) || (session_q == ARMED));
    assign end_start = (state_q == END_CHECK) && (end_code == 0);
    assign end_commit = (state_q == CRC_CHECK) && (readback_crc == image_crc_q);
    assign run_commit = (state_q == CLASSIFY) && (opcode_q == 8'h04) &&
                        (classify_code == 0) && !duplicate_match;
    assign crc_failed = (state_q == CRC_CHECK) && (readback_crc != image_crc_q);
    assign read_failed = (state_q == READ_RESPONSE) && response_fire && bus2boot_rsp_err_i;
    assign crc_fire = (state_q == CRC_BYTES) && crc_ready;

    // 1a. 读回CRC数据路径：仅成功读响应进入本word寄存器，低字节先累加。
    crc32_stream u_image_crc (
        .clk_i        (clk_i),
        .rst_ni       (rst_ni),
        .clear_i      (state_q == CRC_CLEAR),
        .byte_valid_i (state_q == CRC_BYTES),
        .byte_data_i  (crc_byte),
        .byte_ready_o (crc_ready),
        .crc_value_o  (readback_crc)
    );

    always @(*) begin
        case (read_lane_q)
            2'd0: crc_byte = read_word_q[7:0];
            2'd1: crc_byte = read_word_q[15:8];
            2'd2: crc_byte = read_word_q[23:16];
            2'd3: crc_byte = read_word_q[31:24];
        endcase
    end

    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            read_addr_q <= 0;
            read_word_q <= 0;
            read_lane_q <= 0;
        end else if (end_start) begin
            read_addr_q <= 0;
            read_lane_q <= 0;
        end else if (state_q == READ_RESPONSE && response_fire && !bus2boot_rsp_err_i) begin
            read_word_q <= bus2boot_rsp_data_i;
            read_lane_q <= 0;
        end else if (crc_fire) begin
            if (read_lane_q == 2'd3) begin
                // 32位完成计数可表示65536；最后word之后不再发读请求。
                read_addr_q <= read_addr_q + 32'd4;
                read_lane_q <= 0;
            end else begin
                read_lane_q <= read_lane_q + 2'd1;
            end
        end
    end

    // 2. 分类错误：ERROR只能系统复位退出；同seq但指纹不同为CONFLICT，不再执行写入。
    always @(*) begin
        classify_code = 8'd0;
        if (session_q == ERROR) begin
            classify_code = BUSY;
        end else if (duplicate_seq) begin
            if (!duplicate_match) begin
                classify_code = CONFLICT;
            end
        end else if (session_q == ARMED) begin
            // 最后成功RUN已在上面处理重传/冲突；其他命令不得改变ARMED或访问ROM。
            classify_code = BUSY;
        end else begin
            case (opcode_q)
                8'h01: begin
                    if (session_q != WAIT_BEGIN && (session_q != RECEIVE || committed_q != 0)) begin
                        classify_code = BUSY;
                    end else if (length_q != 9'd12) begin
                        classify_code = BAD_LENGTH;
                    end else if (seq_q != 0 || offset_q != 0) begin
                        classify_code = BAD_ORDER;
                    end
                end
                8'h02: begin
                    if (session_q != RECEIVE) begin
                        classify_code = BAD_ORDER;
                    end
                end
                8'h03: begin
                    if (session_q != RECEIVE) begin
                        classify_code = NOT_VERIFIED;
                    end
                end
                8'h04: begin
                    // 只接受END成功后的下一seq；字段拒绝不覆盖最后成功END缓存。
                    if (session_q != VERIFIED) begin
                        classify_code = NOT_VERIFIED;
                    end else if (length_q != 0) begin
                        classify_code = BAD_LENGTH;
                    end else if (seq_q != expected_seq_q || offset_q != 0) begin
                        classify_code = BAD_ORDER;
                    end
                end
                default: begin
                    classify_code = BAD_ORDER;
                end
            endcase
        end
    end

    // 3. BEGIN元数据检查和DATA整包检查：33位范围检查必须先于任何BUS_REQUEST。
    always @(*) begin
        begin_code = 8'd0;
        if (begin_length_q < 32'd4 || begin_length_q > 32'd65536 || begin_entry_q != 0) begin
            begin_code = OUT_OF_RANGE;
        end else if (begin_length_q[1:0] != 0) begin
            begin_code = BAD_LENGTH;
        end

        // END先验证命令字段及已提交长度，拒绝路径不能进入读请求。
        end_code = 8'd0;
        if (length_q != 0) begin
            end_code = BAD_LENGTH;
        end else if (seq_q != expected_seq_q || offset_q != image_length_q) begin
            end_code = BAD_ORDER;
        end else if (committed_q != image_length_q) begin
            end_code = BAD_LENGTH;
        end

        data_code = 8'd0;
        if (length_q < 9'd4 || length_q > 9'd256 || length_q[1:0] != 0 || offset_q[1:0] != 0) begin
            data_code = BAD_LENGTH;
        end else if (packet_end > {1'b0, image_length_q} || packet_end > 33'd65536) begin
            data_code = OUT_OF_RANGE;
        end else if (seq_q != expected_seq_q || offset_q != committed_q) begin
            data_code = BAD_ORDER;
        end
    end

    // 4. 执行状态转移：只有成功响应才能准备下一word，最后成功响应后才整包COMMIT。
    always @(*) begin
        state_next = state_q;
        case (state_q)
            IDLE: begin
                if (frame_valid_i) begin
                    state_next = CLASSIFY;
                end
            end
            CLASSIFY: begin
                if (classify_code != 0 || duplicate_match) begin
                    state_next = REPLY;
                end else if (opcode_q == 8'h01) begin
                    state_next = BEGIN_BYTES;
                end else if (opcode_q == 8'h03) begin
                    state_next = END_CHECK;
                end else if (opcode_q == 8'h04) begin
                    // 无载荷、无总线事务；本沿提交会话与应答，下一周期呈现REPLY。
                    state_next = REPLY;
                end else begin
                    state_next = DATA_CHECK;
                end
            end
            BEGIN_BYTES: begin
                if (cursor_q == 9'd11) begin
                    state_next = BEGIN_CHECK;
                end
            end
            BEGIN_CHECK: begin
                state_next = REPLY;
            end
            DATA_CHECK: begin
                if (data_code != 0) begin
                    state_next = REPLY;
                end else begin
                    state_next = WORD_BYTES;
                end
            end
            WORD_BYTES: begin
                if (cursor_q[1:0] == 2'b11) begin
                    state_next = BUS_REQUEST;
                end
            end
            BUS_REQUEST: begin
                if (request_fire) begin
                    state_next = BUS_RESPONSE;
                end
            end
            BUS_RESPONSE: begin
                if (response_fire) begin
                    if (bus2boot_rsp_err_i) begin
                        state_next = REPLY;
                    end else if (cursor_q + 9'd1 == length_q) begin
                        state_next = COMMIT;
                    end else begin
                        state_next = WORD_BYTES;
                    end
                end
            end
            COMMIT: begin
                state_next = REPLY;
            end
            END_CHECK: begin
                if (end_code != 0) begin
                    state_next = REPLY;
                end else begin
                    state_next = CRC_CLEAR;
                end
            end
            CRC_CLEAR: begin
                state_next = READ_REQUEST;
            end
            READ_REQUEST: begin
                if (request_fire) begin
                    state_next = READ_RESPONSE;
                end
            end
            READ_RESPONSE: begin
                if (response_fire) begin
                    if (bus2boot_rsp_err_i) begin
                        state_next = REPLY;
                    end else begin
                        state_next = CRC_BYTES;
                    end
                end
            end
            CRC_BYTES: begin
                if (crc_fire && read_lane_q == 2'd3) begin
                    if (read_addr_q + 32'd4 == image_length_q) begin
                        state_next = CRC_CHECK;
                    end else begin
                        state_next = READ_REQUEST;
                    end
                end
            end
            CRC_CHECK: begin
                // 最后字节在上一沿被CRC接受，此周期才读取更新后的最终值。
                state_next = REPLY;
            end
            REPLY: begin
                if (reply_ready_i) begin
                    state_next = IDLE;
                end
            end
            default: begin
                state_next = IDLE;
            end
        endcase
    end

    // 5. 状态及当前命令各自归属：捕获元数据不意味着释放载荷缓存。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            state_q <= IDLE;
        end else begin
            state_q <= state_next;
        end
    end

    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            opcode_q <= 0;
            seq_q <= 0;
            offset_q <= 0;
            length_q <= 0;
            frame_crc_q <= 0;
        end else if (state_q == IDLE && frame_valid_i) begin
            opcode_q <= frame_opcode_i;
            seq_q <= frame_seq_i;
            offset_q <= frame_offset_i;
            length_q <= frame_payload_len_i;
            frame_crc_q <= frame_crc_i;
        end
    end

    // 6. 载荷索引归属：第四字节后在REQ/RSP保持，成功响应才前进到下一word。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            cursor_q <= 0;
        end else if ((state_q == CLASSIFY && state_next == BEGIN_BYTES) ||
                     (state_q == DATA_CHECK && data_code == 0)) begin
            cursor_q <= 0;
        end else if (state_q == BEGIN_BYTES && cursor_q < 9'd11) begin
            cursor_q <= cursor_q + 9'd1;
        end else if (state_q == WORD_BYTES && cursor_q[1:0] != 2'b11) begin
            cursor_q <= cursor_q + 9'd1;
        end else if (state_q == BUS_RESPONSE && response_fire && !bus2boot_rsp_err_i &&
                     cursor_q + 9'd1 != length_q) begin
            cursor_q <= cursor_q + 9'd1;
        end
    end

    // 7. BEGIN三个32位字段按小端采样，最后CRC字节在BEGIN_CHECK之前已经锁存。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            begin_length_q <= 0;
            begin_entry_q <= 0;
            begin_crc_q <= 0;
        end else if (state_q == BEGIN_BYTES) begin
            case (cursor_q)
                0: begin_length_q[7:0] <= payload_data_i;
                1: begin_length_q[15:8] <= payload_data_i;
                2: begin_length_q[23:16] <= payload_data_i;
                3: begin_length_q[31:24] <= payload_data_i;
                4: begin_entry_q[7:0] <= payload_data_i;
                5: begin_entry_q[15:8] <= payload_data_i;
                6: begin_entry_q[23:16] <= payload_data_i;
                7: begin_entry_q[31:24] <= payload_data_i;
                8: begin_crc_q[7:0] <= payload_data_i;
                9: begin_crc_q[15:8] <= payload_data_i;
                10: begin_crc_q[23:16] <= payload_data_i;
                11: begin_crc_q[31:24] <= payload_data_i;
            endcase
        end
    end

    // 8. DATA单词唯一驱动：四字节都采齐后才进入REQ，没有一拍load_we旁路。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            word_q <= 0;
        end else if (state_q == WORD_BYTES) begin
            case (cursor_q[1:0])
                0: word_q[7:0] <= payload_data_i;
                1: word_q[15:8] <= payload_data_i;
                2: word_q[23:16] <= payload_data_i;
                3: word_q[31:24] <= payload_data_i;
            endcase
        end
    end

    // 9. 会话/进度归属：DATA整包成功推进字节数；END成功推进seq；读写/CRC失败进入ERROR。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            session_q <= WAIT_BEGIN;
            committed_q <= 0;
            expected_seq_q <= 0;
            image_length_q <= 0;
            image_crc_q <= 0;
        end else if (begin_commit) begin
            session_q <= RECEIVE;
            committed_q <= 0;
            expected_seq_q <= 16'd1;
            image_length_q <= begin_length_q;
            image_crc_q <= begin_crc_q;
        end else if (data_commit) begin
            committed_q <= packet_end[31:0];
            expected_seq_q <= seq_q + 16'd1;
        end else if (end_start) begin
            session_q <= VERIFY;
        end else if (end_commit) begin
            session_q <= VERIFIED;
            expected_seq_q <= seq_q + 16'd1;
        end else if (run_commit) begin
            session_q <= ARMED;
            expected_seq_q <= seq_q + 16'd1;
        end else if (write_failed || read_failed || crc_failed) begin
            session_q <= ERROR;
        end
    end

    // 10. 只缓存最后成功命令的身份和ACK进度，NACK不覆盖它；ERROR先于重放检查。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            cache_valid_q <= 0;
            cache_opcode_q <= 0;
            cache_seq_q <= 0;
            cache_offset_q <= 0;
            cache_length_q <= 0;
            cache_crc_q <= 0;
            cache_committed_q <= 0;
        end else if (begin_commit || data_commit || end_commit || run_commit) begin
            cache_valid_q <= 1;
            cache_opcode_q <= opcode_q;
            cache_seq_q <= seq_q;
            cache_offset_q <= offset_q;
            cache_length_q <= length_q;
            cache_crc_q <= frame_crc_q;
            if (begin_commit) begin
                cache_committed_q <= 0;
            end else if (run_commit) begin
                // RUN的请求offset为0，但ACK offset必须仍回报完整镜像的已提交长度。
                cache_committed_q <= committed_q;
            end else begin
                cache_committed_q <= packet_end[31:0];
            end
        end
    end

    // 11. 应答元数据唯一驱动：进入REPLY前锁存，等待编码器ready时全部保持。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            reply_code_q <= 0;
            reply_offset_q <= 0;
            reply_state_q <= WAIT_BEGIN;
        end else if (state_q == CLASSIFY && (classify_code != 0 || duplicate_match || run_commit)) begin
            reply_code_q <= classify_code;
            if (run_commit) begin
                reply_state_q <= ARMED;
            end else begin
                reply_state_q <= session_q;
            end
            if (run_commit) begin
                reply_offset_q <= committed_q;
            end else if (classify_code == 0) begin
                reply_offset_q <= cache_committed_q;
            end else begin
                reply_offset_q <= committed_q;
            end
        end else if (state_q == BEGIN_CHECK) begin
            reply_code_q <= begin_code;
            if (begin_code == 0) begin
                reply_offset_q <= 0;
                reply_state_q <= RECEIVE;
            end else begin
                reply_offset_q <= committed_q;
                reply_state_q <= session_q;
            end
        end else if (state_q == DATA_CHECK && data_code != 0) begin
            reply_code_q <= data_code;
            reply_offset_q <= committed_q;
            reply_state_q <= session_q;
        end else if (state_q == END_CHECK && end_code != 0) begin
            reply_code_q <= end_code;
            reply_offset_q <= committed_q;
            reply_state_q <= session_q;
        end else if (state_q == CRC_CHECK) begin
            if (end_commit) begin
                reply_code_q <= 0;
                reply_state_q <= VERIFIED;
            end else begin
                reply_code_q <= IMAGE_CRC;
                reply_state_q <= ERROR;
            end
            reply_offset_q <= committed_q;
        end else if (write_failed || read_failed) begin
            reply_code_q <= BUS_ERROR;
            reply_offset_q <= committed_q;
            reply_state_q <= ERROR;
        end else if (data_commit) begin
            reply_code_q <= 0;
            reply_offset_q <= packet_end[31:0];
            reply_state_q <= RECEIVE;
        end
    end

endmodule