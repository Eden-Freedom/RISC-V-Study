# SoC V1 工程使用说明

本工程将三级流水线 RISC-V CPU、存储器、AHB/APB 总线、UART、定时器和 GPIO 集成到 FPGA。FPGA 配置完成后，电脑可以通过 UART 下载裸机 C 程序，由 SoC 校验镜像并启动 CPU。

本文使用当前精简交付目录，按“工程功能 → 部署 SoC → 编译和下载 C 程序”的顺序介绍操作。Windows 命令在 PowerShell 中执行，C 编译命令在 WSL Ubuntu 中执行。

## 1. 当前工程的功能

| 部分 | 当前功能 |
| --- | --- |
| CPU | 32 位 RISC-V，RV32IM 整数指令，三级 IF/ID/EX 流水线，多周期除法与求余，寄存器回写及结果旁路 |
| 异常与中断 | CSR、同步异常、定时器中断、UART 中断及 `mret`；应用需自行安装处理程序并使能中断 |
| 总线 | CPU 取指、CPU 数据访问和 BOOT 下载请求汇聚到唯一 AHB 主接口；外设经过 AHB→APB 桥访问 |
| 程序存储器 | 64 KiB，下载阶段可写，运行阶段用于取指及程序数据读取 |
| 数据存储器 | 32 KiB RAM，用于全局变量、栈和运行时数据 |
| UART | 默认 115200、8 数据位、无校验、1 停止位；包含收发队列，下载阶段与应用阶段共用物理串口 |
| 定时器 | 计数、预分频、到期中断 |
| GPIO | 36 位输入、输出及输出使能，板级实现三态接口 |
| 下载与启动 | BEGIN/DATA/END/RUN 帧协议、CRC32、实际程序存储器读回校验、KEY1 启动资格与 CPU 复位控制 |
| 板级仿真 | 下载保持及 hello 运行；串口启动、CRC 错误拦截、CPU/RAM/GPIO 和复位链路 |

当前为单核裸机系统，不包含操作系统、Cache、MMU、SPI 外设或 JTAG CPU 调试模块。FPGA 的 JTAG 接口用于配置 FPGA。

### 1.1 地址空间与软件运行环境

| 用途 | 地址范围或基地址 | 说明 |
| --- | --- | --- |
| 程序存储器 | `0x00000000`～`0x0000FFFF` | 64 KiB，程序入口为 `0x00000000` |
| 数据 RAM | `0x10000000`～`0x10007FFF` | 32 KiB，初始栈顶为 `0x10008000` |
| 定时器 | `0x20000000` | APB 寄存器 |
| UART | `0x30000000` | APB 寄存器 |
| GPIO | `0x40000000` | APB 寄存器 |

基地址表示已实现设备的位置，不代表整个高地址窗口都有物理存储空间。

`sw/linker.ld` 将代码、只读数据及 `.data` 初值放入程序镜像，将 `.data` 的运行地址和 `.bss` 放入 RAM，并预留 4 KiB 栈。`sw/start.S` 设置栈、初始化 `.data`、清零 `.bss`，然后调用 `main()`。当前启动代码默认关闭中断，异常进入停止循环；`main()` 返回后也进入停止循环。

### 1.2 目录结构

```text
SoC_V1_2026-12-03_minimal/
├─ rtl/
│  ├─ core/                 CPU流水线、寄存器堆、CSR和除法器
│  ├─ soc/                  board_top与soc_top
│  ├─ bus/                  AHB/APB接口、互连和外设连接层
│  ├─ perips/               存储器、UART、定时器和GPIO
│  ├─ boot/                 下载协议、CRC和启动控制
│  └─ utils/                存储阵列实现
├─ fpga/
│  ├─ constrs/board_full.xdc 唯一板级约束
│  └─ create_project.tcl    Vivado建工程入口
├─ tb/                      两个板级仿真用例
├─ sim/                     RTL清单、仿真入口和固定向量
├─ sw/
│  ├─ start.S               裸机启动代码
│  ├─ linker.ld             链接脚本
│  └─ main.c                可替换的hello示例
├─ tools/download.py        UART协议下载与输出监视工具
├─ requirements.txt         主机下载工具的Python依赖
├─ DELIVERY_FILE_LIST.txt   文件分类及取舍说明
├─ VALIDATION.txt           验证记录
└─ SHA256SUMS.txt           交付文件摘要
```

## 2. 将 SoC 部署到 FPGA

### 2.1 硬件与工具

当前约束对应升腾 Mini 板、Artix-7 器件 `xc7a35tfgg484-2`，板载时钟为 50 MHz。需要 Vivado（本工程使用 2024.2）、目标板的 JTAG 连接，以及板上 USB-UART 连接和相应驱动。

| 顶层信号 | FPGA 管脚 | 用途 |
| --- | --- | --- |
| `clk_i` | W19 | 50 MHz 时钟 |
| `rst_ni` | Y19 | 板载 RESET，低有效 |
| `uart_rx_i` | W17 | FPGA 接收串口数据 |
| `uart_tx_o` | V17 | FPGA 发送串口数据 |
| `download_en_i` | R16 | 板载 KEY1：松开为 1，按下为 0 |
| `gpio_io[35:0]` | 见 `board_full.xdc` | 36 位 GPIO |

GPIO 占用 CN3 的 LCD 共线引脚。使用本约束前，应断开 J10 LCD 及同网扩展模块，取下此前 GPIO 测试使用的回环线。CN3/CN4 的第 1、2 脚为 5V，不能接到 FPGA 信号输入。外接 UART 时使用 3.3V 电平并共地，电脑 TX 接 FPGA RX，电脑 RX 接 FPGA TX。

如果换用其他开发板，必须先核对器件、时钟和引脚约束，再构建配置文件。

### 2.2 创建 Vivado 工程

在 PowerShell 中进入交付目录：

```powershell
Set-Location 'D:\Study\RISC-V\Optimise\releases\SoC_V1_2026-12-03_minimal'

& 'C:\Xilinx\Vivado\2024.2\bin\vivado.bat' `
  -mode batch -source fpga/create_project.tcl
```

如安装路径不同，修改 Vivado 路径。脚本按显式清单加入 36 个 RTL 源文件、2 个头文件和 `board_full.xdc`，设置硬件顶层 `board_top`，生成：

```text
build/vivado/soc_v1.xpr
```

出现 `MINIMAL_PROJECT_READY` 表示工程创建完成。该步骤只创建工程，不生成 `.bit`，也不向板卡写入配置。再次执行会重建同名工程，已有工程可直接打开 `.xpr`。

### 2.3 综合、实现并生成 bitstream

用 Vivado 打开 `build/vivado/soc_v1.xpr`，确认：

- 器件为 `xc7a35tfgg484-2`。
- Design Sources 的顶层为 `board_top`。
- 约束只使用 `fpga/constrs/board_full.xdc`。
- 时钟 `sys_clk` 的周期为 20 ns。

依次执行 **Run Synthesis → Run Implementation → Generate Bitstream**。完成后，配置文件位于：

```text
build/vivado/soc_v1.runs/impl_1/board_top.bit
```

也可以在已打开工程的 Vivado Tcl Console 中执行：

```tcl
launch_runs synth_1 -jobs 2
wait_on_run synth_1
launch_runs impl_1 -to_step write_bitstream -jobs 2
wait_on_run impl_1
open_run impl_1
report_timing_summary
report_drc
```

加载前检查实现和 bitstream 生成成功，50 MHz 时序满足要求：WNS/WHS 非负，无未解释的内部未约束路径，无阻止生成配置的 DRC 错误，特别是无 `REQP-1839` BRAM 复位问题。

### 2.4 通过 JTAG 加载 SoC

1. 给开发板上电，连接 JTAG 和 USB-UART，保持 KEY1 松开。
2. 在 Vivado 中选择 **Open Hardware Manager → Open Target → Auto Connect**。
3. 选择目标 FPGA，点击 **Program Device**。
4. 选择刚生成的 `board_top.bit`，执行 Program，确认配置成功。
5. KEY1 保持松开，按一下 RESET 后松开，使 SoC 进入下载等待状态。

此时 FPGA 中已部署 SoC，但 CPU 尚未获得可运行的应用镜像。后续通过 UART 下载 `.bin`。

`.bit` 描述 CPU 和 SoC 硬件，`.bin` 是运行在 CPU 上的软件。只修改 C 程序时，通常只需重新编译和下载 `.bin`；修改 RTL、时钟或引脚后需要重新生成并加载 `.bit`。

本流程通过 JTAG 写入 FPGA 易失配置，不写 Flash。断电后需要重新加载 `.bit`，再下载应用 `.bin`。

## 3. 将 C 程序编译为 bin

### 3.1 准备 RISC-V 裸机编译器

C 程序使用 RISC-V 裸机 GCC，目标为 **RV32IM / ILP32**。不能使用电脑的 x86 GCC 或要求 Linux 运行环境的 `riscv64-linux-gnu-gcc`。

现有工程使用 WSL Ubuntu 中运行的 GCC 8.3 工具链。虽然命令前缀为 `riscv64-unknown-elf-`，它可通过 `-march=rv32im -mabi=ilp32` 生成 32 位程序。

在 PowerShell 中进入 WSL：

```powershell
wsl -d Ubuntu
```

以下命令均在 **WSL Bash** 中执行。进入同一份交付目录，设置编译器路径：

```bash
cd /mnt/d/Study/RISC-V/Optimise/releases/SoC_V1_2026-12-03_minimal

# 原开发环境中已使用的编译器位置；其他电脑请替换为自己的工具链bin目录。
export PATH="/mnt/d/Study/RISC-V/Optimise/build/soc_optimization/r16a/toolchain/riscv64-unknown-elf-gcc-8.3.0-2020.04.0-x86_64-linux-ubuntu14/bin:$PATH"

riscv64-unknown-elf-gcc --version
riscv64-unknown-elf-objcopy --version
```

工具链没有随交付包分发。更换较新编译器时，如果汇编器提示 CSR 指令需要 `zicsr`，将下面命令中的 `-march=rv32im` 改为 `-march=rv32im_zicsr`；仍保持 `-mabi=ilp32`，不要启用 C 压缩指令扩展或浮点硬件扩展。

### 3.2 编写或替换 C 程序

把自己的程序写入 `sw/main.c`，保留 `int main(void)` 入口。包内示例通过 UART 循环打印 `hello world`，发送函数如下：

```c
typedef unsigned int u32;
#define REG32(addr) (*(volatile u32 *)(addr))

static void uart_putc(char ch)
{
    /* STATUS.bit0=1 表示发送队列仍有空间。 */
    while ((REG32(0x30000008u) & 1u) == 0u) {
    }
    REG32(0x30000000u) = (u32)(unsigned char)ch;
}
```

MMIO 寄存器应使用 `volatile`。当前构建不链接 C 标准库，不能直接依赖 `printf`、`malloc`、文件接口或操作系统服务；可先通过上述发送函数输出字符。浮点计算或其他编译器辅助函数可能需要额外运行库，不能仅凭 C 代码编译成功就假定运行环境已齐备。

### 3.3 编译、链接和导出 bin

在 WSL 中执行：

```bash
mkdir -p build/firmware

riscv64-unknown-elf-gcc \
  -march=rv32im -mabi=ilp32 -O1 -g -std=c11 \
  -ffreestanding -fno-builtin -fno-pic -fno-pie -fno-stack-protector \
  -msmall-data-limit=0 -mno-relax -nostdlib -Wall -Wextra -Werror \
  -Wl,--no-relax -Wl,-Map,build/firmware/app.map \
  -T sw/linker.ld \
  sw/start.S sw/main.c \
  -o build/firmware/app.elf

riscv64-unknown-elf-objcopy -O binary \
  build/firmware/app.elf build/firmware/app.bin

riscv64-unknown-elf-size build/firmware/app.elf
riscv64-unknown-elf-objdump -d build/firmware/app.elf > build/firmware/app.dis
```

多源文件程序可在 `sw/main.c` 后追加其他 `.c` 或 `.S` 文件。不要省略 `sw/start.S` 和 `-T sw/linker.ld`：它们决定启动入口、栈及全局变量初始化方式。

| 产物 | 用途 |
| --- | --- |
| `app.elf` | 保留段、符号和调试信息的可执行文件 |
| `app.bin` | 下载工具发送到 SoC 的原始程序镜像 |
| `app.map` | 查看段布局、符号和内存占用 |
| `app.dis` | 查看反汇编指令 |

下载镜像应为 4～65536 字节。代码、常量和 `.data` 初值共同占用 64 KiB 程序空间；`.data`、`.bss` 和栈使用 32 KiB RAM。链接脚本检查静态数据与预留栈的边界，仍需由程序控制运行时栈深度。

当前未修改的 hello 示例用原 GCC 8.3 和上述参数生成的 `app.bin` 为 280 字节，CRC32 为 `664527C8`。自己的程序无需匹配此长度或 CRC。

## 4. 将 bin 下载到已部署 SoC 的 FPGA

### 4.1 准备 Python 下载环境

退出 WSL 或新开 PowerShell，在交付目录执行。已有本目录虚拟环境时直接使用；首次使用则通过 UV 创建：

```powershell
Set-Location 'D:\Study\RISC-V\Optimise\releases\SoC_V1_2026-12-03_minimal'

if (!(Test-Path -LiteralPath '.venv/Scripts/python.exe')) {
    uv venv .venv --python 3.13
}
uv pip install --python .venv/Scripts/python.exe -r requirements.txt

.venv/Scripts/python.exe tools/download.py --list
```

安装 UV、Python 和 USB-UART 驱动后再执行上述步骤。依赖安装需要网络，或使用本机已有的 UV 缓存。`--list` 输出实际串口号，例如 `COM7`，后面的命令应替换为自己的串口号。

### 4.2 下载与启动顺序

1. 确认 FPGA 已加载本工程的 `board_top.bit`。
2. **松开 KEY1**，按一下 RESET 后松开；KEY1 继续保持松开。
3. 关闭占用该串口的终端、串口助手或其他程序。
4. 在 PowerShell 中执行：

```powershell
.venv/Scripts/python.exe tools/download.py build/firmware/app.bin `
  --port COM7 `
  --monitor-seconds 120 `
  --expect 'hello world' `
  --log build/download/app.json
```

5. 等待工具显示：

```text
VERIFIED: actual ROM readback CRC matched
RUN ACK: ARMED
```

6. **此时按住 KEY1**。启动控制器确认按键稳定及链路空闲后释放 CPU 复位，开始执行程序。
7. 看到 `hello world` 输出后可以松开 KEY1。已经运行的程序不会因松开 KEY1 而停止。

KEY1 与复位的行为为：

| 操作 | 行为 |
| --- | --- |
| KEY1 松开 | 允许下载和校验，保持 CPU 等待 |
| 校验成功且 RUN 已应答后按下 KEY1 | 满足交接条件后启动 CPU |
| 程序运行后松开 KEY1 | 程序继续运行 |
| 按 RESET | 清除当前镜像运行许可，回到新下载会话 |

下载工具会发送 BEGIN、分块 DATA、END 和一次 RUN。END 使 SoC 读回实际程序存储器并校验 CRC；收到 RUN ACK 表示镜像已进入待启动状态，不等于 CPU 已经开始执行。

上述监视持续 120 秒，结束时若捕获到预期文本则输出 `APPLICATION PASS`。可以按 `Ctrl+C` 提前结束监视并统计已收到的文本，也可使用 `--monitor-seconds 0` 一直监视。

对于自己的 C 程序，把 `--expect 'hello world'` 改为该程序实际输出的标志，例如 `--expect 'APP READY'`。不输出串口文本的程序不会满足默认文本检查；此时应以 GPIO、波形等实际行为判断运行结果，不能将文本检查失败直接解释为下载失败。

### 4.3 更新程序

只修改软件时，流程为：

```text
修改C源码 → 编译app.elf → 导出app.bin
→ 松开KEY1并按RESET → UART下载 → 看到RUN ACK后按KEY1 → 程序运行
```

重新下载前必须重新进入 BOOT 会话。运行期间 UART 已交给应用，不能直接向运行中的应用发送新一轮下载帧；不要为尝试启动而重复发送 RUN。

## 5. 板级仿真

安装并配置 ModelSim 命令路径后，在 PowerShell 中执行：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File sim/run.ps1 -Test hold
powershell -NoProfile -ExecutionPolicy Bypass -File sim/run.ps1 -Test boot
```

两个用例使用固定测试程序。其中 `hold` 使用 `sim/vectors/download_hold/` 中的固定 hello 下载向量；修改 `sw/main.c` 或重新生成 `app.bin` 不会自动替换这些向量，也不会自动验证新 C 程序。

## 6. 常见问题

| 现象                  | 检查项                                                    |
| ------------------- | ------------------------------------------------------ |
| Vivado 找不到模块或头文件    | 使用包内建工程脚本；确认36个RTL已加入、头文件搜索路径为 `rtl/core`              |
| 管脚或时序报错             | 确认板卡与器件匹配，未混入其他测试 XDC，时钟为50 MHz                        |
| 无法打开 COM 口          | 检查串口号、USB-UART驱动及其他程序是否占用串口                            |
| BEGIN/DATA/END 应答超时 | 检查SoC配置、RESET状态、KEY1松开、串口115200/8N1和RX/TX连接；按RESET后重试  |
| 收到 RUN ACK 后没有输出    | 按住KEY1，确认程序实际输出的文本与 `--expect` 一致                      |
| 文本为乱码               | 检查实际时钟是否50 MHz、波特率是否115200，以及下载的bit是否来自当前工程            |
| C程序链接失败             | 检查RV32IM/ILP32、启动代码、链接脚本及是否调用了未提供的运行库函数                |
| 程序启动后停止             | 检查反汇编、非法指令、越界访存和栈使用；默认异常处理入口会停止执行                      |
| 中断没有响应              | 当前start.S默认关闭中断；需提供完整异常入口与现场保护、设置CSR并配置外设，不能只在C中声明处理函数 |
| 复位后旧程序未继续运行         | 全局复位会清除镜像许可；即使存储器残留旧内容，也需重新下载和启动                       |
| 断电后无法运行             | 重新JTAG配置bit，再UART下载bin；当前流程未配置Flash自启动                 |

## 7. 验证范围

精简 RTL 的两个 ModelSim 板级仿真已通过，编译和运行均为0错误、0警告；Vivado 2024.2 建工程已验证。原完整发布包保留了此前上板验收产物。

本文的 C 编译命令已在 WSL Ubuntu 和原 GCC 8.3 下执行，生成的 hello `app.bin` 与原已验收镜像逐字节一致。下载工具的命令行参数已核对；本次编写说明时未重新连接板卡执行下载。

精简目录的验证不等于重新完成综合、实现和实板验收。实际部署时应按第2节检查新生成配置的时序、DRC和实板输出。具体记录见 `VALIDATION.txt`。
