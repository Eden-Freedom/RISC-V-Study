`timescale 1ns / 1ps

module tb_trap_v2;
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

    // C. 主程序从字 0 开始，字 64 起为真实处理程序。地址单位为字节。
    reg [31:0] code [0:70];

    task put;
        input integer index;
        input [31:0] opcode;
        begin
            code[index] = opcode;
            dut.fabric.u_rom.u_rom.u_mem.mem[index] = opcode;
        end
    endtask

    initial begin : program_image
        put( 0, 32'h1000_00b7);  // lui x1,0x10000，数据 RAM
        put( 1, 32'h1000_0113);  // addi x2,x0,256
        put( 2, 32'h3051_1073);  // csrw mtvec,x2
        put( 3, 32'h8000_0193);  // addi x3,x0,-2048
        put( 4, 32'h3041_9073);  // csrw mie,x3，MEIE=1
        put( 5, 32'h3004_6073);  // csrsi mstatus,8
        put( 6, 32'h05a0_0213);  // addi x4,x0,90
        put( 7, 32'h3402_1073);  // csrw mscratch,x4
        put( 8, 32'h0550_0293);  // addi x5,x0,85，非法操作不得覆盖
        put( 9, 32'h7c00_22f3);  // csrrs x5,0x7c0,x0，未实现读
        put(10, 32'h7c02_1073);  // csrrw x0,0x7c0,x4，禁止写，rd=x0
        put(11, 32'hc000_d2f3);  // csrrwi x5,0xc00,1，未实现的只读地址
        put(12, 32'h7c00_72f3);  // csrrci x5,0x7c0,0，零掩码仍读
        put(13, 32'h3441_9073);  // csrw mip,x3，电平输入不能软件置位
        put(14, 32'h3440_2373);  // csrr x6,mip
        put(15, 32'h3400_23f3);  // csrr x7,mscratch
        put(16, 32'h0650_0413);  // addi x8,x0,101
        put(17, 32'h0070_0493);  // addi x9,x0,7

        put(18, 32'h0294_4533);  // div x10,x8,x9，商 14
        put(19, 32'h00a0_a023);  // sw x10,0(x1)
        put(20, 32'h0284_45b3);  // div x11,x8,x8，商 1
        put(21, 32'h00b0_a223);  // sw x11,4(x1)
        put(22, 32'h0291_c633);  // div x12,x3,x9，商 -292
        put(23, 32'h00c0_a423);  // sw x12,8(x1)
        put(24, 32'h00a5_86b3);  // add x13,x11,x10
        put(25, 32'h0000_006f);  // jal x0,0，终止哨兵

        put(64, 32'h3420_2b73);  // csrr x22,mcause
        put(65, 32'h000b_4a63);  // blt x22,x0,+20，异步中断直接返回
        put(66, 32'h3410_2bf3);  // csrr x23,mepc
        put(67, 32'h004b_8b93);  // addi x23,x23,4，同步异常跳过故障字
        put(68, 32'h341b_9073);  // csrw mepc,x23
        put(69, 32'h3020_0073);  // mret
        put(70, 32'h3020_0073);  // mret
    end

    // D. 只在下降沿改变外部中断。三次分别在进入迭代、已迭代 16 次和返回沿前触发。
    integer injections = 0;

    initial begin : inject_irq
        wait (dut.cpu_rst_n === 1'b1);
        repeat (3) begin
            @(negedge clk);
            while (div_req !== 1'b1) begin
                @(negedge clk);
            end
            @(negedge clk);
            case (injections)
                0: begin
                    if (dut.cpu.u_div.state_q !== 2'b01 || dut.cpu.u_div.count_q !== 0) begin
                        $fatal(1, "missed DIV start");
                    end
                end
                1: begin
                    while (dut.cpu.u_div.state_q !== 2'b01 || dut.cpu.u_div.count_q !== 16) begin
                        @(negedge clk);
                    end
                end
                2: begin
                    while (div_rsp !== 1'b1) begin
                        @(negedge clk);
                    end
                end
            endcase
            $display("V2 inject pc=%h state=%b count=%0d", pc, dut.cpu.u_div.state_q, dut.cpu.u_div.count_q);
            irq = 1'b1;
            injections = injections + 1;
            @(posedge clk);
            while (trap !== 1'b1) begin
                @(posedge clk);
            end
            @(negedge clk);
            irq = 1'b0;
        end
    end

    // E. 逐沿检查 DIV 归属与 Store 的物理副作用。中断到达后仍须完成旧除法。
    integer requests = 0;
    integer replies  = 0;
    integer stores   = 0;
    integer mrets    = 0;
    reg     pending  = 1'b0;
    reg [31:0] owner;

    always @(posedge clk) begin
        if (dut.cpu_rst_n) begin
            if (!retire && (wr || dut.cpu.csr_wr_en || store || dut.cpu.trap_return)) begin
                $fatal(1, "side effect without retirement pc=%h", pc);
            end
            if (div_req) begin
                if (pending || irq || trap || retire || pc !== 72 + 8 * requests) begin
                    $fatal(1, "DIV issue pc=%h", pc);
                end
                pending  <= 1'b1;
                owner    <= pc;
                requests <= requests + 1;
            end
            if (pending && (valid !== 1'b1 || pc !== owner || trap || retire !== div_rsp)) begin
                $fatal(1, "DIV interrupted pc=%h", pc);
            end
            if (div_rsp) begin
                if (!pending || irq !== 1'b1 || !wr || !retire) begin
                    $fatal(1, "bad DIV return pc=%h", pc);
                end
                pending <= 1'b0;
                replies <= replies + 1;
            end
            if (dut.cpu.trap_return) begin
                mrets <= mrets + 1;
            end
            if (dut.lsu2bus_req_valid !== store || dut.fabric.u_ram.mem_read !== 1'b0) begin
                $fatal(1, "unexpected memory transaction");
            end
            if (store) begin
                if (pc !== 76 + 8 * stores || mrets != 5 + stores || irq ||
                    dut.fabric.u_ram.mem_word_addr !== stores ||
                    dut.fabric.u_ram.mem_strobe !== 4'hf || !dut.bus2lsu_req_ready) begin
                    $fatal(1, "unmatched store pc=%h", pc);
                end
                stores <= stores + 1;
            end
        end
    end

    // F. 每次只取下一个架构事件。空泡和长操作等待不推进参考程序。
    task next_event;
        input integer index;
        begin
            @(posedge clk);
            while (!retire && !trap) begin
                @(posedge clk);
            end
            if (valid !== 1'b1 || pc !== index * 4 || inst !== code[index]) begin
                $fatal(1, "expected index=%0d got pc=%h inst=%h", index, pc, inst);
            end
        end
    endtask

    task step;
        input integer index;
        input [4:0]  target;
        input [31:0] answer;
        reg          csr_write;
        begin
            next_event(index);
            csr_write = (index == 2 || index == 4 || index == 5 ||
                         index == 7 || index == 13 || index == 68);
            if (retire !== 1'b1 || trap || dut.cpu.csr_wr_en !== csr_write ||
                dut.cpu.trap_return !== (index == 69 || index == 70)) begin
                $fatal(1, "unexpected control pc=%h", pc);
            end
            if (target != 0) begin
                if (wr !== 1'b1 || rd !== target || value !== answer) begin
                    $fatal(1, "pc=%h expected x%0d=%h got x%0d=%h", pc, target, answer, rd, value);
                end
            end else if (wr !== 1'b0) begin
                $fatal(1, "unwanted write pc=%h", pc);
            end
            @(negedge clk);
            if (target != 0 && dut.cpu.u_reg.reg_file[target] !== answer) begin
                $fatal(1, "register check x%0d", target);
            end
        end
    endtask

    // G. 进入沿与下一个下降沿分开查。MRET 后由下一次 step 再核对恢复 PC。
    integer faults = 0;
    integer irqs   = 0;

    task handle;
        input integer index;
        input         asynchronous;
        reg [31:0]    epc;
        reg [31:0]    cause;
        reg [31:0]    tval;
        begin
            epc   = index * 4;
            cause = asynchronous ? 32'h8000_000b : 32'd2;
            tval  = asynchronous ? 32'd0 : code[index];
            next_event(index);
            if (trap !== 1'b1 || retire || dut.cpu.trap_pc !== epc ||
                dut.cpu.trap_cause !== cause || dut.cpu.trap_value !== tval ||
                dut.cpu.csr_rd_en || dut.cpu.csr_wr_en || wr || div_req ||
                dut.lsu2bus_req_valid || dut.cpu.redirect_addr_ex !== 256) begin
                $fatal(1, "trap mismatch pc=%h", pc);
            end
            $display("V2 trap mepc=%h cause=%h mtval=%h", epc, cause, tval);
            @(negedge clk);
            if (dut.cpu.u_csr.mepc_reg !== epc || dut.cpu.u_csr.mcause_reg !== cause ||
                dut.cpu.u_csr.mtval_reg !== tval || dut.cpu.u_csr.mstatus_reg[3] !== 1'b0 ||
                dut.cpu.u_csr.mstatus_reg[7] !== 1'b1 || dut.cpu.u_csr.mscratch_reg !== 90 ||
                dut.cpu.u_reg.reg_file[5] !== 85) begin
                $fatal(1, "wrong CSR state");
            end
            step(64, 22, cause);
            step(65,  0, 0);
            if (asynchronous) begin
                step(70, 0, 0);
                irqs = irqs + 1;
            end else begin
                step(66, 23, epc);
                step(67, 23, epc + 4);
                step(68,  0, 0);
                step(69,  0, 0);
                faults = faults + 1;
            end
            if (dut.cpu.u_csr.mstatus_reg[3] !== 1'b1 || dut.cpu.u_csr.mstatus_reg[7] !== 1'b1) begin
                $fatal(1, "MRET did not restore interrupt enable");
            end
        end
    endtask

    // H. 按程序顺序列出全部事件。每次被 IRQ 抢占的写必须在返回后重试一次。
    initial begin : scoreboard
        wait (dut.cpu_rst_n === 1'b1);
        step( 0, 1, 32'h1000_0000);
        step( 1, 2, 256);
        step( 2, 0, 0);
        step( 3, 3, 32'hffff_f800);
        step( 4, 0, 0);
        step( 5, 0, 0);
        step( 6, 4, 90);
        step( 7, 0, 0);
        step( 8, 5, 85);
        handle( 9, 1'b0);
        handle(10, 1'b0);
        handle(11, 1'b0);
        handle(12, 1'b0);
        step(13, 0, 0);
        step(14, 6, 0);
        step(15, 7, 90);
        step(16, 8, 101);
        step(17, 9, 7);

        step(18, 10, 14);
        handle(19, 1'b1);
        step(19, 0, 0);
        step(20, 11, 1);
        handle(21, 1'b1);
        step(21, 0, 0);
        step(22, 12, 32'hffff_fedc);
        handle(23, 1'b1);
        step(23, 0, 0);
        step(24, 13, 15);

        if (faults != 4 || irqs != 3 || injections != 3 || mrets != 7 ||
            pending || requests != 3 || replies != 3 || stores != 3 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[0] !== 14 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[1] !== 1 ||
            dut.fabric.u_ram.u_ram.u_mem.mem[2] !== 32'hffff_fedc) begin
            $fatal(1, "final counts or RAM");
        end
        $display("PASS: V2 trap illegal=%0d irq=%0d div=%0d mret=%0d stores=%0d",
                 faults, irqs, replies, mrets, stores);
        $finish;
    end
endmodule
