`timescale 1ns / 1ps

module tb_muldiv_v2;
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
            if (total != 336 || pending || requests != 82 || replies != 82) begin
                $fatal(1, "bad counts %0d %0d %0d", total, requests, replies);
            end
            $display("PASS: V2 muldiv retired=%0d div_req=%0d div_rsp=%0d", done, requests, replies);
            $finish;
        end
    end

    // E. 每组依次检查 M 扩展全部八种 funct3。期望值是离线计算的常量。
    // 每次都写 x20，下一条立刻读 x20 到 x21，检查长操作结束沿的旁路。
    task check_pair;
        input [4:0]  src_a;
        input [4:0]  src_b;
        input [31:0] low;
        input [31:0] high_ss;
        input [31:0] high_su;
        input [31:0] high_uu;
        input [31:0] quot_s;
        input [31:0] quot_u;
        input [31:0] rem_s;
        input [31:0] rem_u;
        begin
            emit({7'b0000001, src_b, src_a, 3'd0, 5'd20, 7'h33}, 5'd20, low);
            emit(32'h000a_0a93, 5'd21, low);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd1, 5'd20, 7'h33}, 5'd20, high_ss);
            emit(32'h000a_0a93, 5'd21, high_ss);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd2, 5'd20, 7'h33}, 5'd20, high_su);
            emit(32'h000a_0a93, 5'd21, high_su);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd3, 5'd20, 7'h33}, 5'd20, high_uu);
            emit(32'h000a_0a93, 5'd21, high_uu);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd4, 5'd20, 7'h33}, 5'd20, quot_s);
            emit(32'h000a_0a93, 5'd21, quot_s);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd5, 5'd20, 7'h33}, 5'd20, quot_u);
            emit(32'h000a_0a93, 5'd21, quot_u);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd6, 5'd20, 7'h33}, 5'd20, rem_s);
            emit(32'h000a_0a93, 5'd21, rem_s);  // addi x21,x20,0
            emit({7'b0000001, src_b, src_a, 3'd7, 5'd20, 7'h33}, 5'd20, rem_u);
            emit(32'h000a_0a93, 5'd21, rem_u);  // addi x21,x20,0
        end
    endtask

    // F. 覆盖 0、最小负数、最大正数、异号、同号、整除和有余数。
    initial begin : program_image
        emit(32'h8000_00b7, 5'd01, 32'h8000_0000);  // lui x1,0x80000
        emit(32'hfff0_0113, 5'd02, 32'hffff_ffff);  // addi x2,x0,-1
        emit(32'h0010_0193, 5'd03, 32'h0000_0001);  // addi x3,x0,1
        emit(32'h0070_0213, 5'd04, 32'h0000_0007);  // addi x4,x0,7
        emit(32'hff90_0293, 5'd05, 32'hffff_fff9);  // addi x5,x0,-7
        emit(32'h0030_0313, 5'd06, 32'h0000_0003);  // addi x6,x0,3
        emit(32'hffd0_0393, 5'd07, 32'hffff_fffd);  // addi x7,x0,-3
        emit(32'h8000_0437, 5'd08, 32'h8000_0000);  // lui x8,0x80000
        emit(32'hfff4_0413, 5'd08, 32'h7fff_ffff);  // addi x8,x8,-1
        emit(32'h0020_0493, 5'd09, 32'h0000_0002);  // addi x9,x0,2
        emit(32'h4000_0537, 5'd10, 32'h4000_0000);  // lui x10,0x40000

        // 按有符号数读为 -2147483648 和 -1。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd1, 5'd2,
                   32'h8000_0000, 32'h0000_0000, 32'h8000_0000, 32'h7fff_ffff,
                   32'h8000_0000, 32'h0000_0000, 32'h0000_0000, 32'h8000_0000);

        // 按有符号数读为 -2147483648 和 0。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd1, 5'd0,
                   32'h0000_0000, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'hffff_ffff, 32'hffff_ffff, 32'h8000_0000, 32'h8000_0000);

        // 按有符号数读为 7 和 0。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd4, 5'd0,
                   32'h0000_0000, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'hffff_ffff, 32'hffff_ffff, 32'h0000_0007, 32'h0000_0007);

        // 按有符号数读为 0 和 0。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd0, 5'd0,
                   32'h0000_0000, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'hffff_ffff, 32'hffff_ffff, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 0 和 -7。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd0, 5'd5,
                   32'h0000_0000, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'h0000_0000, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 7 和 3。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd4, 5'd6,
                   32'h0000_0015, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'h0000_0002, 32'h0000_0002, 32'h0000_0001, 32'h0000_0001);

        // 按有符号数读为 7 和 -3。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd4, 5'd7,
                   32'hffff_ffeb, 32'hffff_ffff, 32'h0000_0006, 32'h0000_0006,
                   32'hffff_fffe, 32'h0000_0000, 32'h0000_0001, 32'h0000_0007);

        // 按有符号数读为 -7 和 3。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd5, 5'd6,
                   32'hffff_ffeb, 32'hffff_ffff, 32'hffff_ffff, 32'h0000_0002,
                   32'hffff_fffe, 32'h5555_5553, 32'hffff_ffff, 32'h0000_0000);

        // 按有符号数读为 -7 和 -3。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd5, 5'd7,
                   32'h0000_0015, 32'h0000_0000, 32'hffff_fff9, 32'hffff_fff6,
                   32'h0000_0002, 32'h0000_0000, 32'hffff_ffff, 32'hffff_fff9);

        // 按有符号数读为 -1 和 2。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd2, 5'd9,
                   32'hffff_fffe, 32'hffff_ffff, 32'hffff_ffff, 32'h0000_0001,
                   32'h0000_0000, 32'h7fff_ffff, 32'hffff_ffff, 32'h0000_0001);

        // 按有符号数读为 -2147483648 和 -2147483648。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd1, 5'd1,
                   32'h0000_0000, 32'h4000_0000, 32'hc000_0000, 32'h4000_0000,
                   32'h0000_0001, 32'h0000_0001, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 -1 和 -1。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd2, 5'd2,
                   32'h0000_0001, 32'h0000_0000, 32'hffff_ffff, 32'hffff_fffe,
                   32'h0000_0001, 32'h0000_0001, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 2147483647 和 2147483647。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd8, 5'd8,
                   32'h0000_0001, 32'h3fff_ffff, 32'h3fff_ffff, 32'h3fff_ffff,
                   32'h0000_0001, 32'h0000_0001, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 2147483647 和 -2147483648。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd8, 5'd1,
                   32'h8000_0000, 32'hc000_0000, 32'h3fff_ffff, 32'h3fff_ffff,
                   32'h0000_0000, 32'h0000_0000, 32'h7fff_ffff, 32'h7fff_ffff);

        // 按有符号数读为 -2147483648 和 3。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd1, 5'd6,
                   32'h8000_0000, 32'hffff_fffe, 32'hffff_fffe, 32'h0000_0001,
                   32'hd555_5556, 32'h2aaa_aaaa, 32'hffff_fffe, 32'h0000_0002);

        // 按有符号数读为 1073741824 和 2。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd10, 5'd9,
                   32'h8000_0000, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'h2000_0000, 32'h2000_0000, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 -2147483648 和 1。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd1, 5'd3,
                   32'h8000_0000, 32'hffff_ffff, 32'hffff_ffff, 32'h0000_0000,
                   32'h8000_0000, 32'h8000_0000, 32'h0000_0000, 32'h0000_0000);

        // 按有符号数读为 3 和 7。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd6, 5'd4,
                   32'h0000_0015, 32'h0000_0000, 32'h0000_0000, 32'h0000_0000,
                   32'h0000_0000, 32'h0000_0000, 32'h0000_0003, 32'h0000_0003);

        // 按有符号数读为 -1 和 -2147483648。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd2, 5'd1,
                   32'h8000_0000, 32'h0000_0000, 32'hffff_ffff, 32'h7fff_ffff,
                   32'h0000_0000, 32'h0000_0001, 32'hffff_ffff, 32'h7fff_ffff);

        // 按有符号数读为 2147483647 和 -1。第一行是乘法结果，第二行是商与余数。
        check_pair(5'd8, 5'd2,
                   32'h8000_0001, 32'hffff_ffff, 32'h7fff_fffe, 32'h7fff_fffe,
                   32'h8000_0001, 32'h0000_0000, 32'h0000_0000, 32'h7fff_ffff);

        // DIV 写 x0 仍要接收返回，紧邻的 MUL 与 DIV 同写 x20，后一条取最新结果。
        emit(32'h0262_4033, 5'd0,  32'd0);  // div x0,x4,x6
        emit(32'h0000_0b13, 5'd22, 32'd0);  // addi x22,x0,0
        emit(32'h0262_0a33, 5'd20, 32'd21); // mul x20,x4,x6
        emit(32'h024a_4a33, 5'd20, 32'd3);  // div x20,x20,x4
        emit(32'h014a_0bb3, 5'd23, 32'd6);  // add x23,x20,x20
        dut.fabric.u_rom.u_rom.u_mem.mem[total] = 32'h0000_006f;
    end

endmodule
