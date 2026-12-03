# 升腾Mini / XC7A35T-FGG484-2：board_top完整41口约束。
# GPIO采用CN4前10个信号脚和CN3的26个LCD共线脚，映射见第86指导。
set_property PACKAGE_PIN W19 [get_ports clk_i]
set_property PACKAGE_PIN Y19 [get_ports rst_ni]
set_property PACKAGE_PIN W17 [get_ports uart_rx_i]
set_property PACKAGE_PIN V17 [get_ports uart_tx_o]

# 板载KEY1 / R16 / Bank14：松开为1保持等待，按下为0允许启动。
# 板上已有4.7k上拉至3.3V，不设置内部下拉。
set_property PACKAGE_PIN R16 [get_ports download_en_i]

# OE=1时驱动，OE=0时高阻；GPIO0/31/32/35保留第71轮的位置。
# GPIO0: CN4-5, Bank15, L10P_T1_AD11P_15.
set_property PACKAGE_PIN M21 [get_ports {gpio_io[0]}]
# GPIO1: CN4-9, Bank15, L16P_T2_A28_15.
set_property PACKAGE_PIN M18 [get_ports {gpio_io[1]}]
# GPIO2: CN4-10, Bank15, L16N_T2_A27_15.
set_property PACKAGE_PIN L18 [get_ports {gpio_io[2]}]
# GPIO3: CN4-11, Bank15, L17P_T2_A26_15.
set_property PACKAGE_PIN N18 [get_ports {gpio_io[3]}]
# GPIO4: CN4-12, Bank15, L17N_T2_A25_15.
set_property PACKAGE_PIN N19 [get_ports {gpio_io[4]}]
# GPIO5: CN4-13, Bank15, L22P_T3_A17_15.
set_property PACKAGE_PIN L14 [get_ports {gpio_io[5]}]
# GPIO6: CN4-14, Bank15, L22N_T3_A16_15.
set_property PACKAGE_PIN L15 [get_ports {gpio_io[6]}]
# GPIO7: CN3-5, Bank15, LCD_R1.
set_property PACKAGE_PIN H22 [get_ports {gpio_io[7]}]
# GPIO8: CN3-6, Bank15, LCD_R0.
set_property PACKAGE_PIN J16 [get_ports {gpio_io[8]}]
# GPIO9: CN3-7, Bank15, LCD_R3.
set_property PACKAGE_PIN K17 [get_ports {gpio_io[9]}]
# GPIO10: CN3-8, Bank15, LCD_R2.
set_property PACKAGE_PIN J17 [get_ports {gpio_io[10]}]
# GPIO11: CN3-9, Bank15, LCD_R5.
set_property PACKAGE_PIN K13 [get_ports {gpio_io[11]}]
# GPIO12: CN3-10, Bank15, LCD_R4.
set_property PACKAGE_PIN K14 [get_ports {gpio_io[12]}]
# GPIO13: CN3-11, Bank15, LCD_R7.
set_property PACKAGE_PIN J20 [get_ports {gpio_io[13]}]
# GPIO14: CN3-12, Bank15, LCD_R6.
set_property PACKAGE_PIN J21 [get_ports {gpio_io[14]}]
# GPIO15: CN3-13, Bank15, LCD_G1.
set_property PACKAGE_PIN J19 [get_ports {gpio_io[15]}]
# GPIO16: CN3-14, Bank15, LCD_G0.
set_property PACKAGE_PIN H19 [get_ports {gpio_io[16]}]
# GPIO17: CN3-17, Bank15, LCD_G3.
set_property PACKAGE_PIN J15 [get_ports {gpio_io[17]}]
# GPIO18: CN3-18, Bank15, LCD_G2.
set_property PACKAGE_PIN H15 [get_ports {gpio_io[18]}]
# GPIO19: CN3-19, Bank15, LCD_G5.
set_property PACKAGE_PIN G17 [get_ports {gpio_io[19]}]
# GPIO20: CN3-20, Bank15, LCD_G4.
set_property PACKAGE_PIN G18 [get_ports {gpio_io[20]}]
# GPIO21: CN3-21, Bank15, LCD_G7.
set_property PACKAGE_PIN H13 [get_ports {gpio_io[21]}]
# GPIO22: CN3-22, Bank15, LCD_G6.
set_property PACKAGE_PIN G13 [get_ports {gpio_io[22]}]
# GPIO23: CN3-23, Bank16, LCD_B1.
set_property PACKAGE_PIN E22 [get_ports {gpio_io[23]}]
# GPIO24: CN3-24, Bank16, LCD_B0.
set_property PACKAGE_PIN D22 [get_ports {gpio_io[24]}]
# GPIO25: CN3-25, Bank16, LCD_B3.
set_property PACKAGE_PIN C22 [get_ports {gpio_io[25]}]
# GPIO26: CN3-26, Bank16, LCD_B2.
set_property PACKAGE_PIN B22 [get_ports {gpio_io[26]}]
# GPIO27: CN3-29, Bank16, LCD_B5.
set_property PACKAGE_PIN A18 [get_ports {gpio_io[27]}]
# GPIO28: CN3-30, Bank16, LCD_B4.
set_property PACKAGE_PIN A19 [get_ports {gpio_io[28]}]
# GPIO29: CN3-31, Bank16, LCD_B7.
set_property PACKAGE_PIN D20 [get_ports {gpio_io[29]}]
# GPIO30: CN3-32, Bank16, LCD_B6.
set_property PACKAGE_PIN C20 [get_ports {gpio_io[30]}]
# GPIO31: CN4-6, Bank15, L10N_T1_AD11N_15.
set_property PACKAGE_PIN L21 [get_ports {gpio_io[31]}]
# GPIO32: CN4-7, Bank15, L14P_T2_SRCC_15.
set_property PACKAGE_PIN L19 [get_ports {gpio_io[32]}]
# GPIO33: CN3-33, Bank16, LCD_HS.
set_property PACKAGE_PIN E19 [get_ports {gpio_io[33]}]
# GPIO34: CN3-34, Bank16, LCD_CLK.
set_property PACKAGE_PIN D19 [get_ports {gpio_io[34]}]
# GPIO35: CN4-8, Bank15, L14N_T2_SRCC_15.
set_property PACKAGE_PIN L20 [get_ports {gpio_io[35]}]

set_property IOSTANDARD LVCMOS33 [get_ports {clk_i rst_ni uart_rx_i uart_tx_o download_en_i gpio_io[*]}]
set_property DRIVE 4 [get_ports {uart_tx_o gpio_io[*]}]
set_property SLEW SLOW [get_ports {uart_tx_o gpio_io[*]}]

# 板载50MHz；GPIO按异步/静态使用，没有外部同步接口时序承诺。
create_clock -name sys_clk -period 20.000 [get_ports clk_i]
set_false_path -from [get_ports rst_ni]
set_false_path -from [get_ports uart_rx_i]
set_false_path -from [get_ports download_en_i]
set_false_path -from [get_ports {gpio_io[*]}]
set_output_delay -clock sys_clk -max 0.000 [get_ports uart_tx_o]
set_output_delay -clock sys_clk -min 0.000 [get_ports uart_tx_o]

set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]