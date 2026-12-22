#!/bin/sh
# Describe the LC-PI-D1's XR829 in the Lichee RV Dock device tree.
#
# The same device tree still works on boards with the RTL8723DS: rtw88 binds by
# SDIO ID and ignores these properties. There is no local-mac-address here on
# purpose, since every board would share it. The xradio driver derives a stable
# address from the chip ID instead.
set -eu
f="$1"
[ "$(grep -c 'rtl8723ds: wifi@1 {' "$f")" = 1 ] || { echo "wifi@1 node not found in $f" >&2; exit 1; }
sed -i '/rtl8723ds: wifi@1 {/a\
\t\tcompatible = "xradio,xr829";\
\t\tinterrupt-parent = <\&pio>;\
\t\tinterrupts = <6 10 IRQ_TYPE_EDGE_RISING>; /* PG10 */\
\t\tinterrupt-names = "host-wake";\
\t\tnvmem-cells = <\&chip_id>;\
\t\tnvmem-cell-names = "chip-id";' "$f"
cat >> "$f" <<'DTS'

&sid {
	chip_id: chip-id@0 {
		reg = <0x0 0x10>;
	};
};
DTS
