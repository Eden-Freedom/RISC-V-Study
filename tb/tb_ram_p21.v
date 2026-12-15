`timescale 1ns / 1ps

module tb_ram_p21;
    // A. 50 MHz 时钟。下降沿改变请求与背压，上升沿观察握手和物理端口。
    localparam [31:0] BASE    = 32'h1000_0000;
    localparam [31:0] LAST    = 32'h1000_7ffc;
    localparam [31:0] ROM     = 32'h0000_0000;
    localparam [31:0] TIMER   = 32'h2000_0008;
    localparam [31:0] PROGRAM = 32'h0123_4567;
    localparam [31:0] TICKS   = 32'h0bad_cafe;

    localparam [2:0] BYTE_SIZE = 3'd0;
    localparam [2:0] HALF_SIZE = 3'd1;
    localparam [2:0] WORD_SIZE = 3'd2;

    reg         clk       = 1'b0;
    reg         rst_n     = 1'b0;
    reg         boot      = 1'b1;
    reg         req       = 1'b0;
    reg         write_en  = 1'b0;
    reg  [31:0] addr      = BASE;
    reg  [2:0]  size      = WORD_SIZE;
    reg  [31:0] wdata     = 32'd0;
    reg         accept    = 1'b0;
    reg         if_req    = 1'b0;
    reg         apb_ready = 1'b1;
    reg         apb_error = 1'b0;

    wire        ready;
    wire        valid;
    wire [31:0] rdata;
    wire        fault;
    wire        if_ready;
    wire        if_valid;
    wire [31:0] instr;
    wire        if_fault;
    wire [31:0] paddr;
    wire        pwrite;
    wire        psel;
    wire        penable;

    always #10 clk = ~clk;

    // B. 真实存储总线与两份单端口阵列。APB 用可等待、可报错的固定读值模型。
    soc_memory_bus dut (
        .clk_i                 (clk),
        .rst_ni                (rst_n),
        .mode_boot_i           (boot),

        .if2bus_req_valid_i    (if_req),
        .if2bus_req_addr_i     (ROM),
        .bus2if_req_ready_o    (if_ready),
        .bus2if_rsp_valid_o    (if_valid),
        .bus2if_rsp_data_o     (instr),
        .bus2if_rsp_err_o      (if_fault),
        .if2bus_rsp_ready_i    (1'b1),
        .lsu2bus_fast_i        (1'b0),  // 保留可背压的普通本地接口测试
        .lsu2bus_chain_i       (1'b0),  // 普通请求不做接续读
        .lsu2bus_req_valid_i   (req),
        .lsu2bus_req_write_i   (write_en),
        .lsu2bus_req_addr_i    (addr),
        .lsu2bus_req_size_i    (size),
        .lsu2bus_req_wdata_i   (wdata),
        .bus2lsu_req_ready_o   (ready),
        .bus2lsu_rsp_valid_o   (valid),
        .bus2lsu_rsp_data_o    (rdata),
        .bus2lsu_rsp_err_o     (fault),
        .lsu2bus_rsp_ready_i   (accept),

        .boot2bus_req_valid_i  (1'b0),
        .boot2bus_req_write_i  (1'b0),
        .boot2bus_req_addr_i   (32'd0),
        .boot2bus_req_size_i   (WORD_SIZE),
        .boot2bus_req_wdata_i  (32'd0),
        .bus2boot_req_ready_o  (),
        .bus2boot_rsp_valid_o  (),
        .bus2boot_rsp_data_o   (),
        .bus2boot_rsp_err_o    (),
        .boot2bus_rsp_ready_i  (1'b1),

        .bridge2apb_paddr_o    (paddr),
        .bridge2apb_pwrite_o   (pwrite),
        .bridge2apb_pwdata_o   (),
        .bridge2apb_pstrb_o    (),
        .bridge2apb_pprot_o    (),
        .bridge2apb_psel_o     (psel),
        .bridge2apb_penable_o  (penable),
        .apb2bridge_prdata_i   (TICKS),
        .apb2bridge_pready_i   (apb_ready),
        .apb2bridge_pslverr_i  (apb_error)
    );

    // C. 独立计数。跨复位保留总数，末尾核对取消的请求和真正到达阵列的操作。
    integer local_count = 0;
    integer slow_count  = 0;
    integer responses   = 0;
    integer writes      = 0;
    integer reads       = 0;
    integer parallel_io = 0;
    integer apb_count   = 0;
    integer error_first = 0;
    integer error_last  = 0;

    always @(posedge clk) begin
        if (dut.u_ram.mem_write) begin
            writes <= writes + 1;
        end

        if (dut.u_ram.mem_read) begin
            reads <= reads + 1;
        end

        if (dut.u_rom.if_read_enable && (dut.u_ram.mem_read || dut.u_ram.mem_write)) begin
            parallel_io <= parallel_io + 1;
        end

        if (dut.u_ram.local_fire) begin
            local_count <= local_count + 1;
        end

        if (dut.u_master.take_lsu) begin
            slow_count <= slow_count + 1;
        end

        if (valid && accept) begin
            responses <= responses + 1;
        end

        if (psel && penable && apb_ready) begin
            apb_count <= apb_count + 1;
        end

        if (dut.ram_error && !dut.ram_ready) begin
            error_first <= error_first + 1;
        end

        if (dut.ram_error && dut.ram_ready) begin
            error_last <= error_last + 1;
        end
    end

    // D. 独立检查。额外的握手、复位期间的写和两路同时返回均应立即报错。
    always @(posedge clk) begin
        if (!rst_n || boot) begin
            if (ready !== 1'b0 || valid !== 1'b0 ||
                dut.u_ram.mem_write !== 1'b0 || dut.u_ram.mem_read !== 1'b0) begin
                $fatal(1, "LSU active in reset or BOOT");
            end
        end else begin
            if ((dut.u_ram.local_fire && dut.u_master.take_lsu) ||
                (dut.local_rsp_valid && dut.slow_rsp_valid)) begin
                $fatal(1, "two paths active");
            end

            if ((req && ready) !== (dut.u_ram.local_fire || dut.u_master.take_lsu)) begin
                $fatal(1, "request handshake mismatch");
            end

            if ((dut.u_ram.local_fire || dut.lsu_route_q == dut.LSU_LOCAL) &&
                (dut.mst2ahb_htrans !== 2'b00 || psel !== 1'b0)) begin
                $fatal(1, "local access reached AHB or APB");
            end

            if (psel && (paddr !== TIMER || pwrite !== 1'b0)) begin
                $fatal(1, "unexpected APB address or direction");
            end
        end
    end

    initial begin
        repeat (500) @(posedge clk);
        $fatal(1, "timeout addr=%h route=%d", addr, dut.lsu_route_q);
    end

    // E. 激励只驱动请求。调用时处于下降沿，握手后可立刻更换输入字段。
    task drive_request;
        input [31:0] address;
        input [2:0]  width;
        input        is_write;
        input [31:0] value;
        begin
            req      = 1'b1;
            addr     = address;
            size     = width;
            write_en = is_write;
            wdata    = value;
        end
    endtask

    // F. 上升沿 N 要恰好有一个入口接收。退出时在 N 后的下降沿。
    task take_request;
        input expect_local;
        begin
            @(posedge clk);
            if (ready !== 1'b1 || valid !== 1'b0 ||
                dut.u_ram.local_fire !== expect_local ||
                dut.u_master.take_lsu !== !expect_local) begin
                $fatal(1, "route addr=%h size=%d expected_local=%b", addr, size, expect_local);
            end

            @(negedge clk);
            req      = 1'b0;
            addr     = ROM;
            write_en = 1'b0;
            size     = BYTE_SIZE;
            wdata    = 32'hdead_beef;
        end
    endtask

    // G. 从首次可见到消费沿都检查响应。消费前不允许顺便接走下一笔。
    task check_response;
        input [31:0] expected;
        input        expected_fault;
        begin
            if (valid !== 1'b1 || rdata !== expected || fault !== expected_fault ||
                ready !== 1'b0) begin
                $fatal(1, "response valid=%b data=%h expected=%h fault=%b ready=%b",
                       valid, rdata, expected, fault, ready);
            end

            if (dut.u_ram.mem_write !== 1'b0 || dut.u_ram.mem_read !== 1'b0) begin
                $fatal(1, "RAM enabled again during response");
            end
        end
    endtask

    task finish_response;
        input [31:0] expected;
        input        expected_fault;
        begin
            accept = 1'b1;
            @(posedge clk);
            check_response(expected, expected_fault);

            @(negedge clk);
            accept = 1'b0;
            if (valid !== 1'b0) begin
                $fatal(1, "response repeated");
            end
        end
    endtask

    // H. 本地事务。在 N+1 同时发起 IF 读和 RAM 操作，在 N+2 核对两份结果。
    // 非零 mask 代表写。额外保持一个响应拍，用于检测重复写与读值丢失。
    task local_access;
        input [31:0] address;
        input [2:0]  width;
        input [3:0]  mask;
        input [31:0] value;
        input [31:0] expected;
        reg          is_write;
        begin
            is_write = (mask != 4'd0);
            drive_request(address, width, is_write, value);
            take_request(1'b1);
            if_req = 1'b1;

            @(posedge clk);
            if (if_ready !== 1'b1 || dut.u_rom.if_read_enable !== 1'b1 ||
                valid !== 1'b0 || dut.u_ram.word_addr_q !== address[14:2] ||
                dut.u_ram.mem_write !== is_write || dut.u_ram.mem_read !== !is_write) begin
                $fatal(1, "parallel port timing addr=%h", address);
            end

            if (is_write && (dut.u_ram.strobe_q !== mask || dut.u_ram.wdata_q !== value)) begin
                $fatal(1, "bad strobe or write data addr=%h", address);
            end

            @(negedge clk);
            if_req = 1'b0;
            @(posedge clk);
            check_response(expected, 1'b0);
            if (if_valid !== 1'b1 || instr !== PROGRAM || if_fault !== 1'b0) begin
                $fatal(1, "parallel IF response mismatch");
            end

            @(negedge clk);
            finish_response(expected, 1'b0);
        end
    endtask

    // I. 慢请求不假定固定延迟。背压期间仍核对数据与错误位。
    task slow_access;
        input [31:0] address;
        input [2:0]  width;
        input        is_write;
        input [31:0] expected;
        input        expected_fault;
        begin
            drive_request(address, width, is_write, 32'hffff_ffff);
            take_request(1'b0);
            wait (valid === 1'b1);
            @(posedge clk);
            check_response(expected, expected_fault);
            @(negedge clk);
            finish_response(expected, expected_fault);
        end
    endtask

    // J. 在本地读返回前挂起 APB，再在 APB 等待时挂起本地读。
    // 整个背压期下一笔 valid 和载荷保持不动，旧响应消费后一拍才允许接收。
    task cross_routes;
        begin
            drive_request(BASE, WORD_SIZE, 1'b0, 32'd0);
            take_request(1'b1);

            apb_ready = 1'b0;
            drive_request(TIMER, WORD_SIZE, 1'b0, 32'd0);
            @(posedge clk);
            if (ready !== 1'b0 || valid !== 1'b0 || dut.u_ram.mem_read !== 1'b1) begin
                $fatal(1, "slow request cut in during RAM access");
            end

            repeat (3) begin
                @(posedge clk);
                check_response(32'hbeef_cafe, 1'b0);
            end
            @(negedge clk);
            finish_response(32'hbeef_cafe, 1'b0);
            take_request(1'b0);

            drive_request(LAST, WORD_SIZE, 1'b0, 32'd0);
            while (penable !== 1'b1) begin
                @(posedge clk);
                if (ready !== 1'b0 || valid !== 1'b0) begin
                    $fatal(1, "RAM cut in before APB access");
                end
                @(negedge clk);
            end

            repeat (3) begin
                @(posedge clk);
                if (psel !== 1'b1 || penable !== 1'b1 ||
                    ready !== 1'b0 || valid !== 1'b0) begin
                    $fatal(1, "APB wait broken");
                end
            end

            @(negedge clk);
            apb_ready = 1'b1;
            while (valid !== 1'b1) begin
                @(posedge clk);
                if (ready !== 1'b0) begin
                    $fatal(1, "RAM cut in before APB response");
                end
                @(negedge clk);
            end

            repeat (2) begin
                @(posedge clk);
                check_response(TICKS, 1'b0);
            end
            @(negedge clk);
            finish_response(TICKS, 1'b0);
            take_request(1'b1);

            @(posedge clk);
            if (dut.u_ram.mem_read !== 1'b1 || valid !== 1'b0) begin
                $fatal(1, "missing queued RAM read");
            end
            @(negedge clk);
            finish_response(32'ha522_3344, 1'b0);
        end
    endtask

    // K. 复位先经过一个有效的采样沿，再回到 RUN。数组内容应当保留。
    task reset_bus;
        begin
            rst_n = 1'b0;
            boot  = 1'b1;
            repeat (2) @(negedge clk);
            rst_n = 1'b1;
            @(negedge clk);
            boot = 1'b0;
            @(posedge clk);
            if (valid !== 1'b0 || dut.u_ram.mem_write !== 1'b0) begin
                $fatal(1, "stale transaction after reset");
            end
            @(negedge clk);
        end
    endtask

    // L. 按地址和数据组织用例。初始化只在仿真开始时进行。
    initial begin : stimulus
        dut.u_rom.u_rom.u_mem.mem[0] = PROGRAM;
        repeat (3) @(negedge clk);
        rst_n = 1'b1;
        drive_request(BASE, WORD_SIZE, 1'b1, 32'h1122_3344);
        repeat (2) @(negedge clk);
        boot = 1'b0;

        // 首笔请求跨 BOOT 保持到 RUN 接收。先覆盖整字，再逐字节覆盖。
        take_request(1'b1);
        @(posedge clk);
        if (dut.u_ram.mem_write !== 1'b1 || valid !== 1'b0) begin
            $fatal(1, "missing first store");
        end
        @(negedge clk);
        finish_response(32'd0, 1'b0);

        local_access(BASE,     WORD_SIZE, 4'b0000, 32'd0,         32'h1122_3344);
        local_access(BASE,     BYTE_SIZE, 4'b0001, 32'h0000_00aa, 32'd0);
        local_access(BASE + 1, BYTE_SIZE, 4'b0010, 32'h0000_bb00, 32'd0);
        local_access(BASE + 2, BYTE_SIZE, 4'b0100, 32'h00cc_0000, 32'd0);
        local_access(BASE + 3, BYTE_SIZE, 4'b1000, 32'hdd00_0000, 32'd0);
        local_access(BASE + 3, BYTE_SIZE, 4'b0000, 32'd0,         32'hddcc_bbaa);

        // 子字读也返回完整字，符号和零扩展仍由 EX 完成。
        local_access(BASE,     HALF_SIZE, 4'b0011, 32'h0000_cafe, 32'd0);
        local_access(BASE + 2, HALF_SIZE, 4'b1100, 32'hbeef_0000, 32'd0);
        local_access(BASE + 2, HALF_SIZE, 4'b0000, 32'd0,         32'hbeef_cafe);
        local_access(LAST,     WORD_SIZE, 4'b1111, 32'h1122_3344, 32'd0);
        local_access(LAST + 3, BYTE_SIZE, 4'b1000, 32'ha500_0000, 32'd0);
        local_access(LAST + 3, BYTE_SIZE, 4'b0000, 32'd0,         32'ha522_3344);

        // 越界两次走 RAM 两拍 ERROR。未对齐或非法宽度由主机直接拒绝。
        slow_access(LAST + 4,     WORD_SIZE, 1'b1, 32'd0, 1'b1);
        slow_access(32'h1fff_fffc, WORD_SIZE, 1'b0, 32'd0, 1'b1);
        slow_access(BASE + 1,     HALF_SIZE, 1'b1, 32'd0, 1'b1);
        slow_access(BASE + 2,     WORD_SIZE, 1'b0, 32'd0, 1'b1);
        slow_access(BASE,         3'd3,      1'b1, 32'd0, 1'b1);

        // RUN 写 ROM 被拒，重读原字。外设读分别测试报错和带等待成功。
        slow_access(ROM, WORD_SIZE, 1'b1, 32'd0,   1'b1);
        slow_access(ROM, WORD_SIZE, 1'b0, PROGRAM, 1'b0);
        apb_error = 1'b1;
        slow_access(TIMER, WORD_SIZE, 1'b0, 32'd0, 1'b1);
        apb_error = 1'b0;
        cross_routes;

        // 第一次在写入前取消，第二次在写入后取消响应。已写数据不可回滚。
        drive_request(BASE, WORD_SIZE, 1'b1, 32'hffff_ffff);
        take_request(1'b1);
        reset_bus;
        local_access(BASE, WORD_SIZE, 4'b0000, 32'd0, 32'hbeef_cafe);

        drive_request(BASE, WORD_SIZE, 1'b1, 32'h7654_3210);
        take_request(1'b1);
        @(posedge clk);
        if (dut.u_ram.mem_write !== 1'b1) begin
            $fatal(1, "store missing before reset");
        end
        @(posedge clk);
        check_response(32'd0, 1'b0);
        @(negedge clk);
        reset_bus;
        local_access(BASE, WORD_SIZE, 4'b0000, 32'd0, 32'h7654_3210);

        // M. 最后一笔握手后的下降沿，非阻塞计数器已更新。
        if (local_count != 19 || slow_count != 9 || responses != 26 ||
            reads != 8 || writes != 10 || parallel_io != 14 ||
            apb_count != 2 || error_first != 2 || error_last != 2) begin
            $fatal(1, "counts local=%d slow=%d rsp=%d R=%d W=%d parallel=%d APB=%d ERR=%d/%d",
                   local_count, slow_count, responses, reads, writes, parallel_io,
                   apb_count, error_first, error_last);
        end

        $display("PASS: P21 RAM direct local=%0d slow=%0d rsp=%0d R=%0d W=%0d parallel=%0d",
                 local_count, slow_count, responses, reads, writes, parallel_io);
        $finish;
    end
endmodule
