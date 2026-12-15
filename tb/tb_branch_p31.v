`timescale 1ns / 1ps

module tb_branch_p31;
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

    // B. 波形别名。index 以字为单位，异常 PC 与 mtval 始终按字节比较。
    wire [31:0] pc         = dut.cpu.pc_idex;
    wire [29:0] index      = pc[31:2];
    wire        trap       = dut.cpu.trap_enter;
    wire        retire     = dut.cpu.consume_ex && !trap;
    wire        read_port  = dut.fabric.u_ram.mem_read;
    wire        write_port = dut.fabric.u_ram.mem_write;

    // C. 测试程序。ROM 下标为字，注释中的链接、偏移和目标均为字节。
    initial begin : program_image
        dut.fabric.u_rom.u_rom.u_mem.mem[0]  = 32'h1540_006f;  // jal x0,+340，到第 85 字
        dut.fabric.u_rom.u_rom.u_mem.mem[1]  = 32'h1000_0813;  // addi x16,x0,256
        dut.fabric.u_rom.u_rom.u_mem.mem[2]  = 32'h3058_1073;  // csrw mtvec,x16
        dut.fabric.u_rom.u_rom.u_mem.mem[3]  = 32'h8000_0893;  // addi x17,x0,-2048
        dut.fabric.u_rom.u_rom.u_mem.mem[4]  = 32'h3048_9073;  // csrw mie,x17
        dut.fabric.u_rom.u_rom.u_mem.mem[5]  = 32'h3004_6073;  // csrsi mstatus,8

        dut.fabric.u_rom.u_rom.u_mem.mem[6]  = 32'h0020_0113;  // addi x2,x0,2
        dut.fabric.u_rom.u_rom.u_mem.mem[7]  = 32'h0020_a023;  // sw x2,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[8]  = 32'h0000_a183;  // lw x3,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[9]  = 32'h0021_8663;  // beq x3,x2,+12，快读旁路
        dut.fabric.u_rom.u_rom.u_mem.mem[10] = 32'h0000_a023;  // 错误路径，sw x0,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[11] = 32'h0000_0073;  // 错误路径，ecall

        dut.fabric.u_rom.u_rom.u_mem.mem[12] = 32'h00c0_026f;  // jal x4,+12，链接 52
        dut.fabric.u_rom.u_rom.u_mem.mem[13] = 32'h3050_1073;  // 错误路径，清 mtvec
        dut.fabric.u_rom.u_rom.u_mem.mem[14] = 32'h0000_a023;  // 错误路径，覆盖首字
        dut.fabric.u_rom.u_rom.u_mem.mem[15] = 32'h0012_0293;  // addi x5,x4,1，链接旁路
        dut.fabric.u_rom.u_rom.u_mem.mem[16] = 32'h0510_0313;  // addi x6,x0,81
        dut.fabric.u_rom.u_rom.u_mem.mem[17] = 32'h0003_03e7;  // jalr x7,0(x6)，清 bit0 后到 80
        dut.fabric.u_rom.u_rom.u_mem.mem[18] = 32'h0000_a023;  // 错误路径，覆盖首字
        dut.fabric.u_rom.u_rom.u_mem.mem[19] = 32'hffff_ffff;  // 错误路径，非法指令

        dut.fabric.u_rom.u_rom.u_mem.mem[20] = 32'h0013_8413;  // addi x8,x7,1
        dut.fabric.u_rom.u_rom.u_mem.mem[21] = 32'hfff1_0113;  // addi x2,x2,-1
        dut.fabric.u_rom.u_rom.u_mem.mem[22] = 32'hfe01_1ee3;  // bne x2,x0,-4，跳一次，退出一次
        dut.fabric.u_rom.u_rom.u_mem.mem[23] = 32'hfe00_18e3;  // bne x0,x0,-16，撤销非法指令
        dut.fabric.u_rom.u_rom.u_mem.mem[24] = 32'h0000_a483;  // lw x9,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[25] = 32'h00c0_056f;  // jal x10,+12，在 IF/ID 暂存
        dut.fabric.u_rom.u_rom.u_mem.mem[26] = 32'h0000_a023;  // 错误路径，覆盖首字
        dut.fabric.u_rom.u_rom.u_mem.mem[27] = 32'h0000_0073;  // 错误路径，ecall

        dut.fabric.u_rom.u_rom.u_mem.mem[28] = 32'h00a0_a223;  // sw x10,4(x1)，IRQ 返回后执行一次
        dut.fabric.u_rom.u_rom.u_mem.mem[29] = 32'hfe00_1fe3;  // bne x0,x0,-2，错误目标不陷入
        dut.fabric.u_rom.u_rom.u_mem.mem[30] = 32'h0020_05ef;  // jal x11,+2，异常不写链接
        dut.fabric.u_rom.u_rom.u_mem.mem[31] = 32'h0830_0613;  // addi x12,x0,131
        dut.fabric.u_rom.u_rom.u_mem.mem[32] = 32'h0006_06e7;  // jalr x13,0(x12)，错误目标 130
        dut.fabric.u_rom.u_rom.u_mem.mem[33] = 32'h0000_0163;  // beq x0,x0,+2，实际跳才陷入
        dut.fabric.u_rom.u_rom.u_mem.mem[34] = 32'h0000_0663;  // beq x0,x0,+12，压过年轻 JAL
        dut.fabric.u_rom.u_rom.u_mem.mem[35] = 32'h0100_076f;  // 错误路径，jal x14,+16，目标 156
        dut.fabric.u_rom.u_rom.u_mem.mem[36] = 32'h0000_0073;  // 错误路径，ecall
        dut.fabric.u_rom.u_rom.u_mem.mem[37] = 32'hf800_1ae3;  // bne x0,x0,-108，撤销第 10 字写

        dut.fabric.u_rom.u_rom.u_mem.mem[38] = 32'h2000_07b7;  // lui x15,0x20000
        dut.fabric.u_rom.u_rom.u_mem.mem[39] = 32'h00c0_006f;  // jal x0,+12，跳过外设写
        dut.fabric.u_rom.u_rom.u_mem.mem[40] = 32'h0027_a023;  // 错误路径，sw x2,0(x15)
        dut.fabric.u_rom.u_rom.u_mem.mem[41] = 32'h3050_1073;  // 错误路径，清 mtvec
        dut.fabric.u_rom.u_rom.u_mem.mem[42] = 32'hfe00_1ce3;  // bne x0,x0,-8，撤销 TIMER 写
        dut.fabric.u_rom.u_rom.u_mem.mem[43] = 32'hfe00_1ce3;  // bne x0,x0,-8，撤销 CSR 写
        dut.fabric.u_rom.u_rom.u_mem.mem[44] = 32'h0040_a903;  // lw x18,4(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[45] = 32'h0000_0013;  // addi x0,x0,0，结束签名
        dut.fabric.u_rom.u_rom.u_mem.mem[46] = 32'h0000_006f;  // jal x0,0

        // 处理程序从 0x100 开始，mcause 为负时直接返回，其余跳过故障指令。
        dut.fabric.u_rom.u_rom.u_mem.mem[64] = 32'h3420_2b73;  // csrr x22,mcause
        dut.fabric.u_rom.u_rom.u_mem.mem[65] = 32'h000b_4a63;  // blt x22,x0,+20
        dut.fabric.u_rom.u_rom.u_mem.mem[66] = 32'h3410_2bf3;  // csrr x23,mepc
        dut.fabric.u_rom.u_rom.u_mem.mem[67] = 32'h004b_8b93;  // addi x23,x23,4
        dut.fabric.u_rom.u_rom.u_mem.mem[68] = 32'h341b_9073;  // csrw mepc,x23
        dut.fabric.u_rom.u_rom.u_mem.mem[69] = 32'h3020_0073;  // mret
        dut.fabric.u_rom.u_rom.u_mem.mem[70] = 32'h3020_0073;  // mret
        // 相隔 64 字的 B 指令共享表项。用真实退休提前训练原程序需要的六个回跳。
        dut.fabric.u_rom.u_rom.u_mem.mem[85]  = 32'h1000_00b7;  // 原第 0 字，初始化 x1
        dut.fabric.u_rom.u_rom.u_mem.mem[86]  = 32'h0000_0263;  // beq x0,x0,+4，索引 22
        dut.fabric.u_rom.u_rom.u_mem.mem[87]  = 32'h0000_0c63;  // beq x0,x0,+24，索引 23
        dut.fabric.u_rom.u_rom.u_mem.mem[93]  = 32'h0200_0063;  // beq x0,x0,+32，索引 29
        dut.fabric.u_rom.u_rom.u_mem.mem[101] = 32'h0000_0a63;  // beq x0,x0,+20，索引 37
        dut.fabric.u_rom.u_rom.u_mem.mem[106] = 32'h0000_0263;  // beq x0,x0,+4，索引 42
        dut.fabric.u_rom.u_rom.u_mem.mem[107] = 32'h0000_0263;  // beq x0,x0,+4，索引 43
        dut.fabric.u_rom.u_rom.u_mem.mem[108] = 32'he55f_f06f;  // jal x0,-428，回到第 1 字
    end

    // D. 下降沿施加背压。第一次卡住正确 JAL，第二次卡住应当作废的年轻 JAL。
    integer blocked = 0;

    task block_target;
        input [31:0] source_pc;
        input [31:0] target_pc;
        begin
            while (!(dut.cpu.valid_fetch && dut.cpu.pc_fetch == source_pc) &&
                   !(dut.bus2if_rsp_valid && dut.cpu.pc_fetch == source_pc &&
                     dut.cpu.redirect_ex)) begin
                @(negedge clk);
            end

            force dut.fabric.u_rom.bus2if_req_ready_o = 1'b0;
            repeat (2) begin
                @(posedge clk);
                if (dut.if2bus_req_valid !== 1'b1 || dut.if2bus_req_addr !== target_pc ||
                    dut.bus2if_req_ready !== 1'b0) begin
                    $fatal(1, "blocked address changed source=%h", source_pc);
                end
                blocked = blocked + 1;
            end

            @(negedge clk);
            release dut.fabric.u_rom.bus2if_req_ready_o;
            @(posedge clk);
            if (dut.if2bus_req_valid !== 1'b1 || dut.bus2if_req_ready !== 1'b1 ||
                dut.if2bus_req_addr !== target_pc) begin
                $fatal(1, "blocked request lost");
            end
            @(negedge clk);
        end
    endtask

    initial begin : stall_fetch
        wait (dut.cpu_rst_n === 1'b1);
        @(negedge clk);
        block_target(32'd48, 32'd60);
        block_target(32'd140, 32'd156);
    end

    // E. 实际物理访问、暂存和错误路径。此程序只有两次写和三次读。
    integer writes = 0;
    integer reads  = 0;
    integer held   = 0;
    integer drops  = 0;

    always @(posedge clk) begin : effects
        if (dut.cpu_rst_n) begin
            if (dut.bridge2apb_psel !== 1'b0 || dut.fabric.u_master.take_lsu !== 1'b0 ||
                dut.fabric.u_rom.memory_write_enable !== 1'b0) begin
                $fatal(1, "unexpected peripheral or ROM access");
            end

            if (dut.cpu.csr_wr_en && !(retire && (index == 2 || index == 4 ||
                index == 5 || index == 68))) begin
                $fatal(1, "unexpected CSR write");
            end

            if (dut.cpu.wb_we && !retire) begin
                $fatal(1, "write without retirement");
            end

            if (dut.lsu2bus_req_valid && !(read_port || write_port)) begin
                $fatal(1, "unexpected LSU request");
            end

            if (write_port) begin
                if (retire !== 1'b1 || dut.fabric.u_ram.mem_strobe !== 4'hf ||
                    dut.fabric.u_ram.mem_word_addr !== writes ||
                    (writes == 0 && (index !== 7 || dut.fabric.u_ram.mem_wdata !== 2)) ||
                    (writes == 1 && (index !== 28 || dut.fabric.u_ram.mem_wdata !== 104)) ||
                    writes > 1) begin
                    $fatal(1, "unexpected RAM write pc=%h", pc);
                end
                writes = writes + 1;
            end

            if (read_port) begin
                if ((index !== 8 && index !== 24 && index !== 44) ||
                    dut.fabric.u_ram.mem_word_addr !== (index == 44)) begin
                    $fatal(1, "unexpected RAM read pc=%h", pc);
                end
                reads = reads + 1;
            end

            if (dut.cpu.if_id_inst.held_q && dut.cpu.pc_ifid == 100) begin
                if (dut.cpu.pred_pc_ifid !== 112) begin
                    $fatal(1, "held prediction lost");
                end
                held = held + 1;
            end

            if (dut.bus2if_rsp_valid && dut.bus2if_rsp_err && dut.if2bus_rsp_ready &&
                dut.cpu.pc_fetch == 114) begin
                // IRQ 抢占第 28 字时，年轻的第 29 字也会送出 114。
                // 第一次在 IRQ 后排空旧响应，第二次由第 29 字本身纠错。
                if (dut.cpu.valid_ifid !== 1'b0) begin
                    $fatal(1, "speculative alignment fault escaped");
                end
                if (drops == 0) begin
                    if (dut.cpu.fetch_inst.discard_rsp_q !== 1'b1 ||
                        dut.if2bus_req_addr !== 256 || dut.bus2if_req_ready !== 1'b1) begin
                        $fatal(1, "IRQ stale fault");
                    end
                end else if (pc !== 116 || dut.cpu.redirect_ex !== 1'b1 ||
                             dut.cpu.redirect_addr_ex !== 120) begin
                    $fatal(1, "branch stale fault");
                end
                drops = drops + 1;
            end
        end
    end

    // F. 用固定程序的独立顺序检查每次退休。任何额外的陷入都立即失败。
    integer retired = 0;
    integer traps   = 0;
    integer returns = 0;

    task step;
        input [29:0] expected_word;
        begin
            @(posedge clk);
            while (!retire && !trap) begin
                @(posedge clk);
            end
            if (trap !== 1'b0 || retire !== 1'b1 || pc !== {expected_word, 2'b00}) begin
                $fatal(1, "expected word=%0d pc=%h trap=%b", expected_word, pc, trap);
            end
            retired = retired + 1;
        end
    endtask

    // 比较单位均为字节。flush 和 redirect 必须同步，比较地址而非仅比较方向。
    task control;
        input [29:0] expected_word;
        input [31:0] prediction;
        input [31:0] successor;
        reg          correction;
        begin
            step(expected_word);
            correction = (prediction != successor);
            if (dut.cpu.pred_pc_idex !== prediction || dut.cpu.redirect_ex !== correction ||
                dut.cpu.flush_ex !== correction ||
                (correction && dut.cpu.redirect_addr_ex !== successor)) begin
                $fatal(1, "control mismatch pc=%h pred=%h", pc, dut.cpu.pred_pc_idex);
            end
            $display("P31 pc=%h pred=%h next=%h fix=%b", pc, prediction, successor, correction);
        end
    endtask

    task check_link;
        input [4:0]  rd;
        input [31:0] link;
        begin
            if (dut.cpu.wb_we !== 1'b1 || dut.cpu.wb_addr !== rd || dut.cpu.wb_data !== link) begin
                $fatal(1, "bad link pc=%h", pc);
            end
        end
    endtask

    // G. 调用时刚检查完前一条退休。IRQ 在下降沿拉高，同步异常则由程序产生。
    task check_trap;
        input [31:0] epc;
        input [31:0] cause;
        input [31:0] value;
        input [31:0] resume_pc;
        begin
            @(negedge clk);
            irq = cause[31];
            @(posedge clk);
            while (!trap && !retire) begin
                @(posedge clk);
            end
            if (trap !== 1'b1 || dut.cpu.trap_pc !== epc || dut.cpu.trap_cause !== cause ||
                dut.cpu.trap_value !== value || dut.cpu.wb_we !== 1'b0 ||
                dut.cpu.redirect_ex !== 1'b1 || dut.cpu.redirect_addr_ex !== 256 ||
                dut.cpu.flush_ex !== 1'b1 || dut.lsu2bus_req_valid !== 1'b0) begin
                $fatal(1, "trap mismatch expected=%h got=%h", epc, dut.cpu.trap_pc);
            end
            traps = traps + 1;

            @(negedge clk);
            irq = 1'b0;
            if (dut.cpu.u_csr.mepc_reg !== epc || dut.cpu.u_csr.mcause_reg !== cause ||
                dut.cpu.u_csr.mtval_reg !== value) begin
                $fatal(1, "saved CSRs incorrect");
            end
            $display("P31 mepc=%h cause=%h mtval=%h", epc, cause, value);
            step(64);
            step(65);
            if (cause[31]) begin
                step(70);
            end else begin
                step(66);
                step(67);
                step(68);
                step(69);
            end
            if (dut.cpu.trap_return !== 1'b1 || dut.cpu.redirect_ex !== 1'b1 ||
                dut.cpu.redirect_addr_ex !== resume_pc) begin
                $fatal(1, "MRET target");
            end
            returns = returns + 1;
        end
    endtask

    // H. 启动、逐条核对、最终签名。复位和启动资格只在下降沿改变。
    initial begin : scenario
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

        step(0);
        // 先执行预热段。每个 BEQ 都实际跳，+4 的两条即使无纠错也必须训练。
        step(85);
        control(86, 348, 348);
        control(87, 352, 372);
        control(93, 376, 404);
        control(101, 408, 424);
        control(106, 428, 428);
        control(107, 432, 432);
        control(108, 4, 4);
        step(1);
        step(2);
        step(3);
        step(4);
        step(5);
        step(6);
        step(7);
        step(8);
        control(9, 40, 48);
        control(12, 60, 60);
        check_link(4, 52);
        step(15);
        step(16);
        control(17, 72, 80);
        check_link(7, 72);
        step(20);

        // 后跳命中紧接 IRQ。返回到减法本身，退出时纠正到 92。
        step(21);
        control(22, 84, 84);
        check_trap(84, 32'h8000_000b, 0, 84);
        step(21);
        control(22, 84, 92);
        control(23, 76, 96);
        step(24);
        control(25, 112, 112);
        check_link(10, 104);
        check_trap(112, 32'h8000_000b, 0, 112);
        step(28);

        // 错路目标 114 的故障被丢弃。三次真异常由软件各跳过一条。
        control(29, 114, 120);
        check_trap(120, 0, 122, 124);
        step(31);
        check_trap(128, 0, 130, 132);
        check_trap(132, 0, 134, 136);
        control(34, 140, 148);
        control(37, 40, 152);
        step(38);
        control(39, 168, 168);
        control(42, 160, 172);
        control(43, 164, 176);
        step(44);
        step(45);

        @(negedge clk);
        if (dut.cpu.u_reg.reg_file[5]  !== 53  || dut.cpu.u_reg.reg_file[8]  !== 73 ||
            dut.cpu.u_reg.reg_file[9]  !== 2   || dut.cpu.u_reg.reg_file[11] !== 0  ||
            dut.cpu.u_reg.reg_file[13] !== 0   || dut.cpu.u_reg.reg_file[14] !== 0  ||
            dut.cpu.u_reg.reg_file[18] !== 104 || dut.cpu.mtvec_csr !== 256 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[0] !== 2 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[1] !== 104) begin
            $fatal(1, "register or memory signature");
        end
        if (writes != 2 || reads != 3 || blocked != 4 || held == 0 ||
            drops != 2 || traps != 5 || returns != 5) begin
            $fatal(1, "coverage blocked=%0d held=%0d drops=%0d", blocked, held, drops);
        end
        $display("PASS: P31 control retired=%0d R=%0d W=%0d blocked=%0d held=%0d drops=%0d traps=%0d mret=%0d",
                 retired, reads, writes, blocked, held, drops, traps, returns);
        $finish;
    end

    // I. 独立看门狗也覆盖启动失败和请求丢失。
    initial begin : watchdog
        repeat (2000) @(posedge clk);
        $fatal(1, "timeout pc=%h retired=%0d", pc, retired);
    end
endmodule
