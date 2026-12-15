// A. 时钟、DUT 和固定参数。只生成时钟，复位由 B 段驱动。
`timescale 1ns/1ps

module tb_coremark_perf;
    localparam int unsigned RUNS       = 3;
    localparam int unsigned MAX_CYCLES = 15000000;

    localparam logic [31:0] MAIN_PC     = 32'h0000_0330;
    localparam logic [31:0] TIMER_COUNT = 32'h2000_0008;
    localparam logic [31:0] UART_TXDATA = 32'h3000_0000;

    logic clk   = 1'b0;
    logic rst_n = 1'b0;

    wire [35:0] gpio_out;
    wire [35:0] gpio_oe;
    wire        uart_tx;

    always #10 clk = ~clk;

    soc_top dut (
        .clk_i          (clk),
        .rst_ni         (rst_n),
        .irq_external_i (1'b0),
        .uart_rx_i      (1'b1),
        .download_en_i  (1'b0),
        .gpio_in_i      (36'd0),
        .gpio_out_o     (gpio_out),
        .gpio_oe_o      (gpio_oe),
        .uart_tx_o      (uart_tx)
    );

        // B. 预装镜像，模拟下载器给出的两项启动资格。其余启动路径照常运行。
    bit seeded = 1'b0;

    initial begin : prepare_program
        $readmemh("coremark.hex", dut.fabric.u_rom.u_rom.u_mem.mem, 0, 7991);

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

        // main 的第一条指令进入 EX 后，在提交前的下降沿改一次 RAM。
        // 启动代码已经复制 .data，此时尚未读取迭代数。
        while (dut.cpu.valid_idex !== 1'b1 || dut.cpu.pc_idex !== MAIN_PC) begin
            @(negedge clk);
        end

        if (dut.fabric.u_ram.u_ram.u_mem.mem[3] !== 32'd10000) begin
            $fatal(1, "seed4 initial value differs");
        end

        dut.fabric.u_ram.u_ram.u_mem.mem[3] = RUNS;
        seeded = 1'b1;
    end

    // 独立看门狗也覆盖 CPU 未释放、未到 main 和打印挂起。
    initial begin : watchdog
        repeat (MAX_CYCLES) @(posedge clk);
        $fatal(1, "timeout pc=%h seeded=%b", dut.cpu.pc_idex, seeded);
    end

        // C. 只观察上升沿实际完成的 APB 传输，排除 SETUP 和等待拍。
    wire apb_access = dut.bridge2apb_psel && dut.bridge2apb_penable;
    wire apb_done   = apb_access && dut.apb2bridge_pready;
    wire apb_ok     = apb_done && !dut.apb2bridge_pslverr;

    wire timer_read = apb_ok && !dut.bridge2apb_pwrite &&
                      (dut.bridge2apb_paddr == TIMER_COUNT);

    wire uart_write = apb_ok && dut.bridge2apb_pwrite &&
                      dut.bridge2apb_pstrb[0] &&
                      (dut.bridge2apb_paddr == UART_TXDATA);

    wire [7:0] tx_byte = dut.bridge2apb_pwdata[7:0];

        // D. 从 EX 取当前指令与提交资格。等待中的同一条指令不能重复退休。
    wire        commit  = dut.cpu.consume_ex && !dut.cpu.trap_enter;
    wire [31:0] inst    = dut.cpu.instr_idex;
    wire [6:0]  opcode  = inst[6:0];
    wire [4:0]  rs1     = inst[19:15];
    wire [4:0]  rs2     = inst[24:20];
    wire [4:0]  rd      = inst[11:7];

    wire is_load   = (opcode == 7'b0000011);
    wire is_store  = (opcode == 7'b0100011);
    wire is_branch = (opcode == 7'b1100011);
    wire is_divrem = (opcode == 7'b0110011) &&
                     (inst[31:25] == 7'b0000001) && inst[14];

    wire ex_wait = dut.cpu.valid_idex && dut.cpu.stall_ex;
    wire if_fire = dut.if2bus_req_valid && dut.bus2if_req_ready;
    wire if_back = dut.bus2if_rsp_valid && dut.if2bus_rsp_ready;

    // 判断寄存器字段是否真的是源操作数。立即数位不能造成假相关。
    logic uses_rs1;
    logic uses_rs2;

    always @* begin
        uses_rs1 = 1'b0;
        uses_rs2 = 1'b0;

        case (opcode)
            7'b0110011,  // OP，包括 M 扩展
            7'b0100011,  // STORE
            7'b1100011: begin  // BRANCH
                uses_rs1 = 1'b1;
                uses_rs2 = 1'b1;
            end

            7'b0010011,  // OP-IMM
            7'b0000011,  // LOAD
            7'b1100111: begin  // JALR
                uses_rs1 = 1'b1;
            end

            7'b1110011: begin
                // CSR 寄存器形式使用 rs1，立即数形式使用 zimm。
                uses_rs1 = !inst[14] && (inst[13:12] != 2'b00);
            end

            default: begin
                uses_rs1 = 1'b0;
                uses_rs2 = 1'b0;
            end
        endcase
    end

        // E. 统计窗口由两次 COUNT 读完成沿界定。只运行一次，计数器从零开始。
    int unsigned reads = 0;
    logic [31:0] start_tick;
    logic [31:0] ticks;

    wire first_read  = timer_read && (reads == 0);
    wire second_read = timer_read && (reads == 1);
    wire count_now   = first_read || ((reads == 1) && !second_read);

    longint unsigned cycles     = 0;
    longint unsigned retired    = 0;
    longint unsigned load_wait  = 0;
    longint unsigned store_wait = 0;
    longint unsigned div_wait   = 0;
    longint unsigned recovery   = 0;
    longint unsigned if_empty   = 0;
    longint unsigned other      = 0;

    // other 的三个子项只用来解释父项，不能重复加进总周期。
    longint unsigned other_ex    = 0;
    longint unsigned other_id    = 0;
    longint unsigned other_fetch = 0;

    bit recovering = 1'b0;

    // 使用非阻塞赋值，所有监视进程在同一上升沿都看到沿前的 reads。
    always @(posedge clk) begin : watch_window
        if (dut.cpu_rst_n) begin
            if (dut.cpu.trap_enter || (apb_done && dut.apb2bridge_pslverr)) begin
                $fatal(1, "trap or APB error pc=%h", dut.cpu.pc_idex);
            end

            if (timer_read) begin
                if (!seeded || $isunknown(dut.apb2bridge_prdata)) begin
                    $fatal(1, "invalid timer sample");
                end

                if (first_read) begin
                    start_tick <= dut.apb2bridge_prdata;
                end else if (second_read) begin
                    ticks <= dut.apb2bridge_prdata - start_tick;
                end else begin
                    $fatal(1, "unexpected third timer read");
                end

                reads <= reads + 1;
            end
        end
    end


    // F. 每拍只记一项。正确路径首次进入 EX 后结束恢复计时。
    always @(posedge clk) begin : classify_cycle
        if (count_now) begin
            cycles <= cycles + 1;

            if (commit) begin
                retired <= retired + 1;
            end else if (ex_wait && is_load) begin
                load_wait <= load_wait + 1;
            end else if (ex_wait && is_store) begin
                store_wait <= store_wait + 1;
            end else if (ex_wait && is_divrem) begin
                div_wait <= div_wait + 1;
            end else if (recovering && !dut.cpu.valid_idex) begin
                recovery <= recovery + 1;
            end else if (!dut.cpu.valid_idex && !dut.cpu.valid_ifid &&
                         !dut.cpu.valid_fetch) begin
                if_empty <= if_empty + 1;
            end else begin
                other <= other + 1;

                if (dut.cpu.valid_idex) begin
                    other_ex <= other_ex + 1;
                end else if (dut.cpu.valid_ifid) begin
                    other_id <= other_id + 1;
                end else if (dut.cpu.valid_fetch) begin
                    other_fetch <= other_fetch + 1;
                end else begin
                    $fatal(1, "unknown pipeline valid flags");
                end
            end

            if (dut.cpu.valid_idex) begin
                recovering <= commit && dut.cpu.redirect_ex;
            end
        end
    end
    // G1. 用 EX 两个真实操作数独立判断，兼容预测前后两版 RTL。
    wire [31:0] lhs = dut.cpu.rs1_data_idex;
    wire [31:0] rhs = dut.cpu.rs2_data_idex;
    logic       actual_taken;

    always @* begin
        case (inst[14:12])
            3'b000: actual_taken = (lhs == rhs);
            3'b001: actual_taken = (lhs != rhs);
            3'b100: actual_taken = ($signed(lhs) <  $signed(rhs));
            3'b101: actual_taken = ($signed(lhs) >= $signed(rhs));
            3'b110: actual_taken = (lhs <  rhs);
            3'b111: actual_taken = (lhs >= rhs);
            default: actual_taken = 1'bx;
        endcase
    end

    // G2. 只在正常退休沿分类。B 立即数符号就是指令 bit31。
    longint unsigned jal_count  = 0;
    longint unsigned jalr_count = 0;
    longint unsigned back_yes   = 0;
    longint unsigned back_no    = 0;
    longint unsigned front_yes  = 0;
    longint unsigned front_no   = 0;
    longint unsigned fix_j      = 0;
    longint unsigned fix_jr     = 0;
    longint unsigned fix_b      = 0;
    longint unsigned lost_j     = 0;
    longint unsigned lost_jr    = 0;
    longint unsigned lost_b     = 0;
    logic [6:0] last_redirect = 7'd0;

    // G3. 用已随指令保存的下一 PC 还原预测。固定窗口要求分支目标有别于顺序地址。
    wire [31:0] fall_pc          = dut.cpu.pc_idex + 32'd4;
    wire [31:0] branch_target_pc = dut.cpu.pc_idex + dut.cpu.imm_idex;
    wire        predicted_jump   = (dut.cpu.pred_pc_idex != fall_pc);

    longint unsigned bht_wins      = 0;
    longint unsigned bht_losses    = 0;
    longint unsigned both_wrong    = 0;
    longint unsigned both_right    = 0;
    longint unsigned target_checks = 0;

    always @(posedge clk) begin : control_cost
        if (count_now && commit) begin
            if (opcode == 7'b1101111) begin
                jal_count <= jal_count + 1;
            end else if (opcode == 7'b1100111) begin
                jalr_count <= jalr_count + 1;
            end else if (is_branch) begin
                // 同一退休流同时计算静态和动态输赢，按 P3.1 符号位规则作对照。
                if (branch_target_pc === fall_pc || $isunknown(dut.cpu.pred_pc_idex)) begin
                    $fatal(1, "ambiguous direction in fixed image");
                end
                if (predicted_jump) begin
                    if (dut.cpu.pred_pc_idex !== branch_target_pc) begin
                        $fatal(1, "incorrect B target");
                    end
                    target_checks <= target_checks + 1;
                end
                if (dut.cpu.redirect_ex !== (predicted_jump != actual_taken)) begin
                    $fatal(1, "incorrect B correction");
                end

                case ({inst[31] != actual_taken, predicted_jump != actual_taken})
                    2'b10: bht_wins   <= bht_wins + 1;
                    2'b01: bht_losses <= bht_losses + 1;
                    2'b11: both_wrong <= both_wrong + 1;
                    2'b00: both_right <= both_right + 1;
                    default: $fatal(1, "unknown direction");
                endcase
                case ({inst[31], actual_taken})
                    2'b11: back_yes  <= back_yes + 1;
                    2'b10: back_no   <= back_no + 1;
                    2'b01: front_yes <= front_yes + 1;
                    2'b00: front_no  <= front_no + 1;
                    default: $fatal(1, "unknown branch");
                endcase
            end

            if (dut.cpu.redirect_ex) begin
                last_redirect <= opcode;
                case (opcode)
                    7'b1101111: fix_j  <= fix_j + 1;
                    7'b1100111: fix_jr <= fix_jr + 1;
                    7'b1100011: fix_b  <= fix_b + 1;
                    default: $fatal(1, "unexpected redirect in fixed window");
                endcase
            end
        end else if (count_now && recovering && !dut.cpu.valid_idex) begin
            // 和 F 段使用同一恢复窗口。首条有效 EX 即使在等 Load 也结束恢复。
            case (last_redirect)
                7'b1101111: lost_j  <= lost_j + 1;
                7'b1100111: lost_jr <= lost_jr + 1;
                7'b1100011: lost_b  <= lost_b + 1;
                default: $fatal(1, "missing redirect owner");
            endcase
        end
    end
        // G. 事件允许重叠。previous_rd 只随退休指令更新，跨气泡保持。
    longint unsigned loads      = 0;
    longint unsigned stores     = 0;
    longint unsigned branches   = 0;
    longint unsigned taken      = 0;
    longint unsigned redirects  = 0;
    longint unsigned load_use   = 0;
    longint unsigned requests   = 0;
    longint unsigned responses  = 0;
    longint unsigned blocked    = 0;

    logic [4:0] previous_rd = 5'd0;

    always @(posedge clk) begin : count_events
        if (count_now) begin
            if (if_fire) begin
                requests <= requests + 1;
            end

            if (if_back) begin
                responses <= responses + 1;
            end

            if (dut.if2bus_req_valid && !dut.bus2if_req_ready) begin
                blocked <= blocked + 1;
            end

            if (commit) begin
                if (is_load) begin
                    loads       <= loads + 1;
                    previous_rd <= rd;
                end else begin
                    previous_rd <= 5'd0;
                end

                if (is_store) begin
                    stores <= stores + 1;
                end

                if (is_branch) begin
                    branches <= branches + 1;
                    if (actual_taken) begin
                        taken <= taken + 1;
                    end
                end

                if (dut.cpu.redirect_ex) begin
                    redirects <= redirects + 1;
                end

                if ((previous_rd != 5'd0) &&
                    ((uses_rs1 && rs1 == previous_rd) ||
                     (uses_rs2 && rs2 == previous_rd))) begin
                    load_use <= load_use + 1;
                end
            end
        end
    end

    // G4. 在退休流里先问 Load 的下一条能否独立运算，再反向看 ID 中的 Load。
    wire simple_alu = (opcode == 7'b0010011) || (opcode == 7'b0110111) ||
                      (opcode == 7'b0010111) ||
                      ((opcode == 7'b0110011) && (inst[31:25] != 7'b0000001));
    wire next_dep   = (previous_rd != 0) && ((uses_rs1 && rs1 == previous_rd) ||
                                             (uses_rs2 && rs2 == previous_rd));
    wire [31:0] id_inst = dut.cpu.instr_ifid;
    wire [31:0] id_addr = dut.cpu.rs1_data_forward + dut.cpu.imm_decode;
    wire local_id_load  = dut.cpu.valid_ifid && !dut.cpu.fault_ifid &&
                          !dut.cpu.illegal_decode && (id_inst[6:0] == 7'b0000011) &&
                          (id_addr[31:15] == 17'h02000);
    wire ram_read       = dut.fabric.u_ram.mem_read;

    bit previous_local = 0;
    longint unsigned next_raw        = 0;
    longint unsigned independent_alu = 0;
    longint unsigned dual_write      = 0;
    longint unsigned same_rd         = 0;
    longint unsigned prior_alu       = 0;
    longint unsigned base_raw        = 0;
    longint unsigned held_load       = 0;
    longint unsigned eligible        = 0;
    longint unsigned early_reads     = 0;
    longint unsigned normal_reads    = 0;

    always @(posedge clk) begin : profile_load
        if (count_now && commit) begin
            previous_local <= is_load && (dut.cpu.ex_inst.mem_addr_q[31:15] == 17'h02000);
            if (previous_local && next_dep) begin
                next_raw <= next_raw + 1;
            end
            if (previous_local && simple_alu && !next_dep) begin
                independent_alu <= independent_alu + 1;
                if (previous_rd != 0 && rd != 0) begin
                    dual_write <= dual_write + 1;
                    if (rd == previous_rd) begin
                        same_rd <= same_rd + 1;
                    end
                end
            end

            // 固定镜像中所有退休访存都合法对齐，前一条写基址时单独归类。
            if (local_id_load && simple_alu) begin
                prior_alu <= prior_alu + 1;
                if (rd != 0 && rd == id_inst[19:15]) begin
                    base_raw <= base_raw + 1;
                end else if (!dut.cpu.ready_ifid) begin
                    held_load <= held_load + 1;
                end else begin
                    eligible <= eligible + 1;
                end
            end
        end

        if (count_now && ram_read) begin
            if (commit) begin
                // 用真实退休与物理读相交识别提前读，不依赖新 RTL 的内部名称。
                if (!local_id_load || !dut.cpu.ready_idex || dut.cpu.redirect_ex ||
                    (!is_load && (!dut.cpu.ready_ifid || (!simple_alu && !is_branch))) ||
                    (is_load && (!dut.cpu.ex_inst.load_done || dut.bus2lsu_rsp_err ||
                                 dut.cpu.irq_eligible_csr)) ||
                    ((simple_alu || is_load) && rd != 0 && rd == id_inst[19:15]) ||
                    dut.lsu2bus_req_addr !== id_addr ||
                    dut.fabric.u_ram.mem_word_addr !== id_addr[14:2]) begin
                    $fatal(1, "P4 illegal overlap pc=%h", dut.cpu.pc_idex);
                end
                early_reads <= early_reads + 1;
            end else begin
                normal_reads <= normal_reads + 1;
            end
        end
    end

    // G5. 用真正的 ID/EX 接收沿把每次本地读归到前一条指令或气泡。
    longint unsigned after_branch = 0;
    longint unsigned bubble_load  = 0;
    longint unsigned after_load   = 0;
    longint unsigned after_store  = 0;
    longint unsigned other_load   = 0;

    always @(posedge clk) begin
        if (count_now && local_id_load && dut.cpu.ready_idex) begin
            if (!dut.cpu.valid_idex) begin
                bubble_load <= bubble_load + 1;
            end else if (is_branch) begin
                after_branch <= after_branch + 1;
            end else if (is_load) begin
                after_load <= after_load + 1;
            end else if (is_store) begin
                after_store <= after_store + 1;
            end else if (!simple_alu) begin
                other_load <= other_load + 1;
            end
        end
    end

    // G6. 只在老 Load 真正完成、下一条本地 Load 被接收的沿计一次。
    longint unsigned pairs     = 0;
    longint unsigned pair_raw  = 0;
    longint unsigned held_ok   = 0;
    longint unsigned direct_ok = 0;
    longint unsigned pair_waw  = 0;
    longint unsigned joined    = 0;

    always @(posedge clk) begin : count_pairs
        if (count_now && commit && is_load && local_id_load && dut.cpu.ready_idex) begin
            if (!dut.cpu.ex_inst.load_done || dut.cpu.pc_ifid !== dut.cpu.pc_idex + 4) begin
                $fatal(1, "unexpected predecessor in fixed image");
            end
            pairs <= pairs + 1;
            if (rd != 0 && rd == id_inst[19:15]) begin
                pair_raw <= pair_raw + 1;
            end else begin
                if (dut.cpu.ready_ifid) begin
                    direct_ok <= direct_ok + 1;
                end else begin
                    held_ok <= held_ok + 1;
                end
                if (rd != 0 && rd == id_inst[11:7]) begin
                    pair_waw <= pair_waw + 1;
                end
            end
            if (ram_read) begin
                joined <= joined + 1;
            end
        end
    end

        // H. 窗口关闭后核对统计。由 UART 最后一行触发，此时计数已稳定。
    task automatic report_result;
        longint unsigned total;
        longint signed   delta;
        real             cpi;
        real             estimate;
        begin
            total = retired + load_wait + store_wait + div_wait +
                    recovery + if_empty + other;

            if (reads != 2 || cycles == 0 || retired == 0 || ticks == 0) begin
                $fatal(1, "missing samples or empty window");
            end

            if (total != cycles) begin
                $fatal(1, "cycle sum mismatch");
            end

            if (other != other_ex + other_id + other_fetch) begin
                $fatal(1, "other sum mismatch");
            end

            delta = longint'(cycles) - 64'sd50 * longint'(ticks);
            if (delta < -49 || delta > 49) begin
                $fatal(1, "timer delta=%0d", delta);
            end

            cpi      = real'(cycles) / real'(retired);
            estimate = 1.0e6 * RUNS / real'(cycles);

            $display("P4 next_raw=%0d independent_alu=%0d dual_write=%0d same_rd=%0d",
                     next_raw, independent_alu, dual_write, same_rd);
            $display("P4 prior_alu=%0d base_raw=%0d held=%0d eligible=%0d early=%0d normal=%0d",
                     prior_alu, base_raw, held_load, eligible, early_reads, normal_reads);
            $display("P4 branch=%0d bubble=%0d after_load=%0d after_store=%0d other=%0d",
                     after_branch, bubble_load, after_load, after_store, other_load);
            $display("P42 pairs=%0d raw=%0d held_ok=%0d direct_ok=%0d waw=%0d joined=%0d",
                     pairs, pair_raw, held_ok, direct_ok, pair_waw, joined);
            if (after_load != pairs || pairs != pair_raw + held_ok + direct_ok ||
                joined > held_ok + direct_ok || early_reads != eligible + after_branch + joined) begin
                $fatal(1, "P42 pair accounting mismatch");
            end
            if (early_reads + normal_reads + 1 != loads ||
                prior_alu + after_branch + bubble_load + after_load + after_store + other_load
                    != early_reads + normal_reads ||
                prior_alu != base_raw + held_load + eligible) begin
                $fatal(1, "P4 load accounting mismatch");
            end            

            $display("P0 cycles=%0d retired=%0d ticks=%0d delta=%0d",
                     cycles, retired, ticks, delta);
            $display("P0 load_wait=%0d store_wait=%0d div_wait=%0d",
                     load_wait, store_wait, div_wait);
            $display("P0 recovery=%0d if_empty=%0d other=%0d",
                     recovery, if_empty, other);
            $display("P0 other_ex=%0d other_id=%0d other_fetch=%0d",
                     other_ex, other_id, other_fetch);
            $display("P0 loads=%0d stores=%0d load_use=%0d",
                     loads, stores, load_use);
            $display("P0 branches=%0d taken=%0d redirects=%0d",
                     branches, taken, redirects);
            $display("P0 requests=%0d responses=%0d blocked=%0d",
                     requests, responses, blocked);
            $display("P0 CPI=%0.6f estimate=%0.6f", cpi, estimate);
            $display("P31 jal=%0d jalr=%0d back_T=%0d back_N=%0d front_T=%0d front_N=%0d",
                     jal_count, jalr_count, back_yes, back_no, front_yes, front_no);
            $display("P31 redirects J=%0d JR=%0d B=%0d recovery J=%0d JR=%0d B=%0d",
                     fix_j, fix_jr, fix_b, lost_j, lost_jr, lost_b);
                     $display("P32 wins=%0d losses=%0d both_wrong=%0d both_right=%0d targets=%0d",
                     bht_wins, bht_losses, both_wrong, both_right, target_checks);
            if (branches != bht_wins + bht_losses + both_wrong + both_right ||
                fix_b != bht_losses + both_wrong || front_yes + back_no != bht_wins + both_wrong) begin
                $fatal(1, "direction accounting mismatch");
            end
            if (taken != back_yes + front_yes || branches != taken + back_no + front_no ||
                redirects != fix_j + fix_jr + fix_b || recovery != lost_j + lost_jr + lost_b) begin
                $fatal(1, "control accounting mismatch");
            end
        end
    endtask

        // I. 逐行检查应用写给 UART 的内容。3 次迭代只允许时间不足这一项错误。
    string line = "";
    int unsigned time_errors = 0;
    bit [7:0] seen = 8'h00;

    task automatic check_line(input string message);
        int unsigned value;
        begin
            $display("UART %s", message);

            if (message == "ERROR! Must execute for at least 10 secs for a valid result!") begin
                time_errors = time_errors + 1;
            end else if (message.substr(0, 4) == "ERROR" ||
                         message.substr(3, 7) == "ERROR" ||
                         (message.substr(0, 4) == "Error" && message != "Errors detected")) begin
                $fatal(1, "unexpected CoreMark error");
            end

            if ($sscanf(message, "Total ticks : %d", value) == 1) begin
                if (reads != 2 || value !== ticks) begin
                    $fatal(1, "printed ticks mismatch");
                end
                seen[0] = 1'b1;
            end

            if (message == "Iterations       : 3") begin
                seen[1] = 1'b1;
            end
            if (message == "seedcrc          : 0xe9f5") begin
                seen[2] = 1'b1;
            end
            if (message == "[0]crclist       : 0xe714") begin
                seen[3] = 1'b1;
            end
            if (message == "[0]crcmatrix     : 0x1fd7") begin
                seen[4] = 1'b1;
            end
            if (message == "[0]crcstate      : 0x8e3a") begin
                seen[5] = 1'b1;
            end
            if (message == "[0]crcfinal      : 0x2e87") begin
                seen[6] = 1'b1;
            end
            if (message == "2K performance run parameters for coremark.") begin
                seen[7] = 1'b1;
            end

            if (message == "Errors detected") begin
                if (seen != 8'hff || time_errors != 1) begin
                    $fatal(1, "short run check failed seen=%h", seen);
                end

                report_result();
                $display("PASS: P0 SHORT PROFILE ONLY");
                $finish;
            end
        end
    endtask

    // 字符串仅由此进程组装。阻塞赋值让本行在清空之前完成检查。
    always @(posedge clk) begin : collect_uart
        if (dut.cpu_rst_n && uart_write) begin
            if ($isunknown(tx_byte)) begin
                $fatal(1, "unknown TX byte");
            end

            if (tx_byte == 8'h0a) begin
                check_line(line);
                line = "";
            end else if (tx_byte != 8'h0d) begin
                line = {line, tx_byte};
            end
        end
    end
endmodule