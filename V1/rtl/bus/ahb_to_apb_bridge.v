`timescale 1ns / 1ps

// 同时钟AHB-Lite到APB4桥；一次仅处理一个事务，APB结果先寄存再返回AHB。
module ahb_to_apb_bridge (
    input  wire        clk_i,                       // AHB/APB共用时钟
    input  wire        rst_ni,                      // 系统低有效同步复位

    input  wire        ahb2bridge_hsel_i,           // 当前地址选择，高有效
    input  wire        ahb2slv_hready_i,            // 所有AHB目标共用的全局HREADY
    input  wire [31:0] mst2ahb_haddr_i,            // 完整字节地址
    input  wire [ 1:0] mst2ahb_htrans_i,           // bit1表示有效地址传输
    input  wire        mst2ahb_hwrite_i,            // 地址相位方向，1写0读
    input  wire [ 2:0] mst2ahb_hsize_i,            // 000字节、001半字、010字
    input  wire [31:0] mst2ahb_hwdata_i,           // 数据相位写值，源端已摆好字节位置
    output wire [31:0] bridge2ahb_hrdata_o,        // 保存的APB读结果
    output wire        bridge2ahb_hreadyout_o,     // 本地完成信号，不组合依赖全局ready
    output wire        bridge2ahb_hresp_o,         // 两拍ERROR，高有效

    output wire [31:0] bridge2apb_paddr_o,         // 保存地址按32位寄存器边界对齐
    output wire        bridge2apb_pwrite_o,        // 保存的方向，1写0读
    output wire [31:0] bridge2apb_pwdata_o,        // 数据相位捕获值，不再次移位
    output wire [ 3:0] bridge2apb_pstrb_o,         // 写字节选通，读固定0
    output wire [ 2:0] bridge2apb_pprot_o,         // 固定011，特权非安全数据访问
    output wire        bridge2apb_psel_o,          // SETUP/ACCESS期间高有效
    output wire        bridge2apb_penable_o,       // ACCESS期间高有效
    input  wire [31:0] apb2bridge_prdata_i,        // APB完成沿才采样
    input  wire        apb2bridge_pready_i,        // ACCESS完成条件
    input  wire        apb2bridge_pslverr_i        // 只在ACCESS完成沿采样
);

    // 1. 状态与事务字段：地址、写数据、读结果分别有独立的寄存驱动块。
    localparam [2:0] ST_IDLE        = 3'd0;
    localparam [2:0] ST_WRITE_DATA  = 3'd1;
    localparam [2:0] ST_SETUP       = 3'd2;
    localparam [2:0] ST_ACCESS      = 3'd3;
    localparam [2:0] ST_RESPONSE    = 3'd4;
    localparam [2:0] ST_ERROR_FIRST = 3'd5;
    localparam [2:0] ST_ERROR_LAST  = 3'd6;

    reg  [ 2:0] state_q;
    reg  [ 2:0] state_d;
    reg  [31:0] address_q;
    reg         write_q;
    reg  [ 3:0] strobe_q;
    reg  [31:0] write_data_q;
    reg  [31:0] read_data_q;

    wire        address_accept;
    wire        window_invalid;
    reg         size_alignment_invalid;
    reg  [ 3:0] address_strobe;
    wire        request_invalid;
    wire        apb_complete;

    // 2. 完整地址/大小检查：slot0/1属于存储，桥只接slot2-F。
    // APB没有读大小信号，所以子字读必须在拉高PSEL前拒绝。
    assign address_accept = rst_ni && ahb2bridge_hsel_i &&
                            mst2ahb_htrans_i[1] && ahb2slv_hready_i;
    assign window_invalid = (mst2ahb_haddr_i[31:28] < 4'h2);

    always @(*) begin
        size_alignment_invalid = 1'b0;
        address_strobe         = 4'b0000;

        if (!mst2ahb_hwrite_i) begin
            size_alignment_invalid = (mst2ahb_hsize_i != 3'd2) ||
                                     (mst2ahb_haddr_i[1:0] != 2'b00);
        end else begin
            case (mst2ahb_hsize_i)
                3'd0: begin
                    address_strobe = 4'b0001 << mst2ahb_haddr_i[1:0];
                end

                3'd1: begin
                    address_strobe         = 4'b0011 << mst2ahb_haddr_i[1:0];
                    size_alignment_invalid = mst2ahb_haddr_i[0];
                end

                3'd2: begin
                    address_strobe         = 4'b1111;
                    size_alignment_invalid = (mst2ahb_haddr_i[1:0] != 2'b00);
                end

                default: begin
                    size_alignment_invalid = 1'b1;
                end
            endcase
        end
    end

    assign request_invalid = window_invalid || size_alignment_invalid;
    assign apb_complete    = rst_ni && (state_q == ST_ACCESS) && apb2bridge_pready_i;

    // 3. 下一状态组合逻辑：只驱动state_d，SETUP至少完整停留一拍。
    always @(*) begin
        state_d = state_q;

        case (state_q)
            ST_IDLE, ST_RESPONSE, ST_ERROR_LAST: begin
                if (ahb2slv_hready_i) begin
                    if (address_accept) begin
                        if (request_invalid) begin
                            state_d = ST_ERROR_FIRST;
                        end else if (mst2ahb_hwrite_i) begin
                            state_d = ST_WRITE_DATA;
                        end else begin
                            state_d = ST_SETUP;
                        end
                    end else begin
                        state_d = ST_IDLE;
                    end
                end
            end

            ST_WRITE_DATA: begin
                state_d = ST_SETUP;
            end

            ST_SETUP: begin
                state_d = ST_ACCESS;
            end

            ST_ACCESS: begin
                if (apb2bridge_pready_i) begin
                    if (apb2bridge_pslverr_i) begin
                        state_d = ST_ERROR_FIRST;
                    end else begin
                        state_d = ST_RESPONSE;
                    end
                end
            end

            ST_ERROR_FIRST: begin
                // 此态使全局ready为0，仍须主动推进，不能等自身解除等待。
                state_d = ST_ERROR_LAST;
            end

            default: begin
                state_d = ST_IDLE;
            end
        endcase
    end

    // 4. 状态寄存：只驱动state_q。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            state_q <= ST_IDLE;
        end else begin
            state_q <= state_d;
        end
    end

    // 5. 地址控制寄存：完成旧AHB数据相位的同沿可以接下一地址。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            address_q <= 32'd0;
            write_q   <= 1'b0;
            strobe_q  <= 4'b0000;
        end else if (address_accept) begin
            address_q <= mst2ahb_haddr_i;
            write_q   <= mst2ahb_hwrite_i;
            strobe_q  <= address_strobe;
        end
    end

    // 6. 写数据寄存：必须在地址接受之后的数据相位取HWDATA。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            write_data_q <= 32'd0;
        end else if (state_q == ST_WRITE_DATA) begin
            write_data_q <= mst2ahb_hwdata_i;
        end
    end

    // 7. 读结果寄存：只在成功APB读完成沿采样，失败/新地址清为0。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            read_data_q <= 32'd0;
        end else if (address_accept) begin
            read_data_q <= 32'd0;
        end else if (apb_complete && !write_q && !apb2bridge_pslverr_i) begin
            read_data_q <= apb2bridge_prdata_i;
        end
    end

    // 8. APB输出：保存字段贯穿SETUP/ACCESS等待，副作用由目标在完成沿产生。
    assign bridge2apb_paddr_o   = {address_q[31:2], 2'b00};
    assign bridge2apb_pwrite_o  = write_q;
    assign bridge2apb_pwdata_o  = write_data_q;
    assign bridge2apb_pprot_o   = 3'b011;
    assign bridge2apb_psel_o    = rst_ni && ((state_q == ST_SETUP) || (state_q == ST_ACCESS));
    assign bridge2apb_penable_o = rst_ni && (state_q == ST_ACCESS);
    assign bridge2apb_pstrb_o   = (bridge2apb_psel_o && write_q) ? strobe_q : 4'b0000;

    // 9. AHB返回：APB完成后先撤销PSEL，下一状态才结束AHB，不能重复执行APB。
    assign bridge2ahb_hreadyout_o = !rst_ni || (state_q == ST_IDLE) ||
                                   (state_q == ST_RESPONSE) || (state_q == ST_ERROR_LAST);
    assign bridge2ahb_hresp_o     = rst_ni &&
                                   ((state_q == ST_ERROR_FIRST) || (state_q == ST_ERROR_LAST));
    assign bridge2ahb_hrdata_o    = (rst_ni && state_q == ST_RESPONSE && !write_q)
                                   ? read_data_q : 32'd0;

endmodule