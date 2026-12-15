`timescale 1ns / 1ps

// 只验下载保持输入：真实UART下载hello，GPIO没有激励或检查。
module tb_download_hold_s93c;
    localparam integer CPB = 16;
    localparam integer BIT_NS = CPB * 20;
    localparam integer QUALIFY = 4;

    reg clk = 0;
    reg rst_n = 0;
    reg rx = 1;
    reg download_pin = 1;
    wire tx;
    wire [35:0] unused_gpio;

    board_top #(
        .CLKS_PER_BIT           (CPB),
        .DOWNLOAD_STABLE_CYCLES (QUALIFY)
    ) dut (
        .clk_i         (clk),
        .rst_ni        (rst_n),
        .uart_rx_i     (rx),
        .download_en_i (download_pin),
        .gpio_io       (unused_gpio),
        .uart_tx_o     (tx)
    );

    reg [4095:0] folder;
    reg [31:0] layout [0:31];
    reg [7:0] requests [0:1023];
    reg [7:0] expected [0:255];
    reg [7:0] decoded;
    integer seen = 0;
    integer limit = 0;
    integer frame_index;
    integer byte_index;
    integer bit_index;
    integer age;
    integer starts = 0;
    reg cpu_previous = 0;
    reg checking_hold = 0;

    always #10 clk = ~clk;

    // TX从引脚独立解码，逐字节核对六个应答及首行hello。
    initial begin
        forever begin
            @(negedge tx);
            if (rst_n) begin
                #(BIT_NS/2);
                if (tx !== 0) $fatal(1, "hold TX start");
                for (bit_index = 0; bit_index < 8; bit_index = bit_index+1) begin
                    #(BIT_NS);
                    decoded[bit_index] = tx;
                end
                #(BIT_NS);
                if (tx !== 1 || seen >= limit || decoded !== expected[seen])
                    $fatal(1, "hold serial byte=%0d got=%h expected=%h", seen, decoded, expected[seen]);
                seen = seen+1;
            end
        end
    end

    task send_byte;
        input [7:0] value;
        integer bit_number;
        begin
            #7;
            rx = 0;
            #(BIT_NS);
            for (bit_number = 0; bit_number < 8; bit_number = bit_number+1) begin
                rx = value[bit_number];
                #(BIT_NS);
            end
            rx = 1;
            #(BIT_NS);
        end
    endtask

    // CPU复位只观察、不强制。高电平保持阶段不能出现启动边沿。
    always @(posedge clk) begin
        #1;
        if (rst_n) begin
            if (dut.soc_top_inst.cpu_rst_n && !cpu_previous) starts = starts+1;
            cpu_previous = dut.soc_top_inst.cpu_rst_n;
            if (checking_hold && dut.soc_top_inst.cpu_rst_n !== 0)
                $fatal(1, "CPU released while download input held HIGH");
            if (dut.soc_top_inst.cpu.trap_enter) $fatal(1, "hello trapped");
        end
    end

    initial begin
        if (!$value$plusargs("VECTOR_DIR=%s", folder)) $fatal(1, "missing VECTOR_DIR");
        $readmemh({folder, "/layout.mem"}, layout, 0, 31);
        $readmemh({folder, "/requests.mem"}, requests, 0, layout[2]-1);
        $readmemh({folder, "/expected.mem"}, expected, 0, layout[3]-1);
        repeat (8) @(negedge clk);
        rst_n = 1;
        checking_hold = 1;
        repeat (10*CPB+10) @(negedge clk);

        for (frame_index = 0; frame_index < layout[1]; frame_index = frame_index+1) begin
            limit = layout[6+3*frame_index];
            for (byte_index = 0; byte_index < layout[5+3*frame_index]; byte_index = byte_index+1)
                send_byte(requests[layout[4+3*frame_index]+byte_index]);
            wait (seen == limit && dut.soc_top_inst.uart_idle);
        end
        if (!dut.soc_top_inst.image_valid || !dut.soc_top_inst.mode_boot || starts != 0)
            $fatal(1, "image/RUN ACK did not remain in boot hold");

        // ACK全部发完后继续保持高，两字符期间TX空闲且CPU保持复位。
        repeat (20*CPB) begin
            @(negedge clk);
            if (tx !== 1 || seen != limit || dut.soc_top_inst.cpu_rst_n !== 0)
                $fatal(1, "hold window not silent/reset");
        end
        $display("HOLD PASS: six replies, image valid, RUN armed, CPU reset, TX silent");

        // 小于资格门限的低脉冲不能启动；返回高后清除累计。
        @(negedge clk);
        download_pin = 0;
        repeat (QUALIFY-1) @(negedge clk);
        download_pin = 1;
        repeat (QUALIFY+4) @(negedge clk);
        if (dut.soc_top_inst.control.download_hold !== 1 || starts != 0)
            $fatal(1, "short LOW pulse released CPU");

        // 不复位、不发第二个RUN；原始输入经过两级同步及N次稳定采样。
        limit = layout[3];
        @(negedge clk);
        download_pin = 0;
        for (age = 1; age <= QUALIFY+2; age = age+1) begin
            @(posedge clk);
            #2;
            if (age < QUALIFY+2 && dut.soc_top_inst.control.download_hold !== 1)
                $fatal(1, "early filtered release age=%0d", age);
            if (age == QUALIFY+2 && dut.soc_top_inst.control.download_hold !== 0)
                $fatal(1, "missing filtered release");
        end
        checking_hold = 0;
        wait (seen == layout[3] && dut.soc_top_inst.uart_idle);
        if (starts != 1 || dut.soc_top_inst.mode_boot || !dut.soc_top_inst.cpu_rst_n)
            $fatal(1, "release did not start exactly one CPU run");
        $display("PASS: DOWNLOAD_HOLD frames=6 high_blocks=1 short_low_rejected=1 release_starts=1 no_reset_no_second_RUN=1");
        $finish;
    end

    initial begin
        #100000000;
        $fatal(1, "download hold watchdog");
    end
endmodule