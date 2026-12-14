`timescale 1ns / 1ps

// 全链路仅通过串行引脚下载；CPU复位由真实boot_ctrl驱动，没有手动释放或存储预填。
module board_boot_case_s75e #(
    parameter integer CPB = 16
) (
    input wire clk,
    output reg passed = 0
);
    localparam integer BIT_NS = 20 * CPB;
    reg rst_n = 0;
    reg serial_rx = 1;
    reg raw_switch = 0;
    wire serial_tx;
    wire cpu_rst_n;
    wire mode_boot;
    wire image_valid;
    wire [2:0] session;
    wire run_ack_done;
    wire downloader_idle;
    wire uart_idle;
    wire rx_idle;
    wire uart_boot;
    wire uart_run_valid;
    wire uart_run_ready;
    wire irq_timer;
    wire irq_uart;



    // CPU与总线、下载器与UART、桥与真实外设均为实际连线，无请求或响应替身。
    wire if2bus_req_valid, bus2if_req_ready, bus2if_rsp_valid, bus2if_rsp_err, if2bus_rsp_ready;
    wire [31:0] if2bus_req_addr, bus2if_rsp_data;
    wire lsu2bus_req_valid, lsu2bus_req_write, bus2lsu_req_ready;
    wire bus2lsu_rsp_valid, bus2lsu_rsp_err, lsu2bus_rsp_ready;
    wire [31:0] lsu2bus_req_addr, lsu2bus_req_wdata, bus2lsu_rsp_data;
    wire [2:0] lsu2bus_req_size;
    wire boot2bus_req_valid, boot2bus_req_write, bus2boot_req_ready;
    wire bus2boot_rsp_valid, bus2boot_rsp_err, boot2bus_rsp_ready;
    wire [31:0] boot2bus_req_addr, boot2bus_req_wdata, bus2boot_rsp_data;
    wire [2:0] boot2bus_req_size;
    wire uart2boot_rx_valid, boot2uart_rx_ready, boot2uart_tx_valid, uart2boot_tx_ready;
    wire [7:0] uart2boot_rx_data, boot2uart_tx_data;
    wire [31:0] bridge2apb_paddr, bridge2apb_pwdata, apb2bridge_prdata;
    wire [3:0] bridge2apb_pstrb;
    wire [2:0] bridge2apb_pprot;
    wire bridge2apb_pwrite, bridge2apb_psel, bridge2apb_penable;
    wire apb2bridge_pready, apb2bridge_pslverr;
    wire bus_idle;


    tri [35:0] gpio_pins;
    // 测试外部只驱动GPIO0，其余输入高阻；GPIO35由CPU软件开启输出。
    assign gpio_pins[0] = 1'b0;
    board_top #(
        .CLKS_PER_BIT(CPB),
        .DOWNLOAD_STABLE_CYCLES(4),
        .INTER_BYTE_TIMEOUT(32*CPB),
        .FRAME_TIMEOUT(6000*CPB)
    ) dut (
        .clk_i(clk),
        .rst_ni(rst_n),
        .uart_rx_i(serial_rx),
        .download_en_i(raw_switch),
        .gpio_io(gpio_pins),
        .uart_tx_o(serial_tx)
    );
    assign cpu_rst_n = dut.soc_top_inst.cpu_rst_n;
    assign mode_boot = dut.soc_top_inst.mode_boot;
    assign image_valid = dut.soc_top_inst.image_valid;
    assign session = dut.soc_top_inst.session;
    assign run_ack_done = dut.soc_top_inst.run_ack_done;
    assign downloader_idle = dut.soc_top_inst.downloader_idle;
    assign uart_idle = dut.soc_top_inst.uart_idle;
    assign rx_idle = dut.soc_top_inst.rx_idle;
    assign uart_boot = dut.soc_top_inst.uart_boot;
    assign uart_run_valid = dut.soc_top_inst.uart_run_valid;
    assign uart_run_ready = dut.soc_top_inst.uart_run_ready;
    assign irq_timer = dut.soc_top_inst.irq_timer;
    assign irq_uart = dut.soc_top_inst.irq_uart;
    assign if2bus_req_valid = dut.soc_top_inst.if2bus_req_valid;
    assign bus2if_req_ready = dut.soc_top_inst.bus2if_req_ready;
    assign bus2if_rsp_valid = dut.soc_top_inst.bus2if_rsp_valid;
    assign bus2if_rsp_err = dut.soc_top_inst.bus2if_rsp_err;
    assign if2bus_rsp_ready = dut.soc_top_inst.if2bus_rsp_ready;
    assign if2bus_req_addr = dut.soc_top_inst.if2bus_req_addr;
    assign bus2if_rsp_data = dut.soc_top_inst.bus2if_rsp_data;
    assign lsu2bus_req_valid = dut.soc_top_inst.lsu2bus_req_valid;
    assign lsu2bus_req_write = dut.soc_top_inst.lsu2bus_req_write;
    assign bus2lsu_req_ready = dut.soc_top_inst.bus2lsu_req_ready;
    assign bus2lsu_rsp_valid = dut.soc_top_inst.bus2lsu_rsp_valid;
    assign bus2lsu_rsp_err = dut.soc_top_inst.bus2lsu_rsp_err;
    assign lsu2bus_rsp_ready = dut.soc_top_inst.lsu2bus_rsp_ready;
    assign lsu2bus_req_addr = dut.soc_top_inst.lsu2bus_req_addr;
    assign lsu2bus_req_wdata = dut.soc_top_inst.lsu2bus_req_wdata;
    assign bus2lsu_rsp_data = dut.soc_top_inst.bus2lsu_rsp_data;
    assign lsu2bus_req_size = dut.soc_top_inst.lsu2bus_req_size;
    assign boot2bus_req_valid = dut.soc_top_inst.boot2bus_req_valid;
    assign boot2bus_req_write = dut.soc_top_inst.boot2bus_req_write;
    assign bus2boot_req_ready = dut.soc_top_inst.bus2boot_req_ready;
    assign bus2boot_rsp_valid = dut.soc_top_inst.bus2boot_rsp_valid;
    assign bus2boot_rsp_err = dut.soc_top_inst.bus2boot_rsp_err;
    assign boot2bus_rsp_ready = dut.soc_top_inst.boot2bus_rsp_ready;
    assign boot2bus_req_addr = dut.soc_top_inst.boot2bus_req_addr;
    assign boot2bus_req_wdata = dut.soc_top_inst.boot2bus_req_wdata;
    assign bus2boot_rsp_data = dut.soc_top_inst.bus2boot_rsp_data;
    assign boot2bus_req_size = dut.soc_top_inst.boot2bus_req_size;
    assign uart2boot_rx_valid = dut.soc_top_inst.uart2boot_rx_valid;
    assign boot2uart_rx_ready = dut.soc_top_inst.boot2uart_rx_ready;
    assign boot2uart_tx_valid = dut.soc_top_inst.boot2uart_tx_valid;
    assign uart2boot_tx_ready = dut.soc_top_inst.uart2boot_tx_ready;
    assign uart2boot_rx_data = dut.soc_top_inst.uart2boot_rx_data;
    assign boot2uart_tx_data = dut.soc_top_inst.boot2uart_tx_data;
    assign bridge2apb_paddr = dut.soc_top_inst.bridge2apb_paddr;
    assign bridge2apb_pwdata = dut.soc_top_inst.bridge2apb_pwdata;
    assign apb2bridge_prdata = dut.soc_top_inst.apb2bridge_prdata;
    assign bridge2apb_pstrb = dut.soc_top_inst.bridge2apb_pstrb;
    assign bridge2apb_pprot = dut.soc_top_inst.bridge2apb_pprot;
    assign bridge2apb_pwrite = dut.soc_top_inst.bridge2apb_pwrite;
    assign bridge2apb_psel = dut.soc_top_inst.bridge2apb_psel;
    assign bridge2apb_penable = dut.soc_top_inst.bridge2apb_penable;
    assign apb2bridge_pready = dut.soc_top_inst.apb2bridge_pready;
    assign apb2bridge_pslverr = dut.soc_top_inst.apb2bridge_pslverr;
    assign bus_idle = dut.soc_top_inst.bus_idle;


    // 1. 独立黄金镜像：48字节程序，末尾再下载4字节NOP供年轻错路径预取。
    function [31:0] image_word;
        input integer index;
        begin
            case (index)
                0: image_word = 32'h10000137;
                1: image_word = 32'h00700093;
                2: image_word = 32'h00112023;
                3: image_word = 32'h00012183;
                4: image_word = 32'h40000337;
                5: image_word = 32'h00800393;
                6: image_word = 32'h00732223;
                7: image_word = 32'h00732623;
                8: image_word = 32'h30000237;
                9: image_word = 32'h04100293;
                10: image_word = 32'h00522023;
                11: image_word = 32'h0000006F;
                12: image_word = 32'h00000013;
                default: $fatal(1,"instruction request outside downloaded image");
            endcase
        end
    endfunction

    reg [7:0] request [0:127];
    reg [7:0] expected [0:1023];
    integer request_count = 0;
    integer expected_count = 0;
    integer host_seen = 0;
    integer transactions = 0;
    reg [7:0] decoded;
    integer bit_number;
    integer i;
    time serial_stop_end = 0;

    // 2. 主机接收器只看TX引脚；逐字节比较包含头、载荷、CRC、转义和边界的黄金应答。
    initial begin
        forever begin
            @(negedge serial_tx);
            if (rst_n) begin
                #(BIT_NS/2);
                if (serial_tx !== 0) $fatal(1,"serial TX start");
                for (bit_number = 0; bit_number < 8; bit_number = bit_number+1) begin
                    #(BIT_NS);
                    decoded[bit_number] = serial_tx;
                end
                #(BIT_NS);
                if (serial_tx !== 1) $fatal(1,"serial TX stop");
                serial_stop_end = $time + BIT_NS/2;
                if (host_seen >= expected_count || decoded !== expected[host_seen])
                    $fatal(1,"golden mismatch cpb=%0d byte=%0d actual=%h expected=%h",CPB,host_seen,decoded,expected[host_seen]);
                host_seen = host_seen+1;
            end
        end
    end

    task host_byte;
        input [7:0] value;
        integer b;
        begin
            #7;
            serial_rx = 0;
            #(BIT_NS);
            for (b = 0; b < 8; b = b+1) begin
                serial_rx = value[b];
                #(BIT_NS);
            end
            serial_rx = 1;
            #(BIT_NS);
        end
    endtask

    task load_transaction;
        input integer id;
        begin
            case (id)
                0: begin
                    request_count = 18;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h04;
                    request[3] = 8'h00;
                    request[4] = 8'h00;
                    request[5] = 8'h00;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h00;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'h82;
                    request[14] = 8'hF9;
                    request[15] = 8'hA9;
                    request[16] = 8'h50;
                    request[17] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h81;
                    expected[expected_count+3] = 8'h00;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h00;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h08;
                    expected[expected_count+14] = 8'h00;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'h82;
                    expected[expected_count+18] = 8'hD7;
                    expected[expected_count+19] = 8'h51;
                    expected[expected_count+20] = 8'hF4;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                1: begin
                    request_count = 30;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h01;
                    request[3] = 8'h00;
                    request[4] = 8'h00;
                    request[5] = 8'h00;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h0C;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'h34;
                    request[14] = 8'h00;
                    request[15] = 8'h00;
                    request[16] = 8'h00;
                    request[17] = 8'h00;
                    request[18] = 8'h00;
                    request[19] = 8'h00;
                    request[20] = 8'h00;
                    request[21] = 8'h33;
                    request[22] = 8'h31;
                    request[23] = 8'h2A;
                    request[24] = 8'h3D;
                    request[25] = 8'hB1;
                    request[26] = 8'hC3;
                    request[27] = 8'hAE;
                    request[28] = 8'hF9;
                    request[29] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h80;
                    expected[expected_count+3] = 8'h00;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h00;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h00;
                    expected[expected_count+14] = 8'h01;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'hB2;
                    expected[expected_count+18] = 8'h4E;
                    expected[expected_count+19] = 8'hDC;
                    expected[expected_count+20] = 8'h89;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                2: begin
                    request_count = 70;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h02;
                    request[3] = 8'h01;
                    request[4] = 8'h00;
                    request[5] = 8'h00;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h34;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'h37;
                    request[14] = 8'h01;
                    request[15] = 8'h00;
                    request[16] = 8'h10;
                    request[17] = 8'h93;
                    request[18] = 8'h00;
                    request[19] = 8'h70;
                    request[20] = 8'h00;
                    request[21] = 8'h23;
                    request[22] = 8'h20;
                    request[23] = 8'h11;
                    request[24] = 8'h00;
                    request[25] = 8'h83;
                    request[26] = 8'h21;
                    request[27] = 8'h01;
                    request[28] = 8'h00;
                    request[29] = 8'h37;
                    request[30] = 8'h03;
                    request[31] = 8'h00;
                    request[32] = 8'h40;
                    request[33] = 8'h93;
                    request[34] = 8'h03;
                    request[35] = 8'h80;
                    request[36] = 8'h00;
                    request[37] = 8'h23;
                    request[38] = 8'h22;
                    request[39] = 8'h73;
                    request[40] = 8'h00;
                    request[41] = 8'h23;
                    request[42] = 8'h26;
                    request[43] = 8'h73;
                    request[44] = 8'h00;
                    request[45] = 8'h37;
                    request[46] = 8'h02;
                    request[47] = 8'h00;
                    request[48] = 8'h30;
                    request[49] = 8'h93;
                    request[50] = 8'h02;
                    request[51] = 8'h10;
                    request[52] = 8'h04;
                    request[53] = 8'h23;
                    request[54] = 8'h20;
                    request[55] = 8'h52;
                    request[56] = 8'h00;
                    request[57] = 8'h6F;
                    request[58] = 8'h00;
                    request[59] = 8'h00;
                    request[60] = 8'h00;
                    request[61] = 8'h13;
                    request[62] = 8'h00;
                    request[63] = 8'h00;
                    request[64] = 8'h00;
                    request[65] = 8'hE6;
                    request[66] = 8'h47;
                    request[67] = 8'hF0;
                    request[68] = 8'h6C;
                    request[69] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h80;
                    expected[expected_count+3] = 8'h01;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h34;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h00;
                    expected[expected_count+14] = 8'h01;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'hBF;
                    expected[expected_count+18] = 8'hA2;
                    expected[expected_count+19] = 8'hFC;
                    expected[expected_count+20] = 8'h03;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                3: begin
                    request_count = 18;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h03;
                    request[3] = 8'h02;
                    request[4] = 8'h00;
                    request[5] = 8'h34;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h00;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'hBB;
                    request[14] = 8'h61;
                    request[15] = 8'hE0;
                    request[16] = 8'h7C;
                    request[17] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h81;
                    expected[expected_count+3] = 8'h02;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h34;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h07;
                    expected[expected_count+14] = 8'h05;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'hE9;
                    expected[expected_count+18] = 8'hCC;
                    expected[expected_count+19] = 8'hB8;
                    expected[expected_count+20] = 8'h5C;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                4: begin
                    request_count = 18;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h04;
                    request[3] = 8'h03;
                    request[4] = 8'h00;
                    request[5] = 8'h00;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h00;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'h81;
                    request[14] = 8'h42;
                    request[15] = 8'h9E;
                    request[16] = 8'hBB;
                    request[17] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h81;
                    expected[expected_count+3] = 8'h03;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h34;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h09;
                    expected[expected_count+14] = 8'h05;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'hAC;
                    expected[expected_count+18] = 8'h5A;
                    expected[expected_count+19] = 8'h68;
                    expected[expected_count+20] = 8'h21;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                5: begin
                    request_count = 30;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h01;
                    request[3] = 8'h00;
                    request[4] = 8'h00;
                    request[5] = 8'h00;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h0C;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'h34;
                    request[14] = 8'h00;
                    request[15] = 8'h00;
                    request[16] = 8'h00;
                    request[17] = 8'h00;
                    request[18] = 8'h00;
                    request[19] = 8'h00;
                    request[20] = 8'h00;
                    request[21] = 8'h32;
                    request[22] = 8'h31;
                    request[23] = 8'h2A;
                    request[24] = 8'h3D;
                    request[25] = 8'hD4;
                    request[26] = 8'hA4;
                    request[27] = 8'h12;
                    request[28] = 8'h41;
                    request[29] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h80;
                    expected[expected_count+3] = 8'h00;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h00;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h00;
                    expected[expected_count+14] = 8'h01;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'hB2;
                    expected[expected_count+18] = 8'h4E;
                    expected[expected_count+19] = 8'hDC;
                    expected[expected_count+20] = 8'h89;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                6: begin
                    request_count = 18;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h03;
                    request[3] = 8'h02;
                    request[4] = 8'h00;
                    request[5] = 8'h34;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h00;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'hBB;
                    request[14] = 8'h61;
                    request[15] = 8'hE0;
                    request[16] = 8'h7C;
                    request[17] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h80;
                    expected[expected_count+3] = 8'h02;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h34;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h00;
                    expected[expected_count+14] = 8'h03;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'h0A;
                    expected[expected_count+18] = 8'h53;
                    expected[expected_count+19] = 8'h19;
                    expected[expected_count+20] = 8'h7C;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                7: begin
                    request_count = 18;
                    request[0] = 8'h7E;
                    request[1] = 8'h01;
                    request[2] = 8'h04;
                    request[3] = 8'h03;
                    request[4] = 8'h00;
                    request[5] = 8'h00;
                    request[6] = 8'h00;
                    request[7] = 8'h00;
                    request[8] = 8'h00;
                    request[9] = 8'h00;
                    request[10] = 8'h00;
                    request[11] = 8'h00;
                    request[12] = 8'h00;
                    request[13] = 8'h81;
                    request[14] = 8'h42;
                    request[15] = 8'h9E;
                    request[16] = 8'hBB;
                    request[17] = 8'h7E;
                    expected[expected_count+0] = 8'h7E;
                    expected[expected_count+1] = 8'h01;
                    expected[expected_count+2] = 8'h80;
                    expected[expected_count+3] = 8'h03;
                    expected[expected_count+4] = 8'h00;
                    expected[expected_count+5] = 8'h34;
                    expected[expected_count+6] = 8'h00;
                    expected[expected_count+7] = 8'h00;
                    expected[expected_count+8] = 8'h00;
                    expected[expected_count+9] = 8'h04;
                    expected[expected_count+10] = 8'h00;
                    expected[expected_count+11] = 8'h00;
                    expected[expected_count+12] = 8'h00;
                    expected[expected_count+13] = 8'h00;
                    expected[expected_count+14] = 8'h04;
                    expected[expected_count+15] = 8'h00;
                    expected[expected_count+16] = 8'h00;
                    expected[expected_count+17] = 8'hF9;
                    expected[expected_count+18] = 8'hA4;
                    expected[expected_count+19] = 8'h59;
                    expected[expected_count+20] = 8'hE4;
                    expected[expected_count+21] = 8'h7E;
                    expected_count = expected_count + 22;
                end
                default: $fatal(1,"unknown golden transaction");
            endcase
        end
    endtask

    task transaction;
        input integer id;
        begin
            load_transaction(id);
            for (i = 0; i < request_count; i = i+1) host_byte(request[i]);
            wait (host_seen == expected_count);
            wait (uart_idle);
            #1;
            if ($time < serial_stop_end || serial_tx !== 1) $fatal(1,"reply not physically drained");
            transactions = transactions+1;
        end
    endtask

    // 3. 每个系统复位周期独立计数。复位不清ROM，下一会话必须重新建立image_valid。
    integer boot_requests = 0;
    integer boot_responses = 0;
    integer rom_writes = 0;
    integer boot_rom_reads = 0;
    integer if_requests = 0;
    integer if_responses = 0;
    integer lsu_requests = 0;
    integer lsu_responses = 0;
    integer ram_writes = 0;
    integer apb_writes = 0;
    integer commits = 0;
    integer loop_commits = 0;
    integer switches = 0;
    integer release_age = -1;
    reg if_pending = 0;
    reg [31:0] saved_if_addr;
    reg saved_boot_write;
    reg [31:0] saved_boot_addr;
    integer first_commit_cycle = -1;
    integer cpu_cycles = 0;

    always @(posedge clk) begin
        if (!rst_n) begin
            boot_requests = 0;
            boot_responses = 0;
            rom_writes = 0;
            boot_rom_reads = 0;
            if_requests = 0;
            if_responses = 0;
            lsu_requests = 0;
            lsu_responses = 0;
            ram_writes = 0;
            apb_writes = 0;
            commits = 0;
            loop_commits = 0;
            switches = 0;
            release_age = -1;
            if_pending = 0;
            first_commit_cycle = -1;
            cpu_cycles = 0;
        end else begin
            // 复位隔离检查：公开native请求不能仅依赖master忽略CPU来掩盖提前执行。
            if (!cpu_rst_n && (if2bus_req_valid || lsu2bus_req_valid || dut.soc_top_inst.cpu.wb_we))
                $fatal(1,"CPU activity while reset asserted");
            if (mode_boot && cpu_rst_n) $fatal(1,"CPU released in BOOT");
            if (!mode_boot && (boot2bus_req_valid || bus2boot_rsp_valid))
                $fatal(1,"BOOT traffic survived ownership handoff");
            if (uart_run_valid && uart_run_ready) begin
                switches = switches+1;
                release_age = 0;
                if (!image_valid || !uart_idle || !bus_idle || cpu_rst_n ||
                    boot_requests != 26 || boot_responses != 26 || rom_writes != 13 || boot_rom_reads != 13)
                    $fatal(1,"handoff before download verification drain");
            end else if (release_age >= 0) begin
                release_age = release_age+1;
            end

            if (boot2bus_req_valid && bus2boot_req_ready) begin
                if (!mode_boot || cpu_rst_n || boot2bus_req_size !== 2 || boot_requests >= 26 ||
                    boot2bus_req_addr !== 4*(boot_requests%13) || boot2bus_req_write !== (boot_requests < 13))
                    $fatal(1,"BOOT native sequence");
                if (boot2bus_req_write && boot2bus_req_wdata !== image_word(boot_requests%13))
                    $fatal(1,"BOOT data assembly");
                saved_boot_write = boot2bus_req_write;
                saved_boot_addr = boot2bus_req_addr;
                boot_requests = boot_requests+1;
            end
            if (bus2boot_rsp_valid && boot2bus_rsp_ready) begin
                if (bus2boot_rsp_err || (!saved_boot_write && bus2boot_rsp_data !== image_word(saved_boot_addr/4)))
                    $fatal(1,"BOOT actual ROM response");
                boot_responses = boot_responses+1;
            end
            if (dut.soc_top_inst.fabric.u_rom.memory_write_enable) begin
                if (!mode_boot || cpu_rst_n) $fatal(1,"ROM write during CPU execution");
                rom_writes = rom_writes+1;
            end
            if (mode_boot && dut.soc_top_inst.fabric.u_rom.memory_read_enable) boot_rom_reads = boot_rom_reads+1;
            if (dut.soc_top_inst.fabric.u_ram.mem_write) begin
                // 只检查阵列端口实际采样的地址、数据和字节使能。
                if (!cpu_rst_n || mode_boot ||
                    dut.soc_top_inst.fabric.u_ram.mem_word_addr !== 13'd0 ||
                    dut.soc_top_inst.fabric.u_ram.mem_wdata !== 32'd7 ||
                    dut.soc_top_inst.fabric.u_ram.mem_strobe !== 4'hf) begin
                    $fatal(1, "RAM signature write");
                end
                ram_writes = ram_writes+1;
            end
            if (bridge2apb_psel && bridge2apb_penable && apb2bridge_pready) begin
                if (apb2bridge_pslverr || !bridge2apb_pwrite || bridge2apb_pstrb !== 4'hF || !cpu_rst_n)
                    $fatal(1,"CPU production APB store");
                case (apb_writes)
                    0: if (bridge2apb_paddr !== 32'h40000004 || bridge2apb_pwdata !== 8) $fatal(1,"GPIO35 OUT");
                    1: if (bridge2apb_paddr !== 32'h4000000C || bridge2apb_pwdata !== 8) $fatal(1,"GPIO35 OE");
                    2: if (bridge2apb_paddr !== 32'h30000000 || bridge2apb_pwdata !== 65) $fatal(1,"UART A");
                    default: $fatal(1,"repeated APB side effect");
                endcase
                apb_writes = apb_writes+1;
            end

            if (cpu_rst_n) begin
                cpu_cycles = cpu_cycles+1;
                if (dut.soc_top_inst.cpu.trap_enter || dut.soc_top_inst.cpu.trap_return) $fatal(1,"unexpected CPU trap");
                // IF 最多一笔待响应。先核对旧响应，再登记本沿新地址。
                if (bus2if_rsp_valid && if2bus_rsp_ready) begin
                    if (!if_pending || bus2if_rsp_err !== 1'b0 ||
                        bus2if_rsp_data !== image_word(saved_if_addr/4)) begin
                        $fatal(1, "CPU IF address data pairing");
                    end

                    if_pending   = 0;
                    if_responses = if_responses + 1;
                end

                if (if2bus_req_valid && bus2if_req_ready) begin
                    if (if_pending || if2bus_req_addr[1:0] != 0 ||
                        if2bus_req_addr > 48 || release_age < 3 ||
                        (if_requests == 0 && if2bus_req_addr != 0)) begin
                        $fatal(1, "CPU first fetch PC0 or IF lifecycle");
                    end

                    saved_if_addr = if2bus_req_addr;
                    if_pending    = 1;
                    if_requests   = if_requests + 1;
                end
                if (lsu2bus_req_valid && bus2lsu_req_ready) begin
                    case (lsu_requests)
                        0: if (!lsu2bus_req_write || lsu2bus_req_addr !== 32'h10000000 || lsu2bus_req_wdata !== 7)
                               $fatal(1,"CPU RAM store request");
                        1: if (lsu2bus_req_write || lsu2bus_req_addr !== 32'h10000000)
                               $fatal(1,"CPU RAM load request");
                        2: if (!lsu2bus_req_write || lsu2bus_req_addr !== 32'h40000004 || lsu2bus_req_wdata !== 8)
                               $fatal(1,"CPU GPIO OUT request");
                        3: if (!lsu2bus_req_write || lsu2bus_req_addr !== 32'h4000000C || lsu2bus_req_wdata !== 8)
                               $fatal(1,"CPU GPIO OE request");
                        4: if (!lsu2bus_req_write || lsu2bus_req_addr !== 32'h30000000 || lsu2bus_req_wdata !== 65)
                               $fatal(1,"CPU UART store request");
                        default: $fatal(1,"repeated CPU side effect");
                    endcase
                    if (lsu2bus_req_size !== 2) $fatal(1,"CPU word access size");
                    lsu_requests = lsu_requests+1;
                end
                if (bus2lsu_rsp_valid && lsu2bus_rsp_ready) begin
                    if (bus2lsu_rsp_err || (lsu_responses == 1 && bus2lsu_rsp_data !== 7))
                        $fatal(1,"CPU LSU response");
                    lsu_responses = lsu_responses+1;
                end
                // 本用例无trap：valid_idex && consume_ex意味着该指令正常完成。
                if (dut.soc_top_inst.cpu.valid_idex && dut.soc_top_inst.cpu.consume_ex) begin
                    if (dut.soc_top_inst.cpu.pc_idex[1:0] != 0 || dut.soc_top_inst.cpu.pc_idex > 44 ||
                        dut.soc_top_inst.cpu.instr_idex !== image_word(dut.soc_top_inst.cpu.pc_idex/4) ||
                        (commits < 12 && dut.soc_top_inst.cpu.pc_idex !== 4*commits))
                        $fatal(1,"CPU commit order or wrong-path commit");
                    if (commits == 0) first_commit_cycle = cpu_cycles;
                    if (dut.soc_top_inst.cpu.pc_idex == 44) loop_commits = loop_commits+1;
                    commits = commits+1;
                end
            end
            #1;
            if (release_age >= 0 && release_age < 2 && cpu_rst_n) $fatal(1,"early reset release");
            if (release_age == 2 && !cpu_rst_n) $fatal(1,"missing two-edge reset release");
            if (uart_idle && $time < serial_stop_end) $fatal(1,"UART idle before stop end");
        end
    end

    task reset_system;
        begin
            @(negedge clk);
            rst_n = 0;
            raw_switch = 0;
            serial_rx = 1;
            #1;
            if (gpio_pins !== {35'bz,1'b0}) $fatal(1,"GPIO reset must release all outputs");
            if (cpu_rst_n || image_valid || !mode_boot || !uart_boot) $fatal(1,"async global reset");
            repeat (4) @(negedge clk);
            rst_n = 1;
            repeat (10*CPB+10) @(negedge clk);
        end
    endtask

    task assert_no_cpu;
        begin
            repeat (20) @(negedge clk);
            if (cpu_rst_n || !mode_boot || !uart_boot || switches != 0 || if_requests != 0 ||
                lsu_requests != 0 || commits != 0 || ram_writes != 0 || apb_writes != 0)
                $fatal(1,"unverified or unarmed image executed");
        end
    endtask

    // 4. 失败会话→复位→成功会话→运行后复位；旧BRAM内容不能绕过新会话的许可。
    initial begin
        reset_system;
        transaction(0);
        assert_no_cpu;
        transaction(1);
        transaction(2);
        transaction(3);
        if (session != 5 || image_valid || boot_requests != 26 || boot_responses != 26)
            $fatal(1,"bad image CRC accepted");
        transaction(4);
        assert_no_cpu;
        $display("S75E BAD_IMAGE cpb=%0d BOOT=26/26 ROM=13/13 CPU_IF=0 CRC_error=1 PASS",CPB);

        reset_system;
        transaction(5);
        transaction(2);
        transaction(6);
        if (!image_valid || session != 3) $fatal(1,"good END did not verify");
        assert_no_cpu;
        @(negedge clk);
        raw_switch = 1;
        repeat (8) @(negedge clk);
        transaction(7);
        transaction(7);
        assert_no_cpu;
        if (boot_requests != 26 || boot_responses != 26) $fatal(1,"RUN replay touched ROM");

        // 应用A只由真实CPU的store产生。先登记期望字节，再解除原始开关。
        expected[expected_count] = 8'h41;
        expected_count = expected_count+1;
        @(negedge clk);
        raw_switch = 0;
        wait (host_seen == expected_count && uart_idle && loop_commits >= 3);
        @(negedge clk);
        if (!cpu_rst_n || mode_boot || uart_boot || switches != 1 ||
            ram_writes != 1 || apb_writes != 3 || lsu_requests != 5 || lsu_responses != 5 ||
            dut.soc_top_inst.cpu.u_reg.reg_file[1] !== 7 || dut.soc_top_inst.cpu.u_reg.reg_file[2] !== 32'h10000000 ||
            dut.soc_top_inst.cpu.u_reg.reg_file[3] !== 7 || dut.soc_top_inst.cpu.u_reg.reg_file[4] !== 32'h30000000 ||
            dut.soc_top_inst.cpu.u_reg.reg_file[5] !== 65 || first_commit_cycle < 1)
            $fatal(1,"real CPU final architectural results");
        if (gpio_pins !== {1'b1,34'bz,1'b0} || dut.soc_top_inst.gpio_oe_o !== 36'h800000000 ||
            dut.soc_top_inst.gpio_out_o !== 36'h800000000) $fatal(1,"board GPIO35 actual drive");
        $display("S75E CPU cpb=%0d BOOT=26/26 ROM_W=13 LSU=5/5 RAM_W=1 APB_W=3 switch=1 first_commit_cycle=%0d commits=%0d IF=%0d/%0d TX=41 PASS",CPB,first_commit_cycle,commits,if_requests,if_responses);

        // 运行中开关变化不热抢占；最后全局复位清image_valid，保留旧ROM也不能再执行。
        raw_switch = 1;
        repeat (20) @(negedge clk);
        if (!cpu_rst_n || mode_boot) $fatal(1,"hot takeover");
        reset_system;
        transaction(0);
        assert_no_cpu;
        if (image_valid || session != 0 || boot_requests != 0 || rom_writes != 0 || transactions != 11)
            $fatal(1,"stale image restart or transaction count");
        $display("S75E RESET cpb=%0d replies=11 retained_ROM_blocked=1 CPU_IF=0 PASS",CPB);
        passed = 1;
    end
endmodule

module tb_board_boot_s75e;
    reg clk = 0;
    wire [1:0] passed;
    always #10 clk = ~clk;
    board_boot_case_s75e #(.CPB(16)) fast16 (.clk(clk),.passed(passed[0]));
    board_boot_case_s75e #(.CPB(434)) real434 (.clk(clk),.passed(passed[1]));
    initial begin
        wait (&passed);
        $display("PASS: S7.5e production board SoC serial CPU GPIO36 reset ownership");
        $finish;
    end
    initial begin
        #150000000;
        $fatal(1,"real CPU boot watchdog");
    end
endmodule