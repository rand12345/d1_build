#!/bin/sh
#
#  Author: Tim Molteno tim@molteno.net
#  (c) 2022
#
#  Runs inside the riscv64 chroot (under qemu) after the debootstrap second stage.
#
set -e
export DEBIAN_FRONTEND=noninteractive DEBCONF_NONINTERACTIVE_SEEN=true
export LC_ALL=C LANGUAGE=C LANG=C
SUITE="${DEBIAN_SUITE:-trixie}"

#
# APT sources (deb822)
#
rm -f /etc/apt/sources.list
cat > /etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: http://deb.debian.org/debian
Suites: ${SUITE} ${SUITE}-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://deb.debian.org/debian-security
Suites: ${SUITE}-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

#
# Hostname
#
echo lichee-rv > /etc/hostname
grep -q lichee-rv /etc/hosts || echo "127.0.1.1	lichee-rv" >> /etc/hosts

#
# Change root password to 'licheerv'
#
usermod --password "$(echo licheerv | openssl passwd -6 -stdin)" root

#
# Add a new user rv
#
mkdir -p /home/rv
useradd --password dummy \
    -G cdrom,floppy,sudo,audio,dip,video,plugdev \
    --home-dir /home/rv --shell /bin/bash rv
chown rv:rv /home/rv
# Set password to 'lichee'
usermod --password "$(echo lichee | openssl passwd -6 -stdin)" rv

#
# Optional SSH public keys (from config/authorized_keys at build time)
#
if [ -s /authorized_keys ]; then
    for home in /root /home/rv; do
        install -d -m 700 "${home}/.ssh"
        install -m 600 /authorized_keys "${home}/.ssh/authorized_keys"
    done
    chown -R rv:rv /home/rv/.ssh
fi
rm -f /authorized_keys

#
# SSH host keys must be unique per board: drop the build-time keys and
# generate fresh ones on first boot.
#
rm -f /etc/ssh/ssh_host_*
cat > /etc/systemd/system/ssh-host-keys.service <<EOF
[Unit]
Description=Generate missing SSH host keys
Before=ssh.service

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target
EOF

#
# Enable system services
#
systemctl enable systemd-resolved.service systemd-timesyncd.service \
    NetworkManager.service ssh-host-keys.service ssh.service

# Use the systemd-resolved stub rather than the build host's resolv.conf
ln -sf ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf

# Generate the locales sent by SSH clients and set the system default.
sed -i -e 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' \
    -e 's/^# *en_GB.UTF-8 UTF-8/en_GB.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
update-locale LANG=en_US.UTF-8

systemctl mask sleep.target suspend.target hibernate.target \
    hybrid-sleep.target suspend-then-hibernate.target
mkdir -p /etc/systemd/sleep.conf.d
cat > /etc/systemd/sleep.conf.d/no-sleep.conf <<EOF
[Sleep]
AllowSuspend=no
AllowHibernation=no
AllowSuspendThenHibernate=no
AllowHybridSleep=no
EOF

# Power-loss hardening: keep the journal in RAM, no unattended apt runs
# (a power cut during dpkg is the worst case), hardware watchdog on.
# sunxi-wdt allows at most 16 s.
mkdir -p /etc/systemd/journald.conf.d /etc/systemd/system.conf.d
cat > /etc/systemd/journald.conf.d/10-volatile.conf <<EOF
[Journal]
Storage=volatile
RuntimeMaxUse=32M
EOF
cat > /etc/systemd/system.conf.d/10-watchdog.conf <<EOF
[Manager]
RuntimeWatchdogSec=15s
EOF
systemctl mask apt-daily.timer apt-daily-upgrade.timer \
    apt-daily.service apt-daily-upgrade.service
rm -rf /var/log/journal

chmod 755 /usr/local/sbin/grow-rootfs
cat > /etc/systemd/system/grow-rootfs.service <<EOF
[Unit]
Description=Grow root filesystem and move optional swap to the end of the card
After=local-fs.target
Before=multi-user.target
ConditionPathExists=!/var/lib/grow-rootfs/complete

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/grow-rootfs
TimeoutStartSec=10min

[Install]
WantedBy=multi-user.target
EOF
systemctl enable grow-rootfs.service

#
# Clean apt cache on the system
#
apt-get clean
rm -rf /var/cache/apt/*
find /var/lib/apt/lists -type f -not -name '*.gpg' -print0 | xargs -0 rm -f
find /var/log -type f -print0 | xargs -0 truncate --size=0
