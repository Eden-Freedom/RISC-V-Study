`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/30 10:22:43
// Design Name: 
// Module Name: csr
// Project Name: 
// Target Devices: 
// Tool Versions: 
// Description: 
// 
// Dependencies: 
// 
// Revision:
// Revision 0.01 - File Created
// Additional Comments:
// 
//////////////////////////////////////////////////////////////////////////////////

`include "cpu_defs.vh"
module csr (
    input wire        clk_i,
    input wire        rst_ni,
    input wire        we_csr_i,
    input wire        re_csr_i,
    input wire [ 2:0] op_csr_i, //csr_指令类型
    input wire [11:0] waddr_csr_i,
    input wire [31:0] wdata_csr_i, //输入的源数据

    input wire trap_enter_csr_i, //进入异常处理
    input wire [31:0]trap_pc_csr_i, //异常指令的地址
    input wire [31:0]trap_cause_csr_i, //异常或中断原因
    input wire [31:0] trap_value_csr_i, // 异常附加信息，trap_enter同沿写入mtval
    input wire trap_return_csr_i, //返回异常处理

    input wire irq_timer_csr_i, // 定时器中断电平，对应mip.MTIP
    output wire [31:0] irq_cause_csr_o, // 已使能中断的原因，external优先
    input wire irq_external_csr_i, //外部中断请求
    output wire irq_eligible_csr_o,//表明至少一个已使能中断可受理

    output wire [31:0] mtvec_csr_o, //处理异常情况程序的入口地址
    output wire [31:0] mepc_csr_o, //异常指令的地址，可由软件调整为返回地址


    input  wire [11:0] raddr_csr_i,
    output reg  [31:0] rdata_csr_o
);

  reg [31:0] mtval_reg; // 软件可读写；异常进入时由硬件覆盖
  reg     [31:0] mscratch_reg;//保存临时数据
  reg     [31:0] mstatus_reg;//保存状态寄存器
  reg     [31:0] mtvec_reg;//保存处理异常情况程序的地址
  reg     [31:0] mepc_reg;//保存异常指令的地址，可由软件调整为返回地址
  reg     [31:0] mcause_reg;//保存异常或中断原因
  reg     [31:0] mie_reg;//保存中断使能寄存器

  reg [31:0] csr_sw_old;
  reg [31:0] csr_sw_new;
 reg csr_sw_op_valid;

// mip反映输入电平；定时器来源负责保持到软件清除，不在CSR中另存脉冲。
 wire [31:0] mip_value; 
 
 assign mip_value = {20'b0, irq_external_csr_i, 3'b0, irq_timer_csr_i, 7'b0}; // 电平直接映射，不受mie屏蔽影响


//按写地址选取旧值
 always@(*)begin
  csr_sw_old = 32'b0;

  case(waddr_csr_i)
    `CSR_MSTATUS: csr_sw_old = mstatus_reg;
    `CSR_MIE: csr_sw_old = mie_reg;
    `CSR_MSCRATCH: csr_sw_old = mscratch_reg;
    `CSR_MTVEC: csr_sw_old = mtvec_reg;
    `CSR_MEPC: csr_sw_old = mepc_reg;
    `CSR_MCAUSE: csr_sw_old = mcause_reg;
    `CSR_MTVAL: csr_sw_old = mtval_reg;
    default: csr_sw_old = 32'b0;
  endcase
 
 end

 //根据操作计算新值
 always@(*)begin
  csr_sw_new =  csr_sw_old;
  csr_sw_op_valid = 1'b1;

  case(op_csr_i)
    `F3_CSRRW, `F3_CSRRWI: begin
      csr_sw_new = wdata_csr_i;
    end
    `F3_CSRRS, `F3_CSRRSI: begin
      csr_sw_new = csr_sw_old | wdata_csr_i;
    end
    `F3_CSRRC, `F3_CSRRCI: begin
      csr_sw_new = csr_sw_old & ~wdata_csr_i;
    end
    default: begin
      csr_sw_op_valid = 1'b0;
    end
  endcase
 end


 //写入路径

  always @(posedge clk_i) begin
    if (!rst_ni) begin
        mtval_reg <= 32'd0; // 复位值
        mscratch_reg <= 32'h00000000;
        mie_reg <= 32'h00000000;
        mstatus_reg  <= 32'h00001800;
        mtvec_reg    <= 32'h00000000;
        mepc_reg     <= 32'h00000000;
        mcause_reg   <= 32'h00000000;
    end
    else if (trap_enter_csr_i) begin
        mepc_reg   <= {trap_pc_csr_i[31:2], 2'b00};
        mcause_reg <= trap_cause_csr_i;
        mtval_reg <= trap_value_csr_i; // 与mepc/mcause同沿保存，优先于软件写

        // MPIE 保存进入前的 MIE
        mstatus_reg[7] <= mstatus_reg[3];

        // 把 MIE，也就是 mstatus_reg[3]，清零
        mstatus_reg[3] <= 1'b0;
    end
    else if (trap_return_csr_i) begin
        // MIE 从 MPIE 恢复
        // 目标是 mstatus_reg[3]，来源是 mstatus_reg[7]
        mstatus_reg[3] <= mstatus_reg[7];

        // MPIE 置为 1
        // 目标是 mstatus_reg[7]，来源是常量 1'b1
        mstatus_reg[7] <= 1'b1;
    end
    else if(we_csr_i && csr_sw_op_valid) begin
      case(waddr_csr_i)
        `CSR_MSTATUS: mstatus_reg <= (csr_sw_new & 32'h0000_0088) | 32'h0000_1800;
        `CSR_MIE: mie_reg <= csr_sw_new & 32'h0000_0880;
        `CSR_MSCRATCH: mscratch_reg <= csr_sw_new;
        `CSR_MTVEC: mtvec_reg <= {csr_sw_new[31:2], 2'b00};
        `CSR_MEPC: mepc_reg <= {csr_sw_new[31:2], 2'b00};
        `CSR_MCAUSE: mcause_reg <= csr_sw_new;
        `CSR_MTVAL: mtval_reg <= csr_sw_new; // 完整32位，地址低位不可清零
        default: begin
          mstatus_reg <= mstatus_reg;
          mscratch_reg <= mscratch_reg;
          mtvec_reg <= mtvec_reg;
          mepc_reg <= mepc_reg;
          mcause_reg <= mcause_reg;
        end
      endcase
    end
end


//读出路径

always@(*)begin
  rdata_csr_o = 32'b0;

  if(re_csr_i)begin
    case(raddr_csr_i)
      `CSR_MSTATUS: rdata_csr_o = mstatus_reg;
      `CSR_MIE: rdata_csr_o = mie_reg;
      `CSR_MSCRATCH: rdata_csr_o = mscratch_reg;
      `CSR_MTVEC: rdata_csr_o = mtvec_reg;
      `CSR_MEPC: rdata_csr_o = mepc_reg;
      `CSR_MCAUSE: rdata_csr_o = mcause_reg;
      `CSR_MTVAL: rdata_csr_o = mtval_reg;
      `CSR_MIP: rdata_csr_o = mip_value;
      default: rdata_csr_o = 32'b0;
    endcase
  end
end

assign mtvec_csr_o = mtvec_reg;
assign mepc_csr_o = mepc_reg;
// 先检查各来源的mie，再检查全局MIE。没有可受理中断时cause输出0。
wire external_pending = irq_external_csr_i && mie_reg[11];
wire timer_pending = irq_timer_csr_i && mie_reg[7];
assign irq_eligible_csr_o = mstatus_reg[3] && (external_pending || timer_pending);
assign irq_cause_csr_o = !irq_eligible_csr_o ? 32'd0 :
    (external_pending ? 32'h8000000B : 32'h80000007);


endmodule