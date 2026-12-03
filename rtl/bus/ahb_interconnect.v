`timescale 1ns / 1ps

// 地址相位组合选择ROM/RAM/桥；返回按已接受地址保存的数据相位目标选择。
module ahb_interconnect (
    input  wire        clk_i,
    input  wire        rst_ni,
    input  wire [31:0] mst2ahb_haddr_i,           // 当前地址相位完整字节地址
    input  wire [ 1:0] mst2ahb_htrans_i,          // bit1表示有效传输

    output wire        ahb2rom_hsel_o,           // slot0地址选择
    output wire        ahb2ram_hsel_o,           // slot1地址选择
    output wire        ahb2bridge_hsel_o,        // slot2-F地址选择
    input  wire [31:0] rom2ahb_hrdata_i,
    input  wire        rom2ahb_hreadyout_i,
    input  wire        rom2ahb_hresp_i,
    input  wire [31:0] ram2ahb_hrdata_i,
    input  wire        ram2ahb_hreadyout_i,
    input  wire        ram2ahb_hresp_i,
    input  wire [31:0] bridge2ahb_hrdata_i,       // 桥当前数据相位返回
    input  wire        bridge2ahb_hreadyout_i,
    input  wire        bridge2ahb_hresp_i,

    output reg  [31:0] ahb2mst_hrdata_o,
    output reg         ahb2mst_hready_o,         // 广播给主机和全部AHB目标
    output reg         ahb2mst_hresp_o
);

    // 1. 选择编码：数值0/1仍对应ROM/RAM，2现在表示真实桥端口。
    localparam [1:0] SEL_ROM    = 2'd0;
    localparam [1:0] SEL_RAM    = 2'd1;
    localparam [1:0] SEL_BRIDGE = 2'd2;

    reg [1:0] address_sel;
    reg [1:0] data_sel_q;
    reg       data_valid_q;
    wire      address_valid;

    // 2. 地址译码：只驱动address_sel和三个HSEL，不决定旧数据的返回来源。
    always @(*) begin
        address_sel = SEL_BRIDGE;
        case (mst2ahb_haddr_i[31:28])
            4'h0: begin
                address_sel = SEL_ROM;
            end
            4'h1: begin
                address_sel = SEL_RAM;
            end
            default: begin
                address_sel = SEL_BRIDGE;
            end
        endcase
    end

    assign address_valid     = rst_ni && mst2ahb_htrans_i[1];
    assign ahb2rom_hsel_o     = address_valid && (address_sel == SEL_ROM);
    assign ahb2ram_hsel_o     = address_valid && (address_sel == SEL_RAM);
    assign ahb2bridge_hsel_o  = address_valid && (address_sel == SEL_BRIDGE);

    // 3. 数据相位返回：只读保存的data_sel_q；无在途数据时返回空闲值。
    always @(*) begin
        ahb2mst_hrdata_o = 32'd0;
        ahb2mst_hready_o = 1'b1;
        ahb2mst_hresp_o  = 1'b0;

        if (rst_ni && data_valid_q) begin
            case (data_sel_q)
                SEL_ROM: begin
                    ahb2mst_hrdata_o = rom2ahb_hrdata_i;
                    ahb2mst_hready_o = rom2ahb_hreadyout_i;
                    ahb2mst_hresp_o  = rom2ahb_hresp_i;
                end
                SEL_RAM: begin
                    ahb2mst_hrdata_o = ram2ahb_hrdata_i;
                    ahb2mst_hready_o = ram2ahb_hreadyout_i;
                    ahb2mst_hresp_o  = ram2ahb_hresp_i;
                end
                SEL_BRIDGE: begin
                    ahb2mst_hrdata_o = bridge2ahb_hrdata_i;
                    ahb2mst_hready_o = bridge2ahb_hreadyout_i;
                    ahb2mst_hresp_o  = bridge2ahb_hresp_i;
                end
                default: begin
                    // 正常只保存0/1/2；未用编码仍选桥返回，不另造单拍错误。
                    ahb2mst_hrdata_o = bridge2ahb_hrdata_i;
                    ahb2mst_hready_o = bridge2ahb_hreadyout_i;
                    ahb2mst_hresp_o  = bridge2ahb_hresp_i;
                end
            endcase
        end
    end

    // 4. 数据相位寄存：HREADY低时保留目标/有效位，完成沿可接下一地址。
    always @(posedge clk_i) begin
        if (!rst_ni) begin
            data_sel_q   <= SEL_BRIDGE;
            data_valid_q <= 1'b0;
        end else if (ahb2mst_hready_o) begin
            data_valid_q <= mst2ahb_htrans_i[1];
            if (mst2ahb_htrans_i[1]) begin
                data_sel_q <= address_sel;
            end
        end
    end

endmodule