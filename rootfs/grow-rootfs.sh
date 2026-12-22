#!/bin/sh
# Run once on the board, never in the image-building chroot.
set -eu
export LC_ALL=C

fail() { echo "grow-rootfs: $*; stopped without rebooting" >&2; exit 1; }
finish() {
    touch "$state/complete"
    systemctl disable grow-rootfs.service
}

root=$(findmnt -nro SOURCE /)
root=$(readlink -f "$root")
parent=$(lsblk -dnro PKNAME "$root")
[ -n "$parent" ] || fail 'root is not a disk partition'
disk=/dev/$parent
# This image supports the SD card only; never probe or write SPI flash.
case "$disk" in /dev/mmcblk[0-9]*) ;; *) fail "unsupported root disk $disk" ;; esac
[ "$(cat "/sys/class/block/$parent/device/type")" = SD ] || fail 'root disk is not an SD card'
[ "$root" = "${disk}p2" ] || fail 'root is not partition 2'
swap=${disk}p3
[ "$(findmnt -nro FSTYPE /)" = ext4 ] || fail 'root is not ext4'
[ "$(blockdev --getss "$disk")" = 512 ] || fail 'unsupported sector size'
[ "$(sfdisk --part-label "$disk" 2)" = root ] || fail 'missing root PARTLABEL'
[ "$(sfdisk --part-label "$disk" 3)" = swap ] || fail 'missing swap PARTLABEL'
[ "$(sfdisk --part-type "$disk" 3)" = 0657FD6D-A4AB-43C4-84E5-0933C84B4F4F ] || fail 'unexpected swap type'
# Fixed 128-entry GPT: primary entry array ends at byte 17408.
# Word splitting intentionally separates the two numeric GPT fields.
# shellcheck disable=SC2046
set -- $(od -An -tu4 -j 592 -N 8 "$disk")
[ "$#" = 2 ] && [ "$1" = 128 ] && [ "$2" = 128 ] || fail 'unsupported GPT entry array'
[ "$(dd if="$disk" bs=1 skip=131076 count=8 status=none)" = eGON.BT0 ] || fail 'SPL signature missing'
# Explicit noauto also prevents systemd-gpt-auto-generator activating swap.
awk '$1 == "PARTLABEL=swap" && $3 == "swap" && $4 ~ /(^|,)noauto(,|$)/ { ok=1 } END { exit !ok }' /etc/fstab || fail 'swap must be noauto in fstab'

state=/var/lib/grow-rootfs
mkdir -p "$state"
[ ! -e "$state/complete" ] || exit 0
sfdisk -d "$disk" > "$state/current.sfdisk"
cat "$state/current.sfdisk"
[ "$(awk '/^label:/ {print $2}' "$state/current.sfdisk")" = gpt ] || fail 'not GPT'
[ "$(awk '/^first-lba:/ {print $2}' "$state/current.sfdisk")" = 34 ] || fail 'unsupported GPT first sector'
[ "$(awk '/^\/dev\// {n++} END {print n}' "$state/current.sfdisk")" = 3 ] || fail 'expected exactly three partitions'

# Use GPT's last usable sector, not the raw last sector (backup GPT occupies 33).
last=$(( $(blockdev --getsz "$disk") - 34 ))
swap_start=$((last + 1 - 2097152))
root_start=$(cat "/sys/class/block/${parent}p2/start")
root_size=$((swap_start - root_start))
[ "$root_start" -ge 81920 ] && [ "$root_size" -gt 0 ] || fail 'invalid root geometry'
field() {
    awk -v dev="$1" -v key="$2" '$1 == dev { for(i=3;i<=NF;i++) if($i == key "=") {gsub(/,/, "", $(i+1)); print $(i+1)} }' "$state/current.sfdisk"
}
old_root_size=$(field "$root" size)
old_swap_start=$(field "$swap" start)
old_swap_size=$(field "$swap" size)
[ -n "$old_root_size" ] && [ -n "$old_swap_start" ] && [ -n "$old_swap_size" ] || fail 'cannot parse partition sizes'
[ "$root_size" -ge "$old_root_size" ] || fail 'would shrink root'
[ "$old_swap_start" -ge "$((root_start + old_root_size))" ] || fail 'swap overlaps root'

if [ "$old_root_size" = "$root_size" ] && [ "$old_swap_start" = "$swap_start" ] && [ "$old_swap_size" = 2097152 ]; then
    if [ ! -e "$state/before.sfdisk" ]; then
        # Already fills the card: no partition or filesystem changes.
        finish
        exit 0
    fi
    # Resume a prior attempt interrupted after the GPT write (kernel now sees it).
else
    [ ! -e "$state/before.sfdisk" ] || fail 'unfinished prior attempt; inspect saved backups'
    cp "$state/current.sfdisk" "$state/before.sfdisk"
    dd if="$disk" of="$state/first40M.bin" bs=1M count=40
    sync
    awk -v root="$root" -v swap="$swap" -v last="$last" -v start="$swap_start" -v size="$root_size" '
        /^last-lba:/ {print "last-lba: " last; next}
        $1 == root {sub(/size= *[0-9]+/, "size= " size)}
        $1 == swap {sub(/start= *[0-9]+/, "start= " start); sub(/size= *[0-9]+/, "size= 2097152")}
        {print}
    ' "$state/before.sfdisk" > "$state/after.sfdisk"
    # Validate without writing and without wiping filesystem signatures.
    sfdisk --no-act --no-reread --no-tell-kernel --wipe never --wipe-partitions never "$disk" < "$state/after.sfdisk"
    if swapon --noheadings --raw --show=NAME | grep -Fxq "$swap"; then
        swapoff "$swap"
    fi
    write_status=0
    sfdisk --no-reread --no-tell-kernel --wipe never --wipe-partitions never "$disk" < "$state/after.sfdisk" || write_status=$?
    sfdisk -d "$disk"
    dd if="$disk" of="$state/first40M-after.bin" bs=1M count=40
    if ! cmp -i 17408 "$state/first40M.bin" "$state/first40M-after.bin"; then
        dd if="$state/first40M.bin" of="$disk" bs=512 skip=34 seek=34 count=81886 conv=notrunc,fsync
        fail 'protected bootloader region differed and has been restored; DO NOT REBOOT'
    fi
    [ "$(dd if="$disk" bs=1 skip=131076 count=8 status=none)" = eGON.BT0 ] || fail 'SPL signature changed; DO NOT REBOOT'
    [ "$write_status" = 0 ] || fail 'partition writer failed'
    # Remove the old swap kernel mapping first: otherwise it overlaps enlarged root.
    partx --delete --nr 3 "$disk"
    partx --update --nr 2 "$disk"
    partx --add --nr 3 "$disk"
fi

[ "$(cat "/sys/class/block/${parent}p2/size")" = "$root_size" ] || fail 'kernel root size not updated'
[ "$(cat "/sys/class/block/${parent}p3/start")" = "$swap_start" ] || fail 'kernel swap start not updated'
[ "$(cat "/sys/class/block/${parent}p3/size")" = 2097152 ] || fail 'kernel swap size not updated'
# Never format active swap, including during recovery of an interrupted attempt.
if swapon --noheadings --raw --show=NAME | grep -Fxq "$swap"; then
    swapoff "$swap"
fi
mkswap -L swap "$swap"
udevadm trigger --action=change "$swap"
udevadm settle
resize2fs "$root"
sync
sfdisk -d "$disk"
finish
