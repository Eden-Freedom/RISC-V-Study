`timescale 1ns / 1ps
module div (
    input wire clk_i,
    input wire rst_ni,
    input wire req_valid_div_i,
    output wire req_ready_div_o,
    input wire rsp_ready_div_i,
    input wire signed_div_i,
    input wire [31:0] dividend_div_i,
    input wire [31:0] divisor_div_i,
    output reg [31:0] quotient_div_o,
    output reg [31:0] remainder_div_o,
    output wire rsp_valid_div_o
);
    localparam [1:0] DIV_IDLE = 2'b00;
    localparam [1:0] DIV_RUN  = 2'b01;
    localparam [1:0] DIV_SIGN = 2'b10;
    localparam [1:0] DIV_RESP = 2'b11;

    reg [1:0] state_q;
    reg [31:0] quotient_q;
    reg [31:0] remainder_q;
    reg [31:0] divisor_q;
    reg [4:0] count_q;
    reg quotient_neg_q;
    reg remainder_neg_q;
    reg divisor_zero_q;

    wire [31:0] dividend_abs;
    wire [31:0] divisor_abs;
    reg [32:0] trial_c;
    reg [32:0] remainder_work_c;
    reg [31:0] quotient_next_c;
    reg [31:0] remainder_next_c;

    assign req_ready_div_o = rst_ni && (state_q == DIV_IDLE);
    assign rsp_valid_div_o = rst_ni && (state_q == DIV_RESP);

    assign dividend_abs = (signed_div_i && dividend_div_i[31])
                        ? (~dividend_div_i + 32'd1) : dividend_div_i;
    assign divisor_abs = (signed_div_i && divisor_div_i[31])
                       ? (~divisor_div_i + 32'd1) : divisor_div_i;

    always @(*) begin
        trial_c = {remainder_q, quotient_q[31]};
        remainder_work_c = trial_c;
        quotient_next_c = {quotient_q[30:0], 1'b0};
        if (trial_c >= {1'b0, divisor_q}) begin
            quotient_next_c[0] = 1'b1;
            remainder_work_c = trial_c - {1'b0, divisor_q};
        end
        remainder_next_c = remainder_work_c[31:0];
    end

    always @(posedge clk_i) begin
        if (!rst_ni) begin
            state_q <= DIV_IDLE;
            quotient_q <= 32'd0;
            remainder_q <= 32'd0;
            divisor_q <= 32'd0;
            count_q <= 5'd0;
            quotient_neg_q <= 1'b0;
            remainder_neg_q <= 1'b0;
            divisor_zero_q <= 1'b0;
            quotient_div_o <= 32'd0;
            remainder_div_o <= 32'd0;
        end else begin
            case (state_q)
                DIV_IDLE: begin
                    if (req_valid_div_i && req_ready_div_o) begin
                        quotient_q <= dividend_abs;
                        remainder_q <= 32'd0;
                        divisor_q <= divisor_abs;
                        count_q <= 5'd0;
                        quotient_neg_q <= signed_div_i && (dividend_div_i[31] ^ divisor_div_i[31]);
                        remainder_neg_q <= signed_div_i && dividend_div_i[31];
                        divisor_zero_q <= (divisor_div_i == 32'd0);
                        state_q <= DIV_RUN;
                    end
                end
                DIV_RUN: begin
                    quotient_q <= quotient_next_c;
                    remainder_q <= remainder_next_c;
                    if (count_q == 5'd31) begin
                        state_q <= DIV_SIGN;
                    end else begin
                        count_q <= count_q + 5'd1;
                    end
                end
                DIV_SIGN: begin
                    if (divisor_zero_q) begin
                        quotient_div_o <= 32'hFFFFFFFF;
                    end else if (quotient_neg_q) begin
                        quotient_div_o <= ~quotient_q + 32'd1;
                    end else begin
                        quotient_div_o <= quotient_q;
                    end
                    if (remainder_neg_q) begin
                        remainder_div_o <= ~remainder_q + 32'd1;
                    end else begin
                        remainder_div_o <= remainder_q;
                    end
                    state_q <= DIV_RESP;
                end
                DIV_RESP: begin
                    if (rsp_ready_div_i) begin
                        state_q <= DIV_IDLE;
                    end
                end
                default: begin
                    state_q <= DIV_IDLE;
                end
            endcase
        end
    end
endmodule