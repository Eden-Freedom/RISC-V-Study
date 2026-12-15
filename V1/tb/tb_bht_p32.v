`timescale 1ns / 1ps

module tb_bht_p32;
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

    // C. 测试程序。ROM 下标为字，注释中的链接、偏移和目标均为字节。
    initial begin : program_image
        dut.fabric.u_rom.u_rom.u_mem.mem[0]  = 32'h1000_00b7;  // lui x1,0x10000，RAM 基址
        dut.fabric.u_rom.u_rom.u_mem.mem[1]  = 32'h1000_0813;  // addi x16,x0,256
        dut.fabric.u_rom.u_rom.u_mem.mem[2]  = 32'h3058_1073;  // csrw mtvec,x16
        dut.fabric.u_rom.u_rom.u_mem.mem[3]  = 32'h8000_0893;  // addi x17,x0,-2048
        dut.fabric.u_rom.u_rom.u_mem.mem[4]  = 32'h3048_9073;  // csrw mie,x17
        dut.fabric.u_rom.u_rom.u_mem.mem[5]  = 32'h3004_6073;  // csrsi mstatus,8

        // 四轮 BNE 的方向依次为跳、跳、跳、不跳。第 10 字不可退休。
        dut.fabric.u_rom.u_rom.u_mem.mem[6]   = 32'h0040_0113;  // addi x2,x0,4
        dut.fabric.u_rom.u_rom.u_mem.mem[7]   = 32'hfff1_0113;  // addi x2,x2,-1
        dut.fabric.u_rom.u_rom.u_mem.mem[8]   = 32'hfe01_1ee3;  // bne x2,x0,-4
        dut.fabric.u_rom.u_rom.u_mem.mem[9]   = 32'h0000_0463;  // beq x0,x0,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[10]  = 32'h0000_0463;  // 错误路径，不能训练
        dut.fabric.u_rom.u_rom.u_mem.mem[11]  = 32'h0000_1463;  // bne x0,x0,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[12]  = 32'h0f00_006f;  // jal x0,+240

        // 72～75 与 8～11 分别共用表项。第 72 字两方向同地址，必须按条件训练。
        dut.fabric.u_rom.u_rom.u_mem.mem[72]  = 32'h0000_1263;  // bne x0,x0,+4
        dut.fabric.u_rom.u_rom.u_mem.mem[73]  = 32'h0000_1463;  // bne x0,x0,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[74]  = 32'h0000_1463;  // bne x0,x0,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[75]  = 32'h0000_1463;  // bne x0,x0,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[76]  = 32'h0000_0163;  // beq x0,x0,+2，未对齐
        dut.fabric.u_rom.u_rom.u_mem.mem[77]  = 32'h0000_2063;  // B 类保留 funct3
        dut.fabric.u_rom.u_rom.u_mem.mem[78]  = 32'h0000_0463;  // IRQ 返回后重试一次
        dut.fabric.u_rom.u_rom.u_mem.mem[79]  = 32'h0000_a023;  // 错误路径，禁止写 RAM
        dut.fabric.u_rom.u_rom.u_mem.mem[80]  = 32'h0000_006f;  // jal x0,0

        // 读取 mcause。异步中断原地重试，同步异常返回下一条。
        dut.fabric.u_rom.u_rom.u_mem.mem[64] = 32'h3420_2b73;  // csrr x22,mcause
        dut.fabric.u_rom.u_rom.u_mem.mem[65] = 32'h000b_4a63;  // blt x22,x0,+20
        dut.fabric.u_rom.u_rom.u_mem.mem[66] = 32'h3410_2bf3;  // csrr x23,mepc
        dut.fabric.u_rom.u_rom.u_mem.mem[67] = 32'h004b_8b93;  // addi x23,x23,4
        dut.fabric.u_rom.u_rom.u_mem.mem[68] = 32'h341b_9073;  // csrw mepc,x23
        dut.fabric.u_rom.u_rom.u_mem.mem[69] = 32'h3020_0073;  // mret
        dut.fabric.u_rom.u_rom.u_mem.mem[70] = 32'h3020_0073;  // mret
    end

    // D. 独立 Fetch 探针。用模拟训练口制造同址冲突，不改 SoC 的表内容。
    reg         probe_run  = 1'b0;
    reg         grant      = 1'b0;
    reg         response   = 1'b0;
    reg         train      = 1'b0;
    reg         probe_done = 1'b0;
    wire        offer;
    wire [31:0] address;

    fetch probe (
        .clk_i                 (clk),
        .rst_ni                (probe_run),
        .redirect_fetch_i      (1'b0),
        .redirect_addr_fetch_i (32'd0),
        .train_valid_i         (train),
        .train_index_i         (6'd0),
        .train_taken_i         (1'b1),
        .if2bus_req_valid_o    (offer),
        .if2bus_req_addr_o     (address),
        .bus2if_req_ready_i    (grant),
        .bus2if_rsp_valid_i    (response),
        .bus2if_rsp_data_i     (32'h0000_0463),
        .bus2if_rsp_err_i      (1'b0),
        .if2bus_rsp_ready_o    (),
        .clean_response_o      (),
        .valid_fetch_o         (),
        .ready_fetch_i         (1'b1),
        .pc_fetch_o            (),
        .pred_pc_fetch_o       (),
        .instr_fetch_o         (),
        .fault_fetch_o         (),
        .fault_addr_fetch_o    ()
    );

    initial begin : collision
        repeat (3) @(negedge clk);
        probe_run = 1'b1;
        grant     = 1'b1;
        repeat (2) @(posedge clk);
        if (offer !== 1'b1 || address !== 0) begin
            $fatal(1, "probe reset request");
        end

        // 沿 N 读 PC=0 的旧 01，模拟 PC=256 训练同一项到 10，顺序请求 4 被挡住。
        @(negedge clk);
        response = 1'b1;
        grant    = 1'b0;
        train    = 1'b1;
        @(posedge clk);
        if (address !== 4 || probe.predict_taken !== 1'b0) begin
            $fatal(1, "same-index bypass");
        end

        @(negedge clk);
        response = 1'b0;
        train    = 1'b0;
        @(posedge clk);
        if (offer !== 1'b1 || address !== 4 || probe.train_state !== 2'b10) begin
            $fatal(1, "blocked prediction changed");
        end

        @(negedge clk);
        grant = 1'b1;
        @(posedge clk);
        if (offer !== 1'b1 || address !== 4) begin
            $fatal(1, "blocked retry lost");
        end

        // 再次复位与训练相撞，沿后全表必须恢复到 01。
        @(negedge clk);
        probe_run = 1'b0;
        train     = 1'b1;
        @(negedge clk);
        train = 1'b0;
        if (probe.bht_high_q !== 64'd0 || probe.bht_low_q !== {64{1'b1}}) begin
            $fatal(1, "reset did not win");
        end
        probe_done = 1'b1;
    end

    // E. 只在下降沿改变启动与 IRQ。抢占第 78 字第一次执行，MRET 后不得重复训练。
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

        while (!(dut.cpu.valid_idex && index == 78)) begin
            @(negedge clk);
        end
        irq = 1'b1;
        @(negedge clk);
        irq = 1'b0;
    end

    // F. 每次期望训练使用固定程序的字编号、真值、旧状态、新状态及预测字节地址。
    // 两个参考向量由本记分进程独占。上升沿检查非阻塞更新前的整张表。
    reg [63:0] expected_high = 64'd0;
    reg [63:0] expected_low  = {64{1'b1}};
    integer    updates       = 0;
    integer    traps         = 0;
    integer    returns       = 0;

    task check_update;
        input [29:0] word_id;
        input        taken;
        input [1:0]  before_state;
        input [1:0]  after_state;
        input [31:0] prediction;
        reg   [5:0]  slot;
        begin
            slot = word_id[5:0];
            if (pc !== {word_id, 2'b00} || dut.cpu.taken_ex !== taken ||
                dut.cpu.fetch_inst.train_index !== slot ||
                dut.cpu.fetch_inst.train_state !== before_state ||
                dut.cpu.pred_pc_idex !== prediction) begin
                $fatal(1, "update=%0d pc=%h pred=%h", updates, pc, dut.cpu.pred_pc_idex);
            end
            expected_high[slot] = after_state[1];
            expected_low[slot]  = after_state[0];
            $display("P32 word=%0d slot=%0d taken=%b state=%b->%b pred=%h",
                     word_id, slot, taken, before_state, after_state, prediction);
            updates = updates + 1;
        end
    endtask

    // G. 陷入时同步检查原始 PC、原因、附加值及禁止训练条件。
    task check_trap;
        input [31:0] epc;
        input [31:0] cause;
        input [31:0] value;
        begin
            if (dut.cpu.trap_pc !== epc || dut.cpu.trap_cause !== cause ||
                dut.cpu.trap_value !== value || dut.cpu.train_branch !== 1'b0 ||
                dut.cpu.wb_we !== 1'b0) begin
                $fatal(1, "trap=%0d pc=%h cause=%h", traps, pc, dut.cpu.trap_cause);
            end
            traps = traps + 1;
        end
    endtask

    // H. 退休、异常及返回的检查顺序。无访存程序的任何 LSU 请求都是错误。
    always @(posedge clk) begin : scoreboard
        if (dut.cpu_rst_n) begin
            if (dut.cpu.fetch_inst.bht_high_q !== expected_high ||
                dut.cpu.fetch_inst.bht_low_q !== expected_low) begin
                $fatal(1, "table mismatch after update %0d", updates);
            end
            if (dut.lsu2bus_req_valid !== 1'b0 || dut.fabric.u_ram.mem_write !== 1'b0) begin
                $fatal(1, "unexpected memory operation");
            end
            if (dut.cpu.train_branch !== (retire && (dut.cpu.instr_idex[6:0] == 7'b1100011))) begin
                $fatal(1, "bad training qualifier pc=%h", pc);
            end

            if (dut.cpu.train_branch) begin
                case (updates)
                    0:  check_update(8,  1, 2'b01, 2'b10, 36);
                    1:  check_update(8,  1, 2'b10, 2'b11, 28);
                    2:  check_update(8,  1, 2'b11, 2'b11, 28);
                    3:  check_update(8,  0, 2'b11, 2'b10, 28);
                    4:  check_update(9,  1, 2'b01, 2'b10, 40);
                    5:  check_update(11, 0, 2'b01, 2'b00, 48);
                    6:  check_update(72, 0, 2'b10, 2'b01, 292);
                    7:  check_update(73, 0, 2'b10, 2'b01, 300);
                    8:  check_update(74, 0, 2'b01, 2'b00, 300);
                    9:  check_update(75, 0, 2'b00, 2'b00, 304);
                    10: check_update(65, 0, 2'b01, 2'b00, 264);
                    11: check_update(65, 0, 2'b00, 2'b00, 264);
                    12: check_update(65, 1, 2'b00, 2'b01, 264);
                    13: check_update(78, 1, 2'b01, 2'b10, 316);
                    default: $fatal(1, "extra training");
                endcase
            end

            if (trap) begin
                case (traps)
                    0: check_trap(304, 0, 306);
                    1: check_trap(308, 2, 32'h0000_2063);
                    2: check_trap(312, 32'h8000_000b, 0);
                    default: $fatal(1, "extra trap");
                endcase
            end

            if (retire && dut.cpu.trap_return) begin
                if (dut.cpu.redirect_ex !== 1'b1 ||
                    dut.cpu.redirect_addr_ex !== ((returns == 0) ? 32'd308 : 32'd312)) begin
                    $fatal(1, "MRET mismatch");
                end
                returns = returns + 1;
            end

            if (retire && index == 80) begin
                if (!probe_done || updates != 14 || traps != 3 || returns != 3 ||
                    dut.cpu.u_reg.reg_file[2] !== 0) begin
                    $fatal(1, "coverage incomplete");
                end
                $display("PASS: P32 BHT updates=%0d traps=%0d mret=%0d collision=1 reset=1",
                         updates, traps, returns);
                $finish;
            end
        end
    end

    // I. 启动、分支重放或返回出现死锁时终止仿真。
    initial begin : watchdog
        repeat (2000) @(posedge clk);
        $fatal(1, "timeout pc=%h updates=%0d", pc, updates);
    end
endmodule
