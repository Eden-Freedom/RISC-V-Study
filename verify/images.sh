#!/usr/bin/env bash
# 在新的输出目录编译两套固件。只在 validation 私有副本中切换种子宏。
set -euo pipefail
root=$(pwd)
export PATH="/mnt/d/Study/RISC-V/Optimise/build/soc_optimization/r16a/toolchain/riscv64-unknown-elf-gcc-8.3.0-2020.04.0-x86_64-linux-ubuntu14/bin:$PATH"
dest="$root/build/images10"
mkdir "$dest"
for mode in performance validation; do
    out="$dest/$mode"
    mkdir "$out"
    cp -R "$root/sw" "$out/sw"
    cd "$out"
    if [ "$mode" = validation ]; then
        grep -q '^#define PERFORMANCE_RUN 1' sw/coremark/core_portme.h
        sed -i 's/^#define PERFORMANCE_RUN 1/#define VALIDATION_RUN 1/' sw/coremark/core_portme.h
    fi
    grep -q '^#define ITERATIONS 10000' sw/coremark/core_portme.h
    echo "$mode"
    riscv64-unknown-elf-gcc \
      -march=rv32im -mabi=ilp32 -O2 -fno-common -funroll-loops -finline-functions \
      --param max-inline-insns-auto=20 -falign-functions=4 -falign-jumps=4 -falign-loops=4 \
      -ffreestanding -fno-builtin -fno-pic -fno-pie -fno-stack-protector \
      -msmall-data-limit=0 -mno-relax -nostdlib -Wall -Wextra \
      -Wl,--no-relax -Wl,-Map,"$out/coremark.map" -T sw/linker.ld \
      sw/start.S sw/coremark/core_main.c sw/coremark/core_list_join.c \
      sw/coremark/core_matrix.c sw/coremark/core_state.c sw/coremark/core_util.c \
      sw/coremark/core_portme.c sw/coremark/xprintf.c -lgcc -o "$out/coremark.elf" \
      > "$out/compile.log" 2>&1
    riscv64-unknown-elf-objcopy -O binary "$out/coremark.elf" "$out/coremark.bin"
    riscv64-unknown-elf-size "$out/coremark.elf"
    riscv64-unknown-elf-nm -u "$out/coremark.elf"
    wc -c "$out/coremark.bin"
    sha256sum coremark.bin
    riscv64-unknown-elf-nm "$out/coremark.elf" | grep -E 'seed[1-5]_volatile|start_time|stop_time'
done
cmp "$root/build/firmware/coremark/coremark.bin" "$dest/performance/coremark.bin"
echo "V2 IMAGES READY"
