`timescale 1ns / 1ps

// 真实APB外设连接层：只连线，不新增寄存器、总线主机或重复存储。
// IRQ分别传出，UART的BOOT→RUN握手不代替系统boot_ctrl的CPU复位管理。
module apb_peripherals #(
    parameter integer UART_CLKS_PER_BIT = 434
) (

    // 公共时钟和低有效复位：同一个系统时钟域。
    input  wire         clk_i,
    input  wire         rst_ni,

    // 完整APB边界：桥驱动七控制，本层返回三应答。
    input  wire [31:0]  bridge2apb_paddr_i,
    input  wire         bridge2apb_pwrite_i,
    input  wire [31:0]  bridge2apb_pwdata_i,
    input  wire [ 3:0]  bridge2apb_pstrb_i,
    input  wire [ 2:0]  bridge2apb_pprot_i,
    input  wire         bridge2apb_psel_i,
    input  wire         bridge2apb_penable_i,
    output wire [31:0]  apb2bridge_prdata_o,
    output wire         apb2bridge_pready_o,
    output wire         apb2bridge_pslverr_o,

    // 独立中断电平：分别接CPU timer/external输入。
    output wire         irq_timer_o,
    output wire         irq_uart_o,

    // 唯一UART物理端口和BOOT流，RUN交接仍需上层管理CPU复位。
    input  wire         uart_rx_i,
    output wire         uart_tx_o,
    output wire         uart2boot_rx_valid_o,
    output wire [7:0]   uart2boot_rx_data_o,
    input  wire         boot2uart_rx_ready_i,
    input  wire         boot2uart_tx_valid_i,
    input  wire [7:0]   boot2uart_tx_data_i,
    output wire         uart2boot_tx_ready_o,
    input  wire         boot2uart_run_valid_i,
    output wire         uart2boot_run_ready_o,
    output wire         uart_mode_boot_o,
    output wire         uart_tx_idle_o,
    output wire         uart_rx_idle_o,             // 透传UART连续高资格，供启动控制使用

    // 36位分离I/O：本连接层不生成三态。
    input  wire [35:0]  gpio_in_i,
    output wire [35:0]  gpio_out_o,
    output wire [35:0]  gpio_oe_o

);

    // 1. 译码器驱动共享控制和选择；三个目标分别独占自己的返回线。
    wire [31:0]  apb2dev_paddr;
    wire         apb2dev_pwrite;
    wire [31:0]  apb2dev_pwdata;
    wire [ 3:0]  apb2dev_pstrb;
    wire [ 2:0]  apb2dev_pprot;
    wire         apb2dev_penable;
    wire [15:0]  apb2dev_psel;
    wire [31:0]  timer2apb_prdata;
    wire         timer2apb_pready;
    wire         timer2apb_pslverr;
    wire [31:0]  uart2apb_prdata;
    wire         uart2apb_pready;
    wire         uart2apb_pslverr;
    wire [31:0]  gpio2apb_prdata;
    wire         gpio2apb_pready;
    wire         gpio2apb_pslverr;

    // 2. 完整32位地址译码；slot2/3/4分别只选一个目标，其他窗口明确报错。
    apb_decoder u_decoder (
        .bridge2apb_paddr_i           (bridge2apb_paddr_i),
        .bridge2apb_pwrite_i          (bridge2apb_pwrite_i),
        .bridge2apb_pwdata_i          (bridge2apb_pwdata_i),
        .bridge2apb_pstrb_i           (bridge2apb_pstrb_i),
        .bridge2apb_pprot_i           (bridge2apb_pprot_i),
        .bridge2apb_psel_i            (bridge2apb_psel_i),
        .bridge2apb_penable_i         (bridge2apb_penable_i),
        .apb2dev_paddr_o              (apb2dev_paddr),
        .apb2dev_pwrite_o             (apb2dev_pwrite),
        .apb2dev_pwdata_o             (apb2dev_pwdata),
        .apb2dev_pstrb_o              (apb2dev_pstrb),
        .apb2dev_pprot_o              (apb2dev_pprot),
        .apb2dev_penable_o            (apb2dev_penable),
        .apb2dev_psel_o               (apb2dev_psel),
        .timer2apb_prdata_i           (timer2apb_prdata),
        .timer2apb_pready_i           (timer2apb_pready),
        .timer2apb_pslverr_i          (timer2apb_pslverr),
        .uart2apb_prdata_i            (uart2apb_prdata),
        .uart2apb_pready_i            (uart2apb_pready),
        .uart2apb_pslverr_i           (uart2apb_pslverr),
        .gpio2apb_prdata_i            (gpio2apb_prdata),
        .gpio2apb_pready_i            (gpio2apb_pready),
        .gpio2apb_pslverr_i           (gpio2apb_pslverr),
        .apb2bridge_prdata_o          (apb2bridge_prdata_o),
        .apb2bridge_pready_o          (apb2bridge_pready_o),
        .apb2bridge_pslverr_o         (apb2bridge_pslverr_o)
    );

    // 3. TIMER返回和中断：中断仅传出irq_timer_o，不与UART合并。
    timer u_timer (
        .clk_i                        (clk_i),
        .rst_ni                       (rst_ni),
        .apb2timer_paddr_i            (apb2dev_paddr),
        .apb2timer_pwrite_i           (apb2dev_pwrite),
        .apb2timer_pwdata_i           (apb2dev_pwdata),
        .apb2timer_pstrb_i            (apb2dev_pstrb),
        .apb2timer_pprot_i            (apb2dev_pprot),
        .apb2timer_psel_i             (apb2dev_psel[2]),
        .apb2timer_penable_i          (apb2dev_penable),
        .timer2apb_prdata_o           (timer2apb_prdata),
        .timer2apb_pready_o           (timer2apb_pready),
        .timer2apb_pslverr_o          (timer2apb_pslverr),
        .timer_irq_o                  (irq_timer_o)
    );

    // 4. UART返回、唯一物理收发和BOOT流全部传出，内部已有RX同步器。
    uart #(.CLKS_PER_BIT(UART_CLKS_PER_BIT)) u_uart (
        .clk_i                        (clk_i),
        .rst_ni                       (rst_ni),
        .apb2uart_paddr_i             (apb2dev_paddr),
        .apb2uart_pwrite_i            (apb2dev_pwrite),
        .apb2uart_pwdata_i            (apb2dev_pwdata),
        .apb2uart_pstrb_i             (apb2dev_pstrb),
        .apb2uart_pprot_i             (apb2dev_pprot),
        .apb2uart_psel_i              (apb2dev_psel[3]),
        .apb2uart_penable_i           (apb2dev_penable),
        .uart2apb_prdata_o            (uart2apb_prdata),
        .uart2apb_pready_o            (uart2apb_pready),
        .uart2apb_pslverr_o           (uart2apb_pslverr),
        .uart_rx_i                    (uart_rx_i),
        .uart_tx_o                    (uart_tx_o),
        .uart_irq_o                   (irq_uart_o),
        .uart2boot_rx_valid_o         (uart2boot_rx_valid_o),
        .uart2boot_rx_data_o          (uart2boot_rx_data_o),
        .boot2uart_rx_ready_i         (boot2uart_rx_ready_i),
        .boot2uart_tx_valid_i         (boot2uart_tx_valid_i),
        .boot2uart_tx_data_i          (boot2uart_tx_data_i),
        .uart2boot_tx_ready_o         (uart2boot_tx_ready_o),
        .boot2uart_run_valid_i        (boot2uart_run_valid_i),
        .uart2boot_run_ready_o        (uart2boot_run_ready_o),
        .uart_mode_boot_o             (uart_mode_boot_o),
        .uart_tx_idle_o               (uart_tx_idle_o),
        .uart_rx_idle_o                (uart_rx_idle_o)
    );

    // 5. GPIO返回及36位分离I/O，三态仍由最终板级实现。
    gpio u_gpio (
        .clk_i                        (clk_i),
        .rst_ni                       (rst_ni),
        .apb2gpio_paddr_i             (apb2dev_paddr),
        .apb2gpio_pwrite_i            (apb2dev_pwrite),
        .apb2gpio_pwdata_i            (apb2dev_pwdata),
        .apb2gpio_pstrb_i             (apb2dev_pstrb),
        .apb2gpio_pprot_i             (apb2dev_pprot),
        .apb2gpio_psel_i              (apb2dev_psel[4]),
        .apb2gpio_penable_i           (apb2dev_penable),
        .gpio2apb_prdata_o            (gpio2apb_prdata),
        .gpio2apb_pready_o            (gpio2apb_pready),
        .gpio2apb_pslverr_o           (gpio2apb_pslverr),
        .gpio_in_i                    (gpio_in_i),
        .gpio_out_o                   (gpio_out_o),
        .gpio_oe_o                    (gpio_oe_o)
    );

endmodule