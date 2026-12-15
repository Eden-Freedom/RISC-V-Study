// Simulation-only image loader. Exercise the real CPU, memory fabric and APB.
`timescale 1ns/1ps
module tb_program;
    bit clk, rst_n;
    always #10 clk = !clk;
    soc_top #(.DOWNLOAD_STABLE_CYCLES(8)) dut (
        .clk_i(clk), .rst_ni(rst_n), .irq_external_i(1'b0),
        .uart_rx_i(1'b1), .download_en_i(1'b0), .gpio_in_i(36'd0),
        .gpio_out_o(), .gpio_oe_o(), .uart_tx_o()
    );

    string name, mode;
    string greeting = "hello world\015\012";
    logic [31:0] golden [0:35];
    wire [31:0] pc = dut.cpu.pc_idex;
    wire [31:0] x26 = dut.cpu.u_reg.reg_file[26];
    wire [31:0] x27 = dut.cpu.u_reg.reg_file[27];
    wire [31:0] test_num = dut.cpu.u_reg.reg_file[3];
    wire [31:0] result = dut.cpu.u_reg.reg_file[10];
    wire tx_write = dut.bridge2apb_psel && dut.bridge2apb_penable &&
        dut.apb2bridge_pready && dut.bridge2apb_pwrite && dut.bridge2apb_pstrb[0] &&
        dut.bridge2apb_paddr == 32'h30000000 && !dut.apb2bridge_pslverr;
    wire [7:0] tx_data = dut.bridge2apb_pwdata[7:0];

    `define RAM dut.fabric.u_ram.u_ram.u_mem.mem
    initial begin
        if (!$value$plusargs("NAME=%s", name) || !$value$plusargs("MODE=%s", mode))
            $fatal(1, "Missing NAME or MODE");
        $readmemh({name,".rom"}, dut.fabric.u_rom.u_rom.u_mem.mem);
        if (mode == "isa" || mode == "compliance")
            $readmemh({name,".ram"}, `RAM);
        if (mode == "compliance") begin
            $readmemh({name,".ref"}, golden);
            `RAM[8191] = 0;
        end
        repeat (8) @(negedge clk);
        rst_n = 1;
        repeat (4) @(negedge clk);
        force dut.image_valid = 1;
        force dut.run_ack_done = 1;
        @(negedge clk);
        release dut.run_ack_done;
        wait (dut.cpu_rst_n === 1'b1);
        @(negedge clk);
        release dut.image_valid;
    end

    initial begin
        @(negedge clk);
        repeat ((mode == "hello") ? 10000000 : 200000) @(posedge clk);
        $fatal(1, "timeout pc=%h x3=%h", pc, test_num);
    end

    int pos, lines;
    bit legacy_done;
    always @(posedge clk) if (dut.cpu_rst_n) begin
        legacy_done <= (x26 === 1 && dut.cpu.wb_we && dut.cpu.wb_addr == 27);
        if (dut.cpu.trap_enter) $fatal(1, "trap pc=%h cause=%h", pc, dut.cpu.trap_cause);
        if (mode == "hello") begin
            if (tx_write) begin
                if (tx_data !== greeting[pos]) $fatal(1,"UART byte %0d got %h",pos,tx_data);
                pos++;
                if (pos == greeting.len()) begin
                    $display("hello world");
                    pos = 0;
                    lines++;
                    if (lines == 3) begin
                        $display("PROGRAM PASS %s UART x3",name);
                        $finish;
                    end
                end
            end
        end else if (mode == "compliance") begin
            if (`RAM[8191] === 1) begin
                for (int i=0; i<36; i++)
                    if ($isunknown(golden[i]) || `RAM[i] !== golden[i])
                        $fatal(1,"signature[%0d] got=%h expected=%h",i,`RAM[i],golden[i]);
                $display("PROGRAM PASS %s signature=36/36",name);
                $finish;
            end
        end else if ((mode == "simple" && x26 === 1) || (mode == "isa" && legacy_done)) begin
            // Legacy macros write x27 immediately after x26.
            if ((mode == "simple" && (result !== 7550 || x27 !== 1)) ||
                (mode == "isa" && x27 !== 1))
                $fatal(1,"failed pc=%h x3=%h result=%h", pc,test_num,result);
            if (mode == "simple") $display("PROGRAM PASS %s sum=%0d",name,result);
            else $display("PROGRAM PASS %s x26=1 x27=1",name);
            $finish;
        end
    end
    `undef RAM
endmodule
