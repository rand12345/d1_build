# XR829 Wi-Fi for the LC-PI-D1 (mainline 6.12)

The LC-PI-D1 v1.3 has an XRadio XR829 (SDIO `0a9e:2282`) on `mmc1` instead of the Lichee RV Dock's
RTL8723DS. Mainline has no driver for it. This directory builds one as an out-of-tree module.

- `xradio/`: fifteenhex/xradio as imported in leow149/trimui-a133-mainline-port (patch 0086),
  plus that port's XR829 series (patches 0087-0098, kept in `patches/`), plus one local fix in
  `sdio.c`: stack and vmalloc buffers are bounced through kmalloc memory before SDIO block
  transfers. Without it, 6.12 hits `kernel BUG at include/linux/scatterlist.h:187` on probe.
- `50-xradio.conf`: NetworkManager config. The driver only accepts the MAC address it was
  given, so MAC randomisation must be off for this device.

The dock image build does the rest:

- `kernel/add_dock_wifi_dts.sh` adds the XR829 to the Dock device tree's `wifi@1` node
  (compatible `xradio,xr829`, host-wake IRQ on PG10 rising edge, chip ID cell).
- The `Dockerfile` builds `xradio_wlan.ko`, and installs it in `/lib/modules/<version>/updates/`
  with `50-xradio.conf`.

The MAC address comes from `local-mac-address` in the device tree if there is one. Otherwise it is
derived from the D1's unique chip ID, so it is stable and different on each board.

## Firmware

The driver needs `boot_xr829.bin`, `fw_xr829.bin` and `sdd_xr829.bin` in `/lib/firmware/xr829/`.
They are proprietary and not included here. Put them in `config/firmware/xr829/` before building to
include them in your image. The tested copy is from REG-Linux/xr829-firmware
(label `XR_C09.08.52.73_DBG_02.122 2GHZ HT40`).

Known issue: one `DEBUG_LOCKS_WARN_ON` warning per boot from `wsm_handle_rx` (a mutex released
by the bh thread that another thread locked; vendor driver behaviour). Wi-Fi keeps working.

## TUN and connmark (for Tailscale)

`kernel/update_kernel_config.sh` now enables `CONFIG_TUN=m`, `CONFIG_NF_CONNTRACK_MARK=y`,
`CONFIG_NETFILTER_XT_CONNMARK=m`, and `CONFIG_NETFILTER_XT_MATCH_CONNMARK=m`.
When upgrading a board that used the old standalone `updates/tun.ko` (from `build-tun.sh`), remove
that module.

The kernel still lacks nf_tables, so Tailscale uses the legacy iptables backend.
`CONFIG_IP_MULTIPLE_TABLES` remains disabled (Tailscale turns off tunneled IPv6).
