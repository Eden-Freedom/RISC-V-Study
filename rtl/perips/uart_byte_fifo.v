`timescale 1ns / 1ps

// UART收发队列基础单元：固定16项，每项8位，先入先出，无空队列旁路。
module uart_byte_fifo (
    input  wire       clk_i,
    input  wire       rst_ni,                    // 异步低有效复位
    input  wire       clear_i,                   // 同步清空，高有效，优先于出入队

    input  wire       producer2fifo_valid_i,
    input  wire [7:0] producer2fifo_data_i,
    output wire       fifo2producer_ready_o,

    output wire       fifo2consumer_valid_o,
    output reg  [7:0] fifo2consumer_data_o,
    input  wire       consumer2fifo_ready_i,

    output wire [4:0] level_o                    // 0到16，不能用4位表示满队列
);

    reg [7:0] byte_memory [0:15];
    reg [3:0] write_pointer_q;
    reg [3:0] read_pointer_q;
    reg [4:0] level_q;

    wire push_fire;
    wire pop_fire;

    // 1. 握手产生：读有效只依赖已有数据；满时允许用本沿出队腾出的空间。
    // ready的组合依赖止于consumer_ready，不从producer_valid反向生成读有效。
    assign fifo2consumer_valid_o = rst_ni && !clear_i && (level_q != 5'd0);
    assign pop_fire              = fifo2consumer_valid_o && consumer2fifo_ready_i;
    assign fifo2producer_ready_o = rst_ni && !clear_i && ((level_q < 5'd16) || pop_fire);
    assign push_fire             = producer2fifo_valid_i && fifo2producer_ready_o;
    assign level_o               = level_q;

    // 2. 队首数据输出：只驱动data_o；空/复位/清空时不暴露未初始化数组。
    // 消费者阻塞时读指针不动，生产者只改未占用位置，队首数据因此稳定。
    always @(*) begin
        fifo2consumer_data_o = 8'd0;

        if (fifo2consumer_valid_o) begin
            fifo2consumer_data_o = byte_memory[read_pointer_q];
        end
    end

    // 3. 数据存储归属：只在push_fire沿写一项；复位不逐项清数组。
    // 满队列同拍出入指向同一物理位置，消费者在该沿读取覆盖前的旧队首。
    always @(posedge clk_i) begin
        if (push_fire) begin
            byte_memory[write_pointer_q] <= producer2fifo_data_i;
        end
    end

    // 4. 写指针归属：4位加法自动在15之后回到0，clear不执行残留push。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            write_pointer_q <= 4'd0;
        end else if (clear_i) begin
            write_pointer_q <= 4'd0;
        end else if (push_fire) begin
            write_pointer_q <= write_pointer_q + 4'd1;
        end
    end

    // 5. 读指针归属：只在真正消费队首时移动，不因ready单独拉高而移动。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            read_pointer_q <= 4'd0;
        end else if (clear_i) begin
            read_pointer_q <= 4'd0;
        end else if (pop_fire) begin
            read_pointer_q <= read_pointer_q + 4'd1;
        end
    end

    // 6. 占用数归属：四种出入组合在一个case中决定，避免两个赋值互相覆盖。
    always @(posedge clk_i or negedge rst_ni) begin
        if (!rst_ni) begin
            level_q <= 5'd0;
        end else if (clear_i) begin
            level_q <= 5'd0;
        end else begin
            case ({push_fire, pop_fire})
                2'b10: begin
                    level_q <= level_q + 5'd1;
                end

                2'b01: begin
                    level_q <= level_q - 5'd1;
                end

                default: begin
                    // 00无握手、11同拍出入，占用数均不变。
                    level_q <= level_q;
                end
            endcase
        end
    end

endmodule