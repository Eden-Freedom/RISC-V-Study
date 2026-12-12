`timescale 1ns/1ps

module fetch (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        redirect_fetch_i,
    input  wire [31:0] redirect_addr_fetch_i,

    output wire        if2bus_req_valid_o,
    output wire [31:0] if2bus_req_addr_o,
    input  wire        bus2if_req_ready_i,
    input  wire        bus2if_rsp_valid_i,
    input  wire [31:0] bus2if_rsp_data_i,
    input  wire        bus2if_rsp_err_i,
    output wire        if2bus_rsp_ready_o,

    output wire        valid_fetch_o,
    input  wire        ready_fetch_i,
    output wire [31:0] pc_fetch_o,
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
    reg         wait_jal_q;

    wire        req_fire;
    wire        rsp_fire;
    wire        req_blocked;
    wire        jal_received;

    assign if2bus_req_valid_o = request_valid_q;
    assign if2bus_req_addr_o  = request_pc_q;
    assign if2bus_rsp_ready_o = ready_fetch_i || discard_rsp_q;

    assign req_fire    = request_valid_q && bus2if_req_ready_i;
    assign req_blocked = request_valid_q && !bus2if_req_ready_i;
    assign rsp_fire    = bus2if_rsp_valid_i && if2bus_rsp_ready_o;

    // 2. 直接把同步读输出送往 ID。旧路径连同错误标志一起作废。
    assign valid_fetch_o      = rst_ni && bus2if_rsp_valid_i &&
                                !discard_rsp_q && !redirect_fetch_i;
    assign pc_fetch_o         = response_pc_q;
    assign instr_fetch_o      = bus2if_rsp_data_i;
    assign fault_fetch_o      = valid_fetch_o && bus2if_rsp_err_i;
    assign fault_addr_fetch_o = response_pc_q;

    // JAL 必定改变控制流。已送出的顺序请求仍须握手，此后等 EX 给真实目标。
    // 不在 IF 计算跳转目标，也不改变 JAL 的异常和写回语义。
    assign jal_received = valid_fetch_o && ready_fetch_i &&
                          !bus2if_rsp_err_i &&
                          (bus2if_rsp_data_i[6:0] == 7'b1101111);

    // 3. 驱动请求有效与 JAL 等待位。请求一旦被挡住，绝不能撤回。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            request_valid_q <= 1'b0;
            wait_jal_q      <= 1'b0;
        end else if (redirect_fetch_i) begin
            request_valid_q <= 1'b1;
            wait_jal_q      <= 1'b0;
        end else begin
            if (jal_received) begin
                wait_jal_q <= 1'b1;
            end

            if (req_blocked) begin
                request_valid_q <= 1'b1;
            end else begin
                request_valid_q <= !(wait_jal_q || jal_received);
            end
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
                target_q      <= redirect_addr_fetch_i;
                discard_req_q <= 1'b1;
            end else begin
                request_pc_q  <= redirect_addr_fetch_i;
                discard_req_q <= 1'b0;
            end
        end else if (req_fire) begin
            if (discard_req_q) begin
                request_pc_q  <= target_q;
                discard_req_q <= 1'b0;
            end else begin
                request_pc_q <= request_pc_q + 32'd4;
            end
        end
    end

    // 5. 响应标签随请求握手更新。替换时新请求的标签优先于旧响应清除。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            response_pc_q <= 32'd0;
            discard_rsp_q <= 1'b0;
        end else if (req_fire) begin
            response_pc_q <= request_pc_q;
            discard_rsp_q <= redirect_fetch_i || discard_req_q;
        end else if (rsp_fire) begin
            discard_rsp_q <= 1'b0;
        end else if (redirect_fetch_i && bus2if_rsp_valid_i) begin
            discard_rsp_q <= 1'b1;
        end
    end
endmodule
