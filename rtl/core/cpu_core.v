`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/22 20:29:44
// Design Name: 
// Module Name: cpu_core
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


module cpu_core(
    input wire clk_i, // 时钟，上升沿更新事务
    input wire rst_ni, // 低有效复位，清除当前事务

    input wire irq_external_i,
    input wire irq_timer_i, // SoC内部定时器独立输入，不与external合并

    output wire if2bus_req_valid_o,
    output wire [31:0] if2bus_req_addr_o,
    input wire bus2if_req_ready_i,
    input wire bus2if_rsp_valid_i,
    input wire [31:0] bus2if_rsp_data_i,
    input wire bus2if_rsp_err_i,
    output wire if2bus_rsp_ready_o,
    output wire lsu2bus_fast_o,      // 透传 EX 的同步本地执行许可
    output wire lsu2bus_chain_o,     // 旧读返回沿接续新读的同步许可
    output wire lsu2bus_req_valid_o, // CPU访存单元送往总线：请求有效，须保持到请求被接收
    output wire lsu2bus_req_write_o, // CPU访存单元送往总线：请求方向，1写入、0读取
    output wire [31:0] lsu2bus_req_addr_o, // CPU访存单元送往总线：请求的完整字节地址
    output wire [2:0] lsu2bus_req_size_o, // CPU访存单元送往总线：访问大小，0为字节、1为半字、2为字
    output wire [31:0] lsu2bus_req_wdata_o, // CPU访存单元送往总线：已按地址摆好字节位置的写数据
    output wire lsu2bus_rsp_ready_o, // CPU访存单元送往总线：可以接收响应；与响应有效同时为1才接收
    input wire bus2lsu_req_ready_i, // 总线返回CPU访存单元：可以接收请求；与请求有效同时为1才接收
    input wire bus2lsu_rsp_valid_i, // 总线返回CPU访存单元：响应有效，读写请求均必须返回响应
    input wire [31:0] bus2lsu_rsp_data_i, // 总线返回CPU访存单元：响应读数据，完整32位字
    input wire bus2lsu_rsp_err_i // 总线返回CPU访存单元：响应错误标志，1表示访问失败
);

  // fetch result slot and elastic pipeline handshake.
  wire [31:0] pc_fetch;
  wire [31:0] pred_pc_fetch;  // 同步返回对应的下一请求地址
  wire [31:0] instr_fetch;
  wire valid_fetch;
  wire ready_ifid;
  wire ready_idex;
  wire consume_ex;
  wire fault_fetch;
  wire [31:0] fault_addr_fetch;
  wire valid_ifid;
  wire [31:0] pc_ifid;
  wire [31:0] instr_ifid;
  wire [31:0] pred_pc_ifid;  // 暂存或旁路选出的预测地址
  wire fault_ifid;
  wire [31:0] fault_addr_ifid;
  wire fault_idex;
  wire [31:0] fault_addr_idex;
  wire [31:0] instr_idex; // ID/EX保存的原始指令
  wire [31:0] trap_value; // EX到CSR的mtval写入值

  //decode
  wire [31:0] imm_decode; // decode到ID/EX的普通立即数
  wire [4:0] csr_zimm_decode; // decode到ID/EX的CSR立即数

  wire [ 4:0] rs1_addr_decode;  //decode输出，id_ex，regs输入
  wire [ 4:0] rs2_addr_decode;  //decode输出，id_ex，regs输入
  wire [11:0] csr_addr_decode;  //decode输出，id_ex输入
  wire [ 4:0] rd_addr_decode;  //decode输出，id_ex输入

  wire [ 5:0] op_decode;  //decode输出，id_ex输入

  wire        illegal_decode;  //decode输出，id_ex输入


  //id_ex
  wire        valid_idex_in;  //id_ex输入，if_id，decode组合逻辑输出
  wire        valid_idex;  //id_ex输出，ex输入
  wire [31:0] pc_idex;  //id_ex输出
  wire [31:0] pred_pc_idex;  // ID/EX 寄存后的预测地址
  wire [31:0] rs1_data_idex;  //id_ex输出，ex输入
  wire [31:0] rs2_data_idex;  //id_ex输出，ex输入
  wire [31:0] imm_idex; // ID/EX到EX的普通立即数
  wire [4:0] csr_zimm_idex; // ID/EX到EX的CSR立即数
  wire [11:0] csr_addr_idex;  //id_ex输出，ex输入
  wire [ 4:0] rd_addr_idex;  //id_ex输出，ex输入


  wire [ 5:0] op_idex;  //id_ex输出，ex输入

  wire        illegal_idex;  //id_ex输出 ex输入

  //ex
  wire        wb_we;  //ex输出，regs输入
  wire [ 4:0] wb_addr;  //ex输出，regs输入
  wire [31:0] wb_data;  //ex输出，regs输入
  wire        redirect_ex;  //ex输出，fetch输入
  wire [31:0] redirect_addr_ex;  //ex输出，fetch输入
  wire        flush_ex;  //ex输出，if_id输入,id_ex输入
  wire        stall_ex;  //ex输出，fetch输入，if_id输入,id_ex输入


    // EX requests and CPU-level divider/CSR results.
  wire div_req_valid;
  wire div_rsp_ready;
  wire div_signed;
  wire [31:0] dividend_ex;
  wire [31:0] divisor_ex;
  wire [2:0] csr_type;
  wire csr_wr_en;
  wire [11:0] csr_wr_addr;
  wire [31:0] csr_wr_data;
  wire csr_rd_en;
  wire [11:0] csr_rd_addr;
  wire trap_enter;
  wire [31:0] trap_cause;
  wire [31:0] trap_pc;
  wire trap_return;
  wire div_req_ready;
  wire div_rsp_valid;
  wire [31:0] quotient_div;
  wire [31:0] remainder_div;
  wire [31:0] csr_rdata;
  wire [31:0] mtvec_csr;
  wire [31:0] mepc_csr;
  wire irq_eligible_csr;
  wire [31:0] irq_cause; // CSR选择的中断原因，送EX


  //regs
  wire [31:0] rs1_data_reg;  //regs输出，id_ex输入
  wire [31:0] rs2_data_reg;  //regs输出，id_ex输入


  //旁路，解决数据冒险
  wire [31:0] rs1_data_forward;  //id_ex输入
  wire [31:0] rs2_data_forward;  //id_ex输入

  wire clean_response;  // 原始同步 ROM 响应，尚未应用 EX 当拍的重定向
  wire held_clean;      // IF/ID 自己保存的有效且无错记录  
  // BHT 只接收正常退休的条件分支。纠错也要训练，中断和同步异常都不训练。
  wire taken_ex;
  wire train_branch;

  assign train_branch = consume_ex && !trap_enter && (instr_idex[6:0] == 7'b1100011);
  fetch fetch_inst (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .redirect_fetch_i(redirect_ex),
      .redirect_addr_fetch_i(redirect_addr_ex),
      .train_valid_i  (train_branch),
      .train_index_i  (pc_idex[7:2]),
      .train_taken_i  (taken_ex),
      .if2bus_req_valid_o(if2bus_req_valid_o),
      .if2bus_req_addr_o(if2bus_req_addr_o),
      .bus2if_req_ready_i(bus2if_req_ready_i),
      .bus2if_rsp_valid_i(bus2if_rsp_valid_i),
      .bus2if_rsp_data_i(bus2if_rsp_data_i),
      .bus2if_rsp_err_i(bus2if_rsp_err_i),
      .if2bus_rsp_ready_o(if2bus_rsp_ready_o),
      .clean_response_o(clean_response),
      .valid_fetch_o(valid_fetch),
      .ready_fetch_i(ready_ifid),
      .pc_fetch_o(pc_fetch),
      .pred_pc_fetch_o(pred_pc_fetch),
      .instr_fetch_o(instr_fetch),
      .fault_fetch_o(fault_fetch),
      .fault_addr_fetch_o(fault_addr_fetch)
  );

  if_id if_id_inst (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .valid_ifid_i(valid_fetch),
      .ready_ifid_o(ready_ifid),
      .held_clean_o(held_clean),
      .ready_down_ifid_i(ready_idex),
      .flush_ifid_i(flush_ex),
      .pc_ifid_i(pc_fetch),
      .pred_pc_ifid_i(pred_pc_fetch),
      .instr_ifid_i(instr_fetch),
      .fault_ifid_i(fault_fetch),
      .fault_addr_ifid_i(fault_addr_fetch),
      .valid_ifid_o(valid_ifid),
      .pc_ifid_o(pc_ifid),
      .pred_pc_ifid_o(pred_pc_ifid),
      .instr_ifid_o(instr_ifid),
      .fault_ifid_o(fault_ifid),
      .fault_addr_ifid_o(fault_addr_ifid)
  );

  decode decode_inst (
      .instr_decode_i(instr_ifid),

      .imm_decode_o(imm_decode),
      .csr_zimm_decode_o(csr_zimm_decode),

      .rs1_addr_decode_o(rs1_addr_decode),
      .rs2_addr_decode_o(rs2_addr_decode),
      .csr_addr_decode_o(csr_addr_decode),
      .rd_addr_decode_o (rd_addr_decode),

      .op_decode_o(op_decode),

      .illegal_decode_o(illegal_decode)
  );

  assign rs1_data_forward = (rs1_addr_decode == wb_addr && wb_we && wb_addr != 5'h0) ? wb_data : rs1_data_reg;
  assign rs2_data_forward = (rs2_addr_decode == wb_addr && wb_we && wb_addr != 5'h0) ? wb_data : rs2_data_reg;
  assign valid_idex_in = valid_ifid;
  id_ex id_ex_inst (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .valid_idex_i(valid_idex_in),
      .flush_idex_i(flush_ex),
      .consume_idex_i(consume_ex),
      .ready_idex_o(ready_idex),
      .pc_idex_i(pc_ifid),
      .pred_pc_idex_i(pred_pc_ifid),
      .instr_idex_i(instr_ifid), // 直接传原始字，不重新拼接编码
      .fault_idex_i(fault_ifid),
      .fault_addr_idex_i(fault_addr_ifid),
      .rs1_data_idex_i(rs1_data_forward),
      .rs2_data_idex_i(rs2_data_forward),

      .imm_idex_i(imm_decode),
      .csr_zimm_idex_i(csr_zimm_decode),

      .csr_addr_idex_i(csr_addr_decode),
      .rd_addr_idex_i(rd_addr_decode),

      .op_idex_i(op_decode),

      .illegal_idex_i(illegal_decode),

      .valid_idex_o(valid_idex),
      .pc_idex_o(pc_idex),
      .pred_pc_idex_o(pred_pc_idex),
      .instr_idex_o(instr_idex),
      .fault_idex_o(fault_idex),
      .fault_addr_idex_o(fault_addr_idex),
      .rs1_data_idex_o(rs1_data_idex),
      .rs2_data_idex_o(rs2_data_idex),

      .imm_idex_o(imm_idex),
      .csr_zimm_idex_o(csr_zimm_idex),

      .csr_addr_idex_o(csr_addr_idex),
      .rd_addr_idex_o(rd_addr_idex),

      .op_idex_o(op_idex),

      .illegal_idex_o(illegal_idex)
  );

  // P4.2. 对 IF/ID 选出的 Load 计算候选地址。使用原寄存器堆，避开 EX 结果长路径。
  // rs1 相关时由 EX 禁止提前读，原 rs1_data_forward 仍会给 ID/EX 保存新基址。
  wire [31:0] id_offset;
  wire [31:0] id_addr;
  wire [2:0]  id_size;
  wire        id_aligned;
  wire        id_local_load;

  // 本候选仅含 I 型 Load，直接符号扩展 12 位偏移，不经过多种立即数选择器。
  assign id_offset = {{20{instr_ifid[31]}}, instr_ifid[31:20]};
  assign id_addr   = rs1_data_reg + id_offset;
  assign id_size   = {1'b0, instr_ifid[13:12]};

  // LB/LBU 的低两位为 00，LH/LHU 为 01，LW 为 10。非法编码由译码器排除。
  assign id_aligned = (id_size == 3'd0) ||
                      ((id_size == 3'd1) && !id_addr[0]) ||
                      ((id_size == 3'd2) && (id_addr[1:0] == 2'b00));

  // 直通和暂存二选一。两者都只看同步来源，是否发起由 EX 判定。
  wire id_clean;

  assign id_clean      = held_clean || (ready_ifid && clean_response);
  assign id_local_load = id_clean && !illegal_decode &&
                         (instr_ifid[6:0] == 7'b0000011) &&
                         (id_addr[31:15] == 17'h02000) && id_aligned;

ex ex_inst (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .valid_ex_i(valid_idex),
      .pc_ex_i(pc_idex),
      .pred_pc_ex_i(pred_pc_idex),
      .instr_ex_i(instr_idex),

      .id_local_load_i (id_local_load),
      .id_pc_i         (pc_ifid),
      .id_addr_i       (id_addr),
      .id_size_i       (id_size),
      .id_op_i         (op_decode),
      .id_rs1_i        (rs1_addr_decode),
      .id_rd_i         (rd_addr_decode),

      .op_ex_i(op_idex),

      .illegal_ex_i(illegal_idex),
      .fault_ex_i(fault_idex),
      .fault_addr_ex_i(fault_addr_idex),

      .rs1_data_ex_i(rs1_data_idex),
      .rs2_data_ex_i(rs2_data_idex),

      .imm_ex_i(imm_idex),
      .csr_zimm_ex_i(csr_zimm_idex),

      .csr_addr_ex_i(csr_addr_idex),
      .rd_addr_ex_i(rd_addr_idex),
      .we_ex_o(wb_we),
      .waddr_ex_o(wb_addr),
      .wdata_ex_o(wb_data),

      .taken_ex_o(taken_ex),

      .redirect_ex_o(redirect_ex),
      .redirect_addr_ex_o(redirect_addr_ex),

      .flush_ex_o(flush_ex),
      .lsu2bus_fast_o(lsu2bus_fast_o),
      .lsu2bus_chain_o(lsu2bus_chain_o),
      .lsu2bus_req_valid_o(lsu2bus_req_valid_o),
      .lsu2bus_req_write_o(lsu2bus_req_write_o),
      .lsu2bus_req_addr_o(lsu2bus_req_addr_o),
      .lsu2bus_req_size_o(lsu2bus_req_size_o),
      .lsu2bus_req_wdata_o(lsu2bus_req_wdata_o),
      .lsu2bus_rsp_ready_o(lsu2bus_rsp_ready_o),
      .bus2lsu_req_ready_i(bus2lsu_req_ready_i),
      .bus2lsu_rsp_valid_i(bus2lsu_rsp_valid_i),
      .bus2lsu_rsp_data_i(bus2lsu_rsp_data_i),
      .bus2lsu_rsp_err_i(bus2lsu_rsp_err_i),

      .stall_ex_o(stall_ex),
      .consume_ex_o(consume_ex),

      .div_req_valid_ex_o(div_req_valid),
      .div_rsp_ready_ex_o(div_rsp_ready),
      .signed_ex_o(div_signed),
      .dividend_ex_o(dividend_ex),
      .divisor_ex_o(divisor_ex),
      .csr_type_ex_o(csr_type),
      .csr_wr_en_ex_o(csr_wr_en),
      .csr_wr_addr_ex_o(csr_wr_addr),
      .csr_wr_data_ex_o(csr_wr_data),
      .csr_rd_en_ex_o(csr_rd_en),
      .csr_rd_addr_ex_o(csr_rd_addr),
      .trap_enter_ex_o(trap_enter),
      .trap_cause_ex_o(trap_cause),
      .trap_pc_ex_o(trap_pc),
      .trap_value_ex_o(trap_value),
      .trap_return_ex_o(trap_return),
      .div_req_ready_ex_i(div_req_ready),
      .div_rsp_valid_ex_i(div_rsp_valid),
      .quotient_ex_i(quotient_div),
      .remainder_ex_i(remainder_div),
      .csr_rdata_ex_i(csr_rdata),
      .mtvec_ex_i(mtvec_csr),
      .mepc_ex_i(mepc_csr),
      .irq_cause_ex_i(irq_cause),
      .irq_eligible_ex_i(irq_eligible_csr)
  );

  regs u_reg (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .we_reg_i(wb_we),
      .waddr_reg_i(wb_addr),
      .wdata_reg_i(wb_data),
      .rs1_addr_reg_i(rs1_addr_decode),
      .rs2_addr_reg_i(rs2_addr_decode),
      .rs1_data_reg_o(rs1_data_reg),
      .rs2_data_reg_o(rs2_data_reg)
  );

    div u_div (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .req_valid_div_i(div_req_valid),
      .req_ready_div_o(div_req_ready),
      .rsp_ready_div_i(div_rsp_ready),
      .signed_div_i(div_signed),
      .dividend_div_i(dividend_ex),
      .divisor_div_i(divisor_ex),
      .quotient_div_o(quotient_div),
      .remainder_div_o(remainder_div),
      .rsp_valid_div_o(div_rsp_valid)
  );


  csr u_csr (
      .clk_i(clk_i),
      .rst_ni(rst_ni),
      .trap_enter_csr_i(trap_enter),
      .trap_cause_csr_i(trap_cause),
      .trap_pc_csr_i(trap_pc),
      .trap_value_csr_i(trap_value),
      .trap_return_csr_i(trap_return),
      .we_csr_i(csr_wr_en),
      .re_csr_i(csr_rd_en),
      .op_csr_i(csr_type),
      .waddr_csr_i(csr_wr_addr),
      .wdata_csr_i(csr_wr_data),
      .raddr_csr_i(csr_rd_addr),
      .irq_external_csr_i(irq_external_i),
      .irq_timer_csr_i(irq_timer_i),
      .irq_cause_csr_o(irq_cause),
      .rdata_csr_o(csr_rdata),
      .mtvec_csr_o(mtvec_csr),
      .mepc_csr_o(mepc_csr),
      .irq_eligible_csr_o(irq_eligible_csr)
  );
  

endmodule