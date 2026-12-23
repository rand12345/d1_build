# Build an Image for the Sipeed Lichee RV

Automatic building of a Debian image for the Sipeed Lichee RV Risc-V single board computer. This project uses Docker for the heavy lifting. This means that bootable disk images can be created on any kind of OS (windows, mac or Linux).

Author: Tim Molteno (tim@molteno.net)

The image contains:

* Debian 13 (trixie) riscv64, from the official Debian archive
* Mainline Linux 6.12 LTS (v6.12.121), using the kernel's own device trees
* OpenSBI v1.7, and U-Boot from smaeul's D1 branches

Build targets are `dock` (Lichee RV Dock, also used for the LC-PI-D1) and `panel` (Lichee RV 86 Panel).

## Pre-built images

A universal trixie image for the Lichee RV Dock and the LC-PI-D1 can be downloaded from [the releases page of this fork](https://github.com/rand12345/d1_build/releases), and installed using any standard disk imaging utility (dd on linux). It does not support the RV 86 Panel, so build that one yourself (see below).

The [upstream project's releases](https://github.com/tmolteno/d1_build/releases) are older and do not include the changes described here.

### Username, Password and WiFi

The username is rv, with password lichee. The root password is licheerv. These defaults are public, so change both with `passwd` after the first login.

The dock image includes WiFi drivers for both the RTL8723DS (Lichee RV Dock) and the XR829 (LC-PI-D1). The v0.5.0-rc1 release does not. You can use nmcli or [nmtui](https://www.tecmint.com/nmtui-configure-network-connection/) command line tools to set up a wifi connection

    sudo nmcli dev wifi connect "MyWifi" password "my-password"

This will connect to a network called "MyWifi", with password "my-password"

The XR829 also needs proprietary firmware. The universal release image (v0.5.0-rc2 onwards) includes it, but this repository does not. To build it into your own image, put `boot_xr829.bin`, `fw_xr829.bin` and `sdd_xr829.bin` in `config/firmware/xr829/` before building. Git ignores this directory, and its contents are copied to `/lib/firmware`. See [xr829/README.md](xr829/README.md).

### SSH

SSH host keys are generated on first boot, so each board has its own. To install your SSH public keys for both root and rv, put them in `config/authorized_keys` before building. Git ignores this file.

### Machine ID

Boards flashed from the same image share one `/etc/machine-id`. If you run more than one on a network, give each its own:

    sudo rm -f /etc/machine-id /var/lib/dbus/machine-id
    sudo systemd-machine-id-setup
    sudo ln -s /etc/machine-id /var/lib/dbus/machine-id
    sudo reboot

## Ethernet

The builds currently contain a handful of standard USB Ethernet drivers, including those for Realtek 100M adapters. Upon connection, Debian will automatically configure the USB device and connect to the network, with no need for manual configuration.

## Tailscale

The kernel configuration enables the TUN and connmark options that Tailscale needs. Tailscale itself is not installed. The kernel has no nf_tables support, so Tailscale uses the legacy iptables backend. See [xr829/README.md](xr829/README.md) for details.

## First boot and storage

The image needs an SD card of 8GB or larger. On first boot, `grow-rootfs.service` expands the root partition to fill the card and moves the 1 GiB swap partition to the end. It checks the partition layout first, and stops without changing anything if the layout is not what it expects. To see what it did:

    systemctl status grow-rootfs
    journalctl -b -u grow-rootfs

Swap is off by default. To turn it on until the next reboot:

    sudo swapon PARTLABEL=swap

To turn it on at every boot, remove `noauto` from the swap line in `/etc/fstab`, but only after the first-boot expansion has finished.

## Power-loss protection

The image is set up to survive having its power cut, which changes a few things you may expect from Debian:

* `/boot` is mounted read-only. Remount it before changing the kernel, device tree or `boot.scr`:

        sudo mount -o remount,rw /boot
        # make changes
        sudo mount -o remount,ro /boot

* The root filesystem is checked and repaired at boot. It switches to read-only if errors are found while running, and up to about 30 seconds of recent writes can be lost in a power cut.
* The system journal is kept in RAM (32 MB maximum), so logs do not survive a reboot.
* The automatic apt timers are disabled. Install updates, including security updates, yourself with `sudo apt update && sudo apt upgrade`.
* The hardware watchdog resets the board if the system hangs for 15 seconds.

Sleep and hibernation are also disabled.

## How to build your own image

This is intended to be used on a debian system with docker, and docker-compose installed. Modify the parameters of the build in the file docker-compose.yml such as kernel version and board target. Then issue.

    DOCKER_BUILDKIT=1 docker-compose build dock
    docker-compose up dock

Use `panel` instead of `dock` for the RV 86 Panel.

The build stage does a lot of the work (compiling kernels e.t.c and takes quite a bit of time). Once this is done it will be cached by Docker, so should run faster. The execution stage (docker-compose up) runs a script that does more of the image building using a series of scripts (build.sh, create_image.sh).

This should produce a compressed disk image, `lichee_rv_dock_trixie_kernel_v6.12.121.img.xz`, in the directory ./lichee_rv_dock/ located in the same folder as the repository.

There is a Makefile that automates this, and you can just type

    make dock

And the image will be built (plain `make` builds both boards). Note that this first deletes everything in ./lichee_rv_dock/. The image can be transferred to an SD card using dd (on Linux)

    xz -dc lichee_rv_dock/lichee_rv_dock_trixie_kernel_v6.12.121.img.xz | sudo dd of=/dev/sdX bs=4M status=progress

where /dev/sdX is the name of the sdcard device (check dmesg output).


### Clean Build

Just issue,

    DOCKER_BUILDKIT=1 docker-compose build --no-cache

And everything will be rebuilt (new kernel download e.t.c.). This is very slow (on my laptop)

## NOTES

* The root partition is resized automatically on first boot. Do NOT let a partitioning tool "fix" the GPT if you resize it yourself, as this can overwrite the bootloader and cause boot errors.
* WiFi on the RV 86 Panel does not work as the xr829 driver is missing. Issue here (https://github.com/tmolteno/d1_build/issues/7)
* The tiny LCD screen is not going yet. (https://github.com/tmolteno/d1_build/issues/8)
   

## Links

* https://wiki.debian.org/Debootstrap
* https://linux-sunxi.org/Mainline_Debian_HowTo
* https://linux-sunxi.org/Allwinner_Nezha#U-Boot
* https://andreas.welcomes-you.com/boot-sw-debian-risc-v-lichee-rv
* https://github.com/sehraf/riscv-arch-image-builder/blob/main/1_compile.sh
* https://github.com/DongshanPI/NezhaSTU-ReleaseLinux/tree/master/.github/workflows

## How Booting Works

### First Boot Stage
* The first sun20i_d1_spl code is loaded. It looks for a u-boot toc1 file from the mmc drive (sd-card reader). This file is written directly onto the first part of the SDcard (not in a filesystem)
* The TOC file contains a list of parts of the system. These are (in order) opensbi, dtb, u-boot.
These parts are loaded into memory.

### Second Boot stage

* The OpenSBI runs as the second boot stage. It is responsible for loading U-Boot

### Third boot stage

This is U-Boot. It mounts the boot partition on the mmc drive. Reads a file called 'boot.scr' and executes this script. This loads the kernel (Image.gz) and the board's device tree, adds the 512 MiB memory node that the mainline device tree lacks, uncompresses the kernel and starts things running.
