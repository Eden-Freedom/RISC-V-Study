`timescale 1ns / 1ps

module tb_isa_v2;
    // A. 50 MHz 时钟与真实 SoC。程序直接预装，串行下载由 boot、hold 另验。
    reg         clk       = 1'b0;
    reg         rst_n     = 1'b0;
    reg         irq       = 1'b0;
    wire [35:0] gpio_out;
    wire [35:0] gpio_oe;
    wire        uart_tx;

    always #10 clk = ~clk;

    soc_top #(
        .CLKS_PER_BIT           (16),
        .DOWNLOAD_STABLE_CYCLES (4)
    ) dut (
        .clk_i                  (clk),
        .rst_ni                 (rst_n),
        .irq_external_i         (irq),
        .uart_rx_i              (1'b1),
        .download_en_i          (1'b0),
        .gpio_in_i              (36'd0),
        .gpio_out_o             (gpio_out),
        .gpio_oe_o              (gpio_oe),
        .uart_tx_o              (uart_tx)
    );

    wire [31:0] pc       = dut.cpu.pc_idex;
    wire [31:0] inst     = dut.cpu.instr_idex;
    wire        valid    = dut.cpu.valid_idex;
    wire        trap     = dut.cpu.trap_enter;
    wire        retire   = dut.cpu.consume_ex && !trap;
    wire        wr       = dut.cpu.wb_we;
    wire [4:0]  rd       = dut.cpu.wb_addr;
    wire [31:0] value    = dut.cpu.wb_data;
    wire        div_req  = dut.cpu.div_req_valid && dut.cpu.div_req_ready;
    wire        div_rsp  = dut.cpu.div_rsp_valid && dut.cpu.div_rsp_ready;
    wire        store    = dut.fabric.u_ram.mem_write;

    // B. 仅模拟已经下载完毕的条件。下降沿改变激励，后续上升沿由原控制器释放 CPU。
    initial begin : boot
        repeat (8) @(negedge clk);
        rst_n = 1'b1;
        repeat (4) @(negedge clk);
        force dut.image_valid  = 1'b1;
        force dut.run_ack_done = 1'b1;
        @(negedge clk);
        release dut.run_ack_done;
        wait (dut.cpu_rst_n === 1'b1);
        @(negedge clk);
        release dut.image_valid;
    end

    initial begin : watchdog
        repeat (20000) @(posedge clk);
        $fatal(1, "timeout pc=%h", pc);
    end

    // C. 参考表与物理 ROM 分开保存。每项给出指令、期望目的和常量结果。
    reg [31:0] code    [0:511];
    reg [4:0]  dest    [0:511];
    reg [31:0] result  [0:511];
    integer    total = 0;

    task emit;
        input [31:0] opcode;
        input [4:0]  target;
        input [31:0] answer;
        begin
            dut.fabric.u_rom.u_rom.u_mem.mem[total] = opcode;
            code[total]   = opcode;
            dest[total]   = target;
            result[total] = answer;
            total = total + 1;
        end
    endtask

    // D. 每个上升沿先核对本次 EX，再在下降沿检查已经更新的物理寄存器。
    integer    done     = 0;
    integer    requests = 0;
    integer    replies  = 0;
    reg        pending  = 1'b0;
    reg        verify   = 1'b0;
    reg [4:0]  saved_rd;
    reg [31:0] saved_value;
    wire       is_div = (inst[6:0] == 7'b0110011) &&
                        (inst[31:25] == 7'b0000001) && inst[14];

    always @(posedge clk) begin
        verify <= 1'b0;
        if (dut.cpu_rst_n) begin
            if (trap !== 1'b0 || dut.lsu2bus_req_valid !== 1'b0 ||
                store !== 1'b0 || dut.cpu.csr_wr_en !== 1'b0) begin
                $fatal(1, "unexpected side effect pc=%h", pc);
            end
            if (valid && (pc !== done * 4 || inst !== code[done])) begin
                $fatal(1, "order pc=%h expected index=%0d inst=%h", pc, done, inst);
            end
            if (div_req) begin
                if (!valid || !is_div || pending || retire || div_rsp) begin
                    $fatal(1, "unexpected DIV request pc=%h", pc);
                end
                pending  <= 1'b1;
                requests <= requests + 1;
            end
            if (div_rsp) begin
                if (!pending || !valid || !is_div || !retire) begin
                    $fatal(1, "unexpected DIV response pc=%h", pc);
                end
                pending <= 1'b0;
                replies <= replies + 1;
            end
            if (pending && (!valid || !is_div)) begin
                $fatal(1, "lost DIV owner pc=%h", pc);
            end
            if (retire) begin
                if (valid !== 1'b1 || is_div !== div_rsp || rd !== dest[done]) begin
                    $fatal(1, "bad retirement pc=%h rd=%d", pc, rd);
                end
                // rd=x0 的写意图可被寄存器堆丢弃，下一条读取 x0 检查真值。
                if (dest[done] != 0) begin
                    if (wr !== 1'b1 || value !== result[done]) begin
                        $fatal(1, "pc=%h x%0d expected=%h got=%h", pc, rd, result[done], value);
                    end
                    verify      <= 1'b1;
                    saved_rd    <= rd;
                    saved_value <= result[done];
                end
                done <= done + 1;
            end else if (wr !== 1'b0) begin
                $fatal(1, "write without retirement pc=%h", pc);
            end
        end
    end

    always @(negedge clk) begin
        if (verify && dut.cpu.u_reg.reg_file[saved_rd] !== saved_value) begin
            $fatal(1, "register file x%0d not updated", saved_rd);
        end
        if (total > 0 && done == total) begin
            if (total != 50 || pending || requests != 0 || replies != 0) begin
                $fatal(1, "bad counts %0d %0d %0d", total, requests, replies);
            end
            $display("PASS: V2 isa retired=%0d div_req=%0d div_rsp=%0d", done, requests, replies);
            $finish;
        end
    end

    // E. 顺序测试。x1=最小负数，x2=-1，x3=1，x4=31，x5=32。
    initial begin : program_image
        emit(32'h8000_00b7, 5'd01, 32'h8000_0000);  // lui x1,0x80000
        emit(32'hfff0_0113, 5'd02, 32'hffff_ffff);  // addi x2,x0,-1
        emit(32'h0010_0193, 5'd03, 32'h0000_0001);  // addi x3,x0,1
        emit(32'h01f0_0213, 5'd04, 32'h0000_001f);  // addi x4,x0,31
        emit(32'h0200_0293, 5'd05, 32'h0000_0020);  // addi x5,x0,32
        emit(32'h0000_1317, 5'd06, 32'h0000_1014);  // auipc x6,1，基准是自身 PC

        // 有符号溢出按低 32 位截断，紧接着同时使用两个旁路源。
        emit(32'h0020_83b3, 5'd07, 32'h7fff_ffff);  // add x7,x1,x2
        emit(32'h0073_83b3, 5'd07, 32'hffff_fffe);  // add x7,x7,x7
        emit(32'h4071_83b3, 5'd07, 32'h0000_0003);  // sub x7,x3,x7
        emit(32'h4030_8433, 5'd08, 32'h7fff_ffff);  // sub x8,x1,x3
        emit(32'h8000_0493, 5'd09, 32'hffff_f800);  // addi x9,x0,-2048
        emit(32'h7ff4_8493, 5'd09, 32'hffff_ffff);  // addi x9,x9,2047

        // 比较覆盖同值、异号和负立即数的符号扩展。
        emit(32'h0030_a533, 5'd10, 32'h0000_0001);  // slt x10,x1,x3
        emit(32'h0021_a5b3, 5'd11, 32'h0000_0000);  // slt x11,x3,x2
        emit(32'h0010_a633, 5'd12, 32'h0000_0000);  // slt x12,x1,x1
        emit(32'hfff1_a693, 5'd13, 32'h0000_0000);  // slti x13,x3,-1
        emit(32'h0000_a713, 5'd14, 32'h0000_0001);  // slti x14,x1,0
        emit(32'h0030_b533, 5'd10, 32'h0000_0000);  // sltu x10,x1,x3
        emit(32'h0021_b5b3, 5'd11, 32'h0000_0001);  // sltu x11,x3,x2
        emit(32'h0010_b633, 5'd12, 32'h0000_0000);  // sltu x12,x1,x1
        emit(32'hfff1_b693, 5'd13, 32'h0000_0001);  // sltui x13,x3,-1
        emit(32'h0000_b713, 5'd14, 32'h0000_0000);  // sltui x14,x1,0

        // 移位量使用低五位。32 等价于 0，负数右移区分补零和补符号。
        emit(32'h0001_97b3, 5'd15, 32'h0000_0001);  // sll x15,x3,x0
        emit(32'h0041_97b3, 5'd15, 32'h8000_0000);  // sll x15,x3,x4
        emit(32'h0051_97b3, 5'd15, 32'h0000_0001);  // sll x15,x3,x5
        emit(32'h0021_97b3, 5'd15, 32'h8000_0000);  // sll x15,x3,x2
        emit(32'h0001_9813, 5'd16, 32'h0000_0001);  // slli x16,x3,0
        emit(32'h01f1_9813, 5'd16, 32'h8000_0000);  // slli x16,x3,31
        emit(32'h0000_d7b3, 5'd15, 32'h8000_0000);  // srl x15,x1,x0
        emit(32'h0040_d7b3, 5'd15, 32'h0000_0001);  // srl x15,x1,x4
        emit(32'h0050_d7b3, 5'd15, 32'h8000_0000);  // srl x15,x1,x5
        emit(32'h0020_d7b3, 5'd15, 32'h0000_0001);  // srl x15,x1,x2
        emit(32'h0000_d813, 5'd16, 32'h8000_0000);  // srli x16,x1,0
        emit(32'h01f0_d813, 5'd16, 32'h0000_0001);  // srli x16,x1,31
        emit(32'h4000_d7b3, 5'd15, 32'h8000_0000);  // sra x15,x1,x0
        emit(32'h4040_d7b3, 5'd15, 32'hffff_ffff);  // sra x15,x1,x4
        emit(32'h4050_d7b3, 5'd15, 32'h8000_0000);  // sra x15,x1,x5
        emit(32'h4020_d7b3, 5'd15, 32'hffff_ffff);  // sra x15,x1,x2
        emit(32'h4000_d813, 5'd16, 32'h8000_0000);  // srai x16,x1,0
        emit(32'h41f0_d813, 5'd16, 32'hffff_ffff);  // srai x16,x1,31

        // 逻辑指令和 x0。连续写 x20，最后一条必须读到最新值。
        emit(32'h0020_c8b3, 5'd17, 32'h7fff_ffff);  // xor x17,x1,x2
        emit(32'h0030_e933, 5'd18, 32'h8000_0001);  // or x18,x1,x3
        emit(32'h0019_79b3, 5'd19, 32'h8000_0000);  // and x19,x18,x1
        emit(32'hfff0_ca13, 5'd20, 32'h7fff_ffff);  // xori x20,x1,-1
        emit(32'h800a_6a13, 5'd20, 32'hffff_ffff);  // ori x20,x20,-2048
        emit(32'h055a_7a13, 5'd20, 32'h0000_0055);  // andi x20,x20,85
        emit(32'h014a_0033, 5'd00, 32'h0000_0000);  // add x0,x20,x20
        emit(32'h0140_0ab3, 5'd21, 32'h0000_0055);  // add x21,x0,x20
        emit(32'h0071_8013, 5'd00, 32'h0000_0000);  // addi x0,x3,7
        emit(32'h0000_0b33, 5'd22, 32'h0000_0000);  // add x22,x0,x0
        dut.fabric.u_rom.u_rom.u_mem.mem[total] = 32'h0000_006f;
    end

endmodule
