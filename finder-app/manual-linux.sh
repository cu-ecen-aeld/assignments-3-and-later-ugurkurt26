#!/bin/bash
# Script outline to install and build kernel.
# Author: Siddhant Jajoo.

set -e
set -u

OUTDIR=/tmp/aeld
KERNEL_REPO=git://git.kernel.org/pub/scm/linux/kernel/git/stable/linux-stable.git
KERNEL_VERSION=v5.15.163
BUSYBOX_VERSION=1_33_1
FINDER_APP_DIR=$(realpath $(dirname $0))
ARCH=arm64
CROSS_COMPILE=aarch64-none-linux-gnu-

if [ $# -lt 1 ]
then
	echo "Using default directory ${OUTDIR} for output"
else
	OUTDIR=$1
	echo "Using passed directory ${OUTDIR} for output"
fi

mkdir -p ${OUTDIR}

cd "$OUTDIR"
if [ ! -d "${OUTDIR}/linux-stable" ]; then
    #Clone only if the repository does not exist.
	echo "CLONING GIT LINUX STABLE VERSION ${KERNEL_VERSION} IN ${OUTDIR}"
	git clone ${KERNEL_REPO} --depth 1 --single-branch --branch ${KERNEL_VERSION}
fi
if [ ! -e ${OUTDIR}/linux-stable/arch/${ARCH}/boot/Image ]; then
    cd linux-stable
    echo "Checking out version ${KERNEL_VERSION}"
    git checkout ${KERNEL_VERSION}

    # Kernel build steps
    make ARCH=${ARCH} CROSS_COMPILE=${CROSS_COMPILE} mrproper
    make ARCH=${ARCH} CROSS_COMPILE=${CROSS_COMPILE} defconfig
    make -j"$(nproc)" ARCH=${ARCH} CROSS_COMPILE=${CROSS_COMPILE} all
fi

echo "Adding the Image in outdir"
cp ${OUTDIR}/linux-stable/arch/${ARCH}/boot/Image ${OUTDIR}/Image

echo "Creating the staging directory for the root filesystem"
cd "$OUTDIR"
if [ -d "${OUTDIR}/rootfs" ]
then
	echo "Deleting rootfs directory at ${OUTDIR}/rootfs and starting over"
    sudo /bin/rm  -rf ${OUTDIR}/rootfs
fi

# Create necessary base directories
mkdir -p ${OUTDIR}/rootfs
mkdir -p ${OUTDIR}/rootfs/bin
mkdir -p ${OUTDIR}/rootfs/dev
mkdir -p ${OUTDIR}/rootfs/etc
mkdir -p ${OUTDIR}/rootfs/home
mkdir -p ${OUTDIR}/rootfs/lib
mkdir -p ${OUTDIR}/rootfs/lib64
mkdir -p ${OUTDIR}/rootfs/proc
mkdir -p ${OUTDIR}/rootfs/sbin
mkdir -p ${OUTDIR}/rootfs/sys
mkdir -p ${OUTDIR}/rootfs/tmp
mkdir -p ${OUTDIR}/rootfs/usr/bin
mkdir -p ${OUTDIR}/rootfs/usr/lib
mkdir -p ${OUTDIR}/rootfs/usr/sbin
mkdir -p ${OUTDIR}/rootfs/var/log

cd "$OUTDIR"
if [ ! -d "${OUTDIR}/busybox" ]
then
git clone git://busybox.net/busybox.git
    cd busybox
    git checkout ${BUSYBOX_VERSION}
    # Configure busybox
else
    cd busybox
fi

# Make and install busybox
make distclean
make ARCH=${ARCH} CROSS_COMPILE=${CROSS_COMPILE} defconfig
make -j"$(nproc)" ARCH=${ARCH} CROSS_COMPILE=${CROSS_COMPILE}
make CONFIG_PREFIX="${OUTDIR}/rootfs" ARCH=${ARCH} CROSS_COMPILE=${CROSS_COMPILE} install

BUSYBOX_BIN=busybox

echo "Library dependencies"
${CROSS_COMPILE}readelf -lW ${BUSYBOX_BIN} | grep "Requesting program interpreter"
${CROSS_COMPILE}readelf -dW ${BUSYBOX_BIN} | grep "NEEDED"

# Add library dependencies to rootfs
install_shared_object() {
    local src="$1"
    local dst_dir="$2"
    local link_name="$3"
    local real_src
    local real_name

    real_src="$(readlink -f "${src}")"
    real_name="$(basename "${real_src}")"

    install -D "${real_src}" "${dst_dir}/${real_name}"
    if [ "${real_name}" != "${link_name}" ]; then
        ln -sf "${real_name}" "${dst_dir}/${link_name}"
    fi
}

library_target_dir() {
    local src="$1"

    case "${src}" in
        */lib64/*) echo "${OUTDIR}/rootfs/lib64" ;;
        *) echo "${OUTDIR}/rootfs/lib" ;;
    esac
}

INTERPRETER_PATH=$(${CROSS_COMPILE}readelf -lW ${BUSYBOX_BIN} | awk -F': |]' '/Requesting program interpreter/ {print $2}')
INTERPRETER_SRC="$(${CROSS_COMPILE}gcc -print-file-name="$(basename "${INTERPRETER_PATH}")")"
if [ -z "${INTERPRETER_SRC}" ] || [ "${INTERPRETER_SRC}" = "$(basename "${INTERPRETER_PATH}")" ]; then
    echo "Missing interpreter $(basename "${INTERPRETER_PATH}") in toolchain search path"
    exit 1
fi
install_shared_object "${INTERPRETER_SRC}" "${OUTDIR}/rootfs$(dirname "${INTERPRETER_PATH}")" "$(basename "${INTERPRETER_PATH}")"

for library in $(${CROSS_COMPILE}readelf -dW ${BUSYBOX_BIN} | awk -F'[][]' '/NEEDED/ { print $2 }' | sort -u); do
    library_path="$(${CROSS_COMPILE}gcc -print-file-name="${library}")"
    if [ -z "${library_path}" ] || [ "${library_path}" = "${library}" ]; then
        echo "Missing library ${library} in toolchain search path"
        exit 1
    fi
    install_shared_object "${library_path}" "$(library_target_dir "${library_path}")" "${library}"
done

# Make device nodes
sudo mknod -m 666 ${OUTDIR}/rootfs/dev/null c 1 3
sudo mknod -m 600 ${OUTDIR}/rootfs/dev/console c 5 1

# Clean and build the writer utility
make -C ${FINDER_APP_DIR} clean
make -C ${FINDER_APP_DIR} CROSS_COMPILE=${CROSS_COMPILE}

# Copy the finder related scripts and executables to the /home directory
# on the target rootfs
cp ${FINDER_APP_DIR}/writer ${OUTDIR}/rootfs/home/
cp ${FINDER_APP_DIR}/finder.sh ${OUTDIR}/rootfs/home/
cp ${FINDER_APP_DIR}/finder-test.sh ${OUTDIR}/rootfs/home/
cp ${FINDER_APP_DIR}/autorun-qemu.sh ${OUTDIR}/rootfs/home/
mkdir -p ${OUTDIR}/rootfs/home/conf
cp ${FINDER_APP_DIR}/conf/assignment.txt ${OUTDIR}/rootfs/home/conf/
cp ${FINDER_APP_DIR}/conf/username.txt ${OUTDIR}/rootfs/home/conf/

# Chown the root directory
sudo chown -R root:root ${OUTDIR}/rootfs

# Create initramfs.cpio.gz
cd ${OUTDIR}/rootfs
find . | cpio -H newc -ov --owner root:root > ${OUTDIR}/initramfs.cpio
gzip -f ${OUTDIR}/initramfs.cpio
