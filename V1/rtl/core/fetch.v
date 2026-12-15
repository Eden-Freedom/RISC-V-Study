`timescale 1ns/1ps

module fetch (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        redirect_fetch_i,
    input  wire [31:0] redirect_addr_fetch_i,

    input  wire        train_valid_i,  // 本沿正常退休的条件分支
    input  wire [5:0]  train_index_i,  // 退休分支 PC 的 [7:2]
    input  wire        train_taken_i,  // 真实方向，1 为跳转

    output wire        if2bus_req_valid_o,
    output wire [31:0] if2bus_req_addr_o,
    input  wire        bus2if_req_ready_i,
    input  wire        bus2if_rsp_valid_i,
    input  wire [31:0] bus2if_rsp_data_i,
    input  wire        bus2if_rsp_err_i,
    output wire        if2bus_rsp_ready_o,

    output wire        clean_response_o,  // 无错且未被旧重定向丢弃的同步响应

    output wire        valid_fetch_o,
    input  wire        ready_fetch_i,
    output wire [31:0] pc_fetch_o,
    output wire [31:0] pred_pc_fetch_o,  // 本条的预测后继字节地址
    output wire [31:0] instr_fetch_o,
    output wire        fault_fetch_o,
    output wire [31:0] fault_addr_fetch_o
);
    // 1. 请求 PC 和响应 PC 分开。响应同拍被消费时允许接受下一个地址。
    reg         request_valid_q;
    reg  [31:0] request_pc_q;
    reg  [31:0] response_pc_q;
    reg         discard_req_q;
    reg         discard_rsp_q;
    reg  [31:0] target_q;
    reg         blocked_q;  // 上一沿请求受阻，高有效

    wire        req_fire;
    wire        rsp_fire;
    wire        req_blocked;
    assign if2bus_req_valid_o = request_valid_q;
    assign if2bus_rsp_ready_o = ready_fetch_i || discard_rsp_q;

    assign req_fire    = request_valid_q && bus2if_req_ready_i;
    assign req_blocked = request_valid_q && !bus2if_req_ready_i;
    assign rsp_fire    = bus2if_rsp_valid_i && if2bus_rsp_ready_o;

    // 只检查同步返回的标签与错误。当前 EX 能否让 ID 前进，由 EX 单独判断。
    assign clean_response_o = bus2if_rsp_valid_i && !bus2if_rsp_err_i && !discard_rsp_q;    

    // 2. 直接把同步读输出送往 ID。旧路径连同错误标志一起作废。
    assign valid_fetch_o      = rst_ni && bus2if_rsp_valid_i &&
                                !discard_rsp_q && !redirect_fetch_i;
    assign pc_fetch_o         = response_pc_q;
    assign instr_fetch_o      = bus2if_rsp_data_i;
    assign fault_fetch_o      = valid_fetch_o && bus2if_rsp_err_i;
    assign fault_addr_fetch_o = response_pc_q;
    // 2a. 64 个两位饱和计数器。00 强不跳，01 弱不跳，10 弱跳，11 强跳。
    // 高低位分别存成 64 位向量，读口和训练口均按字地址低 6 位寻址。
    reg  [63:0] bht_high_q;
    reg  [63:0] bht_low_q;
    wire [5:0]  read_index;
    wire [5:0]  train_index;
    wire [1:0]  train_state;
    reg  [1:0]  next_state;
    wire        predict_taken;

    assign read_index    = response_pc_q[7:2];
    assign train_index   = train_index_i;
    assign train_state   = {bht_high_q[train_index], bht_low_q[train_index]};
    assign predict_taken = bht_high_q[read_index];

    // 2b. 使用训练地址对应的当前值。实际跳则加一，不跳则减一，两端饱和。
    always @(*) begin
        case (train_state)
            2'b00: next_state = train_taken_i ? 2'b01 : 2'b00;
            2'b01: next_state = train_taken_i ? 2'b10 : 2'b00;
            2'b10: next_state = train_taken_i ? 2'b11 : 2'b01;
            2'b11: next_state = train_taken_i ? 2'b11 : 2'b10;
            default: next_state = 2'b01;
        endcase
    end

    // 2c. 同步复位到弱不跳。沿 N 查旧值，沿 N 后才看到新值，不向取指口旁路。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            bht_high_q <= 64'd0;
            bht_low_q  <= {64{1'b1}};
        end else if (train_valid_i) begin
            bht_high_q[train_index] <= next_state[1];
            bht_low_q[train_index]  <= next_state[0];
        end
    end
    // 3a. 同步 ROM 输出进入 ID 时并行预译码。B、J 低位补零，最高位符号扩展。
    wire [31:0] inst;
    wire [31:0] b_offset;
    wire [31:0] j_offset;
    wire        is_jal;
    wire        is_branch;
    wire        use_target;
    wire [31:0] offset;
    wire [31:0] predicted_target;

    assign inst        = bus2if_rsp_data_i;
    assign b_offset    = {{20{inst[31]}}, inst[7], inst[30:25], inst[11:8], 1'b0};
    assign j_offset    = {{12{inst[31]}}, inst[19:12], inst[20], inst[30:21], 1'b0};
    assign is_jal      = (inst[6:0] == 7'b1101111);
    assign is_branch   = (inst[6:0] == 7'b1100011);
    assign offset      = is_jal ? j_offset : b_offset;

    // 3b. 地址只依赖同步返回和寄存状态。EX 同沿纠错由第 4、5 段作废旧请求。
    assign predicted_target = response_pc_q + offset;
    assign use_target       = bus2if_rsp_valid_i && !bus2if_rsp_err_i &&
                              !discard_rsp_q && !discard_req_q && !blocked_q &&
                              (is_jal || (is_branch && predict_taken));

    assign if2bus_req_addr_o = use_target ? predicted_target : request_pc_q;
    assign pred_pc_fetch_o   = if2bus_req_addr_o;

    // 3c. 复位释放后的第一沿启动请求。受阻的下一拍禁用组合改址。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            request_valid_q <= 1'b0;
            blocked_q       <= 1'b0;
        end else begin
            request_valid_q <= 1'b1;
            blocked_q       <= req_blocked;
        end
    end

    // 4. 只有握手后才换地址。重定向撞上阻塞请求时，先记住最新目标。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            request_pc_q  <= 32'd0;
            target_q      <= 32'd0;
            discard_req_q <= 1'b0;
        end else if (redirect_fetch_i) begin
            if (req_blocked) begin
                request_pc_q  <= if2bus_req_addr_o;
                target_q      <= redirect_addr_fetch_i;
                discard_req_q <= 1'b1;
            end else begin
                request_pc_q  <= redirect_addr_fetch_i;
                discard_req_q <= 1'b0;
            end
        end else if (req_blocked) begin
            // 当前响应可能已经交付，沿后仍须给出同一个请求。
            request_pc_q <= if2bus_req_addr_o;
        end else if (req_fire) begin
            if (discard_req_q) begin
                request_pc_q  <= target_q;
                discard_req_q <= 1'b0;
            end else begin
                request_pc_q <= if2bus_req_addr_o + 32'd4;
            end
        end
    end

    // 5. 响应标签随请求握手更新。替换时新请求的标签优先于旧响应清除。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            response_pc_q <= 32'd0;
            discard_rsp_q <= 1'b0;
        end else if (req_fire) begin
            response_pc_q <= if2bus_req_addr_o;
            discard_rsp_q <= redirect_fetch_i || discard_req_q;
        end else if (rsp_fire) begin
            discard_rsp_q <= 1'b0;
        end else if (redirect_fetch_i && bus2if_rsp_valid_i) begin
            discard_rsp_q <= 1'b1;
        end
    end
endmodule
