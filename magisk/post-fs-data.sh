#!/system/bin/sh
# post-fs-data.sh
# Runs early at boot (after /data is mounted, before services start).
# Undoes dualboot modifications on the shared vendor partition so the next
# (primary) boot starts clean:
#   1. Restore vendor fstab from backup
#   2. Restore vendor_sepolicy.cil from backup (undo injected SELinux rule)

MODDIR="${0%/*}"
DEVICE_CODENAME=""

[ -f "$MODDIR/config.sh" ] && . "$MODDIR/config.sh"

log() {
    echo "dualboot-restore: $1" >> /dev/kmsg 2>/dev/null
    echo "dualboot-restore: $1" >> "$MODDIR/restore.log" 2>/dev/null
}

[ -z "$DEVICE_CODENAME" ] && exit 0

log "starting vendor partition restore"
mount -o remount,rw /vendor 2>/dev/null

# 1) Restore fstab
FSTAB="/vendor/etc/fstab.${DEVICE_CODENAME}"
BACKUP="${FSTAB}.bak"
if [ -f "$BACKUP" ]; then
    if cp "$BACKUP" "$FSTAB"; then
        log "fstab restored from $BACKUP"
    else
        log "ERROR restoring fstab"
    fi
else
    log "no fstab backup found, skip"
fi

# 2) Restore vendor_sepolicy.cil (undo the injected SELinux rule)
SELINUX_CIL="/vendor/etc/selinux/vendor_sepolicy.cil"
SELINUX_BACKUP="${SELINUX_CIL}.bak"
if [ -f "$SELINUX_BACKUP" ]; then
    if cp "$SELINUX_BACKUP" "$SELINUX_CIL"; then
        log "vendor_sepolicy.cil restored from backup"
    else
        log "ERROR restoring vendor_sepolicy.cil"
    fi
else
    log "no vendor_sepolicy.cil backup found, skip"
fi

mount -o remount,ro /vendor 2>/dev/null
log "done"
