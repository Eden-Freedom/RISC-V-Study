`timescale 1ns / 1ps

// APB4 GPIO：固定36位，bank0为[31:0]，bank1低4位对应[35:32]。
// 内部仅分离输入、输出和输出使能；三态驱动留在最终board_top。
module gpio (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire [31:0] apb2gpio_paddr_i,
    input  wire        apb2gpio_pwrite_i,
    input  wire [31:0] apb2gpio_pwdata_i,
    input  wire [3:0]  apb2gpio_pstrb_i,
    input  wire [2:0]  apb2gpio_pprot_i,
    input  wire        apb2gpio_psel_i,
    input  wire        apb2gpio_penable_i,
    output reg  [31:0] gpio2apb_prdata_o,
    output wire        gpio2apb_pready_o,
    output wire        gpio2apb_pslverr_o,

    input  wire [35:0] gpio_in_i,
    output wire [35:0] gpio_out_o,
    output wire [35:0] gpio_oe_o
);

    localparam [31:0] ADDR_OUT_LO    = 32'h4000_0000;
    localparam [31:0] ADDR_OUT_HI    = 32'h4000_0004;
    localparam [31:0] ADDR_OE_LO     = 32'h4000_0008;
    localparam [31:0] ADDR_OE_HI     = 32'h4000_000C;
    localparam [31:0] ADDR_IN_LO     = 32'h4000_0010;
    localparam [31:0] ADDR_IN_HI     = 32'h4000_0014;
    localparam [31:0] ADDR_SET_LO    = 32'h4000_0018;
    localparam [31:0] ADDR_SET_HI    = 32'h4000_001C;
    localparam [31:0] ADDR_CLR_LO    = 32'h4000_0020;
    localparam [31:0] ADDR_CLR_HI    = 32'h4000_0024;
    localparam [31:0] ADDR_TOGGLE_LO = 32'h4000_0028;
    localparam [31:0] ADDR_TOGGLE_HI = 32'h4000_002C;

    reg [35:0] output_data_q;
    reg [35:0] output_enable_q;
    (* ASYNC_REG = "TRUE" *) reg [35:0] input_meta_q;
    (* ASYNC_REG = "TRUE" *) reg [35:0] input_sync_q;
    reg access_error;
    wire write_fire;
    wire [31:0] write_mask;
    wire [31:0] masked_write_data;

    // 1. 端口与写条件归属：PSTRB每一位扩成一个字节掩码，先屏蔽再执行寄存器操作。
    assign gpio_out_o = output_data_q;
    assign gpio_oe_o  = output_enable_q;
    assign gpio2apb_pready_o = 1'b1;
    assign gpio2apb_pslverr_o = rst_ni && apb2gpio_psel_i && apb2gpio_penable_i && access_error;
    assign write_fire = rst_ni && apb2gpio_psel_i && apb2gpio_penable_i &&
                        apb2gpio_pwrite_i && !access_error && (|apb2gpio_pstrb_i);
    assign write_mask = {{8{apb2gpio_pstrb_i[3]}}, {8{apb2gpio_pstrb_i[2]}},
                         {8{apb2gpio_pstrb_i[1]}}, {8{apb2gpio_pstrb_i[0]}}};
    assign masked_write_data = apb2gpio_pwdata_i & write_mask;

    // 2. 输入同步归属：读取引脚实际采样，不用OUT锁存器冒充IN；不是消抖电路。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            input_meta_q <= 36'd0;
            input_sync_q <= 36'd0;
        end else begin
            input_meta_q <= gpio_in_i;
            input_sync_q <= input_meta_q;
        end
    end

    // 3. 完整地址与权限译码：HI寄存器高28位明确补0，错误或未选中读返回0。
    always @(*) begin
        access_error = 1'b0;
        gpio2apb_prdata_o = 32'd0;

        case (apb2gpio_paddr_i)
            ADDR_OUT_LO: begin
                gpio2apb_prdata_o = output_data_q[31:0];
            end

            ADDR_OUT_HI: begin
                gpio2apb_prdata_o = {28'd0, output_data_q[35:32]};
            end

            ADDR_OE_LO: begin
                gpio2apb_prdata_o = output_enable_q[31:0];
            end

            ADDR_OE_HI: begin
                gpio2apb_prdata_o = {28'd0, output_enable_q[35:32]};
            end

            ADDR_IN_LO: begin
                access_error = apb2gpio_pwrite_i;
                gpio2apb_prdata_o = input_sync_q[31:0];
            end

            ADDR_IN_HI: begin
                access_error = apb2gpio_pwrite_i;
                gpio2apb_prdata_o = {28'd0, input_sync_q[35:32]};
            end

            ADDR_SET_LO, ADDR_SET_HI, ADDR_CLR_LO, ADDR_CLR_HI, ADDR_TOGGLE_LO, ADDR_TOGGLE_HI: begin
                access_error = !apb2gpio_pwrite_i;
            end

            default: begin
                access_error = 1'b1;
            end
        endcase

        if (!rst_ni || !apb2gpio_psel_i || access_error || apb2gpio_pwrite_i) begin
            gpio2apb_prdata_o = 32'd0;
        end
    end

    // 4. 输出数据唯一驱动块：SET/CLR/TOGGLE只修改OUT，不改变方向OE。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            output_data_q <= 36'd0;
        end else if (write_fire) begin
            case (apb2gpio_paddr_i)
                ADDR_OUT_LO: begin
                    output_data_q[31:0] <= (output_data_q[31:0] & ~write_mask) | masked_write_data;
                end

                ADDR_OUT_HI: begin
                    output_data_q[35:32] <= (output_data_q[35:32] & ~write_mask[3:0]) | masked_write_data[3:0];
                end

                ADDR_SET_LO: begin
                    output_data_q[31:0] <= output_data_q[31:0] | masked_write_data;
                end

                ADDR_SET_HI: begin
                    output_data_q[35:32] <= output_data_q[35:32] | masked_write_data[3:0];
                end

                ADDR_CLR_LO: begin
                    output_data_q[31:0] <= output_data_q[31:0] & ~masked_write_data;
                end

                ADDR_CLR_HI: begin
                    output_data_q[35:32] <= output_data_q[35:32] & ~masked_write_data[3:0];
                end

                ADDR_TOGGLE_LO: begin
                    output_data_q[31:0] <= output_data_q[31:0] ^ masked_write_data;
                end

                ADDR_TOGGLE_HI: begin
                    output_data_q[35:32] <= output_data_q[35:32] ^ masked_write_data[3:0];
                end

                default: begin
                    // OE写和输入寄存器访问不驱动OUT。
                end
            endcase
        end
    end

    // 5. 方向唯一驱动块：复位全部输入方向，只有OE_LO/OE_HI写入能打开输出。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            output_enable_q <= 36'd0;
        end else if (write_fire) begin
            case (apb2gpio_paddr_i)
                ADDR_OE_LO: begin
                    output_enable_q[31:0] <= (output_enable_q[31:0] & ~write_mask) | masked_write_data;
                end

                ADDR_OE_HI: begin
                    output_enable_q[35:32] <= (output_enable_q[35:32] & ~write_mask[3:0]) |
                                              masked_write_data[3:0];
                end

                default: begin
                    // OUT/SET/CLR/TOGGLE写入不改变方向。
                end
            endcase
        end
    end

endmodule