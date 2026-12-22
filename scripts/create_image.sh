#!/bin/sh
#
# Author. Tim Molteno tim@molteno.net
# (C) 2022.
# http://www.orangepi.org/Docs/Makingabootable.html

# Make Image the first parameter of this script is the directory containing all the files needed
# This is done to allow the script to be run outside of Docker for testing.
OUTPORT="$1"


set -e

KERNEL_TAG="$(echo "${KERNEL_TAG}" | tr '/' '_')"
IMG_NAME="${BOARD}_${DEBIAN_SUITE}_kernel_${KERNEL_TAG}.img"
IMG="${OUTPORT}/${IMG_NAME}"
MKFS_COMMON_OPTS="-b 4096 -E stride=32,stripe_width=32,lazy_itable_init,lazy_journal_init,packed_meta_blocks=1,discard"

echo "Creating Blank Image ${IMG}"

truncate -s "${DISK_MB}M" "${IMG}"

# Setup Loopback device
LOOP="$(losetup -f --show "${IMG}" | cut -d'/' -f3)"
LOOPDEV="/dev/${LOOP}"
echo "Partitioning loopback device ${LOOPDEV}"


# dd if=/dev/zero of=${LOOPDEV} bs=1M count=200
parted -s -a optimal -- "${LOOPDEV}" mklabel gpt
parted -s -a optimal -- "${LOOPDEV}" mkpart boot ext2 40MiB 300MiB
parted -s -a optimal -- "${LOOPDEV}" mkpart root ext4 300MiB -1GiB
parted -s -a optimal -- "${LOOPDEV}" mkpart swap linux-swap -1GiB 100%

kpartx -av "${LOOPDEV}"

# shellcheck disable=SC2086
mkfs.ext2 -L lichee_rv_boot ${MKFS_COMMON_OPTS} "/dev/mapper/${LOOP}p1"
# shellcheck disable=SC2086
mkfs.ext4 -L lichee_rv_root ${MKFS_COMMON_OPTS} "/dev/mapper/${LOOP}p2"
mkswap -L swap "/dev/mapper/${LOOP}p3"

# Burn U-boot
echo "Burning u-boot to ${LOOPDEV}"

# Copy files https://linux-sunxi.org/Allwinner_Nezha
dd if=/builder/u-boot-sunxi-with-spl.bin "of=${LOOPDEV}" bs=1024 seek=128

# Copy Files, first the boot partition
echo "Mounting  partitions ${LOOPDEV}"
BOOTPOINT=/sdcard_boot

mkdir -p "${BOOTPOINT}"
mount "/dev/mapper/${LOOP}p1" "${BOOTPOINT}"

# Boot partition
cp /builder/Image.gz "${BOOTPOINT}/"

# install U-Boot
cp /builder/boot.scr "${BOOTPOINT}/"
cp /builder/ov_lichee_rv_mini_lcd.dtb "${BOOTPOINT}/"

# Mainline kernel device trees (boot.scr picks the one for the board)
cp /builder/dtbs/*.dtb "${BOOTPOINT}/"

umount "${BOOTPOINT}"
rm -rf "${BOOTPOINT}"


# Now create the root partition
MNTPOINT=/sdcard_rootfs
mkdir -p "${MNTPOINT}"
mount "/dev/mapper/${LOOP}p2" -o discard,noatime "${MNTPOINT}"

# Copy the rootfs
cp -a /builder/rv64-port/* "${MNTPOINT}"

# Finish debootstrap (second stage) and set up the rootfs, both under qemu
cp /usr/bin/qemu-riscv64-static "${MNTPOINT}/usr/bin/"
chroot "${MNTPOINT}" /debootstrap/debootstrap --second-stage
if [ -s /builder/config/authorized_keys ]; then
    cp /builder/config/authorized_keys "${MNTPOINT}/authorized_keys"
fi
if [ -d /builder/config/firmware ]; then
    echo "Installing extra firmware from config/firmware"
    mkdir -p "${MNTPOINT}/usr/lib/firmware"
    cp -Rv /builder/config/firmware/. "${MNTPOINT}/usr/lib/firmware/"
    chown -R 0:0 "${MNTPOINT}/usr/lib/firmware"
fi
chroot "${MNTPOINT}" env DEBIAN_SUITE="${DEBIAN_SUITE}" qemu-riscv64-static /bin/sh /setup_rootfs.sh
rm "${MNTPOINT}/setup_rootfs.sh" "${MNTPOINT}/usr/bin/qemu-riscv64-static"

# Set up fstab (labels, so it does not depend on MMC device numbering)
cat > "${MNTPOINT}/etc/fstab" <<EOF
# <device>             <dir>  <type> <options>                                            <dump> <pass>
# /boot is mounted read-only. Run "mount -o remount,rw /boot" before changing the kernel,
# device tree or boot.scr, then "mount -o remount,ro /boot" afterwards.
LABEL=lichee_rv_root   /      ext4   defaults,noatime,commit=30,errors=remount-ro,discard  0      1
LABEL=lichee_rv_boot   /boot  ext2   ro,noatime                                            0      2
PARTLABEL=swap         none   swap   sw,noauto,discard                                     0      0
EOF

# Clean Up
echo "Cleaning Up..."
fstrim --verbose "${MNTPOINT}"
umount "${MNTPOINT}"
rm -rf "${MNTPOINT}"

kpartx -d "${LOOPDEV}"
losetup -d "${LOOPDEV}"

# Now compress the image
echo "Compressing the image: ${IMG}"

(cd "${OUTPORT}" && xz -T0 "${IMG}")
