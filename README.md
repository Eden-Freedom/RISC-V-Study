# SoC_V2 —— 基于三级流水线的 RV32IM 处理器

## 1. 介绍

### 1.1 项目简介

SoC_V2 是一个用 Verilog HDL 实现的 32 位单核 RISC-V 处理器及小型 SoC。处理器采用取指、译码、执行三级顺序流水线，支持 RV32IM 指令集，可以运行裸机 C 程序。系统已在升腾 Mini 开发板的 Xilinx Artix-7 FPGA 上以 **50 MHz** 运行，实测约 **3.20 CoreMark/MHz**。

如果手边没有开发板，可以先[搭建 Windows 仿真环境](#31-windows-平台环境搭建)，用 ADD 测试观察指令执行结果，再[运行两个 C 程序](#33-运行-c-语言程序)。要编写自己的固件，可直接阅读 [自定义 C 程序从编写到上板](#333-自定义-c-程序从编写到上板)。有开发板时，可以把仿真用的同一个 Hello World 固件[通过串口下载到 FPGA](#43-fpga-配置与串口程序下载)。

### 1.2 处理器及 SoC 特性

- **执行与写回**　单发射、顺序提交，通用寄存器堆提供两个读端口和一个写端口。执行结果可直接旁路给下一条指令。硬件支持乘法、多周期除法与取余。
- **分支预测**　取指级提前计算 JAL 目标。条件分支使用 64 项两位饱和计数器预测方向，执行级确认实际目标、更新预测器，必要时冲刷流水线。
- **访存**　程序 ROM 和数据 RAM 各使用一块独立的单端口存储阵列。译码级可提前计算本地 Load 的候选地址，执行级检查相关性、异常和中断后决定能否提前发起读取。连续独立读可在上一笔数据返回的同一时钟沿交接。
- **异常与中断**　支持机器模式 CSR、异常处理、定时器和 UART 中断。已发起的多周期除法及访存先完成，再响应中断。
- **外设与启动**　通过 AHB 到 APB 的桥接访问 TIMER、UART 和 36 位 GPIO。下载器和应用共用一个 UART，程序写入后读回校验，按键启动。

### 1.3 项目目录说明

| 目录 | 内容 |
| --- | --- |
| [rtl](rtl/) | [处理器核](rtl/core/)、[板级与系统顶层](rtl/soc/)、[总线](rtl/bus/)、[存储器和外设](rtl/perips/)、[启动与下载](rtl/boot/)、[公共模块](rtl/utils/) |
| [sim](sim/) 与 [tb](tb/) | PowerShell 仿真入口、RTL 文件清单、测试向量和测试平台 |
| [tests](tests/) | TinyRISCV 指令测试源码、签名参考值及适配后的链接脚本 |
| [sw](sw/) | 启动汇编、链接脚本、C 示例、CoreMark 移植和固件构建脚本 |
| [fpga](fpga/) | 升腾 Mini 引脚约束和 Vivado 脚本 |
| [tools](tools/) 与 [verify](verify/) | UART 下载工具、CoreMark 镜像构建及板测记录检查 |
| [pic](pic/) | 架构图源文件、矢量图及运行截图 |

### 1.4 整体框架

![SoC_V2 三级流水线、存储通路、启动控制与外设](pic/soc_arch.svg)

[查看高清 PNG](pic/soc_arch.png) · [下载 draw.io 源文件](pic/soc_arch.drawio) · [CPU 顶层](rtl/core/cpu_core.v) · [SoC 顶层](rtl/soc/soc_top.v)

沿图中上半部从左向右看，Fetch 取得指令，Decode 生成操作数和控制信息，EX 完成执行、访存及写回。IF/ID 和 ID/EX 是级间缓冲。遇到等待时，下游通过握手让上游保留当前指令。

下半部的三条路径解释了为什么取指和数据访问可以并行。

| 路径 | 示例 | 硬件行为 |
| --- | --- | --- |
| 蓝色 · 取指 | 读取下一条指令 | Fetch 直达 ROM 端口 |
| 绿色 · 本地数据 | 从栈中读取变量 | 地址、大小及对齐检查通过后，LSU 直达 RAM |
| 深灰色 · AHB | 读取程序区常量、写 UART、下载固件 | 程序区访问与取指共享 ROM 端口，外设访问经过 APB 桥，下载器在 BOOT 阶段可写 ROM |

例如，CPU 读取栈变量时可以同时取指。读取 ROM 中的字符串时，数据读取和取指会竞争同一个端口。具体选择逻辑见 [soc_memory_bus.v](rtl/bus/soc_memory_bus.v)。

### 1.5 地址空间分配

| 模块 | 地址范围或基地址 | 容量与用途 |
| --- | --- | --- |
| ROM | `0x00000000 ~ 0x0000FFFF` | 64 KiB，入口为 0，运行期只读 |
| RAM | `0x10000000 ~ 0x10007FFF` | 32 KiB，初始栈顶为 `0x10008000` |
| TIMER | `0x20000000` | 定时与计数 |
| UART | `0x30000000` | 下载与应用通信，115200 8N1 |
| GPIO | `0x40000000` | 36 位输入、输出和输出使能 |

## 2. CoreMark 测试

升腾 Mini 搭载 XC7A35T，时钟为 50 MHz。实板使用 GCC 8.3.0、`-O2`、单上下文、2K 数据集和 STATIC 存储方式。performance、validation 均运行 10,000 次并通过正确性检查。完整编译参数见 [镜像构建脚本](verify/images.sh)。

![图 1　升腾 Mini 实板 CoreMark validation 串口输出](pic/coremark.png)

**图 1 为 validation 运行。** 该次计时为 62,551,201 ticks。图中的 3.22 来自串口按截断后的 62 秒给出的整数 161 次/秒，再除以 50 MHz，属于粗略估算。

正式成绩取 **performance** 的 62,514,714 ticks。TIMER 每 50 个时钟周期计一次，在 50 MHz 下每 tick 为 1 µs，因此本次耗时 62.514714 秒。

> CoreMark/MHz = 10,000 ÷ 62.514714 ÷ 50 = **3.199247 ≈ 3.20**

## 3. 如何使用

### 3.1 Windows 平台环境搭建

以下命令均在 **PowerShell 7** 中执行。先将项目放到一个可写目录，进入包含 `rtl`、`sim` 和本 README 的目录。下面的示例路径请按实际安装位置替换。所有构建产物和仿真日志写入 `build`。

| 想做什么 | 需要准备 |
| --- | --- |
| 运行自带的 RTL 功能测试 | PowerShell 7、ModelSim |
| 运行本章指令测试和 C 示例 | 再安装 xPack RISC-V GCC，包含 objcopy |
| 生成并加载 FPGA 位流 | Vivado、JTAG 驱动 |
| 通过 UART 下载应用 | UV、Python、pyserial 和串口驱动 |

**第一步　安装 PowerShell 与 ModelSim**

从 [Microsoft 安装指南](https://learn.microsoft.com/zh-cn/powershell/scripting/install/install-powershell-on-windows) 获取 PowerShell 7 的 Windows x64 安装包。打开 PowerShell 7，确认版本号以 7 开头。

```powershell
$PSVersionTable.PSVersion
Set-Location 'D:\Projects\SoC_V2'
Test-Path .\sim\rtl.f
```

从 [Siemens 支持中心](https://support.sw.siemens.com/) 或已有的授权安装介质安装 ModelSim，按许可证说明完成配置。本项目实测使用 ModelSim SE-64 2020.4。将包含 `vlib.exe`、`vlog.exe`、`vsim.exe` 的目录加入 PATH，先用自带的指令测试验证仿真器。

```powershell
$env:Path = 'D:\Software\ModelSim\modeltech64_2020.4\win64;' + $env:Path
Get-Command vlib,vlog,vsim
vsim -version
.\sim\run.ps1 -Test isa
```

看到 `MINIMAL SIM PASS: isa` 即可继续。若找不到命令，检查工具目录。若提示许可证不可用，先确认 ModelSim 能独立启动并取得许可。

**第二步　安装 RISC-V 裸机编译器**

按 [xPack 安装指南](https://xpack-dev-tools.github.io/riscv-none-elf-gcc-xpack/docs/install/) 下载 [15.2.0-1 Windows x64 压缩包](https://github.com/xpack-dev-tools/riscv-none-elf-gcc-xpack/releases/download/v15.2.0-1/xpack-riscv-none-elf-gcc-15.2.0-1-win32-x64.zip)。例如解压到 `D:\Tools`，将下列变量指向实际的 `bin` 目录。

```powershell
$env:RISCV_GCC_BIN = 'D:\Tools\xpack-riscv-none-elf-gcc-15.2.0-1\bin'
$env:Path = "$env:RISCV_GCC_BIN;$env:Path"
riscv-none-elf-gcc --version
riscv-none-elf-objcopy --version
```

脚本优先读取 `RISCV_GCC_BIN`，其次查找 PATH，也能识别直接解压在 `build` 下的上述版本。PowerShell 中设置的变量仅在当前窗口生效。长期使用可在 Windows 的“编辑账户的环境变量”中将两个工具目录加入用户 Path，再重新打开终端。

编译脚本使用 `-march=rv32im_zicsr -mabi=ilp32`。启动汇编会操作 CSR，因此显式启用 Zicsr。指令测试和 C 示例均可直接在 Windows 下编译。

**第三步　按需准备上板环境**

从 [AMD 下载中心](https://www.xilinx.com/support/download.html) 安装 Vivado 2024.2，勾选 Artix-7 器件支持和线缆驱动。将含 `vivado.bat` 的目录加入 PATH。从 [UV 安装指南](https://docs.astral.sh/uv/getting-started/installation/) 安装 Windows 版 UV。用现有虚拟环境或由 UV 创建项目环境。

```powershell
$env:Path = 'C:\Xilinx\Vivado\2024.2\bin;' + $env:Path
vivado -version
uv --version
$py = '.\.venv\Scripts\python.exe'
if ($env:VIRTUAL_ENV) { $py = Join-Path $env:VIRTUAL_ENV 'Scripts\python.exe' }
if (!(Test-Path $py)) { uv venv .venv --python 3.12; $py = '.\.venv\Scripts\python.exe' }
uv pip install --python $py -r .\requirements.txt
& $py .\tools\download.py --list
```

接入开发板后记录实际的 COM 口。若没有列出设备，在设备管理器中检查 USB 串口驱动与数据线。保留这个窗口，后面的下载命令会用到 `$py`。

### 3.2 运行指令测试程序

测试程序已随项目提供。[仿真入口](sim/program.ps1) 编译汇编源码，用 [测试链接脚本](tests/isa.ld) 将指令放入 ROM、可写数据放入 RAM，再由 [测试平台](tb/tb_program.sv) 分别预装两块存储器。仿真模拟下载校验完成的信号，随后由 SoC 启动 CPU。要验证实际串口下载协议，可运行 3.4 节的 `boot` 和 `hold`。

#### 3.2.1 运行旧版指令测试程序

以 [rv32ui-p-add.S](tests/isa/rv32ui-p-add.S) 为例，在项目根目录执行以下命令。

```powershell
.\sim\run_isa.ps1 -Test rv32ui-p-add
```

成功时终端会显示以下内容。

```text
# PROGRAM PASS rv32ui-p-add x26=1 x27=1
PASS=1 FAIL=0 SKIP=0
```

程序用 `x26` 标记结束，下一条指令写入 `x27`。测试平台等写回完成后再检查结果。若 `x27` 为 0，查看日志中的 `x3`，可定位到对应的测试编号。

![TinyRISCV 旧版 ADD 测试示意，待替换](pic/test_output.png)

#### 3.2.2 批量运行指令测试程序

```powershell
.\sim\run_isa.ps1 -All
```

[旧版测试集](tests/isa/) 包含 39 个 RV32UI 和 8 个 RV32UM 用例。批量执行结束后查看汇总，并可按文件名去掉 `.S` 后缀重跑单项。

```powershell
.\sim\run_isa.ps1 -Test rv32um-p-div
Get-Content .\build\programs\isa\rv32um-p-div.log -Tail 20
```

使用上述工具链和 ModelSim 实测汇总为 `PASS=46 FAIL=0 SKIP=1`。唯一跳过的 `rv32ui-p-fence_i` 要求修改正在执行的代码并执行 FENCE.I。当前 [译码器](rtl/core/decode.v) 仅实现基础 FENCE，运行时程序区也禁止 CPU 写入。跳过项不计入通过数。

#### 3.2.3 运行新版指令测试程序

新版以 TinyRISCV 附带的 riscv-compliance 用例 [I-ADD-01](tests/compliance/I-ADD-01.S) 演示签名比对。

```powershell
.\sim\run_compliance.ps1 -Test I-ADD-01
```

用例把结果写入从 `0x10000000` 开始的签名区，在 `0x10007FFC` 写入完成标志。仿真平台逐字比对[参考文件](tests/compliance/I-ADD-01.reference_output)。正确输出包含 `PROGRAM PASS I-ADD-01 signature=36/36`。这里的 36 是参考字数，本例只验证 ADD。

![TinyRISCV 新版测试示意，待替换](pic/new_test_output.png)


签名不一致时，打开 `build/programs/compliance/I-ADD-01.log` 查找第一个不匹配的索引、实际值和期望值。发生意外异常或超时时，日志会打印 PC。编译或仿真失败时，脚本抛出错误。

### 3.3 运行 C 语言程序

两个示例共用 [启动汇编](sw/start.S) 和 [链接脚本](sw/linker.ld)。上电后 CPU 从地址 0 开始执行，初始化栈，将 `.data` 的初值从 ROM 复制到 RAM，清零 `.bss`，再调用 `main`。

[构建脚本](sw/build.ps1) 在 `build/firmware` 下生成带符号的 ELF、记录地址布局的 MAP 和用于加载的 BIN。修改 C 源码后先重新构建，再运行仿真。

#### 3.3.1 simple

[simple.c](sw/simple.c) 移植自 TinyRISCV。程序计算 0 到 100 的和，减去 0 到 50 的和，再乘以 6、除以 3，结果应为 `(5050 − 1275) × 6 ÷ 3 = 7550`。

```powershell
.\sw\build.ps1 -App simple
.\sim\run_app.ps1 -App simple
```

看到 `PROGRAM PASS simple sum=7550` 表示运算结果及成功标志均通过检查。这个例程通过寄存器报告结果，上板观察串口请使用下一个例程。

#### 3.3.2 Hello World

[main.c](sw/main.c) 轮询 `0x30000008` 的最低位，等待 UART 发送队列有空位，再向 `0x30000000` 写入一个字符。

```powershell
.\sw\build.ps1 -App hello
.\sim\run_app.ps1 -App hello
```

```text
# hello world
# hello world
# hello world
# PROGRAM PASS hello UART x3
```

仿真检查 UART 发送寄存器上每次成功写入的字节，包括回车和换行。收到三行后仿真自动停止。实板程序会一直循环输出。两个例程的仿真日志位于 `build/programs/app/`。

#### 3.3.3 自定义 C 程序从编写到上板

**普通 C 的语法和算法可以照常使用。** 变量、数组、结构体、函数、循环和指针的写法都一样。主要区别是程序直接运行在处理器上，没有操作系统，默认也不链接标准 C 库。先用下面的求和示例跑通流程，再把计算部分换成自己的代码即可。

**第一步　编写程序**

项目已提供 [sw/my_test.c](sw/my_test.c)。它计算 1 到 10 的和，若结果为 55 就通过 UART 发送一行 `sum=55 PASS`，否则发送 `sum FAIL`。可以直接修改它，也可以另建一个 `.c` 文件，保留串口输出函数来观察结果。

```c
typedef unsigned int u32;
#define REG32(addr) (*(volatile u32 *)(addr))

static void uart_puts(const char *s)
{
    while (*s) {
        while ((REG32(0x30000008u) & 1u) == 0u) {
            /* Wait for space in the UART transmit queue. */
        }
        REG32(0x30000000u) = (unsigned char)*s++;
    }
}

int main(void)
{
    volatile u32 limit = 10;  /* Keep the loop in the compiled program. */
    u32 sum = 0;
    for (u32 i = 1; i <= limit; ++i)
        sum += i;

    uart_puts(sum == 55 ? "sum=55 PASS\r\n" : "sum FAIL\r\n");
    for (;;) { }
}
```

写自己的程序时，注意以下约定。

| 问题 | 本项目的处理方式 |
| --- | --- |
| 从哪里开始执行？ | 提供一个 `int main(void)`。启动汇编负责设置栈和初始化全局变量。`main` 返回后 CPU 在启动代码中原地循环。需要持续采样或输出时，把任务放进 `for (;;)` 内。 |
| 能直接使用 `printf` 和 `malloc` 吗？ | 默认构建使用 `-ffreestanding -nostdlib`，没有现成的控制台、文件系统或堆分配器。只包含头文件不会提供实现。先用上面的 `uart_puts` 和静态数组。 |
| 怎样访问硬件？ | 用 `volatile` 访问内存映射寄存器。例程检查 UART 状态寄存器的 bit 0，有空位才写发送寄存器。普通计算变量通常不需要 `volatile`，示例给 `limit` 加它是为了保留实际循环。 |
| 程序和数据能有多大？ | 64 KiB ROM 容纳代码、只读常量和已初始化数据的初值。32 KiB RAM 存放可写数据和栈，[链接脚本](sw/linker.ld) 为栈预留 4 KiB。避免大局部数组和深递归，链接成功也不能保证运行时栈不溢出。 |
| 能用浮点和中断吗？ | RV32IM 没有硬件浮点，默认构建也未链接软浮点辅助库。入门时建议使用 32 位整数。启动代码默认关闭中断，使用中断前需实现对应的处理和返回逻辑。 |

**第二步　交叉编译并生成 BIN**

按 [3.1 节](#31-windows-平台环境搭建) 准备 PowerShell 和 RISC-V GCC。在项目根目录执行以下命令。直接编译下载无需启动 ModelSim。

```powershell
.\sw\build.ps1 -Source .\sw\my_test.c
```

脚本用 `riscv-none-elf-gcc` 按 `rv32im_zicsr`、`ilp32` 编译 C 源码，连同 `sw/start.S` 一起按 `sw/linker.ld` 的布局链接成 ELF，再用 `riscv-none-elf-objcopy -O binary` 提取原始固件。编译通过后检查以下三个文件。

| 文件 | 用途 |
| --- | --- |
| `build/firmware/custom/my_test.elf` | 带符号的 RISC-V 可执行文件，用于调试和反汇编 |
| `build/firmware/custom/my_test.map` | 查看各段、函数和变量的地址与空间占用 |
| **`build/firmware/custom/my_test.bin`** | **交给串口下载工具的固件** |

如果程序分成多个源文件，例如另有 `sw/math_utils.c`，可用 `.\sw\build.ps1 -Source .\sw\my_test.c,.\sw\math_utils.c` 一起编译。只保留一个 `main`，头文件通过 `#include` 引入。输出名取第一个源文件的文件名，换名后也要修改下面的 BIN 路径。若编译报错，先解决错误再下载，避免误用上次生成的 BIN。

**第三步　把 BIN 下载到已配置的 FPGA**

如果板上已经加载本项目的 `soc_v2.bit`，更新 C 程序时只需重新编译并通过 UART 下载。首次上板或断电后，先按 [4.3 节](#43-fpga-配置与串口程序下载) 用 Vivado 经 JTAG 加载位流。位流决定 FPGA 中的硬件，BIN 决定处理器执行的程序。

1. 按 3.1 节准备 UV、Python 和 pyserial。关闭其他串口软件，在项目根目录列出端口，输入开发板对应的 COM 口。

```powershell
$py = '.\.venv\Scripts\python.exe'
if ($env:VIRTUAL_ENV) { $py = Join-Path $env:VIRTUAL_ENV 'Scripts\python.exe' }
& $py .\tools\download.py --list
$port = Read-Host '输入开发板串口，例如 COM4'
$bin = '.\build\firmware\custom\my_test.bin'
```

2. **松开 KEY1，按下并松开 RESET**，让 SoC 等待下载。执行以下命令并观察终端。

```powershell
& $py .\tools\download.py $bin --port $port --monitor-seconds 30 --expect 'sum=55 PASS' --expect-lines 1
```

3. 看到 `VERIFIED` 和 `RUN ACK: ARMED` 后，在 30 秒监视期内**按住 KEY1 约半秒再松开**。工具会继续监听同一串口，无需另开串口助手。示例只发送一次，输出后保持等待。

```text
VERIFIED: actual ROM readback CRC matched
RUN ACK: ARMED
sum=55 PASS
APPLICATION PASS: 1 occurrences
```

**第四步　判断测试结果，换成自己的程序**

- `VERIFIED` 表示 ROM 读回校验通过。`RUN ACK: ARMED` 表示系统已准备好启动，仍需按 KEY1。
- `APPLICATION PASS` 表示监视期间收到了预期文本。改程序时同步修改 `--expect`，例如改成 `'sort PASS'`。`--expect-lines` 实际统计这段文本出现的次数。运行时间较长时增加 `--monitor-seconds`。
- 如果程序只控制 GPIO、不输出串口文本，下载工具无法据此判断功能是否正确。可在程序中加入串口自检结果，或直接观察 GPIO。若重复下载，先松开 KEY1 并再次复位。
- [run_app.ps1](sim/run_app.ps1) 内置的判据只适用于 `simple` 和 `hello`。如需先仿真自定义程序，应根据输出修改 [测试平台](tb/tb_program.sv) 的检查逻辑。

### 3.4 运行处理器自带的功能仿真

处理器还提供 14 项针对具体硬件行为的仿真。除 `perf` 外，其余项目只需 ModelSim。比如，观察分支预测更新以及连续 Load 的交接，可以执行以下命令。

```powershell
.\sim\run.ps1 -Test bht
.\sim\run.ps1 -Test chain
```

| 测试名 | 检查内容 |
| --- | --- |
| `isa`、`muldiv`、`trap` | 算术、移位、乘除边界、非法 CSR 与中断 |
| `branch`、`bht`、`pipe`、`ifrom` | 分支恢复、预测器训练、流水线背压和 ROM 端口冲突 |
| `ram`、`lsu`、`early`、`chain` | RAM 访问、访存异常、提前读及连续读 |
| `hold`、`boot` | 下载期间的复位、串口启动及 GPIO |
| `perf` | 指定 CoreMark 镜像的三次迭代短跑及性能计数 |

单项日志在 `build/sim_<测试名>/`。完整回归要求将原版 GCC 8.3.0 构建的 performance 镜像放到 `build/images10/performance/coremark.bin`，源码包不含该预编译文件。[运行脚本](sim/run.ps1) 检查镜像哈希，因为性能监视器依赖固定的入口和变量地址。第 3.1 节的新编译器用于指令和 C 示例，不能保证生成相同的 CoreMark 镜像。

准备好固定镜像后执行 `.\sim\regress_v2.ps1`，成功标志为 `PASS: V2 regression tests=14 logs=29`。短跑用于回归，正式性能数据见第 2 节。

## 4. 移植到 FPGA

目标为升腾 Mini 的 Artix-7 `xc7a35tfgg484-2`，顶层是 [board_top](rtl/soc/board_top.v)。以下两个 Vivado 入口可独立使用。只想生成位流可直接从 4.2 开始。

### 4.1 Vivado 工程创建

```powershell
vivado -mode batch -source fpga/create_project.tcl -notrace -nojournal -log create.log
if ($LASTEXITCODE -ne 0) { throw '检查 create.log' }
```

用 Vivado 打开 `build/vivado/soc_v2.xpr`，可在 Sources 中查看模块层次和 [XDC 约束](fpga/constrs/board_full.xdc)。换用其他板卡时，先核对器件型号、时钟频率、复位极性、串口和 GPIO 电平及引脚，再更新两个 Tcl 入口、约束和板级时钟参数。

### 4.2 综合、实现及位流生成

```powershell
vivado -mode batch -source fpga/release.tcl -notrace -nojournal -log release.log
if ($LASTEXITCODE -ne 0) { throw '检查 release.log' }
```

脚本读取 RTL 和约束，依次完成综合、布局布线及位流生成。输出为 `build/final10/soc_v2.bit`。如已有同名位流，脚本会停止。重新实现前请先归档原输出目录。

已有 Vivado 2024.2 实现记录如下，时钟约束为 20 ns。

| LUT | FF | RAMB36 | DSP | WNS | WHS |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 9,678 | 5,962 | 24 | 4 | +2.343 ns | +0.031 ns |

保持时间裕量较小。每次重新实现后检查同目录下的 `timing.rpt`、`route.rpt`、`drc.rpt` 和 `util_routed.rpt`，确认 WNS、WHS 非负，TNS、THS 为零，且无路由错误或阻断性 DRC。

### 4.3 FPGA 配置与串口程序下载

1. 核对升腾 Mini 的时钟 W19、RESET Y19、KEY1 R16、UART RX W17 和 TX V17。GPIO 与部分 LCD 引脚共线，断开冲突的 LCD、扩展模块与回环线。外接 UART 使用 3.3 V 电平并共地，避免将 5 V 接到信号引脚。
2. 连接 JTAG，在 Vivado 的 Hardware Manager 中选择 **Open Target → Auto Connect**，右键目标器件，选择 **Program Device**，加载 `soc_v2.bit`。断电后需要重新配置。
3. 在第 3.1 节的 PowerShell 窗口中运行下列命令。选择实际 COM 口，并关闭占用它的串口终端。

```powershell
.\sw\build.ps1 -App hello
& $py .\tools\download.py --list
$port = Read-Host '输入开发板串口，例如 COM4'
```

4. 松开 KEY1，按下并松开 RESET，使系统进入下载状态。执行下载命令。

```powershell
& $py .\tools\download.py .\build\firmware\hello.bin --port $port --monitor-seconds 30 --expect 'hello world' --expect-lines 3
```

5. 看到 `VERIFIED` 和 `RUN ACK: ARMED` 后，在 30 秒监视期内按住 KEY1 约半秒再松开。应用开始循环输出 `hello world`，监视结束后应看到 `APPLICATION PASS`。松开 KEY1 不会终止程序。

若下载超时且显示 `seq=0`，先确认 COM 口正确、KEY1 已松开，再复位并重试。若校验通过但没有输出，检查是否在收到启动应答后按下了 KEY1。更新程序只需重新复位并下载 BIN，无须重新综合硬件。

## 5. 第三方代码与致谢

- 感谢 [TinyRISCV](https://github.com/liangkangnan/tinyriscv) 提供指令测试、simple 示例和两张测试示意图。本项目调整了链接布局、测试结束判据和仿真入口。保留 [TinyRISCV 许可](tests/LICENSE)、[测试环境许可](tests/compliance/LICENSE) 及源码中的版权声明。
- [CoreMark](https://github.com/eembc/coremark) 算法源码保留 EEMBC 原始声明。当前副本未附源码头部提到的 CoreMark License，公开分发前请核对对应版本的授权与配套文件。xprintf 保留 ChaN 的原始声明。
