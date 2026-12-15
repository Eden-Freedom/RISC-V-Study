`timescale 1ns / 1ps

// 64 KiB程序存储的AHB接口：所有读写共用instr_rom的一个同步端口。
module ahb_rom_slave (
    input  wire        clk_i,                    // 总线时钟，上升沿采样
    input  wire        rst_ni,                   // 低有效同步复位，不清存储阵列

    // CPU 取指直连。请求、响应各自以 valid 和 ready 同为 1 的上升沿为准。
    input  wire        mode_boot_i,             // 1 仅允许原 BOOT 路径
    input  wire        if2bus_req_valid_i,
    input  wire [31:0] if2bus_req_addr_i,       // 完整字节地址
    output wire        bus2if_req_ready_o,
    output wire        bus2if_rsp_valid_o,
    output reg  [31:0] bus2if_rsp_data_o,
    output wire        bus2if_rsp_err_o,        // 1 表示取指访问错误
    input  wire        if2bus_rsp_ready_i,

    input  wire        ahb2rom_hsel_i,           // 当前地址相位选择，高有效
    input  wire        ahb2slv_hready_i,         // 所有目标共用的全局HREADY
    input  wire [31:0] mst2ahb_haddr_i,          // 完整32位字节地址
    input  wire [ 1:0] mst2ahb_htrans_i,         // bit1为1表示有效地址传输
    input  wire        mst2ahb_hwrite_i,         // 地址相位方向，1写0读
    input  wire [ 2:0] mst2ahb_hsize_i,          // 000字节、001半字、010字
    input  wire [31:0] mst2ahb_hwdata_i,         // 已接受地址对应的数据相位写值
    input  wire        mst2ahb_boot_owner_i,     // master保存的来源标记，1为BOOT事务

    output wire [31:0] rom2ahb_hrdata_o,         // 子字读取也返回完整32位字
    output wire        rom2ahb_hreadyout_o,      // 本地完成信号，高有效
    output wire        rom2ahb_hresp_o           // 两拍ERROR期间为1
);

    // 1. 状态编码与事务寄存器：每组寄存器在后文各有唯一驱动块。
    localparam [2:0] ST_IDLE       = 3'd0;
    localparam [2:0] ST_PREPARE    = 3'd1;
    localparam [2:0] ST_COMPLETE   = 3'd2;
    localparam [2:0] ST_ERROR_FIRST = 3'd3;
    localparam [2:0] ST_ERROR_LAST  = 3'd4;

    reg  [ 2:0] state_q;
    reg  [ 2:0] state_d;
    reg  [13:0] word_addr_q;
    reg         write_q;
    reg         boot_owner_q;
    reg  [31:0] write_data_q;

    wire        address_accept;
    wire        range_invalid;
    reg         size_alignment_invalid;
    wire        write_permission_invalid;
    wire        request_invalid;
    wire        memory_read_enable;
    wire        memory_write_enable;
    wire        memory_enable;
    wire [31:0] memory_read_data;
    // IF 响应槽。有效位和错误位与同步 BRAM 输出同时更新。
    reg         if_run_q;
    reg         if_valid_q;
    reg         if_error_q;
    reg         if_held_q;
    reg  [31:0] if_hold_data_q;

    wire        if_slot_free;
    wire        if_req_fire;
    wire        if_rsp_fire;
    wire        if_bad_addr;
    wire        if_read_enable;
    reg  [13:0] memory_word_addr;

    // 2. 地址检查：只产生组合判定，不驱动阵列或事务寄存器。
    // 先检查完整地址，再取[15:2]，否则0x00010000会镜像到首字。
    assign address_accept = rst_ni && ahb2rom_hsel_i &&
                            mst2ahb_htrans_i[1] && ahb2slv_hready_i;

    assign range_invalid = (mst2ahb_haddr_i[31:16] != 16'h0000);

    always @(*) begin
        size_alignment_invalid = 1'b0;

        case (mst2ahb_hsize_i)
            3'd0: begin
                size_alignment_invalid = 1'b0;
            end

            3'd1: begin
                size_alignment_invalid = mst2ahb_haddr_i[0];
            end

            3'd2: begin
                size_alignment_invalid = (mst2ahb_haddr_i[1:0] != 2'b00);
            end

            default: begin
                size_alignment_invalid = 1'b1;
            end
        endcase
    end

    // CPU写一律失败；BOOT写也必须是对齐word，不能靠读写大小被忽略来通过。
    assign write_permission_invalid = mst2ahb_hwrite_i &&
                                      (!mst2ahb_boot_owner_i ||
                                       mst2ahb_hsize_i != 3'd2);

    assign request_invalid = range_invalid || size_alignment_invalid ||
                             write_permission_invalid;

    // 3. 下一状态组合逻辑：只驱动state_d。
    always @(*) begin
        state_d = state_q;

        case (state_q)
            ST_IDLE, ST_COMPLETE, ST_ERROR_LAST: begin
                if (ahb2slv_hready_i) begin
                    if (address_accept) begin
                        if (request_invalid) begin
                            state_d = ST_ERROR_FIRST;
                        end else begin
                            state_d = ST_PREPARE;
                        end
                    end else begin
                        state_d = ST_IDLE;
                    end
                end
            end

            ST_PREPARE: begin
                // 此拍末沿：读更新同步存储输出；写捕获HWDATA。
                state_d = ST_COMPLETE;
            end

            ST_ERROR_FIRST: begin
                // 本态主动拉低ready，仍须推进，否则会等自己造成的等待。
                state_d = ST_ERROR_LAST;
            end

            default: begin
                state_d = ST_IDLE;
            end
        endcase
    end

    // 4. 状态寄存：只驱动state_q，复位后无待完成事务。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            state_q <= ST_IDLE;
        end else begin
            state_q <= state_d;
        end
    end

    // 5. 地址/权限寄存：只在接受地址的沿更新三个事务字段。
    // 完成旧写并接收新地址时，阵列仍使用本沿更新前的旧地址和旧权限。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            word_addr_q  <= 14'd0;
            write_q      <= 1'b0;
            boot_owner_q <= 1'b0;
        end else if (address_accept) begin
            word_addr_q  <= mst2ahb_haddr_i[15:2];
            write_q      <= mst2ahb_hwrite_i;
            boot_owner_q <= mst2ahb_boot_owner_i;
        end
    end

    // 6. 写数据寄存：只驱动write_data_q，不能在地址接受沿采样HWDATA。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            write_data_q <= 32'd0;
        end else if (state_q == ST_PREPARE && write_q) begin
            write_data_q <= mst2ahb_hwdata_i;
        end
    end

    // 6.1 在总线时钟域采样 RUN 资格。BOOT 到 RUN 后有两拍 CPU 释放间隔。
    // 运行中重新进入 BOOT 仍按原启动合同经过复位。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            if_run_q <= 1'b0;
        end else begin
            if_run_q <= !mode_boot_i;
        end
    end

    // 6.2 IF 仲裁。空槽或旧响应本拍被消费即可接收下一地址。
    // 保持 P1.1 的 AHB ROM 地址优先级，RAM 或 APB 传输不占 ROM。
    assign if_slot_free       = !if_valid_q || if2bus_rsp_ready_i;
    assign bus2if_req_ready_o = rst_ni && if_run_q && if_slot_free &&
                                (state_q == ST_IDLE) && !address_accept;
    assign if_req_fire        = if2bus_req_valid_i && bus2if_req_ready_o;
    assign if_rsp_fire        = bus2if_rsp_valid_o && if2bus_rsp_ready_i;
    assign if_bad_addr        = (if2bus_req_addr_i[31:16] != 16'd0) ||
                                (if2bus_req_addr_i[1:0]   != 2'd0);

    // 6.3 IF 响应控制。请求接受沿同时执行同步读，沿后可见新结果。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            if_valid_q <= 1'b0;
            if_error_q <= 1'b0;
        end else if (if_req_fire) begin
            if_valid_q <= 1'b1;
            if_error_q <= if_bad_addr;
        end else if (if_rsp_fire) begin
            if_valid_q <= 1'b0;
            if_error_q <= 1'b0;
        end
    end

    // 6.4 AHB 要覆盖 BRAM 输出且 IF 仍受阻时，只保存第一次的旧值。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            if_held_q      <= 1'b0;
            if_hold_data_q <= 32'd0;
        end else if (if_req_fire || if_rsp_fire) begin
            if_held_q <= 1'b0;
        end else if (if_valid_q && !if_error_q && !if_held_q &&
                     memory_read_enable) begin
            if_held_q      <= 1'b1;
            if_hold_data_q <= memory_read_data;
        end
    end

    // 6.5 IF 响应译码。无效或错误返回零数据，非法地址不读阵列。
    assign bus2if_rsp_valid_o = rst_ni && if_valid_q;
    assign bus2if_rsp_err_o   = bus2if_rsp_valid_o && if_error_q;

    always @(*) begin
        bus2if_rsp_data_o = 32'd0;

        if (bus2if_rsp_valid_o && !if_error_q) begin
            if (if_held_q) begin
                bus2if_rsp_data_o = if_hold_data_q;
            end else begin
                bus2if_rsp_data_o = memory_read_data;
            end
        end
    end

    // 7. AHB 端口控制。读在 PREPARE 执行，写只在成功完成沿执行一次。
    // 写权限使用boot_owner_q，地址之后的mode/来源变化不会改变旧事务权限。
    assign memory_read_enable  = rst_ni && (state_q == ST_PREPARE) && !write_q;
    assign memory_write_enable = rst_ni && (state_q == ST_COMPLETE) && write_q &&
                                 boot_owner_q && ahb2slv_hready_i;
    // 7.1 仅使用本沿握手的合法 PC，与 AHB 读写使能互斥。
    assign if_read_enable = if_req_fire && !if_bad_addr;
    assign memory_enable  = memory_read_enable || memory_write_enable ||
                            if_read_enable;

    always @(*) begin
        memory_word_addr = word_addr_q;

        if (if_read_enable) begin
            memory_word_addr = if2bus_req_addr_i[15:2];
        end
    end

    instr_rom u_rom (
        .clk_i       (clk_i),
        .en_rom_i    (memory_enable),
        .we_rom_i    (memory_write_enable),
        .addr_rom_i  (memory_word_addr),
        .wdata_rom_i (write_data_q),
        .instr_rom_o (memory_read_data)
    );

    // 8. 总线输出：本地ready不组合引用全局ready，避免互连反馈形成组合环。
    assign rom2ahb_hreadyout_o = !rst_ni ||
                                 ((state_q != ST_PREPARE) &&
                                  (state_q != ST_ERROR_FIRST));

    assign rom2ahb_hresp_o = rst_ni &&
                             ((state_q == ST_ERROR_FIRST) ||
                              (state_q == ST_ERROR_LAST));

    assign rom2ahb_hrdata_o = (rst_ni && state_q == ST_COMPLETE && !write_q)
                              ? memory_read_data : 32'd0;

endmodule