`timescale 1ns / 1ps

// 生产SoC：硬件下载器、启动控制、真实CPU和统一AHB/APB通路。
// rst_ni须已同步释放；UART RX与下载开关以原始引脚进入各自唯一同步处理点。
module soc_top #(
    parameter integer CLK_HZ = 50000000,
    parameter integer UART_BAUD = 115200,
    parameter integer CLKS_PER_BIT = (CLK_HZ + UART_BAUD/2) / UART_BAUD,
    parameter integer DOWNLOAD_STABLE_CYCLES = CLK_HZ / 100,
    parameter integer INTER_BYTE_TIMEOUT = CLK_HZ / 4,
    parameter integer FRAME_TIMEOUT = CLK_HZ / 2
) (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire        irq_external_i,  // 本时钟域外部中断；board_top首版固定接0
    input  wire        uart_rx_i,
    input  wire        download_en_i,
    input  wire [35:0] gpio_in_i,
    output wire [35:0] gpio_out_o,
    output wire [35:0] gpio_oe_o,
    output wire        uart_tx_o
);
    // 存储总线专用同步复位：无异步置位/清零，阻断原始复位到BRAM使能的组合路径。
    // INIT=0只用于配置后的初值；运行中每个上升沿采样系统复位。
    reg fabric_rst_n_q = 1'b0;

    always @(posedge clk_i) begin
        fabric_rst_n_q <= rst_ni;
    end

    wire cpu_rst_n;
    wire mode_boot;
    wire image_valid;
    wire [2:0] session;
    wire run_ack_done;
    wire downloader_idle;
    wire uart_idle;
    wire rx_idle;
    wire uart_boot;
    wire uart_run_valid;
    wire uart_run_ready;
    wire irq_timer;
    wire irq_uart;
    wire irq_external;

    // 片内外设 IRQ 来自带异步复位的寄存器。先在本时钟域采样，再参与 EX 写许可。
    // 外部输入按顶层合同已同步，保留当前拍中断优先级。
    reg timer_irq_q;
    reg uart_irq_q;

    always @(posedge clk_i) begin
        if (!cpu_rst_n) begin
            timer_irq_q <= 1'b0;
            uart_irq_q  <= 1'b0;
        end else begin
            timer_irq_q <= irq_timer;
            uart_irq_q  <= irq_uart;
        end
    end

    assign irq_external = irq_external_i || uart_irq_q;

    wire lsu2bus_fast;
    wire lsu2bus_chain;  // 只在旧 RAM 读返回沿使用，不表示第二个在途槽

    // 1. IF 直连 ROM。fabric 内部分流 LSU，合法 RAM 直连，其他请求和 BOOT 走 AHB。
    wire if2bus_req_valid, bus2if_req_ready, bus2if_rsp_valid, bus2if_rsp_err, if2bus_rsp_ready;
    wire [31:0] if2bus_req_addr, bus2if_rsp_data;
    wire lsu2bus_req_valid, lsu2bus_req_write, bus2lsu_req_ready;
    wire bus2lsu_rsp_valid, bus2lsu_rsp_err, lsu2bus_rsp_ready;
    wire [31:0] lsu2bus_req_addr, lsu2bus_req_wdata, bus2lsu_rsp_data;
    wire [2:0] lsu2bus_req_size;
    wire boot2bus_req_valid, boot2bus_req_write, bus2boot_req_ready;
    wire bus2boot_rsp_valid, bus2boot_rsp_err, boot2bus_rsp_ready;
    wire [31:0] boot2bus_req_addr, boot2bus_req_wdata, bus2boot_rsp_data;
    wire [2:0] boot2bus_req_size;
    wire uart2boot_rx_valid, boot2uart_rx_ready, boot2uart_tx_valid, uart2boot_tx_ready;
    wire [7:0] uart2boot_rx_data, boot2uart_tx_data;
    wire [31:0] bridge2apb_paddr, bridge2apb_pwdata, apb2bridge_prdata;
    wire [3:0] bridge2apb_pstrb;
    wire [2:0] bridge2apb_pprot;
    wire bridge2apb_pwrite, bridge2apb_psel, bridge2apb_penable;
    wire apb2bridge_pready, apb2bridge_pslverr;
    wire bus_idle;

    // BOOT期间ready只在唯一master完全空闲时成立；响应未消费时仍为0。
    assign bus_idle = bus2boot_req_ready && !boot2bus_req_valid;

    // 2. CPU只接native通道，复位只由启动控制器释放。
    cpu_core cpu (
        .clk_i                          (clk_i),
        .rst_ni                         (cpu_rst_n),
        .irq_external_i                 (irq_external),
        .irq_timer_i                    (timer_irq_q),
        .if2bus_req_valid_o             (if2bus_req_valid),
        .if2bus_req_addr_o              (if2bus_req_addr),
        .bus2if_req_ready_i             (bus2if_req_ready),
        .bus2if_rsp_valid_i             (bus2if_rsp_valid),
        .bus2if_rsp_data_i              (bus2if_rsp_data),
        .bus2if_rsp_err_i               (bus2if_rsp_err),
        .if2bus_rsp_ready_o             (if2bus_rsp_ready),
        .lsu2bus_fast_o                 (lsu2bus_fast),
        .lsu2bus_chain_o                (lsu2bus_chain),
        .lsu2bus_req_valid_o            (lsu2bus_req_valid),
        .lsu2bus_req_write_o            (lsu2bus_req_write),
        .lsu2bus_req_addr_o             (lsu2bus_req_addr),
        .lsu2bus_req_size_o             (lsu2bus_req_size),
        .lsu2bus_req_wdata_o            (lsu2bus_req_wdata),
        .lsu2bus_rsp_ready_o            (lsu2bus_rsp_ready),
        .bus2lsu_req_ready_i            (bus2lsu_req_ready),
        .bus2lsu_rsp_valid_i            (bus2lsu_rsp_valid),
        .bus2lsu_rsp_data_i             (bus2lsu_rsp_data),
        .bus2lsu_rsp_err_i              (bus2lsu_rsp_err)
    );

    // 3. 唯一存储/外围总线，BOOT时继续工作，不接CPU复位。
    soc_memory_bus fabric (
        .clk_i                          (clk_i),
        .rst_ni                         (fabric_rst_n_q),
        .mode_boot_i                    (mode_boot),
        .if2bus_req_valid_i             (if2bus_req_valid),
        .if2bus_req_addr_i              (if2bus_req_addr),
        .bus2if_req_ready_o             (bus2if_req_ready),
        .bus2if_rsp_valid_o             (bus2if_rsp_valid),
        .bus2if_rsp_data_o              (bus2if_rsp_data),
        .bus2if_rsp_err_o               (bus2if_rsp_err),
        .if2bus_rsp_ready_i             (if2bus_rsp_ready),
        .lsu2bus_fast_i                 (lsu2bus_fast),
        .lsu2bus_chain_i                (lsu2bus_chain),
        .lsu2bus_req_valid_i            (lsu2bus_req_valid),
        .lsu2bus_req_write_i            (lsu2bus_req_write),
        .lsu2bus_req_addr_i             (lsu2bus_req_addr),
        .lsu2bus_req_size_i             (lsu2bus_req_size),
        .lsu2bus_req_wdata_i            (lsu2bus_req_wdata),
        .bus2lsu_req_ready_o            (bus2lsu_req_ready),
        .bus2lsu_rsp_valid_o            (bus2lsu_rsp_valid),
        .bus2lsu_rsp_data_o             (bus2lsu_rsp_data),
        .bus2lsu_rsp_err_o              (bus2lsu_rsp_err),
        .lsu2bus_rsp_ready_i            (lsu2bus_rsp_ready),
        .boot2bus_req_valid_i           (boot2bus_req_valid),
        .boot2bus_req_write_i           (boot2bus_req_write),
        .boot2bus_req_addr_i            (boot2bus_req_addr),
        .boot2bus_req_size_i            (boot2bus_req_size),
        .boot2bus_req_wdata_i           (boot2bus_req_wdata),
        .bus2boot_req_ready_o           (bus2boot_req_ready),
        .bus2boot_rsp_valid_o           (bus2boot_rsp_valid),
        .bus2boot_rsp_data_o            (bus2boot_rsp_data),
        .bus2boot_rsp_err_o             (bus2boot_rsp_err),
        .boot2bus_rsp_ready_i           (boot2bus_rsp_ready),
        .bridge2apb_paddr_o             (bridge2apb_paddr),
        .bridge2apb_pwrite_o            (bridge2apb_pwrite),
        .bridge2apb_pwdata_o            (bridge2apb_pwdata),
        .bridge2apb_pstrb_o             (bridge2apb_pstrb),
        .bridge2apb_pprot_o             (bridge2apb_pprot),
        .bridge2apb_psel_o              (bridge2apb_psel),
        .bridge2apb_penable_o           (bridge2apb_penable),
        .apb2bridge_prdata_i            (apb2bridge_prdata),
        .apb2bridge_pready_i            (apb2bridge_pready),
        .apb2bridge_pslverr_i           (apb2bridge_pslverr)
    );

    // 4. 真实外设包装：UART物理收发和GPIO36均从这里接出。
    apb_peripherals #(.UART_CLKS_PER_BIT(CLKS_PER_BIT)) peripherals (
        .clk_i                          (clk_i),
        .rst_ni                         (rst_ni),
        .bridge2apb_paddr_i             (bridge2apb_paddr),
        .bridge2apb_pwrite_i            (bridge2apb_pwrite),
        .bridge2apb_pwdata_i            (bridge2apb_pwdata),
        .bridge2apb_pstrb_i             (bridge2apb_pstrb),
        .bridge2apb_pprot_i             (bridge2apb_pprot),
        .bridge2apb_psel_i              (bridge2apb_psel),
        .bridge2apb_penable_i           (bridge2apb_penable),
        .apb2bridge_prdata_o            (apb2bridge_prdata),
        .apb2bridge_pready_o            (apb2bridge_pready),
        .apb2bridge_pslverr_o           (apb2bridge_pslverr),
        .irq_timer_o                    (irq_timer),
        .irq_uart_o                     (irq_uart),
        .uart_rx_i                      (uart_rx_i),
        .uart_tx_o                      (uart_tx_o),
        .uart2boot_rx_valid_o           (uart2boot_rx_valid),
        .uart2boot_rx_data_o            (uart2boot_rx_data),
        .boot2uart_rx_ready_i           (boot2uart_rx_ready),
        .boot2uart_tx_valid_i           (boot2uart_tx_valid),
        .boot2uart_tx_data_i            (boot2uart_tx_data),
        .uart2boot_tx_ready_o           (uart2boot_tx_ready),
        .boot2uart_run_valid_i          (uart_run_valid),
        .uart2boot_run_ready_o          (uart_run_ready),
        .uart_mode_boot_o               (uart_boot),
        .uart_tx_idle_o                 (uart_idle),
        .uart_rx_idle_o                 (rx_idle),
        .gpio_in_i                      (gpio_in_i),
        .gpio_out_o                     (gpio_out_o),
        .gpio_oe_o                      (gpio_oe_o)
    );

    // 5. 协议下载与实际ROM读回，不保留旧裸字节写通路。
    uart_downloader #(.INTER_BYTE_TIMEOUT(INTER_BYTE_TIMEOUT), .FRAME_TIMEOUT(FRAME_TIMEOUT)) downloader (
        .clk_i                          (clk_i),
        .rst_ni                         (rst_ni),
        .uart2boot_rx_valid_i           (uart2boot_rx_valid),
        .uart2boot_rx_data_i            (uart2boot_rx_data),
        .boot2uart_rx_ready_o           (boot2uart_rx_ready),
        .boot2uart_tx_valid_o           (boot2uart_tx_valid),
        .boot2uart_tx_data_o            (boot2uart_tx_data),
        .uart2boot_tx_ready_i           (uart2boot_tx_ready),
        .boot2bus_req_valid_o           (boot2bus_req_valid),
        .boot2bus_req_write_o           (boot2bus_req_write),
        .boot2bus_req_addr_o            (boot2bus_req_addr),
        .boot2bus_req_size_o            (boot2bus_req_size),
        .boot2bus_req_wdata_o           (boot2bus_req_wdata),
        .bus2boot_req_ready_i           (bus2boot_req_ready),
        .bus2boot_rsp_valid_i           (bus2boot_rsp_valid),
        .bus2boot_rsp_data_i            (bus2boot_rsp_data),
        .bus2boot_rsp_err_i             (bus2boot_rsp_err),
        .boot2bus_rsp_ready_o           (boot2bus_rsp_ready),
        .image_valid_o                  (image_valid),
        .session_state_o                (session),
        .run_ack_done_o                 (run_ack_done),
        .idle_o                         (downloader_idle)
    );

    // 6. 镜像许可、RUN应答、物理空闲和开关资格共同控制启动。
    boot_ctrl #(.DOWNLOAD_STABLE_CYCLES(DOWNLOAD_STABLE_CYCLES)) control (
        .clk_i                          (clk_i),
        .rst_ni                         (rst_ni),
        .image_valid_i                  (image_valid),
        .run_ack_done_i                 (run_ack_done),
        .downloader_idle_i              (downloader_idle),
        .uart_tx_idle_i                 (uart_idle),
        .bus_idle_i                     (bus_idle),
        .download_en_i                  (download_en_i),
        .rx_idle_i                      (rx_idle),
        .uart_run_valid_o               (uart_run_valid),
        .uart_run_ready_i               (uart_run_ready),
        .mode_boot_o                    (mode_boot),
        .cpu_rst_no                     (cpu_rst_n)
    );

endmodule