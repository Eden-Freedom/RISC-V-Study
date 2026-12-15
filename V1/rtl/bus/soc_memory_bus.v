`timescale 1ns / 1ps

// IF 直连 ROM，合法数据 RAM 请求直连 u_ram，其他 LSU 请求和 BOOT 经唯一 AHB 主机。
// lsu_route_q 只记录当前 LSU 响应来源，APB 协议状态仍由 u_bridge 管理。
module soc_memory_bus (
    input  wire        clk_i,                                   // 总线时钟，上升沿采样
    input  wire        rst_ni,                                  // 系统低有效复位；BOOT期间必须继续工作
    input  wire        mode_boot_i,                             // 高有效BOOT模式；只在总线空闲时切换

    input  wire        if2bus_req_valid_i,                      // 请求有效，保持到接收
    input  wire [31:0] if2bus_req_addr_i,                       // 完整字节地址
    output wire        bus2if_req_ready_o,                      // 请求可接受，高有效
    output wire        bus2if_rsp_valid_o,                      // 响应有效，保持到来源消费
    output wire [31:0] bus2if_rsp_data_o,                       // 完整32位响应字
    output wire        bus2if_rsp_err_o,                        // 响应错误，高有效
    input  wire        if2bus_rsp_ready_i,                      // 来源可消费响应，高有效
    input  wire        lsu2bus_fast_i,                          // 同步本地执行许可，快写同沿确认
    input  wire        lsu2bus_chain_i,                         // RAM_LOAD 保证收旧读，同时呈现下一笔读
    input  wire        lsu2bus_req_valid_i,                     // 请求有效，保持到接收
    input  wire        lsu2bus_req_write_i,                     // 1写0读
    input  wire [31:0] lsu2bus_req_addr_i,                      // 完整字节地址
    input  wire [2:0]  lsu2bus_req_size_i,                      // 000字节、001半字、010字
    input  wire [31:0] lsu2bus_req_wdata_i,                     // 源端已摆好字节位置的写值
    output wire        bus2lsu_req_ready_o,                     // 请求可接受，高有效
    output wire        bus2lsu_rsp_valid_o,                     // 响应有效，保持到来源消费
    output wire [31:0] bus2lsu_rsp_data_o,                      // 完整32位响应字
    output wire        bus2lsu_rsp_err_o,                       // 响应错误，高有效
    input  wire        lsu2bus_rsp_ready_i,                     // 来源可消费响应，高有效

    input  wire        boot2bus_req_valid_i,                    // 请求有效，保持到接收
    input  wire        boot2bus_req_write_i,                    // 1写0读
    input  wire [31:0] boot2bus_req_addr_i,                     // 完整字节地址
    input  wire [2:0]  boot2bus_req_size_i,                     // 000字节、001半字、010字
    input  wire [31:0] boot2bus_req_wdata_i,                    // 源端已摆好字节位置的写值
    output wire        bus2boot_req_ready_o,                    // 请求可接受，高有效
    output wire        bus2boot_rsp_valid_o,                    // 响应有效，保持到来源消费
    output wire [31:0] bus2boot_rsp_data_o,                     // 完整32位响应字
    output wire        bus2boot_rsp_err_o,                      // 响应错误，高有效
    input  wire        boot2bus_rsp_ready_i,                    // 来源可消费响应，高有效

    output wire [31:0] bridge2apb_paddr_o,                      // 桥保存的完整对齐地址
    output wire        bridge2apb_pwrite_o,                     // 1写0读
    output wire [31:0] bridge2apb_pwdata_o,                     // 保存的数据相位写值
    output wire [3:0]  bridge2apb_pstrb_o,                      // 写字节选通，读为0
    output wire [2:0]  bridge2apb_pprot_o,                      // 保护属性，固定011
    output wire        bridge2apb_psel_o,                       // SETUP/ACCESS有效
    output wire        bridge2apb_penable_o,                    // ACCESS有效
    input  wire [31:0] apb2bridge_prdata_i,                     // 外部APB网络返回读值
    input  wire        apb2bridge_pready_i,                     // 外部APB网络完成条件
    input  wire        apb2bridge_pslverr_i                     // 最终ACCESS错误
);

    // 1. 唯一AHB主接口：u_master驱动地址/控制/数据，u_interconnect驱动返回。
    wire [31:0] mst2ahb_haddr;
    wire [1:0]  mst2ahb_htrans;
    wire        mst2ahb_hwrite;
    wire [2:0]  mst2ahb_hsize;
    wire [2:0]  mst2ahb_hburst;
    wire [3:0]  mst2ahb_hprot;
    wire        mst2ahb_hmastlock;
    wire [31:0] mst2ahb_hwdata;
    wire        mst2ahb_boot_owner;
    wire [31:0] ahb2mst_hrdata;
    wire        ahb2mst_hready;
    wire        ahb2mst_hresp;

    // 2. 目标接口：HSEL由互连驱动，ready/error/data由各存储壳驱动。
    wire        rom_selected;
    wire        ram_selected;
    wire        rom_ready;
    wire        ram_ready;
    wire        rom_error;
    wire        ram_error;
    wire [31:0] rom_rdata;
    wire [31:0] ram_rdata;

    // 桥目标返回接口：选择由互连产生，三条返回由u_bridge产生。
    wire        bridge_selected;
    wire [31:0] bridge_rdata;
    wire        bridge_ready;
    wire        bridge_error;

    // 3a. LSU 在途事务的归属。只有响应被消费后才能再接收请求。
    localparam [1:0] LSU_FREE  = 2'd0;
    localparam [1:0] LSU_LOCAL = 2'd1;
    localparam [1:0] LSU_SLOW  = 2'd2;

    reg  [1:0]  lsu_route_q;
    reg  [1:0]  lsu_route_d;
    wire        ram_hit;
    wire        size_ok;
    wire        use_local;
    wire        lsu_offer;
    wire        local_req_valid;
    wire        local_req_ready;
    wire        local_rsp_valid;
    wire        local_rsp_ready;
    wire [31:0] local_rsp_data;
    wire        slow_req_valid;
    wire        slow_req_ready;
    wire        slow_rsp_valid;
    wire        slow_rsp_ready;
    wire [31:0] slow_rsp_data;
    wire        slow_rsp_err;
    reg         ram_run_q;
    wire        fast_valid;
    wire        fast_fire;
    wire        fast_write_done;
    wire        chain_valid;
    wire        chain_fire;
    // 3b. 只分流请求。完整字节地址先检查 32 KiB 窗口，再检查大小和对齐。
    assign ram_hit = (lsu2bus_req_addr_i[31:15] == 17'h02000);
    assign size_ok = (lsu2bus_req_size_i == 3'd0) ||
                     ((lsu2bus_req_size_i == 3'd1) && !lsu2bus_req_addr_i[0]) ||
                     ((lsu2bus_req_size_i == 3'd2) && (lsu2bus_req_addr_i[1:0] == 2'b00));

    // 3b-1. RUN 许可只经同步触发器到阵列。BOOT 到 RUN 后，CPU 还有两拍释放时间。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            ram_run_q <= 1'b0;
        end else begin
            ram_run_q <= !mode_boot_i;
        end
    end

    // 3b-2. fast_i 是独立的执行许可。快写接收与确认同沿，快读登记本地响应。
    assign use_local       = ram_hit && size_ok;
    assign fast_valid      = rst_ni && ram_run_q && (lsu_route_q == LSU_FREE) &&
                             lsu2bus_fast_i && use_local;
    // chain 是 EX 在 RAM_LOAD 对本沿接收旧响应的同步承诺，不含 CPU 异步复位。
    // 只允许读替换读。普通 P2.1 事务不发 chain，旧响应不就绪时保持原有背压。
    assign chain_valid = rst_ni && ram_run_q && (lsu_route_q == LSU_LOCAL) &&
                         local_rsp_valid && lsu2bus_chain_i && !lsu2bus_req_write_i && use_local;
    assign chain_fire  = chain_valid && local_req_ready;
    assign fast_fire   = (fast_valid && local_req_ready) || chain_fire;

    // 仅空闲路径的写可以即时确认。不能用包含 chain 的 fast_fire 生成旧响应。
    assign fast_write_done = fast_valid && local_req_ready && lsu2bus_req_write_i;

    // 3b-3. 普通握手继续支持 P2.1 本地协议和慢路。同一请求绝不送到两个入口。
    assign lsu_offer       = rst_ni && !mode_boot_i && (lsu_route_q == LSU_FREE) &&
    lsu2bus_req_valid_i && !lsu2bus_fast_i && !lsu2bus_chain_i;
    assign local_req_valid = lsu_offer && use_local;
    assign slow_req_valid  = lsu_offer && !use_local;

    assign bus2lsu_req_ready_o = fast_fire || (local_req_valid && local_req_ready) ||
                                 (slow_req_valid && slow_req_ready);

    // 3c. 归属转移。握手沿锁住路径，不能拿下一笔请求的地址选择旧响应。
    always @(*) begin
        lsu_route_d = lsu_route_q;

        case (lsu_route_q)
            LSU_FREE: begin

                if ((fast_fire && !lsu2bus_req_write_i) ||
                    (local_req_valid && local_req_ready)) begin
                    lsu_route_d = LSU_LOCAL;
                end else if (slow_req_valid && slow_req_ready) begin
                    lsu_route_d = LSU_SLOW;
                end
            end

            // 旧响应和新请求同沿握手时，沿后仍只有一笔本地读在途。
            LSU_LOCAL: begin
                if (local_rsp_valid && local_rsp_ready && !chain_fire) begin
                    lsu_route_d = LSU_FREE;
                end
            end

            LSU_SLOW: begin
                if (bus2lsu_rsp_valid_o && lsu2bus_rsp_ready_i) begin
                    lsu_route_d = LSU_FREE;
                end
            end

            default: begin
                lsu_route_d = LSU_FREE;
            end
        endcase
    end

    // 3d. 归属寄存器与主机、RAM 使用同一低有效同步复位。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            lsu_route_q <= LSU_FREE;
        end else begin
            lsu_route_q <= lsu_route_d;
        end
    end

    // 3e. 响应只交给已登记的来源。本地合法访问不会产生总线错误。
    assign local_rsp_ready = rst_ni && (lsu_route_q == LSU_LOCAL) && lsu2bus_rsp_ready_i;
    assign slow_rsp_ready  = rst_ni && (lsu_route_q == LSU_SLOW)  && lsu2bus_rsp_ready_i;

    // 快写在接收沿返回成功且数据为零，不占用下一拍的路由。
    assign bus2lsu_rsp_valid_o = rst_ni &&
                                 (fast_write_done ||
                                  ((lsu_route_q == LSU_LOCAL) && local_rsp_valid) ||
                                  ((lsu_route_q == LSU_SLOW)  && slow_rsp_valid));

    assign bus2lsu_rsp_data_o = (lsu_route_q == LSU_SLOW) ? slow_rsp_data : local_rsp_data;
    assign bus2lsu_rsp_err_o  = rst_ni && (lsu_route_q == LSU_SLOW) && slow_rsp_err;

    // 3f. 主机只接收 LSU 慢请求和 BOOT。IF 保持直连。
    ahb_master u_master (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .mode_boot_i                 (mode_boot_i),
        // IF 已直连 u_rom。关闭主机的旧请求入口，四个输出留空。
        .if2bus_req_valid_i          (1'b0),
        .if2bus_req_addr_i           (32'd0),
        .bus2if_req_ready_o          (),
        .bus2if_rsp_valid_o          (),
        .bus2if_rsp_data_o           (),
        .bus2if_rsp_err_o            (),
        .if2bus_rsp_ready_i          (1'b0),
        .lsu2bus_req_valid_i         (slow_req_valid),
        .lsu2bus_req_write_i         (lsu2bus_req_write_i),
        .lsu2bus_req_addr_i          (lsu2bus_req_addr_i),
        .lsu2bus_req_size_i          (lsu2bus_req_size_i),
        .lsu2bus_req_wdata_i         (lsu2bus_req_wdata_i),
        .bus2lsu_req_ready_o         (slow_req_ready),
        .bus2lsu_rsp_valid_o         (slow_rsp_valid),
        .bus2lsu_rsp_data_o          (slow_rsp_data),
        .bus2lsu_rsp_err_o           (slow_rsp_err),
        .lsu2bus_rsp_ready_i         (slow_rsp_ready),
        .boot2bus_req_valid_i        (boot2bus_req_valid_i),
        .boot2bus_req_write_i        (boot2bus_req_write_i),
        .boot2bus_req_addr_i         (boot2bus_req_addr_i),
        .boot2bus_req_size_i         (boot2bus_req_size_i),
        .boot2bus_req_wdata_i        (boot2bus_req_wdata_i),
        .bus2boot_req_ready_o        (bus2boot_req_ready_o),
        .bus2boot_rsp_valid_o        (bus2boot_rsp_valid_o),
        .bus2boot_rsp_data_o         (bus2boot_rsp_data_o),
        .bus2boot_rsp_err_o          (bus2boot_rsp_err_o),
        .boot2bus_rsp_ready_i        (boot2bus_rsp_ready_i),
        .mst2ahb_haddr_o             (mst2ahb_haddr),
        .mst2ahb_htrans_o            (mst2ahb_htrans),
        .mst2ahb_hwrite_o            (mst2ahb_hwrite),
        .mst2ahb_hsize_o             (mst2ahb_hsize),
        .mst2ahb_hburst_o            (mst2ahb_hburst),
        .mst2ahb_hprot_o             (mst2ahb_hprot),
        .mst2ahb_hmastlock_o         (mst2ahb_hmastlock),
        .mst2ahb_hwdata_o            (mst2ahb_hwdata),
        .mst2ahb_boot_owner_o        (mst2ahb_boot_owner),
        .ahb2mst_hrdata_i            (ahb2mst_hrdata),
        .ahb2mst_hready_i            (ahb2mst_hready),
        .ahb2mst_hresp_i             (ahb2mst_hresp)
    );

    // 4. 地址译码与数据相位返回选择；slot2-F连接真实APB桥。
    ahb_interconnect u_interconnect (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .mst2ahb_haddr_i             (mst2ahb_haddr),
        .mst2ahb_htrans_i            (mst2ahb_htrans),
        .ahb2rom_hsel_o              (rom_selected),
        .ahb2ram_hsel_o              (ram_selected),
        .rom2ahb_hrdata_i            (rom_rdata),
        .rom2ahb_hreadyout_i         (rom_ready),
        .rom2ahb_hresp_i             (rom_error),
        .ram2ahb_hrdata_i            (ram_rdata),
        .ram2ahb_hreadyout_i         (ram_ready),
        .ram2ahb_hresp_i             (ram_error),
        .ahb2mst_hrdata_o            (ahb2mst_hrdata),
        .ahb2mst_hready_o            (ahb2mst_hready),
        .ahb2mst_hresp_o             (ahb2mst_hresp),
        .ahb2bridge_hsel_o           (bridge_selected),
        .bridge2ahb_hrdata_i         (bridge_rdata),
        .bridge2ahb_hreadyout_i      (bridge_ready),
        .bridge2ahb_hresp_i          (bridge_error)
    );

    // 5. 64 KiB程序存储：全局ready同时反馈，单端口藏在壳内。
    ahb_rom_slave u_rom (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .mode_boot_i                 (mode_boot_i),
        .if2bus_req_valid_i          (if2bus_req_valid_i),
        .if2bus_req_addr_i           (if2bus_req_addr_i),
        .bus2if_req_ready_o          (bus2if_req_ready_o),
        .bus2if_rsp_valid_o          (bus2if_rsp_valid_o),
        .bus2if_rsp_data_o           (bus2if_rsp_data_o),
        .bus2if_rsp_err_o            (bus2if_rsp_err_o),
        .if2bus_rsp_ready_i          (if2bus_rsp_ready_i),      
        .ahb2rom_hsel_i              (rom_selected),
        .ahb2slv_hready_i            (ahb2mst_hready),
        .mst2ahb_haddr_i             (mst2ahb_haddr),
        .mst2ahb_htrans_i            (mst2ahb_htrans),
        .mst2ahb_hwrite_i            (mst2ahb_hwrite),
        .mst2ahb_hsize_i             (mst2ahb_hsize),
        .mst2ahb_hwdata_i            (mst2ahb_hwdata),
        .mst2ahb_boot_owner_i        (mst2ahb_boot_owner),
        .rom2ahb_hrdata_o            (rom_rdata),
        .rom2ahb_hreadyout_o         (rom_ready),
        .rom2ahb_hresp_o             (rom_error)
    );

    // 6. 32 KiB数据存储：全局ready同时反馈，单端口藏在壳内。
    ahb_ram_slave u_ram (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .fast_valid_i                (fast_valid || chain_valid),
        .local_req_valid_i           (local_req_valid),
        .local_req_ready_o           (local_req_ready),
        .local_req_addr_i            (lsu2bus_req_addr_i),
        .local_req_size_i            (lsu2bus_req_size_i),
        .local_req_write_i           (lsu2bus_req_write_i),
        .local_req_wdata_i           (lsu2bus_req_wdata_i),
        .local_rsp_valid_o           (local_rsp_valid),
        .local_rsp_ready_i           (local_rsp_ready),
        .local_rsp_data_o            (local_rsp_data),
        .ahb2ram_hsel_i              (ram_selected),
        .ahb2slv_hready_i            (ahb2mst_hready),
        .mst2ahb_haddr_i             (mst2ahb_haddr),
        .mst2ahb_htrans_i            (mst2ahb_htrans),
        .mst2ahb_hwrite_i            (mst2ahb_hwrite),
        .mst2ahb_hsize_i             (mst2ahb_hsize),
        .mst2ahb_hwdata_i            (mst2ahb_hwdata),
        .ram2ahb_hrdata_o            (ram_rdata),
        .ram2ahb_hreadyout_o         (ram_ready),
        .ram2ahb_hresp_o             (ram_error)
    );

    // 7. 真实APB桥：全局HREADY反馈，APB全部字段传到本模块边界。
    ahb_to_apb_bridge u_bridge (
        .clk_i                       (clk_i),
        .rst_ni                      (rst_ni),
        .ahb2bridge_hsel_i           (bridge_selected),
        .ahb2slv_hready_i            (ahb2mst_hready),
        .mst2ahb_haddr_i             (mst2ahb_haddr),
        .mst2ahb_htrans_i            (mst2ahb_htrans),
        .mst2ahb_hwrite_i            (mst2ahb_hwrite),
        .mst2ahb_hsize_i             (mst2ahb_hsize),
        .mst2ahb_hwdata_i            (mst2ahb_hwdata),
        .bridge2ahb_hrdata_o         (bridge_rdata),
        .bridge2ahb_hreadyout_o      (bridge_ready),
        .bridge2ahb_hresp_o          (bridge_error),
        .bridge2apb_paddr_o          (bridge2apb_paddr_o),
        .bridge2apb_pwrite_o         (bridge2apb_pwrite_o),
        .bridge2apb_pwdata_o         (bridge2apb_pwdata_o),
        .bridge2apb_pstrb_o          (bridge2apb_pstrb_o),
        .bridge2apb_pprot_o          (bridge2apb_pprot_o),
        .bridge2apb_psel_o           (bridge2apb_psel_o),
        .bridge2apb_penable_o        (bridge2apb_penable_o),
        .apb2bridge_prdata_i         (apb2bridge_prdata_i),
        .apb2bridge_pready_i         (apb2bridge_pready_i),
        .apb2bridge_pslverr_i        (apb2bridge_pslverr_i)
    );

endmodule