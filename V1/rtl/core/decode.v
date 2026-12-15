`timescale 1ns / 1ps
//////////////////////////////////////////////////////////////////////////////////
// Company: 
// Engineer: 
// 
// Create Date: 2026/10/19 11:07:23
// Design Name: 
// Module Name: decode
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
module decode (
    input  wire [31:0] instr_decode_i,
    output reg  [31:0] imm_decode_o, // 当前指令选中的I/S/B/U/J立即数
    output wire [4:0] csr_zimm_decode_o, // CSR立即数字段，不做符号扩展
    output wire [11:0] csr_addr_decode_o,
    output wire [ 4:0] rs1_addr_decode_o,
    output wire [ 4:0] rs2_addr_decode_o,
    output wire [ 4:0] rd_addr_decode_o,


    output reg         [5:0] op_decode_o,

    output wire        illegal_decode_o
);

  wire [6:0] opcode;
  wire [6:0] funct7;
  wire [2:0] funct3;

  wire instr_recognized;

  assign instr_recognized = (op_decode_o != `CPU_OP_NONE);

  assign illegal_decode_o = ~instr_recognized;

  assign opcode     = instr_decode_i[6:0];
  assign funct7     = instr_decode_i[31:25];
  assign funct3     = instr_decode_i[14:12];

  assign csr_zimm_decode_o = instr_decode_i[19:15];
  // 按主操作码选择；不使用立即数的指令输出0。合法性仍由下方完整译码判断。
  always @(*) begin
    imm_decode_o = 32'd0;
    case (opcode)
      `INSTR_I_CODE, `INSTR_LOAD_CODE, `INSTR_JALR_CODE:
        imm_decode_o = {{20{instr_decode_i[31]}}, instr_decode_i[31:20]};
      `INSTR_S_CODE:
        imm_decode_o = {{20{instr_decode_i[31]}}, instr_decode_i[31:25], instr_decode_i[11:7]};
      `INSTR_B_CODE:
        imm_decode_o = {{19{instr_decode_i[31]}}, instr_decode_i[31], instr_decode_i[7], instr_decode_i[30:25], instr_decode_i[11:8], 1'b0};
      `INSTR_LUI_CODE, `INSTR_AUIPC_CODE:
        imm_decode_o = {instr_decode_i[31:12], 12'd0};
      `INSTR_JAL_CODE:
        imm_decode_o = {{11{instr_decode_i[31]}}, instr_decode_i[31], instr_decode_i[19:12], instr_decode_i[20], instr_decode_i[30:21], 1'b0};
      default: imm_decode_o = 32'd0;
    endcase
  end
  
  assign csr_addr_decode_o      = instr_decode_i[31:20];
  assign rs1_addr_decode_o = instr_decode_i[19:15];
  assign rs2_addr_decode_o = (opcode == `INSTR_R_CODE || opcode == `INSTR_B_CODE || opcode == `INSTR_S_CODE) ? instr_decode_i[24:20] : 5'b00000;
  assign rd_addr_decode_o  = instr_decode_i[11:7];


  always @(*) begin
    op_decode_o = `CPU_OP_NONE;
    case (opcode)
      `INSTR_R_CODE: begin//R型指令
          case (funct7)

          //普通寄存器组
          `F7_R_BASE: begin
            case (funct3)
            `F3_R_ADD_SUB: op_decode_o = `CPU_OP_ADD;
            `F3_R_SLL: op_decode_o = `CPU_OP_SLL;
            `F3_R_SLT: op_decode_o = `CPU_OP_SLT;
            `F3_R_SLTU: op_decode_o = `CPU_OP_SLTU;
            `F3_R_XOR: op_decode_o = `CPU_OP_XOR;
            `F3_R_SR: op_decode_o = `CPU_OP_SRL;
            `F3_R_OR: op_decode_o = `CPU_OP_OR;
            `F3_R_AND: op_decode_o = `CPU_OP_AND;
            default: op_decode_o = `CPU_OP_NONE;
            endcase
          end

          //SUB、SRA组
          `F7_R_SUB_SRA: begin
            case (funct3)
            `F3_R_ADD_SUB: op_decode_o = `CPU_OP_SUB;
            `F3_R_SR: op_decode_o = `CPU_OP_SRA;
            default: op_decode_o = `CPU_OP_NONE;
            endcase
          end
          
          //乘除法组
          `F7_R_M: begin
            case (funct3)
            `F3_M_MUL: op_decode_o = `CPU_OP_MUL;
            `F3_M_MULH: op_decode_o = `CPU_OP_MULH;
            `F3_M_MULHSU: op_decode_o = `CPU_OP_MULHSU;
            `F3_M_MULHU: op_decode_o = `CPU_OP_MULHU;
            `F3_M_DIV: op_decode_o = `CPU_OP_DIV;
            `F3_M_DIVU: op_decode_o = `CPU_OP_DIVU;
            `F3_M_REM: op_decode_o = `CPU_OP_REM;
            `F3_M_REMU: op_decode_o = `CPU_OP_REMU;
            default: op_decode_o = `CPU_OP_NONE;
            endcase
          end
          default: op_decode_o = `CPU_OP_NONE;
          endcase
      end
      `INSTR_I_CODE: begin
      case (funct3)
        `F3_I_ADDI:  op_decode_o = `CPU_OP_ADDI;
        `F3_I_SLTI:  op_decode_o = `CPU_OP_SLTI;
        `F3_I_SLTIU: op_decode_o = `CPU_OP_SLTIU;
        `F3_I_XORI:  op_decode_o = `CPU_OP_XORI;
        `F3_I_ORI:   op_decode_o = `CPU_OP_ORI;
        `F3_I_ANDI:  op_decode_o = `CPU_OP_ANDI;

        // SLLI：移位量在 instr[24:20]，高7位必须为零
        `F3_I_SLLI: begin
          case (funct7)
            `F7_I_SHIFT_LOGIC: op_decode_o = `CPU_OP_SLLI;
            default:          op_decode_o = `CPU_OP_NONE;
          endcase
        end

        // 右移指令由高7位区分逻辑右移和算术右移
        `F3_I_SR: begin
          case (funct7)
            `F7_I_SHIFT_LOGIC: op_decode_o = `CPU_OP_SRLI;
            `F7_I_SHIFT_ARITH: op_decode_o = `CPU_OP_SRAI;
            default:          op_decode_o = `CPU_OP_NONE;
          endcase
        end

        default: op_decode_o = `CPU_OP_NONE;
      endcase
    end

    `INSTR_LUI_CODE: begin
      op_decode_o = `CPU_OP_LUI;
    end

    `INSTR_AUIPC_CODE: begin
      op_decode_o = `CPU_OP_AUIPC;
    end

    `INSTR_B_CODE: begin
      case (funct3)
        `F3_B_BEQ:  op_decode_o = `CPU_OP_BEQ;
        `F3_B_BNE:  op_decode_o = `CPU_OP_BNE;
        `F3_B_BLT:  op_decode_o = `CPU_OP_BLT;
        `F3_B_BGE:  op_decode_o = `CPU_OP_BGE;
        `F3_B_BLTU: op_decode_o = `CPU_OP_BLTU;
        `F3_B_BGEU: op_decode_o = `CPU_OP_BGEU;
        default:   op_decode_o = `CPU_OP_NONE;
      endcase
    end

    `INSTR_JAL_CODE: begin
      op_decode_o = `CPU_OP_JAL;
    end

    `INSTR_JALR_CODE: begin
      case (funct3)
        `F3_JALR: op_decode_o = `CPU_OP_JALR;
        default:  op_decode_o = `CPU_OP_NONE;
      endcase
    end

    `INSTR_S_CODE: begin
      case (funct3)
        `F3_S_SB: op_decode_o = `CPU_OP_SB;
        `F3_S_SH: op_decode_o = `CPU_OP_SH;
        `F3_S_SW: op_decode_o = `CPU_OP_SW;
        default:  op_decode_o = `CPU_OP_NONE;
      endcase
    end

    `INSTR_LOAD_CODE: begin
      case (funct3)
        `F3_L_LB:  op_decode_o = `CPU_OP_LB;
        `F3_L_LH:  op_decode_o = `CPU_OP_LH;
        `F3_L_LW:  op_decode_o = `CPU_OP_LW;
        `F3_L_LBU: op_decode_o = `CPU_OP_LBU;
        `F3_L_LHU: op_decode_o = `CPU_OP_LHU;
        default:   op_decode_o = `CPU_OP_NONE;
      endcase
    end

    `INSTR_FENCE_CODE: begin
      // 基础FENCE忽略fm、pred/succ及rs1/rd，按最强顺序执行。
      // funct3=001是FENCE.I，本轮未实现，仍按非法指令处理。
      case (funct3)
        3'b000: op_decode_o = `CPU_OP_FENCE;
        default: op_decode_o = `CPU_OP_NONE;
      endcase
    end

    `INSTR_CSR_CODE: begin
      case (funct3)

        // 这一组按完整32位指令识别，不能只检查 funct3
        `F3_SYS_ENV: begin
          case (instr_decode_i)
            `INSTR_ECALL_WORD: op_decode_o = `CPU_OP_ECALL;
          `INSTR_EBREAK_WORD: op_decode_o = `CPU_OP_EBREAK; // 断点异常，不当作非法指令
            `INSTR_MRET_WORD:  op_decode_o = `CPU_OP_MRET;
            default:          op_decode_o = `CPU_OP_NONE;
          endcase
        end

        `F3_CSRRW:  op_decode_o = `CPU_OP_CSRRW;
        `F3_CSRRS:  op_decode_o = `CPU_OP_CSRRS;
        `F3_CSRRC:  op_decode_o = `CPU_OP_CSRRC;
        `F3_CSRRWI: op_decode_o = `CPU_OP_CSRRWI;
        `F3_CSRRSI: op_decode_o = `CPU_OP_CSRRSI;
        `F3_CSRRCI: op_decode_o = `CPU_OP_CSRRCI;

        default: op_decode_o = `CPU_OP_NONE;
      endcase
    end

    default: begin
      op_decode_o = `CPU_OP_NONE;
    end
  endcase
end
endmodule
