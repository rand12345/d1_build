FROM debian:bookworm as builder
MAINTAINER Tim Molteno "tim@molteno.net"
ARG DEBIAN_FRONTEND=noninteractive
ARG DEBIAN_PROXY=""

RUN echo "Acquire::http::Proxy \"${DEBIAN_PROXY}\";" >/etc/apt/apt.conf.d/00proxy
RUN --mount=type=cache,sharing=shared,target=/var/cache \
    --mount=type=cache,sharing=shared,target=/var/lib/apt/lists \
    --mount=type=tmpfs,target=/usr/share/man \
    --mount=type=tmpfs,target=/usr/share/doc \
    apt-get update \
    && apt-get install -y eatmydata \
    && eatmydata apt-get install -y autoconf automake autotools-dev bc binfmt-support \
                                   bison build-essential cpio curl debian-archive-keyring \
                                   debootstrap dosfstools e2fsprogs fdisk flex gawk gcc-riscv64-linux-gnu \
                                   git gperf g++-riscv64-linux-gnu kmod kpartx libexpat-dev \
                                   libgmp-dev libmpc-dev libmpfr-dev libssl-dev \
                                   libtool openssl parted \
                                   patchutils python3 python3-dev python3-distutils \
                                   python3-setuptools qemu-user-static swig \
                                   systemd-container texinfo xz-utils zlib1g-dev wget

ENV CROSS="CROSS_COMPILE=riscv64-linux-gnu-"
RUN riscv64-linux-gnu-gcc --version | grep gcc | cut -d')' -f2


############################################################################################
#
# Build opensbi
#
# v1.2 caused silent early-boot hangs with newer kernels (see upstream issues #31/#34);
# v1.7 boots mainline 6.12 LTS reliably on the D1.
#
FROM builder as build_opensbi
ARG OPENSBI_TAG=v1.7
WORKDIR /build
RUN git clone --depth 1 --branch ${OPENSBI_TAG} https://github.com/riscv-software-src/opensbi
WORKDIR /build/opensbi
RUN eatmydata make $CROSS PLATFORM=generic FW_PIC=y FW_OPTIONS=0x2
# The binary is located here: /build/opensbi/build/platform/generic/firmware/fw_dynamic.bin


############################################################################################
#
# Now build the Linux kernel
#
# Mainline LTS has D1 support (sun20i-d1-*.dts) and replaces the smaeul d1 branches,
# which either hang at boot (d1-wip-v5.18-rc4) or lack USB host (d1/all, issue #29).
#
FROM builder as build_kernel
ARG KERNEL_REPO=https://github.com/gregkh/linux
ARG KERNEL_TAG
ARG KERNEL_COMMIT
WORKDIR /build
RUN eatmydata git clone --depth 1 --branch ${KERNEL_TAG} ${KERNEL_REPO} linux
RUN if [ -n "${KERNEL_COMMIT}" ]; then cd linux && eatmydata git checkout ${KERNEL_COMMIT}; fi
WORKDIR /build/linux/drivers/net/wireless
RUN eatmydata git clone --depth 1 https://github.com/YuzukiHD/Xradio-XR829.git
RUN echo 'obj-$(CONFIG_XR829_WLAN) += Xradio-XR829/' >> Makefile
WORKDIR /build/linux
COPY kernel/update_kernel_config.sh .
RUN ./update_kernel_config.sh defconfig
WORKDIR /build
RUN eatmydata make ARCH=riscv -C linux O=../linux-build defconfig
RUN eatmydata make -j $(nproc) -C linux-build ARCH=riscv $CROSS V=0
RUN eatmydata make -j $(nproc) -C linux-build ARCH=riscv $CROSS dtbs
RUN ls -l linux-build/arch/riscv/boot/dts/allwinner/*.dtb
# Files reside in /build/linux-build/arch/riscv/boot/Image.gz
# Device trees reside in /build/linux-build/arch/riscv/boot/dts/allwinner/


#
# Build wifi modules (best effort: the out-of-tree driver may not build on every kernel)
#
WORKDIR /build
RUN eatmydata git clone --depth 1 https://github.com/lwfinger/rtl8723ds.git
WORKDIR /build/rtl8723ds
RUN (eatmydata make -j $(nproc) ARCH=riscv $CROSS KSRC=../linux-build modules \
     && cp 8723ds.ko /build/) || echo "WARNING: rtl8723ds did not build; image will not include it"
# Module resides in /build/8723ds.ko (if it built)
RUN touch /build/8723ds.ko


############################################################################################
#
# Build u-boot
#
FROM builder as build_uboot
ARG UBOOT_TAG
ARG BOARD
WORKDIR /build
RUN eatmydata git clone --depth 1 --branch ${UBOOT_TAG} https://github.com/smaeul/u-boot.git
WORKDIR /build/u-boot

# Make sure we update the device tree and add the overlays
COPY kernel/update_uboot_config.sh .
COPY config/ov_lichee_rv_mini_lcd.dts ./arch/riscv/dts/ov_lichee_rv_mini_lcd.dts
RUN sed -i '3s/^/dtb-$(CONFIG_TARGET_SUN20I_D1) += ov_lichee_rv_mini_lcd.dtb\n/' ./arch/riscv/dts/Makefile
RUN cat ./arch/riscv/dts/Makefile

RUN if [ "$BOARD" = "lichee_rv_86" ] ; then \
      echo "Building for the RV_86_Panel"; \
      ./update_uboot_config.sh lichee_rv_86_panel_defconfig; \
      eatmydata make $CROSS lichee_rv_86_panel_defconfig; \
    elif [ "$BOARD" = "lichee_rv_dock" ] || [ "$BOARD" = "lichee_rv_lcd" ] ; then \
      echo "Building for Lichee RV Dock"; \
      ./update_uboot_config.sh lichee_rv_dock_defconfig; \
      eatmydata make $CROSS lichee_rv_dock_defconfig; \
    else \
      echo "ERROR: unknown board"; \
    fi
COPY --from=build_opensbi /build/opensbi/build/platform/generic/firmware/fw_dynamic.bin ./
RUN eatmydata make -j $(nproc) $CROSS all OPENSBI=fw_dynamic.bin V=1
RUN ls -l arch/riscv/dts/
# The binary is located here: u-boot/arch/riscv/dts/ov_lichee_rv_mini_lcd.dtb
#
# Create a boot script...
#
WORKDIR /build
RUN ls -l
COPY config/bootscr_${BOARD}.txt .
RUN eatmydata ./u-boot/tools/mkimage -T script -C none -O linux -A riscv -d bootscr_${BOARD}.txt boot.scr
# The boot script is here: boot.scr


############################################################################################
#
#   Build the root filesystem
#
#   Debian riscv64 is an official architecture from trixie onwards, so the rootfs comes
#   from deb.debian.org rather than debian-ports. debootstrap (not multistrap) is used
#   because trixie requires merged-/usr. The first stage runs here; the second stage
#   runs under qemu in create_image.sh.
#
FROM builder as build_rootfs
ARG DEBIAN_SUITE=trixie
ARG DEBIAN_MIRROR=http://deb.debian.org/debian

WORKDIR /build
COPY rootfs/packages_${DEBIAN_SUITE}.txt packages.txt
RUN eatmydata debootstrap --foreign --arch=riscv64 \
        --components=main,contrib,non-free,non-free-firmware \
        --include="$(grep -v '^#' packages.txt | xargs | tr ' ' ',')" \
        "${DEBIAN_SUITE}" /port/rv64-port "${DEBIAN_MIRROR}"

# Now install the kernel modules into the rootfs
WORKDIR /build
COPY --from=build_kernel /build/linux-build/ ./linux-build/
COPY --from=build_kernel /build/linux/ ./linux/
COPY --from=build_kernel /build/8723ds.ko .
WORKDIR /build/linux-build
RUN eatmydata make ARCH=riscv INSTALL_MOD_PATH=/port/rv64-port modules_install

RUN ls /port/rv64-port/lib/modules/ > /kernel_ver
RUN echo "export MODDIR=$(ls /port/rv64-port/lib/modules/)" > /moddef
RUN ls /port/rv64-port/lib/modules/
RUN . /moddef && if [ -s /build/8723ds.ko ]; then \
      install -v -D -p -m 644 /build/8723ds.ko /port/rv64-port/lib/modules/${MODDIR}/kernel/drivers/net/wireless/8723ds.ko \
      && echo '8723ds' >> /port/rv64-port/etc/modules; fi

RUN . /moddef && rm -f /port/rv64-port/lib/modules/${MODDIR}/build /port/rv64-port/lib/modules/${MODDIR}/source

RUN . /moddef && depmod -a -b /port/rv64-port "${MODDIR}"
RUN . /moddef && if find /port/rv64-port/lib/modules/${MODDIR} -name 'xr829.ko*' | grep -q .; then \
      echo 'xr829' >> /port/rv64-port/etc/modules; fi


############################################################################################
#
#   Now Build the disk image
#
FROM builder as build_image
ARG KERNEL_TAG
ARG GNU_TOOLS_TAG
ARG DISK_MB
ARG BOARD
ARG DEBIAN_SUITE=trixie

ENV KERNEL_TAG=$KERNEL_TAG
ENV GNU_TOOLS_TAG=$GNU_TOOLS_TAG
ENV DISK_MB=$DISK_MB
ENV BOARD=$BOARD
ENV DEBIAN_SUITE=$DEBIAN_SUITE

WORKDIR /builder
COPY --from=build_rootfs /kernel_ver ./
COPY --from=build_rootfs /port/rv64-port/ ./rv64-port/
COPY --from=build_kernel /build/linux-build/arch/riscv/boot/Image.gz /build/linux/arch/riscv/configs/defconfig ./
COPY --from=build_kernel /build/linux-build/arch/riscv/boot/dts/allwinner/ ./dtbs/
COPY --from=build_uboot /build/boot.scr /build/u-boot/u-boot-sunxi-with-spl.bin /build/u-boot/arch/riscv/dts/ov_lichee_rv_mini_lcd.dtb ./

# Optional: config/authorized_keys (git-ignored) is installed for root and rv.
COPY config/ ./config/
COPY rootfs/setup_rootfs.sh ./rv64-port/
COPY rootfs/grow-rootfs.sh ./rv64-port/usr/local/sbin/grow-rootfs
COPY scripts/build.sh scripts/create_image.sh ./
RUN ls -l

CMD eatmydata /builder/build.sh
