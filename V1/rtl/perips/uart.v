`timescale 1ns / 1ps

// UART APB4顶层：唯一收发器、BOOT流拥有权、应用寄存器及电平中断。
module uart #(
    parameter integer CLKS_PER_BIT = 434
) (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire [31:0] apb2uart_paddr_i,
    input  wire        apb2uart_pwrite_i,
    input  wire [31:0] apb2uart_pwdata_i,
    input  wire [3:0]  apb2uart_pstrb_i,
    input  wire [2:0]  apb2uart_pprot_i,
    input  wire        apb2uart_psel_i,
    input  wire        apb2uart_penable_i,
    output reg  [31:0] uart2apb_prdata_o,
    output wire        uart2apb_pready_o,
    output wire        uart2apb_pslverr_o,

    input  wire        uart_rx_i,
    output wire        uart_tx_o,
    output wire        uart_irq_o,

    output wire        uart2boot_rx_valid_o,
    output wire [7:0]  uart2boot_rx_data_o,
    input  wire        boot2uart_rx_ready_i,
    input  wire        boot2uart_tx_valid_i,
    input  wire [7:0]  boot2uart_tx_data_i,
    output wire        uart2boot_tx_ready_o,
    input  wire        boot2uart_run_valid_i,     // 持有至run_ready的上升沿；系统复位才返回BOOT
    output wire        uart2boot_run_ready_o,
    output wire        uart_mode_boot_o,
    output wire        uart_tx_idle_o,
    output wire        uart_rx_idle_o             // RX连续高资格，直接来自唯一接收同步点
);

    localparam [31:0] ADDR_TXDATA       = 32'h3000_0000;
    localparam [31:0] ADDR_RXDATA       = 32'h3000_0004;
    localparam [31:0] ADDR_STATUS       = 32'h3000_0008;
    localparam [31:0] ADDR_CTRL         = 32'h3000_000C;
    localparam [31:0] ADDR_IRQ_ENABLE   = 32'h3000_0010;
    localparam [31:0] ADDR_IRQ_STATUS   = 32'h3000_0014;
    localparam [31:0] ADDR_ERROR_STATUS = 32'h3000_0018;
    localparam [31:0] ADDR_FIFO_LEVEL   = 32'h3000_001C;

    reg        mode_boot_q;
    reg [1:0]  control_q;
    reg [2:0]  irq_enable_q;
    reg        access_error;
    wire       apb_write_fire;
    wire       apb_read_fire;
    wire       application_tx_write;
    wire       application_rx_read;
    wire       boot_access;
    wire       run_fire;
    wire       tx_enable;
    wire       rx_enable;
    wire       tx_ready;
    wire       tx_idle;
    wire [4:0] tx_level;
    wire       rx_valid;
    wire [7:0] rx_data;
    wire [4:0] rx_level;
    wire [1:0] rx_errors;
    wire [1:0] clear_rx_errors;
    wire       tx_space;
    wire [2:0] irq_status;
    reg        tx_input_valid;
    reg  [7:0] tx_input_data;
    reg        rx_output_ready;
    wire       tx_clear_ready;

    // 1. 完成沿与状态：PREADY固定1，错误仅在选中ACCESS时对外有效。
    assign uart2apb_pready_o  = 1'b1;
    assign uart2apb_pslverr_o = rst_ni && apb2uart_psel_i && apb2uart_penable_i && access_error;
    assign apb_write_fire    = rst_ni && apb2uart_psel_i && apb2uart_penable_i &&
                               apb2uart_pwrite_i && !access_error;
    assign apb_read_fire     = rst_ni && apb2uart_psel_i && apb2uart_penable_i &&
                               !apb2uart_pwrite_i && !access_error;
    assign application_tx_write = apb_write_fire && (apb2uart_paddr_i == ADDR_TXDATA) && apb2uart_pstrb_i[0];
    assign application_rx_read  = apb_read_fire && (apb2uart_paddr_i == ADDR_RXDATA);

    // TX_SPACE描述实际空间，不因CTRL关闭TX而把空队列误报为满。
    assign tx_space    = (tx_level < 5'd16) || tx_ready;
    assign irq_status  = {|rx_errors, tx_space, rx_valid};
    assign uart_irq_o  = !mode_boot_q && (|(irq_status & irq_enable_q));
    assign tx_enable   = mode_boot_q || control_q[0];
    assign rx_enable   = mode_boot_q || control_q[1];
    assign clear_rx_errors = {2{apb_write_fire && (apb2uart_paddr_i == ADDR_ERROR_STATUS) &&
                                apb2uart_pstrb_i[0]}} & apb2uart_pwdata_i[1:0];

    // 2. BOOT交接：请求期间停止新的BOOT流握手，但已排队ACK继续完整发完。
    assign boot_access              = mode_boot_q && !boot2uart_run_valid_i;
    assign uart2boot_run_ready_o    = rst_ni && mode_boot_q && tx_idle;
    assign run_fire                 = boot2uart_run_valid_i && uart2boot_run_ready_o;
    assign uart2boot_tx_ready_o     = boot_access && tx_ready;
    assign uart2boot_rx_valid_o     = boot_access && rx_valid;
    assign uart2boot_rx_data_o      = rx_data;
    assign uart_mode_boot_o         = mode_boot_q;
    assign uart_tx_idle_o           = tx_idle;

    // 3. 数据拥有者MUX：唯一驱动tx_input_valid/data及rx_output_ready。
    always @(*) begin
        tx_input_valid = 1'b0;
        tx_input_data  = 8'd0;
        rx_output_ready = 1'b0;

        if (mode_boot_q) begin
            if (boot_access) begin
                tx_input_valid  = boot2uart_tx_valid_i;
                tx_input_data   = boot2uart_tx_data_i;
                rx_output_ready = boot2uart_rx_ready_i;
            end
        end else begin
            tx_input_valid  = application_tx_write;
            tx_input_data   = apb2uart_pwdata_i[7:0];
            rx_output_ready = application_rx_read;
        end
    end

    // 4. APB完整地址/权限译码：读副作用另由apb_read_fire限定，只在成功完成沿弹出一次。
    always @(*) begin
        access_error       = 1'b0;
        uart2apb_prdata_o = 32'd0;

        case (apb2uart_paddr_i)
            ADDR_TXDATA: begin
                if (!apb2uart_pwrite_i) begin
                    access_error = 1'b1;
                end else if (|apb2uart_pstrb_i) begin
                    if (!apb2uart_pstrb_i[0] || !control_q[0] || !tx_ready) begin
                        access_error = 1'b1;
                    end
                end
            end

            ADDR_RXDATA: begin
                access_error = apb2uart_pwrite_i || !rx_valid;
                if (!apb2uart_pwrite_i && rx_valid) begin
                    uart2apb_prdata_o = {24'd0, rx_data};
                end
            end

            ADDR_STATUS: begin
                access_error = apb2uart_pwrite_i;
                uart2apb_prdata_o = {29'd0, tx_idle, rx_valid, tx_space};
            end

            ADDR_CTRL: begin
                uart2apb_prdata_o = {30'd0, control_q};
            end

            ADDR_IRQ_ENABLE: begin
                uart2apb_prdata_o = {29'd0, irq_enable_q};
            end

            ADDR_IRQ_STATUS: begin
                access_error = apb2uart_pwrite_i;
                uart2apb_prdata_o = {29'd0, irq_status};
            end

            ADDR_ERROR_STATUS: begin
                uart2apb_prdata_o = {30'd0, rx_errors};
            end

            ADDR_FIFO_LEVEL: begin
                access_error = apb2uart_pwrite_i;
                uart2apb_prdata_o = {16'd0, 3'd0, rx_level, 3'd0, tx_level};
            end

            default: begin
                access_error = 1'b1;
            end
        endcase

        if (mode_boot_q) begin
            access_error = 1'b1;
        end
        if (!rst_ni || !apb2uart_psel_i || access_error || apb2uart_pwrite_i) begin
            uart2apb_prdata_o = 32'd0;
        end
    end

    // 5. 模式及应用配置归属：BOOT复位起步，RUN握手沿恢复CTRL=3/IRQ_ENABLE=0。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            mode_boot_q <= 1'b1;
            control_q   <= 2'b11;
            irq_enable_q <= 3'd0;
        end else if (run_fire) begin
            mode_boot_q <= 1'b0;
            control_q   <= 2'b11;
            irq_enable_q <= 3'd0;
        end else if (apb_write_fire && apb2uart_pstrb_i[0]) begin
            case (apb2uart_paddr_i)
                ADDR_CTRL: begin
                    control_q <= apb2uart_pwdata_i[1:0];
                end

                ADDR_IRQ_ENABLE: begin
                    irq_enable_q <= apb2uart_pwdata_i[2:0];
                end

                default: begin
                    // TX/RX及错误清除交给数据通路，不在此重复驱动队列或错误寄存器。
                end
            endcase
        end
    end

    // 6. 唯一发送通路：RUN握手只在TX_IDLE时清空，不截断ACK停止位。
    uart_tx_queue #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_tx (
        .clk_i                        (clk_i),
        .rst_ni                       (rst_ni),
        .enable_i                     (tx_enable),
        .clear_valid_i                (run_fire),
        .clear_ready_o                (tx_clear_ready),
        .producer2tx_valid_i          (tx_input_valid),
        .producer2tx_data_i           (tx_input_data),
        .tx2producer_ready_o          (tx_ready),
        .tx_level_o                   (tx_level),
        .tx_idle_o                    (tx_idle),
        .uart_tx_o                    (uart_tx_o)
    );

    // 7. 唯一接收通路：内部已有两级同步，RUN握手沿清除下载残留及错误。
    uart_rx_queue #(.CLKS_PER_BIT(CLKS_PER_BIT)) u_rx (
        .clk_i                        (clk_i),
        .rst_ni                       (rst_ni),
        .enable_i                     (rx_enable),
        .clear_i                      (run_fire),
        .clear_errors_i               (clear_rx_errors),
        .uart_rx_i                    (uart_rx_i),
        .rx2consumer_valid_o          (rx_valid),
        .rx2consumer_data_o           (rx_data),
        .consumer2rx_ready_i          (rx_output_ready),
        .rx_level_o                   (rx_level),
        .rx_errors_o                  (rx_errors),
        .rx_idle_o                     (uart_rx_idle_o)
    );

endmodule