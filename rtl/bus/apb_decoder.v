`timescale 1ns / 1ps

// APB组合译码：slot2/3/4选择TIMER/UART/GPIO，其他窗口立即返回错误。
// APB地址由桥保持到ACCESS完成，本模块不增加寄存器或新的协议阶段。
module apb_decoder (
    input  wire [31:0] bridge2apb_paddr_i,         // 完整32位字节地址，不截断设备偏移
    input  wire        bridge2apb_pwrite_i,       // 1写0读
    input  wire [31:0] bridge2apb_pwdata_i,        // 源端已摆好字节位置的写值
    input  wire [ 3:0] bridge2apb_pstrb_i,        // 写字节选通，读由桥给0
    input  wire [ 2:0] bridge2apb_pprot_i,        // 保护属性，直接传递
    input  wire        bridge2apb_psel_i,         // 桥发起访问，高有效
    input  wire        bridge2apb_penable_i,      // ACCESS高有效，SETUP为0

    output wire [31:0] apb2dev_paddr_o,           // 向全部目标广播完整地址
    output wire        apb2dev_pwrite_o,          // 向全部目标广播方向
    output wire [31:0] apb2dev_pwdata_o,          // 向全部目标广播写值
    output wire [ 3:0] apb2dev_pstrb_o,          // 向全部目标广播字节选通
    output wire [ 2:0] apb2dev_pprot_o,          // 向全部目标广播保护属性
    output wire        apb2dev_penable_o,         // 向全部目标广播ACCESS指示
    output reg  [15:0] apb2dev_psel_o,           // 只允许bit2/3/4分别选择三个目标

    input  wire [31:0] timer2apb_prdata_i,        // TIMER当前读结果
    input  wire        timer2apb_pready_i,        // TIMER完成条件
    input  wire        timer2apb_pslverr_i,       // TIMER最终ACCESS错误
    input  wire [31:0] uart2apb_prdata_i,         // UART当前读结果
    input  wire        uart2apb_pready_i,         // UART完成条件
    input  wire        uart2apb_pslverr_i,        // UART最终ACCESS错误
    input  wire [31:0] gpio2apb_prdata_i,         // GPIO当前读结果
    input  wire        gpio2apb_pready_i,         // GPIO完成条件
    input  wire        gpio2apb_pslverr_i,        // GPIO最终ACCESS错误

    output reg  [31:0] apb2bridge_prdata_o,       // 只选择当前被选目标的读值
    output reg         apb2bridge_pready_o,       // 空闲/未实现窗口不产生无限等待
    output reg         apb2bridge_pslverr_o       // 空闲0，未实现窗口1
);

    // 1. 公共控制广播：只驱动六个apb2dev输出，不移动地址或写数据。
    // 未选中目标也能看到这些控制，目标的副作用必须由自己的PSEL门控。
    assign apb2dev_paddr_o   = bridge2apb_paddr_i;
    assign apb2dev_pwrite_o  = bridge2apb_pwrite_i;
    assign apb2dev_pwdata_o  = bridge2apb_pwdata_i;
    assign apb2dev_pstrb_o   = bridge2apb_pstrb_i;
    assign apb2dev_pprot_o   = bridge2apb_pprot_i;
    assign apb2dev_penable_o = bridge2apb_penable_i;

    // 2. 选择和返回MUX：四个reg输出全部在此组合块驱动，每次先赋默认值。
    always @(*) begin
        apb2dev_psel_o          = 16'h0000;
        apb2bridge_prdata_o     = 32'd0;
        apb2bridge_pready_o     = 1'b1;
        apb2bridge_pslverr_o    = 1'b0;

        if (bridge2apb_psel_i) begin
            // 默认未实现：不选择真实目标，下一ACCESS完成沿报告错误。
            apb2bridge_pslverr_o = 1'b1;

            case (bridge2apb_paddr_i[31:28])
                4'h2: begin
                    apb2dev_psel_o       = 16'h0004;
                    apb2bridge_prdata_o  = timer2apb_prdata_i;
                    apb2bridge_pready_o  = timer2apb_pready_i;
                    apb2bridge_pslverr_o = timer2apb_pslverr_i;
                end

                4'h3: begin
                    apb2dev_psel_o       = 16'h0008;
                    apb2bridge_prdata_o  = uart2apb_prdata_i;
                    apb2bridge_pready_o  = uart2apb_pready_i;
                    apb2bridge_pslverr_o = uart2apb_pslverr_i;
                end

                4'h4: begin
                    apb2dev_psel_o       = 16'h0010;
                    apb2bridge_prdata_o  = gpio2apb_prdata_i;
                    apb2bridge_pready_o  = gpio2apb_pready_i;
                    apb2bridge_pslverr_o = gpio2apb_pslverr_i;
                end

                default: begin
                    // slot0/1不属于APB；slot5-F未实现，均使用上面的明确错误返回。
                    apb2dev_psel_o = 16'h0000;
                end
            endcase
        end
    end

endmodule