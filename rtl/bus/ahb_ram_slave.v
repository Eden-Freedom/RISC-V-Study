`timescale 1ns / 1ps

// 32 KiB 单端口 RAM。fabric 只把合法、已对齐的本地事务送入此端口。
// AHB 仍有独立的地址相位与写数据相位。两条路径共用同一组寄存器和阵列。
module ahb_ram_slave (
    input  wire        clk_i,
    input  wire        rst_ni,                // 同步低有效，仅清事务
    input  wire        fast_valid_i,          // 已通过地址、RUN、在途检查的 EX 执行许可
    input  wire        local_req_valid_i,     // 高有效，已通过完整地址检查
    output wire        local_req_ready_o,     // 无 AHB 竞争的空闲槽或连续快读槽
    input  wire [31:0] local_req_addr_i,      // 字节地址，低两位用于选通
    input  wire [2:0]  local_req_size_i,      // 0 字节、1 半字、2 字
    input  wire        local_req_write_i,     // 1 写，0 读
    input  wire [31:0] local_req_wdata_i,     // EX 已按字节位置移位
    output wire        local_rsp_valid_o,     // 保持到响应握手
    input  wire        local_rsp_ready_i,     // 1 表示 EX 可以接收
    output wire [31:0] local_rsp_data_o,      // 读返回完整字，写返回 0

    input  wire        ahb2ram_hsel_i,
    input  wire        ahb2slv_hready_i,
    input  wire [31:0] mst2ahb_haddr_i,
    input  wire [1:0]  mst2ahb_htrans_i,
    input  wire        mst2ahb_hwrite_i,
    input  wire [2:0]  mst2ahb_hsize_i,
    input  wire [31:0] mst2ahb_hwdata_i,
    output wire [31:0] ram2ahb_hrdata_o,
    output wire        ram2ahb_hreadyout_o,
    output wire        ram2ahb_hresp_o
);

    // A. 前 5 个编码沿用原 AHB 时序。新增两态只服务本地请求。
    localparam [2:0] IDLE         = 3'd0;
    localparam [2:0] PREP         = 3'd1;
    localparam [2:0] DONE         = 3'd2;
    localparam [2:0] ERR1         = 3'd3;
    localparam [2:0] ERR2         = 3'd4;
    localparam [2:0] LOCAL_ACCESS = 3'd5;
    localparam [2:0] LOCAL_RESP   = 3'd6;

    reg  [2:0]  state_q;
    reg  [2:0]  state_d;
    reg  [12:0] word_addr_q;
    reg         write_q;
    reg  [3:0]  strobe_q;
    reg  [31:0] wdata_q;

    wire        addr_fire;
    wire        bad_addr;
    wire        fast_fire;
    wire        local_fire;
    wire        local_done;
    wire        mem_read;
    wire        mem_write;
    wire [31:0] mem_rdata;

    // B. 两个入口共用字节选通。bit 0 对应最低字节，半字只允许偏移 0 或 2。
    function [3:0] byte_mask;
        input [2:0] size;
        input [1:0] offset;
        begin
            case (size)
                3'd0:    byte_mask = 4'b0001 << offset;
                3'd1:    byte_mask = 4'b0011 << offset;
                3'd2:    byte_mask = 4'b1111;
                default: byte_mask = 4'b0000;
            endcase
        end
    endfunction

    // C. 地址握手与 AHB 错误判断。高 17 位不匹配时禁止截断后访问阵列。
    assign addr_fire = rst_ni && ahb2ram_hsel_i && mst2ahb_htrans_i[1] &&
                       ahb2slv_hready_i;

    assign bad_addr = (mst2ahb_haddr_i[31:15] != 17'h02000) ||
                      (mst2ahb_hsize_i > 3'd2) ||
                      ((mst2ahb_hsize_i == 3'd1) && mst2ahb_haddr_i[0]) ||
                      ((mst2ahb_hsize_i == 3'd2) && (mst2ahb_haddr_i[1:0] != 2'b00));

    // 只有旧读响应可换入新快读。ready 不依赖 fast_valid_i，避免写确认组合反馈。
    // 普通入口仍只在 IDLE 握手。新快读的许可已在 fabric 用同步信号筛选。
    wire read_slot;

    assign read_slot         = (state_q == LOCAL_RESP) && !write_q && !local_req_write_i;
    assign local_req_ready_o = rst_ni && !addr_fire && ((state_q == IDLE) || read_slot);
    assign fast_fire         = fast_valid_i && local_req_ready_o;
    assign local_fire        = local_req_valid_i && local_req_ready_o && (state_q == IDLE);
    assign local_done        = local_rsp_valid_o && local_rsp_ready_i;

    // D. 只计算下一状态 state_d。旧 AHB 完成沿可同时接收下一个地址。
    always @(*) begin
        state_d = state_q;

        case (state_q)
            IDLE, DONE, ERR2: begin
                if (addr_fire) begin
                    if (bad_addr) begin
                        state_d = ERR1;
                    end else begin
                        state_d = PREP;
                    end
                end else if (fast_fire) begin
                    // 写在本沿完成并保持空闲，读在下一拍返回整字。
                    if (local_req_write_i) begin
                        state_d = IDLE;
                    end else begin
                        state_d = LOCAL_RESP;
                    end
                end else if (local_fire) begin
                    state_d = LOCAL_ACCESS;
                end else if (ahb2slv_hready_i) begin
                    state_d = IDLE;
                end
            end

            PREP: begin
                state_d = DONE;
            end

            ERR1: begin
                // 第一拍 HREADY 为低，仍须主动进入第二个错误拍。
                state_d = ERR2;
            end

            LOCAL_ACCESS: begin
                // 无论响应端是否就绪，阵列只执行一次。
                state_d = LOCAL_RESP;
            end

            LOCAL_RESP: begin
                // 沿 N 取走旧字，同时读取新字就保持 LOCAL_RESP。
                if (local_done && !fast_fire) begin
                    state_d = IDLE;
                end
            end

            default: begin
                state_d = IDLE;
            end
        endcase
    end

    // E. 状态寄存器。复位取消未执行操作和未消费响应。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            state_q <= IDLE;
        end else begin
            state_q <= state_d;
        end
    end

    // F. 接收沿 N 保存地址与控制。32 KiB 共 8192 字，字索引取 [14:2]。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            word_addr_q <= 13'd0;
            write_q     <= 1'b0;
            strobe_q    <= 4'd0;

        end else if (fast_fire) begin
            // 快读沿之后 LOCAL_RESP 直接选读输出，不能沿用上一笔写方向。
            write_q <= local_req_write_i;
        end else if (local_fire) begin
            word_addr_q <= local_req_addr_i[14:2];
            write_q     <= local_req_write_i;
            strobe_q    <= byte_mask(local_req_size_i, local_req_addr_i[1:0]);
        end else if (addr_fire) begin
            word_addr_q <= mst2ahb_haddr_i[14:2];
            write_q     <= mst2ahb_hwrite_i;
            strobe_q    <= byte_mask(mst2ahb_hsize_i, mst2ahb_haddr_i[1:0]);
        end
    end

    // G. 写数据寄存器。本地数据在 N 已有效，AHB 数据须等到 PREP 末沿。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            wdata_q <= 32'd0;
        end else if (local_fire && local_req_write_i) begin
            wdata_q <= local_req_wdata_i;
        end else if ((state_q == PREP) && write_q) begin
            wdata_q <= mst2ahb_hwdata_i;
        end
    end

    // H. 沿前仍返回旧字。接续读沿后更新同步输出，无接续时自然保持。
    assign local_rsp_valid_o = rst_ni && (state_q == LOCAL_RESP);
    assign local_rsp_data_o  = (local_rsp_valid_o && !write_q) ? mem_rdata : 32'd0;

    assign ram2ahb_hreadyout_o = !rst_ni || ((state_q != PREP) && (state_q != ERR1));
    assign ram2ahb_hresp_o     = rst_ni && ((state_q == ERR1) || (state_q == ERR2));
    assign ram2ahb_hrdata_o    = (rst_ni && (state_q == DONE) && !write_q) ?
                                 mem_rdata : 32'd0;

    // I. 物理端口译码。快路径在 N 沿执行，普通本地请求仍在 N+1 沿执行。
    // AHB 保留 PREP 读与 DONE 写。三个入口共享唯一一组地址、数据、字节使能。
    wire        saved_read;
    wire        saved_write;
    wire [12:0] mem_word_addr;
    wire [31:0] mem_wdata;
    wire [3:0]  mem_strobe;

    assign saved_read  = rst_ni && !write_q &&
                         ((state_q == LOCAL_ACCESS) || (state_q == PREP));
    assign saved_write = rst_ni && write_q &&
                         ((state_q == LOCAL_ACCESS) ||
                          ((state_q == DONE) && ahb2slv_hready_i));

    assign mem_read      = saved_read  || (fast_fire && !local_req_write_i);
    assign mem_write     = saved_write || (fast_fire && local_req_write_i);
    assign mem_word_addr = fast_fire ? local_req_addr_i[14:2] : word_addr_q;
    assign mem_wdata     = fast_fire ? local_req_wdata_i : wdata_q;
    assign mem_strobe    = fast_fire ? byte_mask(local_req_size_i, local_req_addr_i[1:0]) :
                                       strobe_q;

    // J. 保持阵列层级，不在读输出后增加寄存器。
    data_ram u_ram (
        .clk_i       (clk_i),
        .en_ram_i    (mem_read || mem_write),
        .we_ram_i    (mem_write),
        .addr_ram_i  (mem_word_addr),
        .wdata_ram_i (mem_wdata),
        .wstrb_ram_i (mem_strobe),
        .rdata_ram_o (mem_rdata)
    );

endmodule
