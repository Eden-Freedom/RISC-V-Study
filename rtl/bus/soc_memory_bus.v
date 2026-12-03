`timescale 1ns / 1ps

// CPU外的统一存储/外围总线：唯一master、互连、ROM、RAM及AHB→APB桥。
// 本连接层不另写状态机；APB事务状态保存在u_bridge中，APB译码与目标由上层连接。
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

    // 3. 请求仲裁与响应保存：IF/LSU/BOOT都由此实例接收，不直接访问阵列。
    ahb_master u_master (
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
        .lsu2bus_req_valid_i         (lsu2bus_req_valid_i),
        .lsu2bus_req_write_i         (lsu2bus_req_write_i),
        .lsu2bus_req_addr_i          (lsu2bus_req_addr_i),
        .lsu2bus_req_size_i          (lsu2bus_req_size_i),
        .lsu2bus_req_wdata_i         (lsu2bus_req_wdata_i),
        .bus2lsu_req_ready_o         (bus2lsu_req_ready_o),
        .bus2lsu_rsp_valid_o         (bus2lsu_rsp_valid_o),
        .bus2lsu_rsp_data_o          (bus2lsu_rsp_data_o),
        .bus2lsu_rsp_err_o           (bus2lsu_rsp_err_o),
        .lsu2bus_rsp_ready_i         (lsu2bus_rsp_ready_i),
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