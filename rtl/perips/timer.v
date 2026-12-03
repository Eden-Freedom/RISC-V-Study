`timescale 1ns / 1ps

// APB4 TIMER：32位计数、可编程分频、单次/周期模式；所有状态由clk_i驱动。
// 地址保留完整32位，防止窗口内部的未实现地址镜像到有效寄存器。
module timer (
    input  wire        clk_i,
    input  wire        rst_ni,                   // 异步低有效复位

    input  wire [31:0] apb2timer_paddr_i,
    input  wire        apb2timer_pwrite_i,
    input  wire [31:0] apb2timer_pwdata_i,
    input  wire [ 3:0] apb2timer_pstrb_i,
    input  wire [ 2:0] apb2timer_pprot_i,        // 当前仅M模式，不按保护属性拒绝访问
    input  wire        apb2timer_psel_i,         // 本目标被选中，高有效
    input  wire        apb2timer_penable_i,      // ACCESS阶段，高有效

    output reg  [31:0] timer2apb_prdata_o,
    output wire        timer2apb_pready_o,
    output wire        timer2apb_pslverr_o,
    output wire        timer_irq_o              // IRQ_EN与PENDING，电平保持至软件清除
);

    localparam [31:0] ADDR_CTRL       = 32'h2000_0000;
    localparam [31:0] ADDR_LIMIT      = 32'h2000_0004;
    localparam [31:0] ADDR_COUNT      = 32'h2000_0008;
    localparam [31:0] ADDR_PRESCALE   = 32'h2000_000C;
    localparam [31:0] ADDR_IRQ_STATUS = 32'h2000_0010;
    localparam [31:0] ADDR_COMMAND    = 32'h2000_0014;

    reg        enable_q;
    reg        irq_enable_q;
    reg        periodic_q;
    reg [31:0] limit_q;
    reg [31:0] prescale_q;
    reg [31:0] count_q;
    reg [31:0] prescale_count_q;
    reg        pending_q;

    wire [31:0] write_mask;
    wire [31:0] limit_candidate;
    wire [31:0] prescale_candidate;
    wire        has_write_byte;
    reg         access_error;
    wire        write_fire;
    wire        control_write;
    wire        restart_command;
    wire        clear_pending;
    wire        restart_count;
    wire        disable_count;

    reg         enable_next;
    reg         irq_enable_next;
    reg         periodic_next;
    reg [31:0]  count_next;
    reg [31:0]  prescale_count_next;
    reg         timer_event;

    // 1. 字节合并与总线完成条件：只驱动组合线，不改变寄存器。
    // PSTRB每一位只控制对应的8位，约束检查使用合并后的完整32位值。
    assign write_mask = {{8{apb2timer_pstrb_i[3]}}, {8{apb2timer_pstrb_i[2]}},
                         {8{apb2timer_pstrb_i[1]}}, {8{apb2timer_pstrb_i[0]}}};

    assign limit_candidate    = (limit_q & ~write_mask) | (apb2timer_pwdata_i & write_mask);
    assign prescale_candidate = (prescale_q & ~write_mask) | (apb2timer_pwdata_i & write_mask);
    assign has_write_byte     = |apb2timer_pstrb_i;

    assign timer2apb_pready_o  = 1'b1;
    assign timer2apb_pslverr_o = rst_ni && apb2timer_psel_i && apb2timer_penable_i && access_error;
    assign write_fire         = rst_ni && apb2timer_psel_i && apb2timer_penable_i &&
                                apb2timer_pwrite_i && !access_error;
    assign control_write      = write_fire && (apb2timer_paddr_i == ADDR_CTRL) && apb2timer_pstrb_i[0];
    assign restart_command    = write_fire && (apb2timer_paddr_i == ADDR_COMMAND) &&
                                apb2timer_pstrb_i[0] && apb2timer_pwdata_i[0];
    assign clear_pending      = write_fire && (apb2timer_paddr_i == ADDR_IRQ_STATUS) &&
                                apb2timer_pstrb_i[0] && apb2timer_pwdata_i[0];

    assign restart_count = restart_command || (control_write && !enable_q && apb2timer_pwdata_i[0]);
    assign disable_count = control_write && !apb2timer_pwdata_i[0];
    assign timer_irq_o   = irq_enable_q && pending_q;

    // 2. 完整地址、权限与字段合法性：驱动access_error和读返回。
    // 未选中、复位、非法读均返回0；错误写不进入write_fire。
    always @(*) begin
        access_error       = 1'b0;
        timer2apb_prdata_o = 32'd0;

        case (apb2timer_paddr_i)
            ADDR_CTRL: begin
                if (!apb2timer_pwrite_i) begin
                    timer2apb_prdata_o = {29'd0, periodic_q, irq_enable_q, enable_q};
                end
            end

            ADDR_LIMIT: begin
                if (apb2timer_pwrite_i) begin
                    if (has_write_byte && (enable_q || (limit_candidate == 32'd0))) begin
                        access_error = 1'b1;
                    end
                end else begin
                    timer2apb_prdata_o = limit_q;
                end
            end

            ADDR_COUNT: begin
                access_error = apb2timer_pwrite_i;
                if (!apb2timer_pwrite_i) begin
                    timer2apb_prdata_o = count_q;
                end
            end

            ADDR_PRESCALE: begin
                if (apb2timer_pwrite_i) begin
                    if (has_write_byte && (enable_q || (prescale_candidate == 32'd0))) begin
                        access_error = 1'b1;
                    end
                end else begin
                    timer2apb_prdata_o = prescale_q;
                end
            end

            ADDR_IRQ_STATUS: begin
                if (!apb2timer_pwrite_i) begin
                    timer2apb_prdata_o = {31'd0, pending_q};
                end
            end

            ADDR_COMMAND: begin
                access_error = !apb2timer_pwrite_i;
            end

            default: begin
                access_error = 1'b1;
            end
        endcase

        if (!rst_ni || !apb2timer_psel_i || access_error) begin
            timer2apb_prdata_o = 32'd0;
        end
    end

    // 3. 控制与计数的下一拍：驱动五个next信号和单拍timer_event。
    // 修改IRQ_EN而EN仍为1不会重启；同沿修改PERIODIC时使用新模式处理到期。
    always @(*) begin
        enable_next         = enable_q;
        irq_enable_next     = irq_enable_q;
        periodic_next       = periodic_q;
        count_next          = count_q;
        prescale_count_next = prescale_count_q;
        timer_event         = 1'b0;

        if (control_write) begin
            enable_next     = apb2timer_pwdata_i[0];
            irq_enable_next = apb2timer_pwdata_i[1];
            periodic_next   = apb2timer_pwdata_i[2];
        end

        if (restart_count) begin
            count_next          = 32'd0;
            prescale_count_next = 32'd0;
        end else if (!disable_count && enable_q) begin
            if (prescale_count_q == prescale_q - 32'd1) begin
                prescale_count_next = 32'd0;

                // 用LIMIT-1比较，LIMIT=32'hFFFF_FFFF也不会依赖加法溢出判断。
                if (count_q == limit_q - 32'd1) begin
                    timer_event = 1'b1;

                    if (periodic_next) begin
                        count_next = 32'd0;
                    end else begin
                        count_next  = limit_q;
                        enable_next = 1'b0;
                    end
                end else begin
                    count_next = count_q + 32'd1;
                end
            end else begin
                prescale_count_next = prescale_count_q + 32'd1;
            end
        end
    end

    // 4. 控制寄存器归属：EN只在此时序块赋值，包含单次到期自动关闭。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            enable_q     <= 1'b0;
            irq_enable_q <= 1'b0;
            periodic_q   <= 1'b0;
        end else begin
            enable_q     <= enable_next;
            irq_enable_q <= irq_enable_next;
            periodic_q   <= periodic_next;
        end
    end

    // 5. 周期配置归属：运行中写入被上面的合法性检查拒绝，零选通不写。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            limit_q    <= 32'd1;
            prescale_q <= 32'd1;
        end else if (write_fire && has_write_byte) begin
            case (apb2timer_paddr_i)
                ADDR_LIMIT: begin
                    limit_q <= limit_candidate;
                end

                ADDR_PRESCALE: begin
                    prescale_q <= prescale_candidate;
                end

                default: begin
                    // CTRL、状态及命令的写访问不驱动这两个周期配置寄存器。
                end
            endcase
        end
    end

    // 6. 计数状态归属：EN开启沿只清零，从其后的第一个上升沿开始计时。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            count_q          <= 32'd0;
            prescale_count_q <= 32'd0;
        end else begin
            count_q          <= count_next;
            prescale_count_q <= prescale_count_next;
        end
    end

    // 7. 中断状态归属：事件置位优先于写1清除；与EN、IRQ_EN独立保存。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            pending_q <= 1'b0;
        end else begin
            pending_q <= (pending_q && !clear_pending) || timer_event;
        end
    end

endmodule