`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/22 19:54:47
// Design Name: 
// Module Name: ex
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
`include "cpu_op_defs.vh"
module ex (

    input wire clk_i, // 时钟，上升沿更新事务
    input wire rst_ni, // 低有效复位，清除当前事务
    input wire valid_ex_i,

    input wire [5:0] op_ex_i,
    input wire illegal_ex_i,
    input wire fault_ex_i,
    input wire [31:0] fault_addr_ex_i,

    input wire [31:0] pc_ex_i,
    input wire [31:0] instr_ex_i, // 当前EX指令的原始32位编码，用于非法指令mtval
    input wire [31:0] rs1_data_ex_i,
    input wire [31:0] rs2_data_ex_i,
    input wire [31:0] imm_ex_i, // decode已选型并经ID/EX保存的立即数
    input wire [4:0] csr_zimm_ex_i, // CSR立即数，仅使用时零扩展
    input wire [11:0] csr_addr_ex_i,
    input wire [ 4:0] rd_addr_ex_i,


    output reg        we_ex_o,
    output reg [ 4:0] waddr_ex_o,
    output reg [31:0] wdata_ex_o,

    output reg        redirect_ex_o, // 跳转、异常、中断和MRET共用的重定向事件
    output reg [31:0] redirect_addr_ex_o, // 重定向的完整目标字节地址
    output reg        flush_ex_o, // 清除IF/ID和ID/EX中的年轻指令
    output wire lsu2bus_fast_o,      // 同步的本地 RAM 执行许可，高有效
    output wire lsu2bus_req_valid_o, // CPU访存单元送往总线：请求有效，须保持到请求被接收
    output wire lsu2bus_req_write_o, // CPU访存单元送往总线：请求方向，1写入、0读取
    output wire [31:0] lsu2bus_req_addr_o, // CPU访存单元送往总线：请求的完整字节地址
    output wire [2:0] lsu2bus_req_size_o, // CPU访存单元送往总线：访问大小，0为字节、1为半字、2为字
    output wire [31:0] lsu2bus_req_wdata_o, // CPU访存单元送往总线：已按地址摆好字节位置的写数据
    output wire lsu2bus_rsp_ready_o, // CPU访存单元送往总线：可以接收响应；与响应有效同时为1才接收
    input wire bus2lsu_req_ready_i, // 总线返回CPU访存单元：可以接收请求；与请求有效同时为1才接收
    input wire bus2lsu_rsp_valid_i, // 总线返回CPU访存单元：响应有效，读写请求均必须返回响应
    input wire [31:0] bus2lsu_rsp_data_i, // 总线返回CPU访存单元：响应读数据，完整32位字
    input wire bus2lsu_rsp_err_i, // 总线返回CPU访存单元：响应错误标志，1表示访问失败

    output reg stall_ex_o,
    output wire consume_ex_o,

    // EX requests to the CPU-level divider and CSR.
    output reg div_req_valid_ex_o,
    output reg div_rsp_ready_ex_o,
    output reg signed_ex_o,
    output reg [31:0] dividend_ex_o,
    output reg [31:0] divisor_ex_o,
    output reg [2:0] csr_type_ex_o,
    output reg csr_wr_en_ex_o,
    output reg [11:0] csr_wr_addr_ex_o,
    output reg [31:0] csr_wr_data_ex_o,
    output reg csr_rd_en_ex_o,
    output reg [11:0] csr_rd_addr_ex_o,
    output reg trap_enter_ex_o,
    output reg [31:0] trap_cause_ex_o,
    output reg [31:0] trap_pc_ex_o,
    output reg [31:0] trap_value_ex_o, // 本次异常附加信息，交给CSR保存到mtval
    output reg trap_return_ex_o,
    // Results from the CPU-level divider and CSR.
    input wire div_req_ready_ex_i,
    input wire div_rsp_valid_ex_i,
    input wire [31:0] quotient_ex_i,
    input wire [31:0] remainder_ex_i,
    input wire [31:0] csr_rdata_ex_i,
    input wire [31:0] mtvec_ex_i,
    input wire [31:0] mepc_ex_i,
    input wire [31:0] irq_cause_ex_i, // 已由CSR按屏蔽和优先级选择
    input wire irq_eligible_ex_i
);

  // 跳转目标是字节地址；本核没有C扩展，合法目标必须4字节对齐。
  wire [31:0] branch_target = pc_ex_i + imm_ex_i; // 条件分支目标
  wire [31:0] jal_target = pc_ex_i + imm_ex_i; // JAL目标
  wire [31:0] jalr_target = (rs1_data_ex_i + imm_ex_i) & 32'hFFFFFFFE; // JALR先清bit0


    // CSR操作类别由译码后的op确定，访问地址来自同一条ID/EX指令。
  reg csr_is_op_c; // 当前是否为六种CSR指令之一
  reg [2:0] csr_kind_c; // 送给CSR的读改写类型
  reg csr_addr_valid_c; // 地址是否为本核已经实现的CSR
  wire csr_replace_c = (op_ex_i == `CPU_OP_CSRRW) || (op_ex_i == `CPU_OP_CSRRWI);
  wire csr_immediate_c = (op_ex_i == `CPU_OP_CSRRWI) ||
      (op_ex_i == `CPU_OP_CSRRSI) || (op_ex_i == `CPU_OP_CSRRCI);
  // instr[19:15]是rs1编号或zimm；rs1编号非零但寄存器数据为0时，仍有写资格。
  wire csr_write_needed_c = csr_replace_c ||
      (csr_immediate_c ? (csr_zimm_ex_i != 5'd0) : (instr_ex_i[19:15] != 5'd0));
  // CSRRW/I在rd=x0时不读；CSRRS/RC及其立即数形式总要读。
  wire csr_read_needed_c = !csr_replace_c || (rd_addr_ex_i != 5'd0);
  always @(*) begin
    csr_is_op_c = 1'b1;
    csr_kind_c = 3'd0;
    case (op_ex_i)
      `CPU_OP_CSRRW: csr_kind_c = `F3_CSRRW;
      `CPU_OP_CSRRS: csr_kind_c = `F3_CSRRS;
      `CPU_OP_CSRRC: csr_kind_c = `F3_CSRRC;
      `CPU_OP_CSRRWI: csr_kind_c = `F3_CSRRWI;
      `CPU_OP_CSRRSI: csr_kind_c = `F3_CSRRSI;
      `CPU_OP_CSRRCI: csr_kind_c = `F3_CSRRCI;
      default: csr_is_op_c = 1'b0;
    endcase
  end
  always @(*) begin
    csr_addr_valid_c = 1'b0; // 未实现的CSR不允许假装读到0
    case (csr_addr_ex_i)
      `CSR_MSTATUS, `CSR_MIE, `CSR_MTVEC, `CSR_MSCRATCH,
      `CSR_MEPC, `CSR_MCAUSE, `CSR_MTVAL, `CSR_MIP: csr_addr_valid_c = 1'b1;
      default: csr_addr_valid_c = 1'b0;
    endcase
  end

  wire signed [32:0] mul_a;
  wire signed [32:0] mul_b;
  wire signed [65:0] mul_result;



  reg [31:0] arch_next_pc_q; // 下一条尚未执行指令的体系结构PC；复位从0开始
  reg div_active_q; // DIV请求已开始呈现，包含等待接收和等待结果两个阶段
  reg div_wait_reg; // DIV请求已握手，等待结果；保留原有结果接收控制

  assign consume_ex_o = rst_ni && valid_ex_i && !stall_ex_o;

  // A. LSU 状态。保留原四态编码，增加 RAM 读返回和首次请求受阻两态。
  localparam [2:0] MEM_IDLE = 3'd0;
  localparam [2:0] MEM_REQ  = 3'd1;
  localparam [2:0] MEM_WAIT = 3'd2;
  localparam [2:0] MEM_DONE = 3'd3;
  localparam [2:0] RAM_LOAD = 3'd4;
  localparam [2:0] RAM_HOLD = 3'd5;

  reg  [2:0]  mem_state_q;
  reg  [2:0]  mem_state_d;
  reg  [5:0]  mem_op_q;
  reg  [4:0]  mem_rd_q;
  reg  [31:0] mem_pc_q;
  reg  [31:0] mem_addr_q;
  reg         mem_write_q;
  reg  [2:0]  mem_size_q;
  reg  [31:0] mem_wdata_q;
  reg  [31:0] mem_rdata_q;
  reg         mem_err_q;

  wire        irq_take;
  wire        irq_boundary;
  wire        mem_is_store_c;
  wire        mem_is_load_c;
  wire        mem_is_op_c;
  wire [31:0] mem_addr_c;
  reg  [2:0]  mem_size_c;
  reg  [31:0] mem_wdata_c;
  wire        mem_bad_align_c;
  wire        mem_start;
  wire        ram_hit;
  wire        fast_first;
  wire        fast_store;
  wire        req_fire;
  wire        rsp_fire;
  wire        store_done;
  wire        load_done;
  wire [31:0] load_word;
  wire [31:0] mem_shifted_c;

  // B. 中断仅抢占尚未发起的指令。ID/EX、访存状态与除法标志均按上升沿更新。
  assign irq_boundary = irq_eligible_ex_i && (mem_state_q == MEM_IDLE) &&
                        !div_active_q && !div_wait_reg;
  assign irq_take     = rst_ni && irq_boundary;

  // C. 译码与地址。仅在宽度、对齐与高 17 位全部检查后才能走快速路径。
  assign mem_is_store_c = (op_ex_i == `CPU_OP_SB) || (op_ex_i == `CPU_OP_SH) ||
                          (op_ex_i == `CPU_OP_SW);
  assign mem_is_load_c  = (op_ex_i == `CPU_OP_LB)  || (op_ex_i == `CPU_OP_LBU) ||
                          (op_ex_i == `CPU_OP_LH)  || (op_ex_i == `CPU_OP_LHU) ||
                          (op_ex_i == `CPU_OP_LW);
  assign mem_is_op_c    = mem_is_load_c || mem_is_store_c;
  assign mem_addr_c     = rs1_data_ex_i + imm_ex_i;
  assign ram_hit        = (mem_addr_c[31:15] == 17'h02000);

  always @(*) begin
    case (op_ex_i)
      `CPU_OP_SB, `CPU_OP_LB, `CPU_OP_LBU: mem_size_c = 3'd0;
      `CPU_OP_SH, `CPU_OP_LH, `CPU_OP_LHU: mem_size_c = 3'd1;
      default:                             mem_size_c = 3'd2;
    endcase
  end

  assign mem_bad_align_c = ((mem_size_c == 3'd1) && mem_addr_c[0]) ||
                           ((mem_size_c == 3'd2) && (mem_addr_c[1:0] != 2'd0));

  // D. Store 只摆位一次。拼接三个 0 将字节偏移换算成移位位数。
  always @(*) begin
    case (mem_size_c)
      3'd0:    mem_wdata_c = {24'd0, rs2_data_ex_i[7:0]} << {mem_addr_c[1:0], 3'b000};
      3'd1:    mem_wdata_c = {16'd0, rs2_data_ex_i[15:0]} << {mem_addr_c[1:0], 3'b000};
      default: mem_wdata_c = rs2_data_ex_i;
    endcase
  end

  // E. fast_o 是已到 EX 执行沿的本地访问许可。只用同步来源驱动阵列。
  // CPU 侧握手另受 rst_ni 约束。fabric 在自己的同步复位边界停止物理操作。
  assign mem_start = (mem_state_q == MEM_IDLE) && valid_ex_i && mem_is_op_c &&
                     !fault_ex_i && !illegal_ex_i && !mem_bad_align_c && !irq_boundary;

  assign fast_first     = mem_start && ram_hit;
  assign lsu2bus_fast_o = fast_first || (mem_state_q == RAM_HOLD);

  // F. 首拍使用 ID/EX 的组合结果，阻塞重试与慢请求一律使用保存的字段。
  assign lsu2bus_req_valid_o = rst_ni && (lsu2bus_fast_o || (mem_state_q == MEM_REQ));
  assign lsu2bus_req_write_o = fast_first ? mem_is_store_c : mem_write_q;
  assign lsu2bus_req_addr_o  = fast_first ? mem_addr_c     : mem_addr_q;
  assign lsu2bus_req_size_o  = fast_first ? mem_size_c     : mem_size_q;
  assign lsu2bus_req_wdata_o = fast_first ? mem_wdata_c    : mem_wdata_q;

  // G. RAM 写握手同时返回成功。RAM 读在下一沿消费，慢路仍等真实响应。
  assign fast_store          = lsu2bus_fast_o && lsu2bus_req_write_o;
  assign lsu2bus_rsp_ready_o = rst_ni && (fast_store || (mem_state_q == RAM_LOAD) ||
                                         (mem_state_q == MEM_WAIT));
  assign req_fire            = lsu2bus_req_valid_o && bus2lsu_req_ready_i;
  assign rsp_fire            = lsu2bus_rsp_ready_o && bus2lsu_rsp_valid_i;
  assign store_done          = fast_store && req_fire && rsp_fire;
  assign load_done           = (mem_state_q == RAM_LOAD) && rsp_fire;

  // H. 两条路径共用扩展器。RAM_LOAD 直接使用同步读输出，慢读用 MEM_WAIT 保存的字。
  assign load_word     = (mem_state_q == RAM_LOAD) ? bus2lsu_rsp_data_i : mem_rdata_q;
  assign mem_shifted_c = load_word >> {mem_addr_q[1:0], 3'b000};


  //有符号乘法或者无符号乘法
  assign mul_a = (op_ex_i == `CPU_OP_MULH || op_ex_i == `CPU_OP_MULHSU)?{rs1_data_ex_i[31], rs1_data_ex_i} : {1'b0, rs1_data_ex_i};
  assign mul_b = (op_ex_i == `CPU_OP_MULH) ? {rs2_data_ex_i[31], rs2_data_ex_i} : {1'b0, rs2_data_ex_i};
  assign mul_result = mul_a * mul_b;

  always @(*) begin
    we_ex_o          = 1'b0;
    waddr_ex_o        = 5'h0;
    wdata_ex_o        = 32'h0;

    redirect_ex_o = 1'b0;
    redirect_addr_ex_o = 32'h0;
    flush_ex_o    = 1'b0;

    stall_ex_o          = 1'b0;
    div_req_valid_ex_o  = 1'b0;



    stall_ex_o          = 1'b0;
    div_req_valid_ex_o  = 1'b0;
    div_rsp_ready_ex_o  = div_wait_reg;
    signed_ex_o         = 1'b0;
    dividend_ex_o       = 32'h0;
    divisor_ex_o        = 32'h0;

    csr_type_ex_o       = 3'b000;
    csr_wr_en_ex_o      = 1'b0;
    csr_wr_addr_ex_o    = 12'h0;
    csr_wr_data_ex_o    = 32'h0;
    csr_rd_en_ex_o      = 1'b0;
    csr_rd_addr_ex_o    = 12'h0;

    trap_enter_ex_o     = 1'b0;
    trap_cause_ex_o     = 32'h0;
    trap_pc_ex_o        = 32'h0;
    trap_return_ex_o    = 1'b0;

    // 多周期完成先于新中断。快速 Load 的结果在返回沿直接旁路给 ID。
    if (mem_state_q != MEM_IDLE) begin
      stall_ex_o = !store_done && !load_done && (mem_state_q != MEM_DONE);

      if (load_done || (mem_state_q == MEM_DONE)) begin
        if ((load_done && bus2lsu_rsp_err_i) ||
            ((mem_state_q == MEM_DONE) && mem_err_q)) begin
          trap_enter_ex_o    = 1'b1;
          trap_cause_ex_o    = mem_write_q ? 32'd7 : 32'd5;
          trap_pc_ex_o       = mem_pc_q;
          redirect_ex_o      = 1'b1;
          redirect_addr_ex_o = mtvec_ex_i;
          flush_ex_o         = 1'b1;
        end else if (!mem_write_q) begin
          we_ex_o    = 1'b1;
          waddr_ex_o = mem_rd_q;

          case (mem_op_q)
            `CPU_OP_LB:  wdata_ex_o = {{24{mem_shifted_c[7]}}, mem_shifted_c[7:0]};
            `CPU_OP_LBU: wdata_ex_o = {24'd0, mem_shifted_c[7:0]};
            `CPU_OP_LH:  wdata_ex_o = {{16{mem_shifted_c[15]}}, mem_shifted_c[15:0]};
            `CPU_OP_LHU: wdata_ex_o = {16'd0, mem_shifted_c[15:0]};
            default:     wdata_ex_o = load_word;
          endcase
        end
      end
    end
    else if (irq_take) begin
      trap_enter_ex_o     = 1'b1;
      trap_cause_ex_o     = irq_cause_ex_i; // timer为7，external为11，最高位为1
      trap_pc_ex_o        = arch_next_pc_q;

      redirect_ex_o = 1'b1;
      redirect_addr_ex_o = mtvec_ex_i;
      flush_ex_o    = 1'b1;
    end
    else if (valid_ex_i && fault_ex_i) begin
      trap_enter_ex_o = 1'b1;
      trap_cause_ex_o = 32'd1;
      trap_pc_ex_o = fault_addr_ex_i;
      redirect_ex_o = 1'b1;
      redirect_addr_ex_o = mtvec_ex_i;
      flush_ex_o = 1'b1;
    end
    else if (valid_ex_i && (illegal_ex_i||
        (csr_is_op_c && !csr_addr_valid_c))) begin
      trap_enter_ex_o = 1'b1;
      trap_cause_ex_o = `ILLEGAL;
      trap_pc_ex_o = pc_ex_i;
      redirect_ex_o = 1'b1;
      redirect_addr_ex_o = mtvec_ex_i;
      flush_ex_o = 1'b1;
    end
    else if (valid_ex_i) begin
      case (op_ex_i)
        `CPU_OP_ADDI: begin
          we_ex_o   = 1'b1;
          waddr_ex_o = rd_addr_ex_i;
          wdata_ex_o = rs1_data_ex_i + imm_ex_i;
        end
        `CPU_OP_XORI: begin
          we_ex_o   = 1'b1;
          waddr_ex_o = rd_addr_ex_i;
          wdata_ex_o = rs1_data_ex_i ^ imm_ex_i;
        end
      `CPU_OP_ORI: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i | imm_ex_i;
      end
      `CPU_OP_ANDI: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i & imm_ex_i;
      end
      `CPU_OP_SLLI: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i << imm_ex_i[4:0];
      end
      `CPU_OP_SRLI: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i >> imm_ex_i[4:0];
      end
      `CPU_OP_SRAI: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = $signed(rs1_data_ex_i) >>> imm_ex_i[4:0];
      end
      `CPU_OP_SLTI: begin
        we_ex_o = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = $signed(rs1_data_ex_i) < $signed(imm_ex_i) ? 32'h0000_0001 :
            32'h0000_0000;
      end
      `CPU_OP_SLTIU: begin
        we_ex_o = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = $unsigned(rs1_data_ex_i) < $unsigned(imm_ex_i) ? 32'h0000_0001 :
            32'h0000_0000;
      end


      `CPU_OP_ADD: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i + rs2_data_ex_i;
      end
      `CPU_OP_SUB: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i - rs2_data_ex_i;
      end
      `CPU_OP_XOR: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i ^ rs2_data_ex_i;
      end
      `CPU_OP_OR: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i | rs2_data_ex_i;
      end
      `CPU_OP_AND: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i & rs2_data_ex_i;
      end
      `CPU_OP_SLL: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i << rs2_data_ex_i[4:0];
      end
      `CPU_OP_SRL: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = rs1_data_ex_i >> rs2_data_ex_i[4:0];
      end
      `CPU_OP_SRA: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = $signed(rs1_data_ex_i) >>> rs2_data_ex_i[4:0];
      end
      `CPU_OP_SLT: begin
        we_ex_o = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = $signed(rs1_data_ex_i) < $signed(rs2_data_ex_i) ? 32'h0000_0001 :
            32'h0000_0000;
      end
      `CPU_OP_SLTU: begin
        we_ex_o = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = $unsigned(rs1_data_ex_i) < $unsigned(rs2_data_ex_i) ? 32'h0000_0001 :
            32'h0000_0000;
      end


      `CPU_OP_BEQ: begin
        if (rs1_data_ex_i == rs2_data_ex_i) begin
          redirect_ex_o = 1'b1;
          redirect_addr_ex_o = branch_target;
          flush_ex_o    = 1'b1;
        end
        else begin
          redirect_ex_o = 1'b0;
          redirect_addr_ex_o = 32'h0;
          flush_ex_o    = 1'b0;
        end
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && branch_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end
      `CPU_OP_BNE: begin
        if (rs1_data_ex_i != rs2_data_ex_i) begin
          redirect_ex_o = 1'b1;
          redirect_addr_ex_o = branch_target;
          flush_ex_o    = 1'b1;
        end
        else begin
          redirect_ex_o = 1'b0;
          redirect_addr_ex_o = 32'h0;
          flush_ex_o    = 1'b0;
        end
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && branch_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end
      `CPU_OP_BLT: begin
        if ($signed(rs1_data_ex_i) < $signed(rs2_data_ex_i)) begin
          redirect_ex_o = 1'b1;
          redirect_addr_ex_o = branch_target;
          flush_ex_o    = 1'b1;
        end
        else begin
          redirect_ex_o = 1'b0;
          redirect_addr_ex_o = 32'h0;
          flush_ex_o    = 1'b0;
        end
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && branch_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end
      `CPU_OP_BGE: begin
        if ($signed(rs1_data_ex_i) >= $signed(rs2_data_ex_i)) begin
          redirect_ex_o = 1'b1;
          redirect_addr_ex_o = branch_target;
          flush_ex_o    = 1'b1;
        end
        else begin
          redirect_ex_o = 1'b0;
          redirect_addr_ex_o = 32'h0;
          flush_ex_o    = 1'b0;
        end
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && branch_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end
      `CPU_OP_BLTU: begin
        if ($unsigned(rs1_data_ex_i) < $unsigned(rs2_data_ex_i)) begin
          redirect_ex_o = 1'b1;
          redirect_addr_ex_o = branch_target;
          flush_ex_o    = 1'b1;
        end
        else begin
          redirect_ex_o = 1'b0;
          redirect_addr_ex_o = 32'h0;
          flush_ex_o    = 1'b0;
        end
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && branch_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end
      `CPU_OP_BGEU: begin
        if ($unsigned(rs1_data_ex_i) >= $unsigned(rs2_data_ex_i)) begin
          redirect_ex_o = 1'b1;
          redirect_addr_ex_o = branch_target;
          flush_ex_o    = 1'b1;
        end
        else begin
          redirect_ex_o = 1'b0;
          redirect_addr_ex_o = 32'h0;
          flush_ex_o    = 1'b0;
        end
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && branch_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end


      `CPU_OP_JAL: begin
        we_ex_o          = 1'b1;
        waddr_ex_o        = rd_addr_ex_i;
        wdata_ex_o        = pc_ex_i + 32'h00000004;
        redirect_ex_o = 1'b1;
        redirect_addr_ex_o = jal_target;
        flush_ex_o    = 1'b1;
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && jal_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end
      `CPU_OP_JALR: begin
        we_ex_o          = 1'b1;
        waddr_ex_o        = rd_addr_ex_i;
        wdata_ex_o        = pc_ex_i + 32'h00000004;
        redirect_ex_o = 1'b1;
        redirect_addr_ex_o = jalr_target;
        flush_ex_o    = 1'b1;
        // 只检查实际发生的跳转；异常时撤销链接寄存器写回。
        if (redirect_ex_o && jalr_target[1:0] != 2'b00) begin
          we_ex_o = 1'b0; // JAL/JALR失败时不写rd
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          trap_enter_ex_o = 1'b1; // 本条跳转指令产生同步异常
          trap_cause_ex_o = 32'd0; // 指令地址未对齐
          trap_pc_ex_o = pc_ex_i; // 保存跳转指令PC，不是错误目标
          redirect_addr_ex_o = mtvec_ex_i; // 改跳异常入口
          flush_ex_o = 1'b1; // 清除年轻指令
        end
      end

      `CPU_OP_LUI: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = imm_ex_i;
      end
      `CPU_OP_AUIPC: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = pc_ex_i + imm_ex_i;
      end


      `CPU_OP_SW, `CPU_OP_SB, `CPU_OP_SH,
      `CPU_OP_LW, `CPU_OP_LB, `CPU_OP_LBU, `CPU_OP_LH, `CPU_OP_LHU: begin
        // 未对齐在 EX 当拍陷入。合法 Store 必须收到同拍确认才能释放。
      if (mem_bad_align_c) begin
        trap_enter_ex_o    = 1'b1;
        trap_cause_ex_o    = mem_is_store_c ? 32'd6 : 32'd4;
        trap_pc_ex_o       = pc_ex_i;
        redirect_ex_o      = 1'b1;
        redirect_addr_ex_o = mtvec_ex_i;
        flush_ex_o         = 1'b1;
      end else begin
        stall_ex_o = !store_done;
      end
      end

      `CPU_OP_MUL: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = mul_result[31:0];
      end
      `CPU_OP_MULH: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = mul_result[63:32];
      end
      `CPU_OP_MULHSU: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = mul_result[63:32];
      end
      `CPU_OP_MULHU: begin
        we_ex_o   = 1'b1;
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = mul_result[63:32];
      end


      `CPU_OP_DIV: begin
        signed_ex_o = 1'b1;
        dividend_ex_o = rs1_data_ex_i;
        divisor_ex_o = rs2_data_ex_i;
        div_req_valid_ex_o = !div_wait_reg;
        if (div_wait_reg && div_rsp_valid_ex_i) begin
          we_ex_o = 1'b1;
          waddr_ex_o = rd_addr_ex_i;
          wdata_ex_o = quotient_ex_i;
          stall_ex_o = 1'b0;
        end else begin
          we_ex_o = 1'b0;
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          stall_ex_o = 1'b1;
        end
      end
      `CPU_OP_DIVU: begin
        signed_ex_o = 1'b0;
        dividend_ex_o = rs1_data_ex_i;
        divisor_ex_o = rs2_data_ex_i;
        div_req_valid_ex_o = !div_wait_reg;
        if (div_wait_reg && div_rsp_valid_ex_i) begin
          we_ex_o = 1'b1;
          waddr_ex_o = rd_addr_ex_i;
          wdata_ex_o = quotient_ex_i;
          stall_ex_o = 1'b0;
        end else begin
          we_ex_o = 1'b0;
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          stall_ex_o = 1'b1;
        end
      end
      `CPU_OP_REM: begin
        signed_ex_o = 1'b1;
        dividend_ex_o = rs1_data_ex_i;
        divisor_ex_o = rs2_data_ex_i;
        div_req_valid_ex_o = !div_wait_reg;
        if (div_wait_reg && div_rsp_valid_ex_i) begin
          we_ex_o = 1'b1;
          waddr_ex_o = rd_addr_ex_i;
          wdata_ex_o = remainder_ex_i;
          stall_ex_o = 1'b0;
        end else begin
          we_ex_o = 1'b0;
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          stall_ex_o = 1'b1;
        end
      end
      `CPU_OP_REMU: begin
        signed_ex_o = 1'b0;
        dividend_ex_o = rs1_data_ex_i;
        divisor_ex_o = rs2_data_ex_i;
        div_req_valid_ex_o = !div_wait_reg;
        if (div_wait_reg && div_rsp_valid_ex_i) begin
          we_ex_o = 1'b1;
          waddr_ex_o = rd_addr_ex_i;
          wdata_ex_o = remainder_ex_i;
          stall_ex_o = 1'b0;
        end else begin
          we_ex_o = 1'b0;
          waddr_ex_o = 5'd0;
          wdata_ex_o = 32'd0;
          stall_ex_o = 1'b1;
        end
      end

      `CPU_OP_CSRRW, `CPU_OP_CSRRS, `CPU_OP_CSRRC,
      `CPU_OP_CSRRWI, `CPU_OP_CSRRSI, `CPU_OP_CSRRCI: begin
        // 到达这里表示地址已通过检查；同一完成沿读旧值并按资格写CSR。
        csr_type_ex_o = csr_kind_c;
        csr_wr_en_ex_o = csr_write_needed_c;
        csr_wr_addr_ex_o = csr_addr_ex_i;
        csr_wr_data_ex_o = csr_immediate_c ? {27'd0, csr_zimm_ex_i} : rs1_data_ex_i;
        csr_rd_en_ex_o = csr_read_needed_c;
        csr_rd_addr_ex_o = csr_addr_ex_i;
        we_ex_o = (rd_addr_ex_i != 5'd0); // rd=x0不写通用寄存器，也不形成旁路
        waddr_ex_o = rd_addr_ex_i;
        wdata_ex_o = csr_rdata_ex_i; // 返回修改之前的CSR值
      end
      
      `CPU_OP_ECALL: begin
        trap_enter_ex_o     = 1'b1;
        trap_cause_ex_o     = `ECALL;
        trap_pc_ex_o        = pc_ex_i;

        redirect_ex_o = 1'b1;
        redirect_addr_ex_o = mtvec_ex_i;
        flush_ex_o    = 1'b1;
      end
      `CPU_OP_EBREAK: begin
        trap_enter_ex_o     = 1'b1; // 断点作为同步异常进入机器态处理程序
        trap_cause_ex_o     = 32'd3; // breakpoint异常原因
        trap_pc_ex_o        = pc_ex_i; // 保存EBREAK自身地址，不自动加4
        redirect_ex_o = 1'b1; // 使用现有异常重定向路径
        redirect_addr_ex_o = mtvec_ex_i;
        flush_ex_o    = 1'b1; // 清除年轻指令，禁止其副作用
      end
      `CPU_OP_FENCE: begin
        // 本核单未完成访存；前序访存完成并释放EX后，FENCE才会进入这里。
        // 沿用本组合块默认值：不写rd/CSR、不发访存/DIV、不跳转、不暂停。
        stall_ex_o = 1'b0;
      end
      `CPU_OP_MRET: begin
        trap_return_ex_o    = 1'b1;

        redirect_ex_o = 1'b1;
        redirect_addr_ex_o = mepc_ex_i;
        flush_ex_o    = 1'b1;
      end
    default: begin
      we_ex_o          = 1'b0;
      waddr_ex_o        = 5'h0;
      wdata_ex_o        = 32'h0;

      redirect_ex_o = 1'b0;
      redirect_addr_ex_o = 32'h0;
      flush_ex_o    = 1'b0;

    stall_ex_o          = 1'b0;
    div_req_valid_ex_o          = 1'b0;
    div_rsp_ready_ex_o   = div_wait_reg;
    signed_ex_o         = 1'b0;
    dividend_ex_o       = 32'h0;
    divisor_ex_o        = 32'h0;

      csr_type_ex_o       = `CPU_OP_NONE;
      csr_wr_en_ex_o      = 1'b0;
      csr_wr_addr_ex_o    = 12'h0;
      csr_wr_data_ex_o    = 32'h0;
      csr_rd_en_ex_o      = 1'b0;
      csr_rd_addr_ex_o    = 12'h0;

      trap_enter_ex_o     = 1'b0;
      trap_cause_ex_o     = 32'h0;
      trap_pc_ex_o        = 32'h0;
      trap_return_ex_o    = 1'b0;
    end
  endcase
end
  end


  // 异常原因已经由主执行逻辑确定；这里只选附加信息，不改变异常优先级。
  always @(*) begin
    trap_value_ex_o = 32'd0; // 无异常、ECALL或中断均提供0
    if (trap_enter_ex_o) begin
      case (trap_cause_ex_o)
        32'd0: begin // 跳转地址未对齐：保存错误目标，不是mtvec
          case (op_ex_i)
            `CPU_OP_JAL: trap_value_ex_o = jal_target;
            `CPU_OP_JALR: trap_value_ex_o = jalr_target; // 已按JALR规则清bit0
            default: trap_value_ex_o = branch_target;
          endcase
        end
        32'd1: trap_value_ex_o = fault_addr_ex_i; // 取指失败地址
        32'd2: trap_value_ex_o = instr_ex_i; // 非法指令原始编码
        32'd3: trap_value_ex_o = pc_ex_i; // 本项目断点异常的mtval保存当前PC
        32'd4, 32'd6: trap_value_ex_o = mem_addr_c; // 对齐检查失败，尚未发请求
        32'd5, 32'd7: trap_value_ex_o = mem_addr_q; // 响应报错，必须用事务保存的地址
        default: trap_value_ex_o = 32'd0; // ECALL与中断
      endcase
    end
  end

  // 成功完成才推进体系PC；陷入后下一条应执行的是处理程序入口。
  // 访存/DIV等待时保持PC，气泡也保持；MRET沿用已有重定向目标mepc。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      arch_next_pc_q <= 32'd0;
    end else if (trap_enter_ex_o) begin
      arch_next_pc_q <= mtvec_ex_i;
    end else if (consume_ex_o) begin
      arch_next_pc_q <= redirect_ex_o ? redirect_addr_ex_o : pc_ex_i + 32'd4;
    end
  end

  // req_valid一旦呈现，就不能因后来的IRQ撤回，即使DIV还没拉高ready。
  // 请求握手后的等待与结果完成拍也属于同一条指令，完成后才恢复IRQ资格。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      div_active_q <= 1'b0;
    end else if (div_rsp_valid_ex_i && div_rsp_ready_ex_o) begin
      div_active_q <= 1'b0;
    end else if (div_req_valid_ex_o) begin
      div_active_q <= 1'b1;
    end
  end

    // 两次握手决定DIV指令的请求生命周期。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      div_wait_reg <= 1'b0;
    end else if (div_rsp_valid_ex_i && div_rsp_ready_ex_o) begin
      div_wait_reg <= 1'b0;
      //div_rsp_valid_i = 1：DIV 说：“商和余数已经准备好了。”
      //div_rsp_ready_ex_o = 1：EX 说：“我可以接收这份结果。”
      //“结果已经拿到，这笔等待结束。”
    end else if (div_req_valid_ex_o && div_req_ready_ex_i) begin
      div_wait_reg <= 1'b1;
      //div_req_valid_ex_o = 1：EX 说：“我要做一次除法，操作数已经准备好。”
      //div_req_ready_i = 1：DIV 说：“我现在可以接下这次任务。”
      //“任务已经交出去了，接下来等结果。”
    end
  end

  // I. 状态转移。首次遇到背压转入 RAM_HOLD，直到接收前都不能被 IRQ 打断。
  always @(*) begin
    mem_state_d = mem_state_q;

    case (mem_state_q)
      MEM_IDLE, RAM_HOLD: begin
        if (lsu2bus_fast_o) begin
          if (!req_fire) begin
            mem_state_d = RAM_HOLD;
          end else if (lsu2bus_req_write_o) begin
            mem_state_d = MEM_IDLE;
          end else begin
            mem_state_d = RAM_LOAD;
          end
        end else if (mem_start) begin
          mem_state_d = MEM_REQ;
        end
      end

      RAM_LOAD: begin
        if (rsp_fire) begin
          mem_state_d = MEM_IDLE;
        end
      end

      MEM_REQ: begin
        if (req_fire) begin
          mem_state_d = MEM_WAIT;
        end
      end

      MEM_WAIT: begin
        if (rsp_fire) begin
          mem_state_d = MEM_DONE;
        end
      end

      MEM_DONE: begin
        mem_state_d = MEM_IDLE;
      end

      default: begin
        mem_state_d = MEM_IDLE;
      end
    endcase
  end

  // J. 状态寄存器。复位只清事务，不清阵列。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      mem_state_q <= MEM_IDLE;
    end else begin
      mem_state_q <= mem_state_d;
    end
  end

  // K. 起始沿保存地址、控制、目的寄存器和异常 PC。等待期间保持不变。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      mem_op_q    <= `CPU_OP_NONE;
      mem_rd_q    <= 5'd0;
      mem_pc_q    <= 32'd0;
      mem_addr_q  <= 32'd0;
      mem_write_q <= 1'b0;
      mem_size_q  <= 3'd0;
    end else if (mem_start) begin
      mem_op_q    <= op_ex_i;
      mem_rd_q    <= rd_addr_ex_i;
      mem_pc_q    <= pc_ex_i;
      mem_addr_q  <= mem_addr_c;
      mem_write_q <= mem_is_store_c;
      mem_size_q  <= mem_size_c;
    end
  end

  // L. 慢写或首次请求受阻时，从下一拍起由此寄存器保持写值。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      mem_wdata_q <= 32'd0;
    end else if (mem_start && mem_is_store_c) begin
      mem_wdata_q <= mem_wdata_c;
    end
  end

  // M. 只有慢路需要将返回再保存一拍。每次 MEM_DONE 都有配对的 MEM_WAIT。
  always @(posedge clk_i) begin
    if (!rst_ni) begin
      mem_rdata_q <= 32'd0;
      mem_err_q   <= 1'b0;
    end else if ((mem_state_q == MEM_WAIT) && rsp_fire) begin
      mem_rdata_q <= bus2lsu_rsp_data_i;
      mem_err_q   <= bus2lsu_rsp_err_i;
    end
  end

endmodule