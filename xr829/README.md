# XR829 Wi-Fi for the LC-PI-D1 (mainline 6.12)

The LC-PI-D1 v1.3 has an XRadio XR829 (SDIO `0a9e:2282`) on `mmc1` instead of the Lichee RV Dock's
RTL8723DS. Mainline has no driver for it. This directory builds one as an out-of-tree module.

- `xradio/`: fifteenhex/xradio as imported in leow149/trimui-a133-mainline-port (patch 0086),
  plus that port's XR829 series (patches 0087-0098, kept in `patches/`), plus one local fix in
  `sdio.c`: stack and vmalloc buffers are bounced through kmalloc memory before SDIO block
  transfers. Without it, 6.12 hits `kernel BUG at include/linux/scatterlist.h:187` on probe.
- `build-in-docker.sh`: run in the `build_kernel` stage image. It adds the XR829 to the Dock
  device tree's `wifi@1` node (compatible `xradio,xr829`, host-wake IRQ on PG10 rising edge,
  fixed `local-mac-address`), rebuilds that dtb, and builds `xradio_wlan.ko`.
- `50-xradio.conf`: NetworkManager config. The driver only accepts the MAC address it was
  given, so MAC randomisation must be off for this device.

```sh
docker build --target build_kernel <same --build-arg values as docker-compose.yml> -t d1-kernel:6.12.121 .
docker run --rm -v "$PWD/xr829:/xr" d1-kernel:6.12.121 sh /xr/build-in-docker.sh   # writes xr829/out/
```

Install on the board: `xradio_wlan.ko` in `/lib/modules/$(uname -r)/updates/` then `depmod -a`;
the dtb in `/boot/`; `50-xradio.conf` in `/etc/NetworkManager/conf.d/`; and the firmware
(`boot_xr829.bin`, `fw_xr829.bin`, `sdd_xr829.bin`) in `/lib/firmware/xr829/`. The firmware is
proprietary and not included here; the tested copy is from REG-Linux/xr829-firmware
(label `XR_C09.08.52.73_DBG_02.122 2GHZ HT40`).

Known issue: one `DEBUG_LOCKS_WARN_ON` warning per boot from `wsm_handle_rx` (a mutex released
by the bh thread that another thread locked; vendor driver behaviour). Wi-Fi keeps working.

## TUN module (for Tailscale)

The defconfig kernel has `CONFIG_TUN` off. `build-tun.sh` (same image, same mount) builds
`drivers/net/tun.c` as a standalone `tun.ko` into `out/`. Install it in
`/lib/modules/$(uname -r)/updates/`, run `depmod -a`, and add `tun` to
`/etc/modules-load.d/tun.conf`. The kernel also lacks nf_tables, so switch to the legacy iptables
backend (`update-alternatives --set iptables /usr/sbin/iptables-legacy`, same for `ip6tables`).
Still missing and needing a kernel rebuild: `CONFIG_NF_CONNTRACK_MARK`/`XT_CONNMARK` (Tailscale
connmark health warning) and `CONFIG_IP_MULTIPLE_TABLES` (Tailscale turns off tunneled IPv6).
