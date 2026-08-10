
#!/bin/bash
#
# Patch TWRP boot image using magiskboot
# Moves /system/bin/init to /system/bin/init.real, then replaces it
# with our ELF wrapper that runs dualboot_init.sh before exec'ing init.real.
#
# Usage: patch_twrp_magisk.sh <input_boot.img> [output_boot.img]
#
# Dependencies (must be in same directory as this script):
#   magiskboot (statically linked ARM64 executable)
#   init_wrapper (.S compiled to static ELF)
#   init_wrapper.sh (dual-boot shell script)

set -e

DIR="$(cd "$(dirname "$0")" && pwd)"
if [ $# -lt 2 ]; then
    echo "Usage: $(basename "$0") <input_boot.img> <output_boot.img>"
    exit 1
fi
INPUT="$1"
OUTPUT="$2"
MAGISKBOOT="${DIR}/magiskboot"

[ -f "$MAGISKBOOT" ] || { echo "ERROR: magiskboot not found at $MAGISKBOOT"; exit 1; }

echo "=== Patch TWRP Boot Image (magiskboot) ==="
echo "Input:  $INPUT"
echo "Output: $OUTPUT"

WORKDIR=$(mktemp -d)
trap "rm -rf $WORKDIR" EXIT

cp "$INPUT" "$WORKDIR/boot.img"
cd "$WORKDIR"

echo "[1/4] Unpacking boot image..."
"$MAGISKBOOT" unpack boot.img

echo "[2/4] Checking for switch_root..."
# Check if switch_root exists in ramdisk
if ! "$MAGISKBOOT" cpio ramdisk.cpio "exists system/bin/switch_root" 2>/dev/null; then
    echo "  switch_root not found, injecting..."
    
    if [ -f "${DIR}/switch_root" ]; then
        echo "  Using native switch_root (aarch64)"
        SWITCH_ROOT_BIN="${DIR}/switch_root"
        INJECT_BUSYBOX=0
    # elif [ -f "${DIR}/busybox-armv7l" ]; then
    #     echo "  Using busybox-armv7l (32-bit ARM)"
    #     SWITCH_ROOT_BIN="${DIR}/busybox-armv7l"
    #     INJECT_BUSYBOX=1
    else
        echo "ERROR:switch_root not found in ${DIR}/"
        exit 1
    fi
    
    # if [ $INJECT_BUSYBOX -eq 1 ]; then
    #     "$MAGISKBOOT" cpio ramdisk.cpio \
    #         "add 755 system/bin/busybox ${SWITCH_ROOT_BIN}" \
    #         "mkdir 755 system/xbin" \
    #         "ln system/bin/busybox system/xbin/switch_root"
    #     echo "  Injected busybox and created switch_root symlink"
    # else
        "$MAGISKBOOT" cpio ramdisk.cpio \
            "add 755 system/bin/switch_root ${SWITCH_ROOT_BIN}"
        echo "  Injected switch_root binary"
    # fi
else
    echo "  switch_root already exists in ramdisk"
fi

echo "[3/4] Adding dualboot ELF binary,config and script..."
"$MAGISKBOOT" cpio ramdisk.cpio \
    "mv system/bin/init system/bin/init.real" \
    "add 755 system/bin/init ${DIR}/init_wrapper" \
    "add 755 dualboot_init.sh ${DIR}/init_wrapper.sh" \
    "add 644 dualboot.conf ${DIR}/dualboot.conf"

echo "[4/4] Repacking boot image..."
"$MAGISKBOOT" repack boot.img "$OUTPUT"

echo "[-/-] Done: $(stat -c '%s %n' "$OUTPUT")"
