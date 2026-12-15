`timescale 1ns / 1ps

module tb_lsu_p22;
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
    wire        occupied   = dut.cpu.valid_idex;
    wire        trap       = dut.cpu.trap_enter;
    wire        retire     = dut.cpu.consume_ex && !trap;
    wire        request    = dut.lsu2bus_req_valid && dut.bus2lsu_req_ready;
    wire        response   = dut.bus2lsu_rsp_valid && dut.lsu2bus_rsp_ready;
    wire        read_port  = dut.fabric.u_ram.mem_read;
    wire        write_port = dut.fabric.u_ram.mem_write;
    wire        fast       = dut.fabric.fast_fire;
    wire        slow       = dut.fabric.u_master.take_lsu;

    // C. 程序与处理程序。第 16 字属于分支错误路径，不得写 RAM。
    // 第 64 字开始按 mcause 符号位分流。IRQ 返回原 PC，异常跳过故障指令。
    initial begin : program_image
        dut.fabric.u_rom.u_rom.u_mem.mem[0]  = 32'h1000_00b7;  // lui x1,0x10000
        dut.fabric.u_rom.u_rom.u_mem.mem[1]  = 32'hf800_0113;  // addi x2,x0,-128
        dut.fabric.u_rom.u_rom.u_mem.mem[2]  = 32'h0020_a023;  // sw x2,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[3]  = 32'h0000_a223;  // sw x0,4(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[4]  = 32'h0020_83a3;  // sb x2,7(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[5]  = 32'h0070_8183;  // lb x3,7(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[6]  = 32'h0011_8213;  // addi x4,x3,1
        dut.fabric.u_rom.u_rom.u_mem.mem[7]  = 32'h0070_c283;  // lbu x5,7(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[8]  = 32'h0050_a423;  // sw x5,8(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[9]  = 32'h0020_9523;  // sh x2,10(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[10] = 32'h00a0_9303;  // lh x6,10(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[11] = 32'h00a0_d383;  // lhu x7,10(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[12] = 32'h0080_a403;  // lw x8,8(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[13] = 32'h0080_a623;  // sw x8,12(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[14] = 32'h0000_a483;  // lw x9,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[15] = 32'h0024_8463;  // beq x9,x2,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[16] = 32'h0000_a023;  // sw x0,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[17] = 32'h0000_a003;  // lw x0,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[18] = 32'h0010_0513;  // addi x10,x0,1
        dut.fabric.u_rom.u_rom.u_mem.mem[19] = 32'h1000_85b7;  // lui x11,0x10008
        dut.fabric.u_rom.u_rom.u_mem.mem[20] = 32'hfe25_ae23;  // sw x2,-4(x11)
        dut.fabric.u_rom.u_rom.u_mem.mem[21] = 32'hffc5_a603;  // lw x12,-4(x11)
        dut.fabric.u_rom.u_rom.u_mem.mem[22] = 32'h0000_2683;  // lw x13,0(x0)
        dut.fabric.u_rom.u_rom.u_mem.mem[23] = 32'h2000_0737;  // lui x14,0x20000
        dut.fabric.u_rom.u_rom.u_mem.mem[24] = 32'h0087_2783;  // lw x15,8(x14)
        dut.fabric.u_rom.u_rom.u_mem.mem[25] = 32'h1000_0813;  // addi x16,x0,256
        dut.fabric.u_rom.u_rom.u_mem.mem[26] = 32'h3058_1073;  // csrw mtvec,x16
        dut.fabric.u_rom.u_rom.u_mem.mem[27] = 32'h8000_0893;  // addi x17,x0,-2048
        dut.fabric.u_rom.u_rom.u_mem.mem[28] = 32'h3048_9073;  // csrw mie,x17
        dut.fabric.u_rom.u_rom.u_mem.mem[29] = 32'h3004_6073;  // csrsi mstatus,8
        dut.fabric.u_rom.u_rom.u_mem.mem[30] = 32'h0020_a823;  // sw x2,16(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[31] = 32'h0100_a903;  // lw x18,16(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[32] = 32'h0120_aa23;  // sw x18,20(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[33] = 32'h04d0_0993;  // addi x19,x0,77
        dut.fabric.u_rom.u_rom.u_mem.mem[34] = 32'h0010_9983;  // lh x19,1(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[35] = 32'h0020_a123;  // sw x2,2(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[36] = 32'h0005_a983;  // lw x19,0(x11)
        dut.fabric.u_rom.u_rom.u_mem.mem[37] = 32'h0025_a023;  // sw x2,0(x11)
        dut.fabric.u_rom.u_rom.u_mem.mem[38] = 32'h0140_aa03;  // lw x20,20(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[39] = 32'h001a_0a93;  // addi x21,x20,1

        // 切换到 0x140 处理入口。启动一次性 TIMER，再使能 UART 的 TX_SPACE 中断。
        dut.fabric.u_rom.u_rom.u_mem.mem[40] = 32'h3000_0db7;  // lui x27,0x30000
        dut.fabric.u_rom.u_rom.u_mem.mem[41] = 32'h1400_0c13;  // addi x24,x0,320
        dut.fabric.u_rom.u_rom.u_mem.mem[42] = 32'h305c_1073;  // csrw mtvec,x24
        dut.fabric.u_rom.u_rom.u_mem.mem[43] = 32'h0800_0c13;  // addi x24,x0,128
        dut.fabric.u_rom.u_rom.u_mem.mem[44] = 32'h304c_2073;  // csrs mie,x24
        dut.fabric.u_rom.u_rom.u_mem.mem[45] = 32'h0030_0c93;  // addi x25,x0,3
        dut.fabric.u_rom.u_rom.u_mem.mem[46] = 32'h0197_2023;  // sw x25,0(x14)
        dut.fabric.u_rom.u_rom.u_mem.mem[47] = 32'h0020_0d13;  // addi x26,x0,2
        dut.fabric.u_rom.u_rom.u_mem.mem[48] = 32'h01ad_a823;  // sw x26,16(x27)
        dut.fabric.u_rom.u_rom.u_mem.mem[49] = 32'h0000_0013;  // addi x0,x0,0
        dut.fabric.u_rom.u_rom.u_mem.mem[50] = 32'h0020_ac23;  // sw x2,24(x1)

        dut.fabric.u_rom.u_rom.u_mem.mem[64] = 32'h3420_2b73;  // csrr x22,mcause
        dut.fabric.u_rom.u_rom.u_mem.mem[65] = 32'h000b_4a63;  // blt x22,x0,+20
        dut.fabric.u_rom.u_rom.u_mem.mem[66] = 32'h3410_2bf3;  // csrr x23,mepc
        dut.fabric.u_rom.u_rom.u_mem.mem[67] = 32'h004b_8b93;  // addi x23,x23,4
        dut.fabric.u_rom.u_rom.u_mem.mem[68] = 32'h341b_9073;  // csrw mepc,x23
        dut.fabric.u_rom.u_rom.u_mem.mem[69] = 32'h3020_0073;  // mret
        dut.fabric.u_rom.u_rom.u_mem.mem[70] = 32'h3020_0073;  // mret

        // x10=1，写 1 清 TIMER 的 pending，再关闭 UART 中断使能。
        dut.fabric.u_rom.u_rom.u_mem.mem[80] = 32'h00a7_2823;  // sw x10,16(x14)
        dut.fabric.u_rom.u_rom.u_mem.mem[81] = 32'h000d_a823;  // sw x0,16(x27)
        dut.fabric.u_rom.u_rom.u_mem.mem[82] = 32'h3020_0073;  // mret
    end

    // D. 只在下降沿改变激励。前两次 IRQ 走外部输入，后两次由 CPU 编程触发。
    initial begin : stimulus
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

        // 仅对末字 Store 人工阻塞两拍。请求必须保持，不能提前退休。
        while (!(occupied && index == 20)) begin
            @(negedge clk);
        end
        force dut.fabric.u_ram.local_req_ready_o = 1'b0;
        repeat (2) begin
            @(posedge clk);
            if (request !== 1'b0 || write_port !== 1'b0 || retire !== 1'b0 ||
                dut.lsu2bus_req_valid !== 1'b1 || dut.lsu2bus_fast !== 1'b1 ||
                dut.lsu2bus_req_addr !== 32'h1000_7ffc ||
                dut.lsu2bus_req_wdata !== 32'hffff_ff80) begin
                $fatal(1, "blocked store changed");
            end
        end
        @(negedge clk);
        release dut.fabric.u_ram.local_req_ready_o;

        // 第一次 IRQ 在 SW 执行前已有效。MRET 后同一条 SW 只允许写一次。
        while (!(occupied && index == 30)) begin
            @(negedge clk);
        end
        irq = 1'b1;
        @(posedge clk);
        if (trap !== 1'b1 || write_port !== 1'b0 || request !== 1'b0) begin
            $fatal(1, "IRQ failed to suppress store");
        end
        @(negedge clk);
        irq = 1'b0;

        // 第二次 IRQ 在 LW 发起之后到达，必须先写回 x18，再在下一边界陷入。
        while (!(occupied && index == 31 && read_port)) begin
            @(negedge clk);
        end
        @(negedge clk);
        irq = 1'b1;
        @(posedge clk);
        if (retire !== 1'b1 || dut.cpu.wb_addr !== 5'd18 ||
            dut.cpu.wb_data !== 32'hffff_ff80) begin
            $fatal(1, "IRQ interrupted load return");
        end
        @(posedge clk);
        if (trap !== 1'b1 || write_port !== 1'b0) begin
            $fatal(1, "IRQ missing after load");
        end
        @(negedge clk);
        irq = 1'b0;
    end

    // 片内两路 IRQ 必须与前一上升沿采样的电平相同，断言和撤销都要检查。
    reg timer_prev = 1'b0;
    reg uart_prev  = 1'b0;

    always @(posedge clk) begin
        if (dut.cpu_rst_n) begin
            if (dut.timer_irq_q !== timer_prev || dut.uart_irq_q !== uart_prev) begin
                $fatal(1, "peripheral IRQ sample mismatch");
            end
            timer_prev <= dut.irq_timer;
            uart_prev  <= dut.irq_uart;
        end
    end

    // E. 物理访问次数和背压单独计数。复位边界的旧写由末段单独检查。
    integer reads     = 0;
    integer writes    = 0;
    integer slow_ops  = 0;
    integer slow_rsp  = 0;
    integer blocked   = 0;
    integer returns   = 0;
    integer traps     = 0;
    integer mrets     = 0;

    always @(posedge clk) begin
        if (dut.cpu_rst_n) begin
            if (read_port) begin
                reads <= reads + 1;
            end
            if (write_port) begin
                writes <= writes + 1;
            end
            if (slow) begin
                slow_ops <= slow_ops + 1;
            end
            if (response && dut.fabric.slow_rsp_valid) begin
                slow_rsp <= slow_rsp + 1;
            end
            if (dut.lsu2bus_fast && !request) begin
                blocked <= blocked + 1;
            end
            if (dut.cpu.ex_inst.load_done) begin
                returns <= returns + 1;
            end
            if (trap) begin
                traps <= traps + 1;
            end
            if (dut.cpu.trap_return) begin
                mrets <= mrets + 1;
            end
        end
    end

    wire       overlap       = occupied && (index == 6);
    // F. 上一沿发起的每个快速读必须在本沿完成，同一 PC 只能读一次。
    reg        expect_return = 1'b0;
    reg [31:0] load_pc       = 32'd0;

    wire       expect_chain  = expect_return && occupied && (index == 10 || index == 11);
    always @(posedge clk) begin
        if (dut.cpu_rst_n) begin
            if (fast !== (read_port || write_port) || (fast && slow) ||
                (read_port && write_port) || request !== (fast || slow)) begin
                $fatal(1, "LSU routing pc=%h", pc);
            end

            if (fast && (dut.fabric.mst2ahb_htrans !== 2'b00 ||
                         dut.bus2lsu_rsp_err !== 1'b0)) begin
                $fatal(1, "unexpected AHB or error on RAM pc=%h", pc);
            end

            if (write_port && (retire !== 1'b1 || response !== 1'b1 ||
                               dut.cpu.wb_we !== 1'b0 || dut.lsu2bus_req_write !== 1'b1)) begin
                $fatal(1, "store must retire on write pc=%h", pc);
            end

            // 字 6 是 P4.1 的提前读。字 10、11 返回时才允许 P4.2 接续读。
            if (dut.lsu2bus_chain !== expect_chain) begin
                $fatal(1, "qualification mismatch pc=%h", pc);
            end
            if (overlap) begin
                if (read_port !== 1'b1 || retire !== 1'b1 || response !== 1'b0 ||
                    dut.cpu.wb_we !== 1'b1 || dut.cpu.pc_ifid !== 32'd28 ||
                    dut.lsu2bus_req_addr !== 32'h1000_0007 || dut.lsu2bus_req_size !== 0) begin
                    $fatal(1, "bad ID load request pc=%h", pc);
                end
            end else if (expect_chain) begin
                if (read_port !== 1'b1 || dut.cpu.pc_ifid !== pc + 4 ||
                    dut.lsu2bus_req_addr !== (index == 10 ? 32'h1000_000a : 32'h1000_0008) ||
                    dut.lsu2bus_req_size !== (index == 10 ? 3'd1 : 3'd2)) begin
                    $fatal(1, "bad chained read pc=%h", pc);
                end
            end else if (read_port && (retire !== 1'b0 || response !== 1'b0 ||
                                       dut.cpu.wb_we !== 1'b0 || dut.cpu.stall_ex !== 1'b1)) begin
                $fatal(1, "early load completion pc=%h", pc);
            end

            if (expect_return && (pc !== load_pc || retire !== 1'b1 ||
            response !== 1'b1 || request !== expect_chain ||
                                  dut.cpu.wb_we !== 1'b1 || dut.bus2lsu_rsp_err !== 1'b0)) begin
                $fatal(1, "load return mismatch pc=%h expected=%h", pc, load_pc);
            end

            if (slow && (response || retire)) begin
                $fatal(1, "slow access completed early");
            end

            if (occupied && index == 16) begin
                $fatal(1, "wrong-path store reached EX");
            end

            expect_return <= read_port;
            load_pc       <= (overlap || expect_chain) ? dut.cpu.pc_ifid : pc;
        end
    end

    // G. 前 16 条为无外部背压的连续片段。逐拍核对每个 PC，禁止暗藏空拍。
    integer next_word = 0;
    reg     started   = 1'b0;

    always @(posedge clk) begin
        if (dut.cpu_rst_n && (started || occupied) && next_word < 16) begin
            started <= 1'b1;
            if (occupied !== 1'b1 || index !== next_word || trap !== 1'b0) begin
                $fatal(1, "unexpected bubble or PC index=%d expected=%d", index, next_word);
            end

            case (next_word)
                2, 3, 4, 8, 9, 13: begin
                    if (write_port !== 1'b1) begin
                        $fatal(1, "store has extra wait pc=%h", pc);
                    end
                end

                6: begin
                    if (retire !== 1'b1 || read_port !== 1'b1 ||
                        dut.cpu.wb_addr !== 5'd4 || dut.cpu.wb_data !== 32'hffff_ff81) begin
                        $fatal(1, "ADDI must retire with next LBU request");
                    end
                end

                7: begin
                    if (!expect_return || retire !== 1'b1 || read_port !== 1'b0 ||
                        dut.cpu.wb_addr !== 5'd5 || dut.cpu.wb_data !== 32'h0000_0080) begin
                        $fatal(1, "LBU must finish on first EX edge");
                    end
                end

                // 字 10 首沿发读，次沿同时启动 11。字 11 的返回沿继续启动 12。
                10: begin
                    if (!read_port || retire !== expect_return ||
                        (expect_return && (dut.cpu.wb_addr !== 6 || dut.cpu.wb_data !== 32'hffff_ff80))) begin
                        $fatal(1, "LH and next read must share return edge");
                    end
                end

                11, 12: begin
                    if (!expect_return || !retire || read_port !== (index == 11) ||
                        (index == 11 && (dut.cpu.wb_addr !== 7 || dut.cpu.wb_data !== 32'hff80)) ||
                        (index == 12 && (dut.cpu.wb_addr !== 8 || dut.cpu.wb_data !== 32'hff80_0080))) begin
                        $fatal(1, "broken continuous return pc=%h", pc);
                    end
                end

                5, 14: begin
                    if (read_port !== !expect_return) begin
                        $fatal(1, "load must occupy exactly two cycles pc=%h", pc);
                    end
                end

                default: begin
                    if (retire !== 1'b1) begin
                        $fatal(1, "ALU or branch stalled pc=%h", pc);
                    end
                end
            endcase

            if (retire) begin
                next_word <= next_word + 1;
            end
        end
    end

    // H. 先核对陷入沿的三元组，再于下降沿检查实际写入的三个 CSR。
    task check_trap;
        input [31:0] expected_pc;
        input [31:0] expected_cause;
        input [31:0] expected_value;
        begin
            if (dut.cpu.trap_pc !== expected_pc || dut.cpu.trap_cause !== expected_cause ||
                dut.cpu.trap_value !== expected_value || dut.cpu.wb_we !== 1'b0 ||
                request !== 1'b0 || write_port !== 1'b0) begin
                $fatal(1, "trap pc=%h cause=%h value=%h",
                       dut.cpu.trap_pc, dut.cpu.trap_cause, dut.cpu.trap_value);
            end

            @(negedge clk);
            if (dut.cpu.u_csr.mepc_reg !== expected_pc ||
                dut.cpu.u_csr.mcause_reg !== expected_cause ||
                dut.cpu.u_csr.mtval_reg !== expected_value) begin
                $fatal(1, "saved CSR mismatch");
            end
        end
    endtask

    always @(posedge clk) begin
        if (dut.cpu_rst_n && trap) begin
            case (traps)
                0: check_trap(32'd120, 32'h8000_000b, 32'd0);
                1: check_trap(32'd128, 32'h8000_000b, 32'd0);
                2: check_trap(32'd136, 32'd4,         32'h1000_0001);
                3: check_trap(32'd140, 32'd6,         32'h1000_0002);
                4: check_trap(32'd144, 32'd5,         32'h1000_8000);
                5: check_trap(32'd148, 32'd7,         32'h1000_8000);
                6: check_trap(32'd188, 32'h8000_0007, 32'd0);
                7: check_trap(32'd196, 32'h8000_000b, 32'd0);
                default: $fatal(1, "extra trap");
            endcase
        end
    end

    // I. 在最后一次普通指令退休后的下降沿验收。x19 必须保留故障前的值。
    task check_reg;
        input [4:0]  rd;
        input [31:0] expected;
        begin
            if (dut.cpu.u_reg.reg_file[rd] !== expected) begin
                $fatal(1, "x%0d=%h expected=%h", rd, dut.cpu.u_reg.reg_file[rd], expected);
            end
        end
    endtask

    initial begin : finish_test
        wait (dut.cpu_rst_n === 1'b1);
        while (!(occupied && index == 50)) begin
            @(negedge clk);
        end

        check_reg(3,  32'hffff_ff80);
        check_reg(4,  32'hffff_ff81);
        check_reg(5,  32'h0000_0080);
        check_reg(6,  32'hffff_ff80);
        check_reg(7,  32'h0000_ff80);
        check_reg(8,  32'hff80_0080);
        check_reg(10, 32'd1);
        check_reg(12, 32'hffff_ff80);
        check_reg(13, 32'h1000_00b7);
        check_reg(18, 32'hffff_ff80);
        check_reg(19, 32'd77);
        check_reg(20, 32'hffff_ff80);
        check_reg(21, 32'hffff_ff81);

        if (dut.fabric.u_ram.u_ram.u_mem.mem[0] !== 32'hffff_ff80 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[1] !== 32'h8000_0000 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[3] !== 32'hff80_0080 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[5] !== 32'hffff_ff80 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[8191] !== 32'hffff_ff80) begin
            $fatal(1, "RAM signature mismatch");
        end

        if (reads != 10 || writes != 9 || returns != 10 || blocked != 2 ||
            traps != 8 || mrets != 8 || slow_ops != 10 || slow_rsp != 10) begin
            $fatal(1, "R=%0d W=%0d ret=%0d blocked=%0d traps=%0d mret=%0d slow=%0d/%0d",
                   reads, writes, returns, blocked, traps, mrets, slow_ops, slow_rsp);
        end

        // J. 复位在第 50 字 Store 已到物理执行阶段时断言。
        // 沿前 CPU 已复位，旧 fabric 仍可在首个采样沿写一次。随后禁止重写。
        rst_n = 1'b0;
        @(posedge clk);
        if (dut.cpu_rst_n !== 1'b0 || request !== 1'b0 || retire !== 1'b0 ||
            write_port !== 1'b1 || dut.fabric.u_ram.mem_word_addr !== 13'd6) begin
            $fatal(1, "reset boundary mismatch");
        end

        repeat (3) begin
            @(posedge clk);
            if (write_port !== 1'b0 || read_port !== 1'b0 ||
                dut.fabric.u_ram.u_ram.u_mem.mem[6] !== 32'hffff_ff80) begin
                $fatal(1, "RAM access repeated in reset");
            end
        end

        $display("PASS: P22 LSU R=%0d W=%0d blocked=%0d slow=%0d/%0d traps=%0d mret=%0d reset_tail=1",
                 reads, writes, blocked, slow_ops, slow_rsp, traps, mrets);
        $finish;
    end

    initial begin
        repeat (2000) @(posedge clk);
        $fatal(1, "timeout pc=%h traps=%0d", pc, traps);
    end
endmodule
