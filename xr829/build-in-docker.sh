#!/bin/sh
# Runs inside the d1_build build_kernel image: /xr is the scratch dir.
set -eu
CROSS=riscv64-linux-gnu-
cd /build
f=linux/arch/riscv/boot/dts/allwinner/sun20i-d1-lichee-rv-dock.dts
grep -q 'local-mac-address' "$f" || sed -i '/rtl8723ds: wifi@1 {/a\
\t\tcompatible = "xradio,xr829";\
\t\tinterrupt-parent = <\&pio>;\
\t\tinterrupts = <6 10 IRQ_TYPE_EDGE_RISING>; /* PG10 */\
\t\tinterrupt-names = "host-wake";\
\t\tlocal-mac-address = [c2 6d ac 6e 29 7d];' "$f"
sed -n '/rtl8723ds: wifi@1/,/};/p' "$f"
make -s -C linux-build ARCH=riscv CROSS_COMPILE=$CROSS allwinner/sun20i-d1-lichee-rv-dock.dtb
rm -rf /tmp/xradio && cp -R /xr/xradio /tmp/xradio
make -C linux-build ARCH=riscv CROSS_COMPILE=$CROSS M=/tmp/xradio CONFIG_XRADIO=m modules -j"$(nproc)" 2>&1 | grep -E 'error|warning: implicit|LD \[M\]|^make.*Error' || true
mkdir -p /xr/out
cp /tmp/xradio/xradio_wlan.ko linux-build/arch/riscv/boot/dts/allwinner/sun20i-d1-lichee-rv-dock.dtb /xr/out/
modinfo /xr/out/xradio_wlan.ko | grep -E 'vermagic|alias|firmware'
echo BUILD-DONE
