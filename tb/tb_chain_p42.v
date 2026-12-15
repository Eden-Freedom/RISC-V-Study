`timescale 1ns / 1ps

module tb_chain_p42;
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
    wire        chain      = dut.lsu2bus_chain;
    wire        accepted   = dut.fabric.chain_fire;
    wire        held       = dut.cpu.if_id_inst.held_q;
    wire [2:0]  state      = dut.cpu.ex_inst.mem_state_q;
    wire [31:0] wb         = dut.cpu.wb_data;

    // C. 以字为下标装入程序和数据。字 64 起是区分 IRQ 与同步异常的处理程序。
    initial begin : program_image
        dut.fabric.u_ram.u_ram.u_mem.mem[0] = 32'h8001_abcd;
        dut.fabric.u_ram.u_ram.u_mem.mem[1] = 32'h1000_0008;
        dut.fabric.u_ram.u_ram.u_mem.mem[2] = 32'h1234_5678;
        dut.fabric.u_ram.u_ram.u_mem.mem[3] = 32'h5566_7788;
        dut.fabric.u_ram.u_ram.u_mem.mem[4] = 32'd0;

        dut.fabric.u_rom.u_rom.u_mem.mem[0]  = 32'h1000_00b7;  // lui x1,0x10000
        dut.fabric.u_rom.u_rom.u_mem.mem[1]  = 32'h1000_0813;  // addi x16,x0,256
        dut.fabric.u_rom.u_rom.u_mem.mem[2]  = 32'h3058_1073;  // csrw mtvec,x16
        dut.fabric.u_rom.u_rom.u_mem.mem[3]  = 32'h8000_0893;  // addi x17,x0,-2048
        dut.fabric.u_rom.u_rom.u_mem.mem[4]  = 32'h3048_9073;  // csrw mie,x17
        dut.fabric.u_rom.u_rom.u_mem.mem[5]  = 32'h3004_6073;  // csrsi mstatus,8
        dut.fabric.u_rom.u_rom.u_mem.mem[6]  = 32'h0000_8493;  // addi x9,x1,0，旧基址也有效
        dut.fabric.u_rom.u_rom.u_mem.mem[7]  = 32'h0000_a103;  // lw x2,0(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[8]  = 32'h0030_8183;  // lb x3,3(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[9]  = 32'h0010_c183;  // lbu x3,1(x1)，连续写 x3
        dut.fabric.u_rom.u_rom.u_mem.mem[10] = 32'h0020_9003;  // lh x0,2(x1)，读仍须执行
        dut.fabric.u_rom.u_rom.u_mem.mem[11] = 32'h0020_d203;  // lhu x4,2(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[12] = 32'h0040_a483;  // lw x9,4(x1)，加载新的基址
        dut.fabric.u_rom.u_rom.u_mem.mem[13] = 32'h0004_a283;  // lw x5,0(x9)，依赖 x9，回退
        dut.fabric.u_rom.u_rom.u_mem.mem[14] = 32'h00c0_a303;  // lw x6,12(x1)，从暂存项接续
        dut.fabric.u_rom.u_rom.u_mem.mem[15] = 32'h0060_a823;  // sw x6,16(x1)，本程序唯一写
        dut.fabric.u_rom.u_rom.u_mem.mem[16] = 32'h0100_a383;  // lw x7,16(x1)，延迟旧响应
        dut.fabric.u_rom.u_rom.u_mem.mem[17] = 32'h0000_a403;  // lw x8,0(x1)，申请时阻塞，返回前拉高 IRQ
        dut.fabric.u_rom.u_rom.u_mem.mem[18] = 32'h0040_a503;  // lw x10,4(x1)，MRET 后重试
        dut.fabric.u_rom.u_rom.u_mem.mem[19] = 32'h0080_a583;  // lw x11,8(x1)，注入响应错误
        dut.fabric.u_rom.u_rom.u_mem.mem[20] = 32'h00c0_a603;  // lw x12,12(x1)，故障沿禁止发出
        dut.fabric.u_rom.u_rom.u_mem.mem[21] = 32'h0100_a683;  // lw x13,16(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[22] = 32'h0010_9703;  // lh x14,1(x1)，未对齐不可接续
        dut.fabric.u_rom.u_rom.u_mem.mem[23] = 32'h00c0_a703;  // lw x14,12(x1)
        dut.fabric.u_rom.u_rom.u_mem.mem[24] = 32'h0000_a783;  // lw x15,0(x1)，返回前复位
        dut.fabric.u_rom.u_rom.u_mem.mem[25] = 32'h0000_a023;  // sw x0,0(x1)，复位应阻止写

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

        // 字 16 第一次到达 EX 时正常起读。接着从 RAM 响应源阻塞两拍。
        wait_word(16);
        @(negedge clk);
        force dut.fabric.u_ram.local_rsp_valid_o = 1'b0;
        repeat (2) begin
            @(posedge clk);
            if (word_id !== 16 || response || retire || request || chain ||
                dut.lsu2bus_req_valid || state !== 4 || !dut.cpu.stall_ex ||
                dut.fabric.u_ram.mem_rdata !== 32'h5566_7788) begin
                $fatal(1, "old response changed");
            end
        end

        // 沿 N 旧读退休，年轻请求遇背压。沿 N+1 仍不接受，N+2 再放行。
        @(negedge clk);
        release dut.fabric.u_ram.local_rsp_valid_o;
        force dut.fabric.u_ram.local_req_ready_o = 1'b0;
        @(posedge clk);
        if (!chain || !blocked || !retire || !response || wb !== 32'h5566_7788) begin
            $fatal(1, "blocked successor lost old return");
        end
        @(negedge clk);
        irq = 1'b1;
        @(posedge clk);
        if (word_id !== 17 || state !== 5 || !blocked || response || retire || trap) begin
            $fatal(1, "RAM_HOLD lost");
        end
        @(negedge clk);
        release dut.fabric.u_ram.local_req_ready_o;
        @(posedge clk);
        if (word_id !== 17 || !reading || addr !== 32'h1000_0000 || retire || trap) begin
            $fatal(1, "retry missing");
        end

        // 字 17 必须完成。已使能 IRQ 阻止接续字 18，从下一条的 PC 返回。
        @(posedge clk);
        if (!retire || !response || chain || request || wb !== 32'h8001_abcd) begin
            $fatal(1, "IRQ starvation");
        end
        @(posedge clk);
        if (!trap || word_id !== 18) begin
            $fatal(1, "IRQ boundary");
        end
        @(negedge clk);
        irq = 1'b0;

        // 正常本地 RAM 不回错。这里只给字 19 注入读错误，字 20 必须等 MRET。
        wait_word(19);
        force dut.bus2lsu_rsp_err = 1'b1;
        @(posedge clk);
        if (!trap || !response || retire || chain || request || dut.cpu.wb_we) begin
            $fatal(1, "error did not kill successor");
        end
        @(negedge clk);
        release dut.bus2lsu_rsp_err;
    end

    // E. 按固定程序给出物理读序列。每次只替换一笔所有者，返回前不得覆盖。
    integer reads     = 0;
    integer returns   = 0;
    integer writes    = 0;
    integer joins     = 0;
    integer from_hold = 0;
    integer waits     = 0;
    integer traps     = 0;
    integer mrets     = 0;

    reg        pending = 1'b0;
    reg [29:0] owner;
    reg [31:0] saved_addr;
    reg        expect_offer;

    // 第 15 和 22 字分别是 Store 和未对齐 Load，两者不计物理读。
    function [29:0] read_word;
        input integer n;
        begin
            if (n < 8) begin
                read_word = n + 7;
            end else if (n < 14) begin
                read_word = n + 8;
            end else begin
                read_word = n + 9;
            end
        end
    endfunction

    function [31:0] read_address;
        input [29:0] index;
        begin
            case (index)
                7, 17, 24:  read_address = 32'h1000_0000;
                8:          read_address = 32'h1000_0003;
                9:          read_address = 32'h1000_0001;
                10, 11:     read_address = 32'h1000_0002;
                12, 18:     read_address = 32'h1000_0004;
                13, 19:     read_address = 32'h1000_0008;
                14, 20, 23: read_address = 32'h1000_000c;
                16, 21:     read_address = 32'h1000_0010;
                default:    read_address = 32'hffff_ffff;
            endcase
        end
    endfunction

    function [31:0] read_value;
        input [29:0] index;
        begin
            case (index)
                7, 17:      read_value = 32'h8001_abcd;
                8:          read_value = 32'hffff_ff80;
                9:          read_value = 32'h0000_00ab;
                10:         read_value = 32'hffff_8001;
                11:         read_value = 32'h0000_8001;
                12, 18:     read_value = 32'h1000_0008;
                13:         read_value = 32'h1234_5678;
                14, 16, 20,
                21, 23:     read_value = 32'h5566_7788;
                default:    read_value = 32'hffff_ffff;
            endcase
        end
    endfunction

    // 是否可以接续来自参考序列。字 16 只呈现，字 17 在 IRQ 前必须停链。
    always @(*) begin
        expect_offer = 1'b0;
        if (pending && response) begin
            case (owner)
                7, 8, 9, 10, 11, 13, 16, 18, 20, 23: expect_offer = 1'b1;
                default: expect_offer = 1'b0;
            endcase
        end
    end


    // F. 上升沿先检查旧项，再按真实读使能装入下一项。
    wire [29:0] launch_word = (early || chain) ? dut.cpu.pc_ifid[31:2] : word_id;

    always @(posedge clk) begin : monitor
        if (dut.cpu_rst_n) begin
            if (dut.fabric.u_master.take_lsu || dut.bridge2apb_psel ||
                request !== (reading || writing) || (reading && writing) ||
                chain !== expect_offer || accepted !== (chain && reading) ||
                (dut.cpu.wb_we && !retire)) begin
                $fatal(1, "route or chain pc=%h expected=%b got=%b", pc, expect_offer, chain);
            end

            if (blocked) begin
                if (addr !== 32'h1000_0000 || dut.lsu2bus_req_size !== 2 ||
                    dut.lsu2bus_req_write || waits >= 2) begin
                    $fatal(1, "blocked fields changed");
                end
                waits <= waits + 1;
            end

            if (pending) begin
                if (!valid || word_id !== owner || state !== 4 ||
                    dut.cpu.ex_inst.mem_pc_q !== pc || dut.cpu.ex_inst.mem_addr_q !== saved_addr ||
                    dut.fabric.lsu_route_q !== 1 || dut.fabric.u_ram.state_q !== 6) begin
                    $fatal(1, "wrong response owner pc=%h expected=%0d", pc, owner);
                end
                if (response) begin
                    returns <= returns + 1;
                    if (owner != 19 && (!retire || !dut.cpu.wb_we ||
                        dut.cpu.wb_addr !== dut.cpu.instr_idex[11:7] || wb !== read_value(owner))) begin
                        $fatal(1, "data mismatch word=%0d wb=%h", owner, wb);
                    end
                    if (owner == 9 && dut.cpu.u_reg.reg_file[3] !== 32'hffff_ff80) begin
                        $fatal(1, "WAW order");
                    end
                end else if (owner != 16 || reading || retire || trap) begin
                    $fatal(1, "old response missing");
                end
            end else if (response && !writing) begin
                $fatal(1, "unowned response");
            end

            if (chain) begin
                if (!retire || !response || !dut.cpu.ready_idex || !dut.cpu.valid_ifid ||
                    dut.cpu.pc_ifid !== pc + 4 || !dut.lsu2bus_req_valid ||
                    dut.lsu2bus_req_write || reading !== (word_id != 16)) begin
                    $fatal(1, "bad replacement pc=%h", pc);
                end
                $display("P42 old=%0d next=%0d held=%b accepted=%b wb=%h addr=%h",
                         word_id, launch_word, held, accepted, wb, addr);
                if (accepted) begin
                    joins <= joins + 1;
                    if (held) begin
                        from_hold <= from_hold + 1;
                    end
                end
            end

            if (reading) begin
                if (reads >= 16 || launch_word !== read_word(reads) ||
                    addr !== read_address(launch_word) || dut.fabric.u_ram.mem_word_addr !== addr[14:2] ||
                    (pending && !accepted) || (word_id == 13 && !chain && dut.cpu.rs1_data_idex !== addr)) begin
                    $fatal(1, "read sequence n=%0d word=%0d addr=%h", reads, launch_word, addr);
                end
                reads      <= reads + 1;
                pending    <= 1'b1;
                owner      <= launch_word;
                saved_addr <= addr;
            end else if (response) begin
                pending <= 1'b0;
            end

            if (writing) begin
                if (word_id !== 15 || !retire || !response || addr !== 32'h1000_0010 ||
                    dut.lsu2bus_req_wdata !== 32'h5566_7788 || writes != 0) begin
                    $fatal(1, "unexpected store");
                end
                writes <= writes + 1;
            end
            if (dut.cpu.trap_return && retire) begin
                mrets <= mrets + 1;
            end
        end
    end

    // G. 检查陷入沿和下一下降沿的真实 CSR。错误以及 IRQ 均不得发新请求。
    task check_trap;
        input [31:0] epc;
        input [31:0] cause;
        input [31:0] value;
        begin
            if (dut.cpu.trap_pc !== epc || dut.cpu.trap_cause !== cause ||
                dut.cpu.trap_value !== value || dut.lsu2bus_req_valid || request || dut.cpu.wb_we) begin
                $fatal(1, "bad trap pc=%h", pc);
            end
            $display("P42 mepc=%h cause=%h mtval=%h", epc, cause, value);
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
                0: check_trap(32'd72, 32'h8000_000b, 32'd0);
                1: check_trap(32'd76, 32'd5, 32'h1000_0008);
                2: check_trap(32'd88, 32'd4, 32'h1000_0001);
                default: $fatal(1, "unexpected trap");
            endcase
        end
    end

    // H. 字 23 退休后字 24 已有待返回的读。在消费前复位，禁止留下旧事务。
    initial begin : finish_test
        wait (dut.cpu_rst_n === 1'b1);
        wait_word(24);
        if (!pending || owner !== 24 || state !== 4 || dut.cpu.u_reg.reg_file[3] !== 32'hab ||
            dut.cpu.u_reg.reg_file[5] !== 32'h1234_5678 || dut.cpu.u_reg.reg_file[11] !== 0 ||
            dut.cpu.u_reg.reg_file[14] !== 32'h5566_7788 || dut.cpu.u_reg.reg_file[15] !== 0 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[4] !== 32'h5566_7788) begin
            $fatal(1, "pre-reset signature");
        end
        if (reads != 16 || returns != 15 || joins != 9 || from_hold != 4 ||
            waits != 2 || writes != 1 || traps != 3 || mrets != 3) begin
            $fatal(1, "counts %0d %0d %0d %0d %0d %0d %0d %0d",
                   reads, returns, joins, from_hold, waits, writes, traps, mrets);
        end

        rst_n = 1'b0;
        repeat (4) begin
            @(posedge clk);
            if (retire || response || request || writing || reading) begin
                $fatal(1, "operation during reset");
            end
        end
        @(negedge clk);
        if (state !== 0 || dut.fabric.lsu_route_q !== 0 || dut.fabric.u_ram.state_q !== 0 ||
            dut.cpu.u_reg.reg_file[15] !== 0 || dut.fabric.u_ram.u_ram.u_mem.mem[0] !== 32'h8001_abcd) begin
            $fatal(1, "stale transaction");
        end
        $display("PASS: P42 chain R=%0d rsp=%0d joins=%0d held=%0d blocked=%0d W=%0d traps=%0d mret=%0d reset=1",
                 reads, returns, joins, from_hold, waits, writes, traps, mrets);
        $finish;
    end

    initial begin
        repeat (500) @(posedge clk);
        $fatal(1, "timeout pc=%h", pc);
    end
endmodule
