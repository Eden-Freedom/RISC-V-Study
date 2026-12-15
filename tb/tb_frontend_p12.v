`timescale 1ns/1ps

module tb_frontend_p12;
    // 1. 主时钟与 SoC。短程序只验证 CPU 和存储通路，串行下载另跑 boot。
    reg         clk   = 1'b0;
    reg         rst_n = 1'b0;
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
        .irq_external_i         (1'b0),
        .uart_rx_i              (1'b1),
        .download_en_i          (1'b0),
        .gpio_in_i              (36'd0),
        .gpio_out_o             (gpio_out),
        .gpio_oe_o              (gpio_oe),
        .uart_tx_o              (uart_tx)
    );

    // 2. 构造程序。下标按字编号，退休 PC 需要乘 4。
    // 前 1024 条只读 x0，轮换写 x1..x31；随后清 x4 并连续累加 1024 次。
    integer i;
    reg [4:0] dest;

    initial begin : load_program
        for (i = 0; i < 1024; i = i + 1) begin
            dest = 1 + (i % 31);
            dut.fabric.u_rom.u_rom.u_mem.mem[i] =
                {i[11:0], 5'd0, 3'b000, dest, 7'b0010011};
        end

        dut.fabric.u_rom.u_rom.u_mem.mem[1024] = 32'h0000_0213;  // addi x4,x0,0
        for (i = 1025; i <= 2048; i = i + 1) begin
            dut.fabric.u_rom.u_rom.u_mem.mem[i] = 32'h0012_0213;  // addi x4,x4,1
        end

        // 从 RAM 回读 1024，紧邻使用产生 1025。DIV 与访存都会暂停 EX。
        dut.fabric.u_rom.u_rom.u_mem.mem[2049] = 32'h1000_0137;  // lui  x2,0x10000
        dut.fabric.u_rom.u_rom.u_mem.mem[2050] = 32'h0041_2023;  // sw   x4,0(x2)
        dut.fabric.u_rom.u_rom.u_mem.mem[2051] = 32'h0001_2283;  // lw   x5,0(x2)
        dut.fabric.u_rom.u_rom.u_mem.mem[2052] = 32'h0012_8313;  // addi x6,x5,1
        dut.fabric.u_rom.u_rom.u_mem.mem[2053] = 32'h0253_43b3;  // div  x7,x6,x5

        // BEQ 不跳，BNE 跳过错误路径上的 Store 与 ECALL。
        dut.fabric.u_rom.u_rom.u_mem.mem[2054] = 32'h0003_8463;  // beq  x7,x0,+8
        dut.fabric.u_rom.u_rom.u_mem.mem[2055] = 32'h0003_9663;  // bne  x7,x0,+12
        dut.fabric.u_rom.u_rom.u_mem.mem[2056] = 32'h0001_2023;
        dut.fabric.u_rom.u_rom.u_mem.mem[2057] = 32'h0000_0073;

        // 老 JALR 冲掉年轻 JAL。第一次末字冷启动取顺序地址，也会遇到越界。
        dut.fabric.u_rom.u_rom.u_mem.mem[2058]  = 32'h0001_0437;  // lui  x8,0x10
        dut.fabric.u_rom.u_rom.u_mem.mem[2059]  = 32'hffc4_0413;  // addi x8,x8,-4
        dut.fabric.u_rom.u_rom.u_mem.mem[2060]  = 32'h0004_0067;  // jalr x0,0(x8)
        dut.fabric.u_rom.u_rom.u_mem.mem[2061]  = 32'h7cd0_d06f;  // jal x0,0x10000（绝对目标）
        dut.fabric.u_rom.u_rom.u_mem.mem[2062]  = 32'h0000_0073;
        dut.fabric.u_rom.u_rom.u_mem.mem[16382] = 32'h0000_0393;  // addi x7,x0,0
        dut.fabric.u_rom.u_rom.u_mem.mem[16383] = 32'hfe03_9ee3;  // bne  x7,x0,-4

        // 第二次末字不跳，下一条真正的越界取指必须触发访问异常。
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

    // 3. 独立 Fetch 实例，控制两种背压。仅在测试顶层使用。
    // 先阻塞 PC=4，再重定向两次，验证未接受的旧请求与未消费的旧响应。
    reg         probe_reset_n  = 1'b0;
    reg         probe_redirect = 1'b0;
    reg  [31:0] probe_target   = 32'd0;
    reg         grant          = 1'b0;
    reg         reply          = 1'b0;
    reg         reply_error    = 1'b0;
    reg         can_decode     = 1'b0;
    reg         probe_done     = 1'b0;
    wire        req;
    wire [31:0] addr;
    wire        take_reply;
    wire        decoded;
    wire [31:0] decoded_pc;
    wire        decoded_error;

    fetch probe (
        .clk_i                  (clk),
        .rst_ni                 (probe_reset_n),
        .redirect_fetch_i       (probe_redirect),
        .redirect_addr_fetch_i  (probe_target),
        .train_valid_i          (1'b0),
        .train_index_i          (6'd0),
        .train_taken_i          (1'b0),
        .if2bus_req_valid_o     (req),
        .if2bus_req_addr_o      (addr),
        .bus2if_req_ready_i     (grant),
        .bus2if_rsp_valid_i     (reply),
        .bus2if_rsp_data_i      (32'h0000_0013),
        .bus2if_rsp_err_i       (reply_error),
        .if2bus_rsp_ready_o     (take_reply),
        .clean_response_o       (),
        .valid_fetch_o          (decoded),
        .ready_fetch_i          (can_decode),
        .pc_fetch_o             (decoded_pc),
        .pred_pc_fetch_o        (),
        .instr_fetch_o          (),
        .fault_fetch_o          (decoded_error),
        .fault_addr_fetch_o     ()
    );

    initial begin : blocked_redirects
        repeat (4) @(negedge clk);
        probe_reset_n = 1'b1;
        grant         = 1'b1;
        @(negedge clk);
        @(posedge clk);
        if (req !== 1'b1 || addr !== 32'd0) begin
            $fatal(1, "probe missing first request");
        end

        // PC=0 的错误响应被阻塞，PC=4 尚未被接受。第一次转向 0x80。
        @(negedge clk);
        grant          = 1'b0;
        reply          = 1'b1;
        reply_error    = 1'b1;
        probe_redirect = 1'b1;
        probe_target   = 32'h80;
        @(posedge clk);
        if (req !== 1'b1 || addr !== 32'd4 || decoded !== 1'b0 ||
            take_reply !== 1'b0) begin
            $fatal(1, "probe redirect collision");
        end

        // 仍然不给请求许可，第二次转向 0x100。旧响应现在应主动排空。
        @(negedge clk);
        probe_target = 32'h100;
        @(posedge clk);
        if (req !== 1'b1 || addr !== 32'd4 || take_reply !== 1'b1 ||
            decoded !== 1'b0 || decoded_error !== 1'b0) begin
            $fatal(1, "probe failed to drain first stale fault");
        end

        @(negedge clk);
        probe_redirect = 1'b0;
        reply          = 1'b0;
        grant          = 1'b1;
        @(posedge clk);
        if (req !== 1'b1 || addr !== 32'd4) begin
            $fatal(1, "probe changed a blocked request");
        end

        // 接受最新目标的同一沿，PC=4 的错误响应也必须被丢弃。
        @(negedge clk);
        reply = 1'b1;
        @(posedge clk);
        if (req !== 1'b1 || addr !== 32'h100 || take_reply !== 1'b1 ||
            decoded !== 1'b0 || decoded_error !== 1'b0) begin
            $fatal(1, "probe stale request or target lost");
        end

        @(negedge clk);
        grant       = 1'b0;
        reply_error = 1'b0;
        can_decode  = 1'b1;
        @(posedge clk);
        if (decoded !== 1'b1 || decoded_pc !== 32'h100 ||
            decoded_error !== 1'b0 || take_reply !== 1'b1) begin
            $fatal(1, "probe target pairing");
        end

        @(negedge clk);
        reply         = 1'b0;
        probe_reset_n = 1'b0;
        probe_done    = 1'b1;
    end

    // 4. 只看实际握手和正常退休。每个寄存器在一个检查进程内更新。
    wire        request = dut.if2bus_req_valid && dut.bus2if_req_ready;
    wire        retire  = dut.cpu.consume_ex && !dut.cpu.trap_enter;
    wire [31:0] pc      = dut.cpu.pc_idex;

    integer cycles       = 0;
    integer first_req    = -1;
    integer first_retire = -1;
    integer retired      = 0;
    integer next_word    = 0;
    integer ram_writes   = 0;
    integer end_visits   = 0;
    integer held_cycles  = 0;
    integer div_cycles   = 0;
    integer fault_drops  = 0;

    task check_write;
        input [ 4:0] expected_rd;
        input [31:0] expected_value;
        begin
            if (dut.cpu.wb_we !== 1'b1 || dut.cpu.wb_addr !== expected_rd ||
                dut.cpu.wb_data !== expected_value) begin
                $fatal(1, "writeback pc=%h rd=%d data=%h",
                       pc, dut.cpu.wb_addr, dut.cpu.wb_data);
            end
        end
    endtask

    // 5. 监视器在上升沿用阻塞赋值顺序检查沿前值，不驱动 DUT。
    always @(posedge clk) begin : scoreboard
        if (dut.cpu_rst_n) begin
            cycles = cycles + 1;

            if (request && first_req < 0) begin
                if (dut.if2bus_req_addr !== 32'd0) begin
                    $fatal(1, "first PC");
                end
                first_req = cycles;
            end

            if (dut.cpu.if_id_inst.held_q) begin
                held_cycles = held_cycles + 1;
            end

            if (dut.cpu.stall_ex && pc == 4 * 2053) begin
                div_cycles = div_cycles + 1;
            end

            // JALR 纠错沿仍允许年轻 JAL 发出越界请求，标签必须在返回沿屏蔽它。
            if (retire && pc == 4 * 2060) begin
                if (dut.cpu.redirect_ex !== 1'b1 || request !== 1'b1 ||
                    dut.if2bus_req_addr !== 32'h0001_0000) begin
                    $fatal(1, "missing speculative fault request");
                end
            end

            // 第一次越界来自年轻 JAL，打上丢弃标签。另一次来自末字的冷启动。
            if (dut.bus2if_rsp_valid && dut.bus2if_rsp_err && end_visits == 0) begin
                if (dut.if2bus_rsp_ready !== 1'b1 || dut.cpu.valid_ifid !== 1'b0 ||
                    dut.cpu.pc_fetch !== 32'h0001_0000) begin
                    $fatal(1, "wrong-path fault was not flushed");
                end
                if (fault_drops == 0) begin
                    if (dut.cpu.fetch_inst.discard_rsp_q !== 1'b1 || retire !== 1'b0) begin
                        $fatal(1, "JAL stale fault");
                    end
                end else if (retire !== 1'b1 || pc !== 32'h0000_fffc ||
                             dut.cpu.fetch_inst.discard_rsp_q !== 1'b0) begin
                    $fatal(1, "cold BNE fault");
                end
                fault_drops = fault_drops + 1;
            end

            // 首次 01 猜不跳但实际回跳，第二次 10 猜回跳但实际退出。
            if (retire && pc == 32'h0000_fffc) begin
                if (dut.cpu.redirect_ex !== 1'b1 || dut.cpu.valid_ifid !== 1'b0) begin
                    $fatal(1, "last branch correction");
                end
                if (end_visits == 0) begin
                    if (dut.cpu.pred_pc_idex !== 32'h0001_0000 ||
                        dut.cpu.redirect_addr_ex !== 32'h0000_fff8 || fault_drops != 2) begin
                        $fatal(1, "cold branch mismatch");
                    end
                end else if (dut.cpu.pred_pc_idex !== 32'h0000_fff8 ||
                             dut.cpu.redirect_addr_ex !== 32'h0001_0000) begin
                    $fatal(1, "missing fall-through correction");
                end
            end

            if (dut.fabric.u_ram.mem_write) begin
                ram_writes = ram_writes + 1;
                if (pc !== 4 * 2050 || ram_writes != 1) begin
                    $fatal(1, "wrong-path or repeated store");
                end
            end

            if (retire) begin
                if (pc !== 4 * next_word) begin
                    $fatal(1, "retire pc=%h expected word=%0d", pc, next_word);
                end

                if (retired == 0) begin
                    first_retire = cycles;
                    if (first_req < 0 || first_retire - first_req != 2) begin
                        $fatal(1, "not a three-stage path");
                    end
                end

                // 对 1024 条独立、1 条初始化及 1024 条 RAW 逐条禁止空拍。
                if (retired <= 2048 && cycles != first_retire + retired) begin
                    $fatal(1, "ALU bubble at index %0d", retired);
                end

                if (next_word < 1024) begin
                    check_write(1 + next_word % 31, next_word);
                end else if (next_word <= 2048) begin
                    check_write(5'd4, next_word - 1024);
                end else begin
                    case (next_word)
                        2051:  check_write(5'd5, 32'd1024);
                        2052:  check_write(5'd6, 32'd1025);
                        2053:  check_write(5'd7, 32'd1);
                        16382: check_write(5'd7, 32'd0);
                    endcase
                end

                // 期望 PC 从程序语义独立生成，不读 DUT 的跳转目标。
                case (next_word)
                    2055: next_word = 2058;
                    2060: next_word = 16383;
                    16383: begin
                        end_visits = end_visits + 1;
                        if (end_visits == 1) begin
                            next_word = 16382;
                        end else begin
                            next_word = 16384;
                        end
                    end
                    default: next_word = next_word + 1;
                endcase

                retired = retired + 1;
            end

            // 只有最终的取指访问异常正确。错误路径上的异常会提前失败。
            if (dut.cpu.trap_enter) begin
                if (next_word != 16384 || end_visits != 2 ||
                    dut.cpu.trap_cause !== 32'd1 ||
                    dut.cpu.trap_pc !== 32'h0001_0000 ||
                    dut.cpu.trap_value !== 32'h0001_0000) begin
                    $fatal(1, "trap pc=%h cause=%h value=%h",
                           dut.cpu.trap_pc, dut.cpu.trap_cause, dut.cpu.trap_value);
                end

                if (!probe_done || ram_writes != 1 || held_cycles == 0 ||
                div_cycles == 0 || fault_drops != 2 ||
                    dut.fabric.u_ram.u_ram.u_mem.mem[0] !== 32'd1024) begin
                    $fatal(1, "missing coverage or RAM corrupted");
                end

                $display("P12 first_req=%0d first_retire=%0d held=%0d div=%0d drops=%0d",
                         first_req, first_retire, held_cycles, div_cycles, fault_drops);
                $display("PASS: P12 frontend independent=1024 raw=1024 writes=%0d retired=%0d",
                         ram_writes, retired);
                $finish;
            end
        end
    end

    // 6. 看门狗覆盖启动失败、重定向丢失及流水死锁。
    initial begin : watchdog
        repeat (20000) @(posedge clk);
        $fatal(1, "timeout retired=%0d pc=%h", retired, pc);
    end
endmodule
