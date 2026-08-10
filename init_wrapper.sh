#!/system/bin/sh
# Dual Boot Init Wrapper (SAR only) - Direct mode
# Replaces /system/bin/init in TWRP ramdisk.
# Always boots into dualboot (no key detection).

REAL_INIT="/system/bin/init.real"
CONF="/dualboot.conf"
NEWROOT="/mnt/dualboot"

# --- defaults (overridden by dualboot.conf) ---
DEVICE_CODENAME="ud710_21c10"
DUALBOOT_DIR="/data/dualboot"
SYSTEM_IMG="system.img"
DATA_IMG="data.img"
DATA_IMG_SIZE="4G"

LOG="/dualboot_log"
log() {
    echo "[dualboot] $1" >> "$LOG" 2>/dev/null
    echo "[dualboot] $1" > /dev/kmsg 2>/dev/null
}

cleanup_and_fallback() {
    log "cleanup: unmounting virtual fs before fallback"
    umount /dev  2>/dev/null
    umount /sys  2>/dev/null
    umount /proc 2>/dev/null
    exec "$REAL_INIT"
    exit 1
}

# ── 1. 挂载基础虚拟文件系统 ─────────────────────────────────────────────────
mount -t proc     proc     /proc 2>/dev/null
mount -t sysfs    sysfs    /sys  2>/dev/null
mount -t devtmpfs devtmpfs /dev  2>/dev/null
mkdir -p /dev/block /dev/block/by-name /dev/input /tmp /data "$NEWROOT"

log "mounts done"

# ── 2. 读取配置文件 ─────────────────────────────────────────────────────────
[ -f "$CONF" ] && . "$CONF"

# ── 3. 从 sysfs 创建 block 设备节点 ────────────────────────────────────────
make_block_devs() {
    local dev_count=0
    local link_count=0
    
    log "scanning /sys/class/block for devices..."
    
    for uevent in /sys/class/block/*/uevent; do
        [ -f "$uevent" ] || continue
        
        dev_name=$(grep  '^DEVNAME=' "$uevent" | cut -d= -f2)
        major=$(grep     '^MAJOR='   "$uevent" | cut -d= -f2)
        minor=$(grep     '^MINOR='   "$uevent" | cut -d= -f2)
        
        if [ -z "$dev_name" -o -z "$major" -o -z "$minor" ]; then
            log "WARN: incomplete uevent in $uevent"
            continue
        fi
        
        node="/dev/block/$dev_name"
        if [ ! -e "$node" ]; then
            if mknod "$node" b "$major" "$minor" 2>/dev/null; then
                dev_count=$((dev_count + 1))
            else
                log "WARN: mknod failed for $node"
            fi
        fi
        
        # by-name 符号链接
        part_dir="$(dirname "$uevent")"
        part_name=$(cat "$part_dir/partition_name" 2>/dev/null)
        
        if [ -n "$part_name" ]; then
            if ln -sf "$node" "/dev/block/by-name/$part_name" 2>/dev/null; then
                link_count=$((link_count + 1))
                log "linked: $part_name -> $node"
            else
                log "WARN: failed to create symlink for $part_name"
            fi
        fi
    done
    
    log "created $dev_count block devices, $link_count by-name links"
}

make_block_devs
log "block devs ready"

# 创建必要的字符设备（init 需要）
[ -c /dev/null ]    || mknod /dev/null    c 1 3
[ -c /dev/zero ]    || mknod /dev/zero    c 1 5
[ -c /dev/random ]  || mknod /dev/random  c 1 8
[ -c /dev/urandom ] || mknod /dev/urandom c 1 9
log "character devices ready"

# 备用方案：如果 by-name 目录为空，尝试从 PARTNAME 创建
if [ -z "$(ls -A /dev/block/by-name/ 2>/dev/null)" ]; then
    log "WARN: no by-name links created, trying alternative method..."
    
    for uevent in /sys/class/block/mmcblk0p*/uevent; do
        [ -f "$uevent" ] || continue
        
        dev_name=$(grep '^DEVNAME=' "$uevent" | cut -d= -f2)
        part_name=$(grep '^PARTNAME=' "$uevent" | cut -d= -f2)
        
        if [ -n "$dev_name" ] && [ -n "$part_name" ]; then
            ln -sf "/dev/block/$dev_name" "/dev/block/by-name/$part_name" 2>/dev/null && \
                log "linked via PARTNAME: $part_name -> /dev/block/$dev_name"
        fi
    done
fi

# 最终检查
by_name_count=$(ls -1 /dev/block/by-name/ 2>/dev/null | wc -l)
log "total by-name links: $by_name_count"

log "=== DUALBOOT MODE ==="

# ── 5. 挂载 /data ────────────────────────────────────────────────────────────
DATA_DEV="/dev/block/by-name/userdata"

# 诊断：检查 userdata 设备
log "checking userdata device: $DATA_DEV"
if [ ! -e "$DATA_DEV" ]; then
    log "ERROR: $DATA_DEV does not exist"
    log "listing /dev/block/by-name/:"
    for f in /dev/block/by-name/*; do 
        [ -e "$f" ] && log "  $f -> $(readlink -f "$f" 2>/dev/null)"
    done
    cleanup_and_fallback
fi

if [ -L "$DATA_DEV" ]; then
    real_dev=$(readlink -f "$DATA_DEV" 2>/dev/null)
    if [ -n "$real_dev" ] && [ -e "$real_dev" ]; then
        log "userdata symlink OK: $DATA_DEV -> $real_dev"
    else
        log "ERROR: broken symlink: $DATA_DEV (target missing or unreadable)"
        cleanup_and_fallback
    fi
else
    log "userdata is not a symlink: $DATA_DEV"
fi

if [ ! -b "$DATA_DEV" ]; then
    log "ERROR: $DATA_DEV is not a block device"
    cleanup_and_fallback
fi

log "attempting to mount $DATA_DEV..."
if ! mountpoint -q /data 2>/dev/null; then
    mount -t f2fs "$DATA_DEV" /data 2>&1 | while read line; do log "mount f2fs: $line"; done
    if ! mountpoint -q /data 2>/dev/null; then
        mount -t ext4 "$DATA_DEV" /data 2>&1 | while read line; do log "mount ext4: $line"; done
    fi
fi

if ! mountpoint -q /data 2>/dev/null; then
    log "FATAL: /data mount failed after all attempts"
    cleanup_and_fallback
fi
log "/data mounted successfully"

# ── 6. 检查镜像文件 ──────────────────────────────────────────────────────────
SYS_PATH="${DUALBOOT_DIR}/${SYSTEM_IMG}"
DAT_PATH="${DUALBOOT_DIR}/${DATA_IMG}"

[ -f "$SYS_PATH" ] || {
    log "FATAL: $SYS_PATH not found"
    umount /data 2>/dev/null
    cleanup_and_fallback
}

# 如果 data.img 不存在则创建并格式化
if [ ! -f "$DAT_PATH" ]; then
    log "creating $DAT_PATH ($DATA_IMG_SIZE) ..."
    truncate -s "$DATA_IMG_SIZE" "$DAT_PATH" 2>/dev/null
    mke2fs -t ext4 -F "$DAT_PATH" > /dev/null 2>&1 || {
        log "FATAL: mke2fs failed"
        umount /data 2>/dev/null
        cleanup_and_fallback
    }
    log "data.img created"
fi

# ── 6b. 确保镜像文件是 system_data_file 标签（配合注入的 SELinux 规则）──────
# kernel 域 loop 线程（comm="loop0"）读写这些文件时按文件标签做 SELinux 检查，
# 标签必须是 system_data_file 才会被 section 10 注入的 allow 规则放行，
# 否则 enforcing 后 loop0 仍会被拒（avc denied -> I/O error -> init panic）。
for IMG in "$SYS_PATH" "$DAT_PATH"; do
    if [ -e "$IMG" ]; then
        log "selinux: chcon $IMG -> u:object_r:system_data_file:s0"
        CHCON_OUTPUT=$(chcon u:object_r:system_data_file:s0 "$IMG" 2>&1)
        CHCON_STATUS=$?
        [ -n "$CHCON_OUTPUT" ] && log "selinux: chcon output: $CHCON_OUTPUT"
        log "selinux: chcon exit status: $CHCON_STATUS"
        LABEL=$(ls -Z "$IMG" 2>/dev/null)
        if echo "$LABEL" | grep -q system_data_file; then
            log "selinux: label OK -> $LABEL"
        else
            log "selinux: WARN chcon failed, current label -> $LABEL"
        fi
    else
        log "selinux: WARN $IMG missing, skip chcon"
    fi
done

# ── 7. 申请 loop 设备 ────────────────────────────────────────────────────────
for i in 0 1 2 3 4 5 6 7; do
    [ -e "/dev/loop$i" ] || mknod "/dev/loop$i" b 7 "$i" 2>/dev/null
done

SYS_LOOP=$(losetup -f 2>/dev/null)
[ -n "$SYS_LOOP" ] || { log "FATAL: no free loop dev"; umount /data 2>/dev/null; cleanup_and_fallback; }
losetup -r "$SYS_LOOP" "$SYS_PATH" || { log "FATAL: losetup sys failed"; umount /data 2>/dev/null; cleanup_and_fallback; }

DAT_LOOP=$(losetup -f 2>/dev/null)
[ -n "$DAT_LOOP" ] || { log "FATAL: no free loop dev for data"; losetup -d "$SYS_LOOP" 2>/dev/null; umount /data 2>/dev/null; cleanup_and_fallback; }
losetup "$DAT_LOOP" "$DAT_PATH" || {
    log "FATAL: losetup data failed"
    losetup -d "$SYS_LOOP" 2>/dev/null
    umount /data 2>/dev/null
    cleanup_and_fallback
}

log "loops: sys=$SYS_LOOP data=$DAT_LOOP"

# ── 8. 挂载 system.img 为新根 ────────────────────────────────────────────────
mount -t ext4 -o ro "$SYS_LOOP" "$NEWROOT" 2>/dev/null || \
mount -t erofs -o ro "$SYS_LOOP" "$NEWROOT" 2>/dev/null || {
    log "FATAL: mount system.img failed"
    losetup -d "$SYS_LOOP" 2>/dev/null
    losetup -d "$DAT_LOOP" 2>/dev/null
    umount /data 2>/dev/null
    cleanup_and_fallback
}
log "system.img mounted at $NEWROOT"

# ── 9. 直接修改 vendor 里的 fstab，把 userdata 指向 data loop ───────────────
# vendor 是 ext4，可 rw 挂载后原地修改 fstab（先备份）。
# switch_root 前会卸载 vendor，新 init 自行挂载时读到的是已打补丁的 fstab。
VENDOR_DEV="/dev/block/by-name/vendor"
if [ -e "$VENDOR_DEV" ]; then
    # 先用 TWRP 自带的 e2fsck 清理上次崩溃残留的 dirty 状态，保证 rw 挂载可行
    log "fscking vendor before rw mount..."
    /system/bin/e2fsck -fy "$VENDOR_DEV" 2>&1 | while read line; do log "e2fsck: $line"; done
    log "fsck done, mounting vendor rw..."
    mount -t ext4 -o rw "$VENDOR_DEV" "$NEWROOT/vendor" 2>/dev/null || \
    mount -t erofs -o ro "$VENDOR_DEV" "$NEWROOT/vendor" 2>/dev/null || \
    log "warn: vendor mount failed"
fi
mount -o remount,rw "$NEWROOT/vendor" 2>/dev/null

FSTAB="$NEWROOT/vendor/etc/fstab.${DEVICE_CODENAME}"
if [ -f "$FSTAB" ]; then
    # 备份原 fstab（仅首次，避免覆盖上次备份）
    if [ ! -f "${FSTAB}.bak" ]; then
        cp "$FSTAB" "${FSTAB}.bak"
        log "fstab backed up: ${FSTAB}.bak"
    else
        log "fstab.bak already exists, skipping backup"
    fi
    # userdata 块设备 → data loop
    sed -i "s|/dev/block/by-name/userdata|${DAT_LOOP}|g" "$FSTAB"
    # SAR: 注释掉 system 分区行（system 已由 system.img 提供）
    sed -i 's|^\([^#].*\)/dev/block/by-name/system|#\1/dev/block/by-name/system|g' "$FSTAB"
    log "fstab modified in place: userdata -> $DAT_LOOP"
else
    log "warn: fstab not found at $FSTAB"
fi

# ── 10. 注入 SELinux 规则：允许 kernel 域读写 /data 上的 loop 后备文件 ──────
# GSI first stage 会用 secilc 运行时编译 plat_sepolicy.cil + vendor_sepolicy.cil，
# 我们追加的规则会随 vendor policy 一起编译进最终 sepolicy。
# /dualboot/system.img 和 data.img 在 /data 上的标签是 system_data_file，
# 内核域 loop 线程（comm="loop0"）读写它需要 allow kernel system_data_file:file，
# 原生 policy 没有这条规则 → enforcing 后 loop0 被拒 → init 读 /system 失败 → panic。
SELINUX_CIL="$NEWROOT/vendor/etc/selinux/vendor_sepolicy.cil"
log "selinux: starting vendor_sepolicy.cil injection"
if [ -f "$SELINUX_CIL" ]; then
    # 修复早期版本用 '#' 注释注入的坏块（'#' 不是 CIL 注释符号，会导致 secilc 编译失败）
    if grep -q "^# dualboot: let kernel loop thread" "$SELINUX_CIL"; then
        sed -i "/^# dualboot: let kernel loop thread/d" "$SELINUX_CIL"
        log "selinux: removed legacy '#' comment line (fixed broken CIL)"
    fi
    log "selinux: found vendor_sepolicy.cil, checking for existing rule..."
    if [ -f "${SELINUX_CIL}.bak" ]; then
        log "selinux: backup already exists (${SELINUX_CIL}.bak), keeping it"
    else
        if cp "$SELINUX_CIL" "${SELINUX_CIL}.bak"; then
            log "selinux: backed up vendor_sepolicy.cil -> ${SELINUX_CIL}.bak"
        else
            log "selinux: ERROR backup of vendor_sepolicy.cil failed"
        fi
    fi
    if ! grep -q "allow kernel system_data_file" "$SELINUX_CIL"; then
        cat >> "$SELINUX_CIL" <<'EOF'

; dualboot: allow kernel to read loop backing files labeled system_data_file
(allow kernel system_data_file (file (ioctl read getattr open map)))
EOF
        log "selinux: appended system_data_file rule"
    else
        log "selinux: system_data_file rule already present"
    fi
    if ! grep -q "allow kernel unlabeled" "$SELINUX_CIL"; then
        cat >> "$SELINUX_CIL" <<'EOF'

; dualboot: allow kernel to read unlabeled loop backing files
(allow kernel unlabeled (file (ioctl read getattr open map)))
EOF
        log "selinux: appended unlabeled backing-file rule"
    else
        log "selinux: unlabeled backing-file rule already present"
    fi
    if ! grep -q "allow fsck loop_device" "$SELINUX_CIL"; then
        cat >> "$SELINUX_CIL" <<'EOF'

; dualboot: allow fsck tools to access loop block devices
(allow fsck loop_device (blk_file (ioctl read write getattr open)))
EOF
        log "selinux: appended fsck loop-device rule"
    else
        log "selinux: fsck loop-device rule already present"
    fi
    grep -q "allow kernel system_data_file" "$SELINUX_CIL" && \
        log "selinux: verified system_data_file rule" || \
        log "selinux: ERROR system_data_file rule missing"
    grep -q "allow kernel unlabeled" "$SELINUX_CIL" && \
        log "selinux: verified unlabeled rule" || \
        log "selinux: ERROR unlabeled rule missing"
    grep -q "allow fsck loop_device" "$SELINUX_CIL" && \
        log "selinux: verified fsck loop-device rule" || \
        log "selinux: ERROR fsck loop-device rule missing"
    log "selinux: vendor_sepolicy.cil last 6 lines:"
    tail -6 "$SELINUX_CIL" 2>&1 | while read line; do log "selinux:   $line"; done
else
    log "selinux: WARN vendor_sepolicy.cil not found at $SELINUX_CIL"
    ls -la "$NEWROOT/vendor/etc/selinux/" 2>&1 | while read line; do log "selinux:   $line"; done
fi

# ── 11. 确认新根里有 init ───────────────────────────────────────────────────
# 直接使用 /system/bin/init，避免符号链接问题
if [ -f "$NEWROOT/system/bin/init" ]; then
    NEW_INIT="/system/bin/init"
    log "found init at: $NEWROOT/system/bin/init"
elif [ -f "$NEWROOT/init" ]; then
    NEW_INIT="/init"
    log "found init at: $NEWROOT/init (fallback)"
else
    log "FATAL: no init found in newroot"
    log "ls $NEWROOT/:"
    ls -la "$NEWROOT/" 2>&1 | while read line; do log "  $line"; done
    log "ls $NEWROOT/system/bin/:"
    ls -la "$NEWROOT/system/bin/" 2>&1 | head -20 | while read line; do log "  $line"; done
    umount "$NEWROOT/vendor" 2>/dev/null
    umount "$NEWROOT" 2>/dev/null
    losetup -d "$SYS_LOOP" 2>/dev/null
    losetup -d "$DAT_LOOP" 2>/dev/null
    cleanup_and_fallback
fi

log "will switch_root to: $NEW_INIT"

# ── 12. 卸载虚拟文件系统，让新 init 自己重新挂载 ────────────────────────────
# Android init 的 first stage 会自行挂载 proc/sysfs/devtmpfs（CHECKCALL 失败即 abort），
# 所以不能在 switch_root 前把这三个挂载点搬进新根，否则新 init 会 EBUSY 崩溃。
# loop 设备绑定在内核层，卸载 /dev 不影响 losetup，devtmpfs 重挂后节点会自动重建。
#
# 顺序很重要：vendor 必须在卸载 /proc 之前先卸载。
# bionic 的动态链接器需要 /proc/self/exe，/proc 一卸载，umount/mount 等命令都会 abort。
log "mount table (before):"
cat /proc/mounts 2>&1 >>"$LOG"
sync 2>/dev/null
log "unmounting vendor..."
if ! umount "$NEWROOT/vendor" 2>>"$LOG"; then
    log "WARN: vendor umount failed, trying lazy unmount"
    umount -l "$NEWROOT/vendor" 2>/dev/null
fi
log "vendor unmount done, mount table:"
cat /proc/mounts 2>&1 >>"$LOG"

# vendor 已卸载，现在可以卸载其余虚拟文件系统（/proc 最后留到 /sys /dev 之后）
umount -l /data 2>/dev/null
log "Unmount kernel filesystem"
umount -l /sys  2>/dev/null
umount -l /dev  2>/dev/null
umount -l /proc 2>/dev/null

# ── 13. switch_root ───────────────────────────────────────────────────────────
exec switch_root "$NEWROOT" "$NEW_INIT"

# switch_root 失败才会到达这里
log "FATAL: switch_root failed, rolling back"
umount "$NEWROOT/vendor" 2>/dev/null
umount "$NEWROOT" 2>/dev/null
losetup -d "$SYS_LOOP" 2>/dev/null
losetup -d "$DAT_LOOP" 2>/dev/null
cleanup_and_fallback
