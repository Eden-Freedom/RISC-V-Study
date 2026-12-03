`timescale 1ns / 1ps
module fetch (
    input wire clk_i,
    input wire rst_ni,
    input wire redirect_fetch_i, // EX要求替换下一条正确取指地址
    input wire [31:0] redirect_addr_fetch_i, // 旧请求仍需排空，随后从此地址取指
    output wire if2bus_req_valid_o,
    output wire [31:0] if2bus_req_addr_o,
    input wire bus2if_req_ready_i,
    input wire bus2if_rsp_valid_i,
    input wire [31:0] bus2if_rsp_data_i,
    input wire bus2if_rsp_err_i,
    output wire if2bus_rsp_ready_o,
    output wire valid_fetch_o,
    input wire ready_fetch_i,
    output reg [31:0] pc_fetch_o,
    output reg [31:0] instr_fetch_o,
    output reg fault_fetch_o,
    output reg [31:0] fault_addr_fetch_o
);
    localparam [1:0] F_IDLE = 2'b00;
    localparam [1:0] F_REQ  = 2'b01;
    localparam [1:0] F_WAIT = 2'b10;
    localparam [1:0] F_HAVE = 2'b11;
    reg [1:0] state_q;
    reg [31:0] next_pc_q;
    reg [31:0] request_pc_q;
    reg discard_q;
    wire req_fire = if2bus_req_valid_o && bus2if_req_ready_i;
    wire rsp_fire = bus2if_rsp_valid_i && if2bus_rsp_ready_o;

    assign if2bus_req_valid_o = rst_ni && (state_q == F_REQ);
    assign if2bus_req_addr_o = request_pc_q;
    assign if2bus_rsp_ready_o = rst_ni && (state_q == F_WAIT);
    assign valid_fetch_o = rst_ni && (state_q == F_HAVE) && !redirect_fetch_i;

    always @(posedge clk_i) begin
        if (!rst_ni) begin
            state_q <= F_IDLE;
            next_pc_q <= 32'd0;
            request_pc_q <= 32'd0;
            discard_q <= 1'b0;
            pc_fetch_o <= 32'd0;
            instr_fetch_o <= 32'd0;
            fault_fetch_o <= 1'b0;
            fault_addr_fetch_o <= 32'd0;
        end else begin
            case (state_q)
                F_IDLE: begin
                    request_pc_q <= next_pc_q;
                    state_q <= F_REQ;
                end
                F_REQ: begin
                    if (req_fire) begin
                        if (!discard_q) next_pc_q <= request_pc_q + 32'd4;
                        state_q <= F_WAIT;
                    end
                end
                F_WAIT: begin
                    if (rsp_fire) begin
                        discard_q <= 1'b0;
                        if (discard_q) begin
                            state_q <= F_IDLE;
                        end else begin
                            pc_fetch_o <= request_pc_q;
                            instr_fetch_o <= bus2if_rsp_data_i;
                            fault_fetch_o <= bus2if_rsp_err_i;
                            fault_addr_fetch_o <= request_pc_q;
                            state_q <= F_HAVE;
                        end
                    end
                end
                F_HAVE: begin
                    if (ready_fetch_i) state_q <= F_IDLE;
                end
                default: begin
                    state_q <= F_IDLE;
                    discard_q <= 1'b0;
                end
            endcase
            // A presented request is drained even when its instruction becomes obsolete.
            if (redirect_fetch_i) begin
                next_pc_q <= redirect_addr_fetch_i;
                if ((state_q == F_REQ) || (state_q == F_WAIT)) begin
                    discard_q <= 1'b1;
                    if ((state_q == F_WAIT) && rsp_fire) begin
                        state_q <= F_IDLE;
                        discard_q <= 1'b0;
                    end
                end else begin
                    state_q <= F_IDLE;
                    discard_q <= 1'b0;
                end
            end
        end
    end
endmodule