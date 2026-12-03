`timescale 1ns/1ps
// 三个native来源仲裁成唯一AHB-Lite主接口，全局仅一个未完成事务。
module ahb_master (
    input wire clk_i, // 公共时钟，上升沿采样
    input wire rst_ni, // 公共低有效复位，只清协议与结果寄存器
    input wire mode_boot_i, // 空闲时模式选择，1仅BOOT、0数据优先取指
    input wire if2bus_req_valid_i, // 取指来源：请求有效，等待接收期间保持
    input wire [31:0] if2bus_req_addr_i, // 取指来源：请求的完整字节地址
    output wire bus2if_req_ready_o, // 返回取指方：本拍可接收该来源请求
    output wire bus2if_rsp_valid_o, // 返回取指方：保存拥有者的响应有效
    output wire [31:0] bus2if_rsp_data_o, // 返回取指方：响应读数据，须配合valid和error使用
    output wire bus2if_rsp_err_o, // 返回取指方：响应错误，1表示访问失败
    input wire if2bus_rsp_ready_i, // 取指来源：来源准备消费自己的响应
    input wire lsu2bus_req_valid_i, // 数据来源：请求有效，等待接收期间保持
    input wire lsu2bus_req_write_i, // 数据来源：请求方向，1写0读
    input wire [31:0] lsu2bus_req_addr_i, // 数据来源：请求的完整字节地址
    input wire [2:0] lsu2bus_req_size_i, // 数据来源：请求大小，0/1/2对应字节/半字/字
    input wire [31:0] lsu2bus_req_wdata_i, // 数据来源：已摆好字节位置的请求写数据
    output wire bus2lsu_req_ready_o, // 返回数据方：本拍可接收该来源请求
    output wire bus2lsu_rsp_valid_o, // 返回数据方：保存拥有者的响应有效
    output wire [31:0] bus2lsu_rsp_data_o, // 返回数据方：响应读数据，须配合valid和error使用
    output wire bus2lsu_rsp_err_o, // 返回数据方：响应错误，1表示访问失败
    input wire lsu2bus_rsp_ready_i, // 数据来源：来源准备消费自己的响应
    input wire boot2bus_req_valid_i, // 下载来源：请求有效，等待接收期间保持
    input wire boot2bus_req_write_i, // 下载来源：请求方向，1写0读
    input wire [31:0] boot2bus_req_addr_i, // 下载来源：请求的完整字节地址
    input wire [2:0] boot2bus_req_size_i, // 下载来源：请求大小，0/1/2对应字节/半字/字
    input wire [31:0] boot2bus_req_wdata_i, // 下载来源：已摆好字节位置的请求写数据
    output wire bus2boot_req_ready_o, // 返回下载方：本拍可接收该来源请求
    output wire bus2boot_rsp_valid_o, // 返回下载方：保存拥有者的响应有效
    output wire [31:0] bus2boot_rsp_data_o, // 返回下载方：响应读数据，须配合valid和error使用
    output wire bus2boot_rsp_err_o, // 返回下载方：响应错误，1表示访问失败
    input wire boot2bus_rsp_ready_i, // 下载来源：来源准备消费自己的响应
    output wire [31:0] mst2ahb_haddr_o, // 完整字节地址，锁存到事务完成
    output wire [1:0] mst2ahb_htrans_o, // 地址相位NONSEQ，其他状态IDLE
    output wire mst2ahb_hwrite_o, // 锁存方向，1写0读
    output wire [2:0] mst2ahb_hsize_o, // 锁存大小，0/1/2对应字节/半字/字
    output wire [2:0] mst2ahb_hburst_o, // 固定SINGLE传输
    output wire [3:0] mst2ahb_hprot_o, // 取指0010，数据和下载0011
    output wire mst2ahb_hmastlock_o, // 固定不锁总线
    output wire [31:0] mst2ahb_hwdata_o, // 锁存且已摆好字节位置的写数据
    output wire mst2ahb_boot_owner_o, // 该AHB事务是否来自下载方
    input wire [31:0] ahb2mst_hrdata_i, // 从设备数据相位返回值
    input wire ahb2mst_hready_i, // 地址接收或数据完成的推进条件
    input wire ahb2mst_hresp_i // 当前数据相位的错误标记
);
    localparam [1:0] M_IDLE=0, M_ADDR=1, M_DATA=2, M_RESP=3;
    localparam [1:0] OWNER_IF=0, OWNER_LSU=1, OWNER_BOOT=2;
    reg [1:0] state_q,owner_q; // 当前协议阶段与已接收事务的来源
    reg [31:0] addr_q,wdata_q,rdata_q; // 保存地址、写数据及完成后的读结果
    reg write_q,error_q; // 保存读写方向和响应错误
    reg [2:0] size_q; // 保存访问大小，不随源输入变化
    wire idle = rst_ni && state_q==M_IDLE;
    // RUN数据优先取指；BOOT仅下载方可接收。等待中的事务不重新仲裁。
    assign bus2boot_req_ready_o = idle && mode_boot_i;
    assign bus2lsu_req_ready_o = idle && !mode_boot_i && lsu2bus_req_valid_i;
    assign bus2if_req_ready_o = idle && !mode_boot_i && !lsu2bus_req_valid_i;
    wire take_boot=boot2bus_req_valid_i && bus2boot_req_ready_o;
    wire take_lsu=lsu2bus_req_valid_i && bus2lsu_req_ready_o;
    wire take_if=if2bus_req_valid_i && bus2if_req_ready_o;
    wire take_any=take_boot || take_lsu || take_if;
    wire [1:0] selected_owner=take_boot ? OWNER_BOOT : (take_lsu ? OWNER_LSU : OWNER_IF);
    wire [31:0] selected_addr=take_boot ? boot2bus_req_addr_i : (take_lsu ? lsu2bus_req_addr_i : if2bus_req_addr_i);
    wire selected_write=take_boot ? boot2bus_req_write_i : (take_lsu ? lsu2bus_req_write_i : 1'b0);
    wire [2:0] selected_size=take_boot ? boot2bus_req_size_i : (take_lsu ? lsu2bus_req_size_i : 3'd2);
    wire [31:0] selected_wdata=take_boot ? boot2bus_req_wdata_i : (take_lsu ? lsu2bus_req_wdata_i : 32'd0);
    wire selected_bad=(selected_size>3'd2) ||
        ((selected_size==3'd1) && selected_addr[0]) ||
        ((selected_size==3'd2) && selected_addr[1:0]!=0) ||
        ((selected_owner==OWNER_IF) && selected_addr[31:16]!=0) ||
        ((selected_owner==OWNER_BOOT) && (selected_addr[31:16]!=0 || selected_size!=3'd2));
    assign bus2if_rsp_valid_o=rst_ni && state_q==M_RESP && owner_q==OWNER_IF;
    assign bus2lsu_rsp_valid_o=rst_ni && state_q==M_RESP && owner_q==OWNER_LSU;
    assign bus2boot_rsp_valid_o=rst_ni && state_q==M_RESP && owner_q==OWNER_BOOT;
    assign bus2if_rsp_data_o=rdata_q;
    assign bus2lsu_rsp_data_o=rdata_q;
    assign bus2boot_rsp_data_o=rdata_q;
    assign bus2if_rsp_err_o=error_q;
    assign bus2lsu_rsp_err_o=error_q;
    assign bus2boot_rsp_err_o=error_q;
    wire response_ready=(owner_q==OWNER_IF) ? if2bus_rsp_ready_i :
        ((owner_q==OWNER_LSU) ? lsu2bus_rsp_ready_i : boot2bus_rsp_ready_i);
        
    assign mst2ahb_haddr_o=addr_q;
    assign mst2ahb_htrans_o=(rst_ni && state_q==M_ADDR) ? 2'b10 : 2'b00;
    assign mst2ahb_hwrite_o=write_q;
    assign mst2ahb_hsize_o=size_q;
    assign mst2ahb_hburst_o=3'b000;
    assign mst2ahb_hprot_o=(owner_q==OWNER_IF) ? 4'b0010 : 4'b0011;
    assign mst2ahb_hmastlock_o=1'b0;
    assign mst2ahb_hwdata_o=wdata_q;
    assign mst2ahb_boot_owner_o=rst_ni && (state_q==M_ADDR || state_q==M_DATA) && owner_q==OWNER_BOOT;

    always @(posedge clk_i) begin
        if(!rst_ni) begin
            state_q<=M_IDLE;owner_q<=OWNER_IF;addr_q<=0;wdata_q<=0;
            write_q<=0;size_q<=2;rdata_q<=0;error_q<=0;
        end else begin
            case(state_q)
                M_IDLE: if(take_any) begin
                    owner_q<=selected_owner;addr_q<=selected_addr;write_q<=selected_write;
                    size_q<=selected_size;wdata_q<=selected_wdata;rdata_q<=0;
                    error_q<=selected_bad;
                    state_q<=selected_bad ? M_RESP : M_ADDR;
                end
                M_ADDR: if(ahb2mst_hready_i) state_q<=M_DATA;
                M_DATA: if(ahb2mst_hready_i) begin
                    // ERROR第一拍HREADY=0不能完成；仅在最终完成沿保存结果。
                    rdata_q<=write_q ? 32'd0 : ahb2mst_hrdata_i;
                    error_q<=ahb2mst_hresp_i;
                    state_q<=M_RESP;
                end
                M_RESP: if(response_ready) state_q<=M_IDLE;
                default: state_q<=M_IDLE;
            endcase
        end
    end
endmodule
