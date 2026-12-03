`timescale 1ns / 1ps
// 32 KiB RAM的AHB壳；合法访问固定一个等待拍，阵列仍只有一个地址端口。
module ahb_ram_slave (
    input  wire        clk_i,                // 总线时钟
    input  wire        rst_ni,               // 只清事务，不清存储阵列
    input  wire        ahb2ram_hsel_i,       // 互连当前地址选择
    input  wire        ahb2slv_hready_i,     // 互连返回的全局HREADY
    input  wire [31:0] mst2ahb_haddr_i,      // 完整字节地址
    input  wire [ 1:0] mst2ahb_htrans_i,     // bit1表示有效地址传输
    input  wire        mst2ahb_hwrite_i,     // 地址相位读写方向
    input  wire [ 2:0] mst2ahb_hsize_i,      // 0字节、1半字、2字
    input  wire [31:0] mst2ahb_hwdata_i,     // 数据相位写数据，源端已摆好字节位置
    output wire [31:0] ram2ahb_hrdata_o,     // 返回完整字，由EX提取子字
    output wire        ram2ahb_hreadyout_o,  // 仅由本地状态产生
    output wire        ram2ahb_hresp_o       // 两拍ERROR标记
);
  localparam [2:0] IDLE = 0, PREP = 1, DONE = 2, ERR1 = 3, ERR2 = 4;
  reg [2:0] state_q;  // 当前数据相位阶段
  reg [12:0] word_addr_q;  // 容量检查通过后使用的字索引
  reg write_q;  // 已接受地址的方向
  reg [3:0] strobe_q;  // 已接受地址生成的字节选通
  reg [31:0] wdata_q;  // PREP末沿捕获的数据相位写值
  wire addr_fire = rst_ni && ahb2ram_hsel_i && mst2ahb_htrans_i[1] && ahb2slv_hready_i;
  // 高17位必须精确匹配，禁止0x10008000截断后镜像到首字。
  wire bad_addr=(mst2ahb_haddr_i[31:15]!=17'h02000) ||
        (mst2ahb_hsize_i>3'd2) ||
        ((mst2ahb_hsize_i==3'd1) && mst2ahb_haddr_i[0]) ||
        ((mst2ahb_hsize_i==3'd2) && mst2ahb_haddr_i[1:0]!=0);
  wire [3:0] address_strobe=(mst2ahb_hsize_i==0) ? (4'b0001 << mst2ahb_haddr_i[1:0]) :
        ((mst2ahb_hsize_i==1) ? (4'b0011 << mst2ahb_haddr_i[1:0]) : 4'b1111);
  wire mem_read = rst_ni && state_q == PREP && !write_q;
  wire mem_write = rst_ni && state_q == DONE && write_q && ahb2slv_hready_i;
  wire [31:0] mem_rdata;
  data_ram u_ram (
      .clk_i(clk_i),
      .en_ram_i(mem_read || mem_write),
      .we_ram_i(mem_write),
      .addr_ram_i(word_addr_q),
      .wdata_ram_i(wdata_q),
      .wstrb_ram_i(strobe_q),
      .rdata_ram_o(mem_rdata)
  );
  assign ram2ahb_hreadyout_o = !rst_ni || (state_q != PREP && state_q != ERR1);
  assign ram2ahb_hresp_o     = rst_ni && (state_q == ERR1 || state_q == ERR2);
  assign ram2ahb_hrdata_o    = (rst_ni && state_q == DONE && !write_q) ? mem_rdata : 32'd0;
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      state_q     <= IDLE;
      word_addr_q <= 0;
      write_q     <= 0;
      strobe_q    <= 0;
      wdata_q     <= 0;
    end
    else begin
      case (state_q)
        IDLE, DONE, ERR2: begin
          // 完成旧数据相位的同沿可以接下一地址；旧写仍用旧寄存器。
          if (addr_fire) begin
            word_addr_q <= mst2ahb_haddr_i[14:2];
            write_q     <= mst2ahb_hwrite_i;
            strobe_q    <= address_strobe;
            state_q     <= bad_addr ? ERR1 : PREP;
          end
          else if (ahb2slv_hready_i) state_q <= IDLE;
        end
        PREP: begin
          if (write_q) wdata_q <= mst2ahb_hwdata_i;
          state_q <= DONE;
        end
        ERR1: state_q <= ERR2;  // 此态全局ready低，仍须主动推进到错误结束拍
        default: state_q <= IDLE;
      endcase
    end
  end
endmodule
