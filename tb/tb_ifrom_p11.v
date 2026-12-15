`timescale 1ns/1ps

module tb_ifrom_p11;
    // A. 时钟、激励寄存器和接口。所有请求在下降沿准备，上升沿检查。
    localparam [31:0] FIRST = 32'h0000_0000;
    localparam [31:0] LAST  = 32'h0000_fffc;
    localparam [31:0] RAM   = 32'h1000_0000;
    localparam [31:0] A     = 32'h1234_5678;
    localparam [31:0] B     = 32'h89ab_cdef;

    reg         clk       = 1'b0;
    reg         rst_n     = 1'b0;
    reg         boot      = 1'b1;
    reg         req       = 1'b0;
    reg  [31:0] pc        = FIRST;
    reg         accept    = 1'b0;
    reg         data_req  = 1'b0;
    reg         data_we   = 1'b0;
    reg  [31:0] data_addr = LAST;

    wire        ready;
    wire        valid;
    wire [31:0] instr;
    wire        fault;
    wire        data_ready;
    wire        data_valid;
    wire [31:0] data_out;
    wire        data_error;

    always #10 clk = ~clk;

    soc_memory_bus dut (
        .clk_i                 (clk),
        .rst_ni                (rst_n),
        .mode_boot_i           (boot),

        .if2bus_req_valid_i    (req),
        .if2bus_req_addr_i     (pc),
        .bus2if_req_ready_o    (ready),
        .bus2if_rsp_valid_o    (valid),
        .bus2if_rsp_data_o     (instr),
        .bus2if_rsp_err_o      (fault),
        .if2bus_rsp_ready_i    (accept),
        
        .lsu2bus_fast_i        (1'b0),  // 继续检查 P2.1 普通握手
        .lsu2bus_chain_i       (1'b0),  // 普通请求不做接续读
        .lsu2bus_req_valid_i   (data_req),
        .lsu2bus_req_write_i   (data_we),
        .lsu2bus_req_addr_i    (data_addr),
        .lsu2bus_req_size_i    (3'd2),
        .lsu2bus_req_wdata_i   (32'hface_cafe),
        .bus2lsu_req_ready_o   (data_ready),
        .bus2lsu_rsp_valid_o   (data_valid),
        .bus2lsu_rsp_data_o    (data_out),
        .bus2lsu_rsp_err_o     (data_error),
        .lsu2bus_rsp_ready_i   (1'b1),

        .boot2bus_req_valid_i  (1'b0),
        .boot2bus_req_write_i  (1'b0),
        .boot2bus_req_addr_i   (32'd0),
        .boot2bus_req_size_i   (3'd2),
        .boot2bus_req_wdata_i  (32'd0),
        .bus2boot_req_ready_o  (),
        .bus2boot_rsp_valid_o  (),
        .bus2boot_rsp_data_o   (),
        .bus2boot_rsp_err_o    (),
        .boot2bus_rsp_ready_i  (1'b1),

        .bridge2apb_paddr_o    (),
        .bridge2apb_pwrite_o   (),
        .bridge2apb_pwdata_o   (),
        .bridge2apb_pstrb_o    (),
        .bridge2apb_pprot_o    (),
        .bridge2apb_psel_o     (),
        .bridge2apb_penable_o  (),
        .apb2bridge_prdata_i   (32'd0),
        .apb2bridge_pready_i   (1'b1),
        .apb2bridge_pslverr_i  (1'b0)
    );

    // B. 独立监视。禁止端口冲突、借旧主机取指、越界读和运行时写 ROM。
    integer requests  = 0;
    integer responses = 0;
    integer reads     = 0;

    always @(posedge clk) begin
        if (rst_n) begin
            if (dut.u_master.take_if !== 1'b0) begin
                $fatal(1, "IF entered AHB master");
            end

            if (dut.u_rom.memory_write_enable !== 1'b0) begin
                $fatal(1, "unexpected ROM write");
            end

            if (dut.u_rom.if_read_enable) begin
                if (dut.u_rom.memory_read_enable || dut.u_rom.if_bad_addr ||
                    !req || !ready) begin
                    $fatal(1, "ROM collision or invalid IF read");
                end
                reads <= reads + 1;
            end

            if (req && ready) begin
                requests <= requests + 1;
            end

            if (valid && accept) begin
                responses <= responses + 1;
            end
        end
    end

    initial begin
        repeat (200) @(posedge clk);
        $fatal(1, "timeout");
    end

    // C. 只在采样沿核对响应，不改变激励。valid、错误位、数据均不能是 X。
    task check_if;
        input [31:0] expected;
        input        expected_fault;
        begin
            if (valid !== 1'b1 || fault !== expected_fault ||
                instr !== expected) begin
                $fatal(1, "IF pc=%h valid=%b fault=%b data=%h",
                       pc, valid, fault, instr);
            end
        end
    endtask

    // 第一个上升沿接收地址并读，同步输出在下一个上升沿被消费。
    // 任务退出时位于下降沿，下一笔可以直接设置新地址。
    task finish_if;
        input [31:0] expected;
        input        expected_fault;
        begin
            @(posedge clk);
            if (req !== 1'b1 || ready !== 1'b1 || valid !== 1'b0) begin
                $fatal(1, "IF request not accepted");
            end

            @(negedge clk);
            req    = 1'b0;
            accept = 1'b1;

            @(posedge clk);
            check_if(expected, expected_fault);

            @(negedge clk);
            accept = 1'b0;
        end
    endtask

    // D. 预装两端的不同数据，先验证 BOOT 隔离，再验证边界与故障。
    initial begin : stimulus
        dut.u_rom.u_rom.u_mem.mem[0]     = A;
        dut.u_rom.u_rom.u_mem.mem[16383] = B;
        dut.u_ram.u_ram.u_mem.mem[0]     = 32'h1357_2468;

        repeat (3) @(negedge clk);
        rst_n = 1'b1;
        req   = 1'b1;

        @(posedge clk);
        if (ready !== 1'b0 || valid !== 1'b0) begin
            $fatal(1, "IF active during BOOT");
        end

        @(negedge clk);
        boot = 1'b0;

        // ROM 在这个上升沿采样运行资格，首笔请求保持到下一沿。
        @(posedge clk);
        if (ready !== 1'b0) begin
            $fatal(1, "IF enabled before registered RUN");
        end
        @(negedge clk);
        finish_if(A, 1'b0);

        req = 1'b1;
        pc  = LAST;
        finish_if(B, 1'b0);

        req = 1'b1;
        pc  = 32'h0001_0000;
        finish_if(32'd0, 1'b1);

        req = 1'b1;
        pc  = 32'h0000_0002;
        finish_if(32'd0, 1'b1);

        // E. 同沿送 IF 首字和 LSU 末字。IF 暂不接收，AHB 将读出另一字。
        req       = 1'b1;
        pc        = FIRST;
        data_req  = 1'b1;
        data_addr = LAST;

        @(posedge clk);
        if (ready !== 1'b1 || data_ready !== 1'b1) begin
            $fatal(1, "parallel IF and LSU request");
        end

        @(negedge clk);
        req      = 1'b0;
        data_req = 1'b0;

        // 同拍原生请求时，IF 已完成同步读，AHB 刚进入地址相位。
        @(posedge clk);
        check_if(A, 1'b0);
        if (dut.u_rom.address_accept !== 1'b1 || ready !== 1'b0) begin
            $fatal(1, "IF must hold its response during AHB address");
        end

        @(posedge clk);
        check_if(A, 1'b0);
        if (dut.u_rom.memory_read_enable !== 1'b1) begin
            $fatal(1, "missing AHB read");
        end

        repeat (2) begin
            @(posedge clk);
            check_if(A, 1'b0);
        end
        if (data_valid !== 1'b1 || data_error !== 1'b0 || data_out !== B) begin
            $fatal(1, "LSU response lost");
        end

        @(negedge clk);
        accept = 1'b1;
        @(posedge clk);
        check_if(A, 1'b0);

        // F. 先送 LSU，再于 AHB 地址相位送 IF。地址、准备、完成三拍都等待。
        @(negedge clk);
        accept   = 1'b0;
        data_req = 1'b1;
        @(posedge clk);
        if (data_ready !== 1'b1) begin
            $fatal(1, "LSU request not accepted");
        end

        @(negedge clk);
        data_req = 1'b0;
        req      = 1'b1;
        repeat (3) begin
            @(posedge clk);
            if (ready !== 1'b0 || valid !== 1'b0) begin
                $fatal(1, "IF did not yield to AHB ROM");
            end
        end

        @(negedge clk);
        if (data_valid !== 1'b1 || data_error !== 1'b0 || data_out !== B) begin
            $fatal(1, "priority read mismatch");
        end
        finish_if(A, 1'b0);

        // G. N 接收本地 RAM 请求，N+1 两个阵列同时读，N+2 同时消费。
        data_req  = 1'b1;
        data_addr = RAM;

        @(posedge clk);
        if (data_ready !== 1'b1 || dut.u_ram.local_fire !== 1'b1 ||
            dut.u_master.take_lsu !== 1'b0) begin
            $fatal(1, "RAM did not bypass AHB");
        end

        @(negedge clk);
        data_req = 1'b0;
        req      = 1'b1;
        pc       = LAST;

        @(posedge clk);
        if (ready !== 1'b1 || valid !== 1'b0 || data_valid !== 1'b0 ||
            dut.u_rom.if_read_enable !== 1'b1 || dut.u_ram.mem_read !== 1'b1) begin
            $fatal(1, "IF and RAM must read together");
        end

        @(negedge clk);
        req    = 1'b0;
        accept = 1'b1;

        @(posedge clk);
        check_if(B, 1'b0);
        if (data_valid !== 1'b1 || data_error !== 1'b0 ||
            data_out !== 32'h1357_2468) begin
            $fatal(1, "RAM response mismatch");
        end

        // H. RUN 尝试写 ROM 应失败，随后重读首字必须不变。
        @(negedge clk);
        accept    = 1'b0;
        data_req  = 1'b1;
        data_we   = 1'b1;
        data_addr = FIRST;
        @(posedge clk);
        if (data_ready !== 1'b1) begin
            $fatal(1, "write not accepted");
        end

        @(negedge clk);
        data_req = 1'b0;
        data_we  = 1'b0;
        wait (data_valid === 1'b1);
        @(posedge clk);
        if (data_error !== 1'b1) begin
            $fatal(1, "missing ROM protection");
        end

        @(negedge clk);
        req = 1'b1;
        pc  = FIRST;
        finish_if(A, 1'b0);

        // I. 最后一笔响应在背压中复位。保留累计值检查恰好取消一笔。
        req = 1'b1;
        @(posedge clk);
        if (ready !== 1'b1) begin
            $fatal(1, "last request not accepted");
        end
        @(negedge clk);
        req = 1'b0;
        @(posedge clk);
        check_if(A, 1'b0);

        @(negedge clk);
        rst_n = 1'b0;
        boot  = 1'b1;
        repeat (2) @(negedge clk);
        rst_n = 1'b1;
        @(posedge clk);
        if (valid !== 1'b0 || ready !== 1'b0) begin
            $fatal(1, "stale response after reset");
        end

        if (requests != 9 || responses != 8 || reads != 7) begin
            $fatal(1, "counts req=%0d rsp=%0d reads=%0d",
                   requests, responses, reads);
        end

        $display("PASS: P11 IF ROM direct req=%0d rsp=%0d reads=%0d",
                 requests, responses, reads);
        $finish;
    end
endmodule
