#!/usr/bin/env bash
# 两套固件共用工具链、启动代码、链接参数和计时逻辑。
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
if [[ -n "${RISCV_GCC_BIN:-}" ]]; then
    export PATH="$RISCV_GCC_BIN:$PATH"
fi
for tool in gcc objcopy size nm; do
    command -v "riscv64-unknown-elf-$tool" >/dev/null || {
        echo "Missing riscv64-unknown-elf-$tool. Set RISCV_GCC_BIN or PATH." >&2
        exit 1
    }
done

# 每次只在 build 下编译，替换验证模式宏时不接触工程源码。
dest="$root/build/images10"
mkdir -p "$dest"
for mode in performance validation; do
    out="$dest/$mode"
    mkdir -p "$out/sw"
    cp -R "$root/sw/." "$out/sw/"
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
# 锁定已通过实板验证的镜像，防止工具链差异使短跑监视器取错地址。
cd "$dest"
sha256sum -c <<'CHECKSUMS'
0365bfbbfb356eb20f7ec7f0f8777e67b072fafde7efd0f9494bef59e495f19b  performance/coremark.bin
c2ba74d09cd2f0c9acd4e04907bfcc3f309735161c3fc10503009e5b2ce98ea2  validation/coremark.bin
CHECKSUMS
echo "V2 IMAGES READY"
