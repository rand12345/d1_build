#!/bin/sh
# Build drivers/net/tun.c as a standalone module against the image's kernel tree.
set -eu
rm -rf /tmp/tun && mkdir /tmp/tun
cp /build/linux/drivers/net/tun.c /tmp/tun/
printf 'obj-m := tun.o\nccflags-y := -DCONFIG_TUN_MODULE=1\n' > /tmp/tun/Makefile
make -C /build/linux-build ARCH=riscv CROSS_COMPILE=riscv64-linux-gnu- M=/tmp/tun modules 2>&1 | grep -E 'error|WARNING|LD \[M\]' || true
mkdir -p /xr/out && cp /tmp/tun/tun.ko /xr/out/
modinfo /xr/out/tun.ko | grep -E 'vermagic|alias: char'
echo BUILD-DONE
