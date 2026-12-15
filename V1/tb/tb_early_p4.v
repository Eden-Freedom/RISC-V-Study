`timescale 1ns / 1ps

module tb_early_p4;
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

    // B. EX 与物理端口。word_id 是字下标，PC 和访存地址是字节地址。
    wire [31:0] pc         = dut.cpu.pc_idex;
    wire [29:0] word_id    = pc[31:2];
    wire        valid      = dut.cpu.valid_idex;
    wire        trap       = dut.cpu.trap_enter;
    wire        retire     = dut.cpu.consume_ex && !trap;
    wire        early      = dut.cpu.ex_inst.early_load;
    wire        reading    = dut.fabric.u_ram.mem_read;
    wire        writing    = dut.fabric.u_ram.mem_write;
    wire        request    = dut.lsu2bus_req_valid && dut.bus2lsu_req_ready;
    wire        response   = dut.bus2lsu_rsp_valid && dut.lsu2bus_rsp_ready;
    wire [31:0] addr       = dut.lsu2bus_req_addr;
    wire        blocked    = dut.lsu2bus_req_valid && !dut.bus2lsu_req_ready;
    wire        expect_chain = valid && (word_id == 20) && response;
    // C. 独立程序。首字从高到低为 80、01、ab、cd，次字用于识别旧基址。
    initial begin : program_image
        dut.fabric.u_ram.u_ram.u_mem.mem[0] = 32'h8001_abcd;
        dut.fabric.u_ram.u_ram.u_mem.mem[1] = 32'h1122_3344;

        dut.fabric.u_rom.u_rom.u_mem.mem[0]  = 32'h1000_00b7;  // lui x1,0x10000
        dut.fabric.u_rom.u_rom.u_mem.mem[1]  = 32'h1000_0813;  // addi x16,x0,256
        dut.fabric.u_rom.u_rom.u_mem.mem[2]  = 32'h3058_1073;  // csrw mtvec,x16
        dut.fabric.u_rom.u_rom.u_mem.mem[3]  = 32'h8000_0893;  // addi x17,x0,-2048
        dut.fabric.u_rom.u_rom.u_mem.mem[4]  = 32'h3048_9073;  // csrw mie,x17
        dut.fabric.u_rom.u_rom.u_mem.mem[5]  = 32'h3004_6073;  // csrsi mstatus,8
        dut.fabric.u_rom.u_rom.u_mem.mem[6]  = 32'h0090_0193;  // addi x3,x0,9，先写 x3
        dut.fabric.u_rom.u_rom.u_mem.mem[7]  = 32'h0030_8183;  // lb x3,3(x1)，再写 x3
        dut.fabric.u_rom.u_rom.u_mem.mem[8]  = 32'h0011_8213;  // addi x4,x3,1，检查符号扩展和旁路
        dut.fabric.u_rom.u_rom.u_mem.mem[9]  = 32'h0000_a003;  // lw x0,0(x1)，仍须读一次
        dut.fabric.u_rom.u_rom.u_mem.mem[10] = 32'h0070_0293;  // addi x5,x0,7，x0 仍为 0
        dut.fabric.u_rom.u_rom.u_mem.mem[11] = 32'h0020_d303;  // lhu x6,2(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[12] = 32'h0060_a423;  // sw x6,8(x1)，紧邻读后写
        dut.fabric.u_rom.u_rom.u_mem.mem[13] = 32'h0080_a383;  // lw x7,8(x1)，前一沿端口给了 Store
        dut.fabric.u_rom.u_rom.u_mem.mem[14] = 32'h0063_9463;  // bne x7,x6,+8，实际不跳，读下一字
        dut.fabric.u_rom.u_rom.u_mem.mem[15] = 32'h0020_9403;  // lh x8,2(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[16] = 32'h0034_1463;  // bne x8,x3,+8，冷启动纠错
        dut.fabric.u_rom.u_rom.u_mem.mem[17] = 32'h0000_af83;  // 错路 lw x31,0(x1)，禁止物理读
        dut.fabric.u_rom.u_rom.u_mem.mem[18] = 32'h0000_8493;  // addi x9,x1,0，先准备合法旧基址
        dut.fabric.u_rom.u_rom.u_mem.mem[19] = 32'h0044_8493;  // addi x9,x9,4，同沿写新基址
        dut.fabric.u_rom.u_rom.u_mem.mem[20] = 32'h0004_a503;  // lw x10,0(x9)，必须回退并读第二字
        dut.fabric.u_rom.u_rom.u_mem.mem[21] = 32'h0000_a583;  // lw x11,0(x1)，连续读
        dut.fabric.u_rom.u_rom.u_mem.mem[22] = 32'h0160_0613;  // addi x12,x0,22，首次被 IRQ 抢占
        dut.fabric.u_rom.u_rom.u_mem.mem[23] = 32'h0010_c683;  // lbu x13,1(x1)，重放时阻塞请求和返回
        dut.fabric.u_rom.u_rom.u_mem.mem[24] = 32'h00d0_a623;  // sw x13,12(x1)，第二次 IRQ 在这里接收
        dut.fabric.u_rom.u_rom.u_mem.mem[25] = 32'h0010_0713;  // addi x14,x0,1
        dut.fabric.u_rom.u_rom.u_mem.mem[26] = 32'h0010_9783;  // lh x15,1(x1)，错位异常
        dut.fabric.u_rom.u_rom.u_mem.mem[27] = 32'h0010_0913;  // addi x18,x0,1
        dut.fabric.u_rom.u_rom.u_mem.mem[28] = 32'h0000_b983;  // 非法 LOAD funct3=011
        dut.fabric.u_rom.u_rom.u_mem.mem[29] = 32'h0010_0a13;  // addi x20,x0,1
        dut.fabric.u_rom.u_rom.u_mem.mem[30] = 32'h0040_aa83;  // lw x21,4(x1)，注入响应错误
        dut.fabric.u_rom.u_rom.u_mem.mem[31] = 32'h0000_0263;  // beq x0,x0,+4，实际跳且后继一致
        dut.fabric.u_rom.u_rom.u_mem.mem[32] = 32'h0040_ab03;  // lw x22,4(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[33] = 32'h001b_0b93;  // addi x23,x22,1
        dut.fabric.u_rom.u_rom.u_mem.mem[34] = 32'h0000_006f;  // jal x0,0，结束标志

        dut.fabric.u_rom.u_rom.u_mem.mem[64] = 32'h3420_2c73;  // csrr x24,mcause
        dut.fabric.u_rom.u_rom.u_mem.mem[65] = 32'h000c_4a63;  // blt x24,x0,+20，IRQ 原址返回
        dut.fabric.u_rom.u_rom.u_mem.mem[66] = 32'h3410_2cf3;  // csrr x25,mepc
        dut.fabric.u_rom.u_rom.u_mem.mem[67] = 32'h004c_8c93;  // addi x25,x25,4
        dut.fabric.u_rom.u_rom.u_mem.mem[68] = 32'h341c_9073;  // csrw mepc,x25
        dut.fabric.u_rom.u_rom.u_mem.mem[69] = 32'h3020_0073;  // mret
        dut.fabric.u_rom.u_rom.u_mem.mem[70] = 32'h3020_0073;  // mret
    end

    // D. 在下降沿施加刺激，避免与 DUT 的接收沿竞争。
    // 激励和终检并行调用，自动任务使两次调用的 target 相互独立。
    task automatic wait_word;
        input [29:0] target;
        begin
            @(negedge clk);
            while (valid !== 1'b1 || word_id !== target) begin
                @(negedge clk);
            end
        end
    endtask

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

        // 早到 IRQ 在字 22 之前生效，阻止它和 ID 的读。MRET 后重试。
        wait_word(22);
        irq = 1'b1;
        @(negedge clk);
        irq = 1'b0;

        // 请求挡两沿，第一沿仅老 ADDI 退休。第二个 IRQ 从 RAM_HOLD 开始保持。
        wait_word(22);
        force dut.fabric.u_ram.local_req_ready_o = 1'b0;
        @(negedge clk);
        irq = 1'b1;
        @(negedge clk);
        release dut.fabric.u_ram.local_req_ready_o;
        @(posedge clk);
        if (!reading || !request || trap || retire || word_id !== 23) begin
            $fatal(1, "retry missing");
        end

        // 模拟读响应晚到两拍，源端也不得提前出队。IRQ 不能拆开在途请求。
        @(negedge clk);
        force dut.fabric.u_ram.local_rsp_valid_o = 1'b0;
        repeat (2) begin
            @(posedge clk);
            if (retire || trap || request || response || !dut.cpu.stall_ex ||
                word_id !== 23 || dut.cpu.ex_inst.mem_state_q !== 3'd4) begin
                $fatal(1, "response not held");
            end
        end
        @(negedge clk);
        release dut.fabric.u_ram.local_rsp_valid_o;
        @(posedge clk);
        if (!response || !retire || word_id !== 23 || dut.cpu.wb_data !== 32'hab) begin
            $fatal(1, "late LBU failed");
        end
        @(posedge clk);
        if (!trap || word_id !== 24 || writing) begin
            $fatal(1, "late IRQ missed");
        end
        @(negedge clk);
        irq = 1'b0;

        // 正常本地 RAM 不回错。仅本测试模拟一笔出错响应，核对保存的年轻 PC。
        wait_word(30);
        force dut.bus2lsu_rsp_err = 1'b1;
        @(negedge clk);
        release dut.bus2lsu_rsp_err;
    end

    // E. 由程序位置独立推断可提前发起的读，旧操作重试时不重复计入。
    integer starts = 0;
    integer reads  = 0;
    integer writes = 0;
    integer waits  = 0;
    integer traps  = 0;
    integer mrets  = 0;
    integer done   = 0;

    reg expect_early;

    always @(*) begin
        expect_early = 1'b0;
        if (valid) begin
            case (word_id)
                6, 8, 10, 14, 29, 31: expect_early = 1'b1;
                22: expect_early = !irq;
                default: expect_early = 1'b0;
            endcase
        end
    end

    always @(posedge clk) begin : watch_port
        if (dut.cpu_rst_n) begin
            if (early !== expect_early || dut.fabric.u_master.take_lsu ||
                dut.bridge2apb_psel || request !== (reading || writing) ||
                (reading && writing) || (dut.cpu.wb_we && !retire)) begin
                $fatal(1, "qualification pc=%h early=%b", pc, early);
            end
            if (dut.lsu2bus_chain !== expect_chain ||
                (expect_chain && (!reading || !retire || dut.cpu.pc_ifid !== 32'd84))) begin
                $fatal(1, "bad x10 to x11 handoff");
            end
            if (early) begin
                if (!retire || !dut.cpu.ready_idex || !dut.cpu.valid_ifid ||
                    dut.cpu.pc_ifid !== pc + 4 || !dut.lsu2bus_req_valid ||
                    dut.lsu2bus_req_write || response || reading !== (word_id != 22)) begin
                    $fatal(1, "bad launch pc=%h", pc);
                end
                starts <= starts + 1;
                $display("P4 EX=%h ID=%h addr=%h accepted=%b", pc, dut.cpu.pc_ifid, addr, reading);
            end

            if (blocked) begin
                if (addr !== 32'h1000_0001 || dut.lsu2bus_req_size !== 0 ||
                    dut.lsu2bus_req_write || !dut.lsu2bus_fast || trap ||
                    (waits == 0 && (word_id !== 22 || !retire)) ||
                    (waits == 1 && (word_id !== 23 || retire)) || waits > 1) begin
                    $fatal(1, "blocked request changed");
                end
                waits <= waits + 1;
            end


            if (reading) begin
                if (!early && word_id != 13 && word_id != 20 && word_id != 23) begin
                    $fatal(1, "extra read pc=%h", pc);
                end
                if (dut.fabric.u_ram.mem_word_addr !== addr[14:2] ||
                    (word_id == 20 && !expect_chain && addr !== 32'h1000_0004) ||
                    (expect_chain && addr !== 32'h1000_0000)) begin
                    $fatal(1, "wrong physical address");
                end
                reads <= reads + 1;
            end

            if (writing) begin
                if (!retire || !response ||
                    !((word_id == 12 && addr == 32'h1000_0008 && dut.lsu2bus_req_wdata == 32'h8001) ||
                      (word_id == 24 && addr == 32'h1000_000c && dut.lsu2bus_req_wdata == 32'hab))) begin
                    $fatal(1, "wrong store pc=%h", pc);
                end
                writes <= writes + 1;
            end

            if (valid && word_id == 6 && (!dut.cpu.wb_we || dut.cpu.wb_addr !== 3 ||
                                          dut.cpu.wb_data !== 9)) begin
                $fatal(1, "older write lost");
            end
            if (valid && word_id == 7 && dut.cpu.u_reg.reg_file[3] !== 9) begin
                $fatal(1, "WAW order");
            end
            if (valid && word_id == 16 && (!dut.cpu.redirect_ex || reading)) begin
                $fatal(1, "wrong path read");
            end
            if (retire && dut.cpu.trap_return) begin
                mrets <= mrets + 1;
            end
            if (retire && word_id < 34) begin
                done <= done + 1;
            end
        end
    end

    // F. 每笔读都必须与相应 EX 指令和返回配对。受阻时保持到真正响应。
    reg        pending = 1'b0;
    reg [31:0] owner;
    reg [31:0] saved_addr;

    always @(posedge clk) begin
        if (dut.cpu_rst_n) begin
            if (pending) begin
                if (!valid || pc !== owner || request !== expect_chain ||
                    dut.cpu.ex_inst.mem_pc_q !== owner || dut.cpu.ex_inst.mem_addr_q !== saved_addr ||
                    dut.cpu.ex_inst.mem_rd_q !== dut.cpu.instr_idex[11:7] ||
                    dut.cpu.ex_inst.mem_op_q !== dut.cpu.op_idex) begin
                    $fatal(1, "owner mismatch pc=%h", pc);
                end
                if (response) begin
                    if (word_id == 30) begin
                        if (!trap || retire || dut.cpu.wb_we) begin
                            $fatal(1, "failed read committed");
                        end
                    end else if (!retire || !dut.cpu.wb_we ||
                                 dut.cpu.wb_addr !== dut.cpu.instr_idex[11:7]) begin
                        $fatal(1, "return not committed pc=%h", pc);
                    end
                    // 字 20 收到 x10 的返回，同时用字 21 的身份替换记录。
                    pending <= expect_chain;
                    if (expect_chain) begin
                        owner      <= dut.cpu.pc_ifid;
                        saved_addr <= addr;
                    end
                end else if (word_id != 23 || !dut.cpu.stall_ex) begin
                    $fatal(1, "missing response");
                end
            end else if (reading) begin
                pending    <= 1'b1;
                owner      <= early ? dut.cpu.pc_ifid : pc;
                saved_addr <= addr;
            end else if (response && !writing) begin
                $fatal(1, "orphan response");
            end
        end
    end

    // G. 检查陷入沿和 CSR 更新后的值。IRQ 回到未执行的指令，异常跳过一字。
    task check_trap;
        input [31:0] epc;
        input [31:0] cause;
        input [31:0] value;
        begin
            if (dut.cpu.trap_pc !== epc || dut.cpu.trap_cause !== cause ||
                dut.cpu.trap_value !== value || request || dut.cpu.wb_we) begin
                $fatal(1, "trap pc=%h cause=%h value=%h",
                       dut.cpu.trap_pc, dut.cpu.trap_cause, dut.cpu.trap_value);
            end
            $display("P4 trap mepc=%h cause=%h mtval=%h", epc, cause, value);
            @(negedge clk);
            if (dut.cpu.u_csr.mepc_reg !== epc || dut.cpu.u_csr.mcause_reg !== cause ||
                dut.cpu.u_csr.mtval_reg !== value) begin
                $fatal(1, "CSR mismatch");
            end
        end
    endtask

    always @(posedge clk) begin
        if (dut.cpu_rst_n && trap) begin
            traps <= traps + 1;
            case (traps)
                0: check_trap(32'd88,  32'h8000_000b, 32'd0);
                1: check_trap(32'd96,  32'h8000_000b, 32'd0);
                2: check_trap(32'd104, 32'd4, 32'h1000_0001);
                3: check_trap(32'd112, 32'd2, 32'h0000_b983);
                4: check_trap(32'd120, 32'd5, 32'h1000_0004);
                default: $fatal(1, "extra trap");
            endcase
        end
    end

    // H. 检查程序结果，34 个主程序字中跳过 1 字错路和 3 字同步异常。
    task check_reg;
        input [4:0]  rd;
        input [31:0] value;
        begin
            if (dut.cpu.u_reg.reg_file[rd] !== value) begin
                $fatal(1, "x%0d expected=%h got=%h", rd, value, dut.cpu.u_reg.reg_file[rd]);
            end
        end
    endtask

    initial begin : finish_test
        wait (dut.cpu_rst_n === 1'b1);
        wait_word(34);
        check_reg(3,  32'hffff_ff80);
        check_reg(4,  32'hffff_ff81);
        check_reg(5,  32'd7);
        check_reg(6,  32'h0000_8001);
        check_reg(7,  32'h0000_8001);
        check_reg(8,  32'hffff_8001);
        check_reg(10, 32'h1122_3344);
        check_reg(11, 32'h8001_abcd);
        check_reg(12, 32'd22);
        check_reg(13, 32'hab);
        check_reg(15, 32'd0);
        check_reg(19, 32'd0);
        check_reg(21, 32'd0);
        check_reg(22, 32'h1122_3344);
        check_reg(23, 32'h1122_3345);
        check_reg(31, 32'd0);

        if (dut.fabric.u_ram.u_ram.u_mem.mem[2] !== 32'h8001 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[3] !== 32'hab || pending ||
            starts != 7 || reads != 10 || writes != 2 || waits != 2 ||
            traps != 5 || mrets != 5 || done != 30) begin
            $fatal(1, "counts %0d %0d %0d %0d %0d %0d %0d",
                   starts, reads, writes, waits, traps, mrets, done);
        end
        $display("PASS: P4 early starts=%0d R=%0d W=%0d blocked=%0d traps=%0d mret=%0d main=%0d",
                 starts, reads, writes, waits, traps, mrets, done);
        $finish;
    end

    initial begin
        repeat (500) @(posedge clk);
        $fatal(1, "timeout pc=%h", pc);
    end
endmodule
