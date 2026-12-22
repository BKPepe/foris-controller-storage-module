# Shared functions for /srv, sourced by the srv init script and by the block
# hotplug scripts. /srv is mounted by block-mount from /etc/config/fstab, so it
# comes back when the drive was away for a while.

# Section in fstab which belongs to this package
SRV_FSTAB=fstab.storage_srv
# "mounted" or "lost", then the device numbers of the drive and of the RAM disk.
# It does not exist until the init script is done.
SRV_STATE=/tmp/storage_plugin_srv

srv_set_mounted() {
    echo "mounted $(stat -c %d /srv)" > "$SRV_STATE"
}

srv_set_lost() {
    local drive ram=''
    drive="$(srv_state 2)"
    ! srv_is_ram || ram="$(stat -c %d /srv)"
    echo "lost ${drive:--} $ram" > "$SRV_STATE"
}

# One word of the state
srv_state() {
    awk -v "word=$1" '{ print $word }' "$SRV_STATE" 2> /dev/null
}

# Is there an enabled entry for /srv in fstab, with the given UUID if there is
# one? "block detect" writes disabled entries for everything that is mounted.
srv_in_fstab() {
    local entry
    for entry in $(uci -q show fstab | sed -n "s|^\(fstab\..*\)\.target='/srv'\$|\1|p"); do
        [ "$(uci -q get "$entry.enabled")" != 0 ] || continue
        [ -n "$1" ] && [ "$(uci -q get "$entry.uuid")" != "$1" ] || return 0
    done
    return 1
}

# UUID of the drive when block-mount takes care of it, otherwise fails
srv_fstab_uuid() {
    local uuid
    uuid="$(uci -q get storage.srv.uuid)"
    [ -n "$uuid" ] && srv_in_fstab "$uuid" && echo "$uuid"
}

# Device, type and options of the filesystem which is on the top of /srv
srv_mount() {
    awk '$2 == "/srv" { mount = $1 " " $3 " " $4 } END { print mount }' /proc/mounts
}

srv_is_ram() {
    case "$(srv_mount)" in
        *" tmpfs "*) return 0 ;;
    esac
    return 1
}

# Is there anything else than the RAM disk?
srv_is_mounted() {
    case "$(srv_mount)" in
        ""|*" tmpfs "*) return 1 ;;
    esac
}

# Is it the drive with the given UUID and subvolume?
srv_is_mounted_drive() {
    srv_is_mounted || return 1
    local mount
    mount="$(srv_mount)"
    [ "$(blkid -c /dev/null -s UUID -o value "${mount%% *}")" = "$1" ] || return 1
    case "$mount" in
        *" btrfs "*) ;;
        *) return 0 ;;
    esac
    case ",${mount##* }," in
        *",subvol=/${2#/},"*) return 0 ;;
    esac
    return 1
}

# Let block-mount mount the drive. An entry for /srv made by the user stays.
srv_set_fstab() {
    ! srv_in_fstab || return 0
    uci set "$SRV_FSTAB=mount"
    uci set "$SRV_FSTAB.enabled=1"
    uci set "$SRV_FSTAB.target=/srv"
    uci set "$SRV_FSTAB.uuid=$1"
    uci set "$SRV_FSTAB.options=$2"
    uci commit fstab
}

# Remove our entry when it is not for the given UUID and subvolume and unmount
# the drive, block-mount could have mounted it before the init script started
srv_check_fstab() {
    local uuid options subvol=''
    uuid="$(uci -q get "$SRV_FSTAB.uuid")" || return 0
    options=",$(uci -q get "$SRV_FSTAB.options"),"
    case "$options" in
        *,subvol=*)
            subvol="${options#*,subvol=}"
            subvol="${subvol%%,*}"
            [ "$uuid" != "$1" ] || [ "${subvol#/}" != "${2#/}" ] || return 0
            ;;
        *)
            [ "$uuid" != "$1" ] || return 0
            ;;
    esac
    uci delete "$SRV_FSTAB"
    uci commit fstab
    ! srv_is_mounted_drive "$uuid" "$subvol" || umount -fl /srv
}

# The kernel mounts btrfs with more drives only when it knows all of them. It
# forgets them when a mount fails, so tell it about all of them each time.
srv_scan_drives() {
    local dev
    for dev in $(blkid -c /dev/null -t "UUID=$1" -o device); do
        btrfs device scan "$dev" > /dev/null 2>&1
    done
}

# A small RAM disk keeps the data off the system drive when the drive is away.
# The drive is mounted over it, so it is there as soon as the drive disappears.
srv_ram_on() {
    [ -z "$(srv_mount)" ] && [ ! -L /srv ] || return 0
    mkdir -p /srv
    mount -t tmpfs -o size=50M,mode=0755 none /srv
}

# Remove files which stayed in the RAM disk from the last time. What is mounted
# on /srv can change any time, so stay in the directory which was checked.
srv_ram_clean() (
    cd /srv && [ "$(stat -f -c %T .)" = tmpfs ] || return 0
    find . -xdev ! -type d ! -newer "$SRV_STATE" -exec rm -f {} \;
)

# Programs which use the filesystem with the given device number. The drive can
# not be mounted again while they keep the old filesystem alive.
srv_holders() {
    local pid
    [ -n "$1" ] || return 0
    stat -L -c '%d %n' /proc/[0-9]*/cwd /proc/[0-9]*/root /proc/[0-9]*/exe /proc/[0-9]*/fd/* 2> /dev/null \
        | sed -n "s|^$1 /proc/\([0-9]*\)/.*|\1|p" \
        | sort -u \
        | while read -r pid; do cat "/proc/$pid/comm" 2> /dev/null; done \
        | sort -u | xargs
}

# Services with files on /srv, listed in /etc/config/storage
srv_services() {
    local service
    for service in $(uci -q get storage.srv.service); do
        "/etc/init.d/$service" enabled 2> /dev/null && "/etc/init.d/$service" "$1"
    done
}

# Programs that decide by the state of /srv
srv_changed() {
    /usr/libexec/lighttpd_srv_setting.sh > /dev/null 2>&1
    pidof syslog-ng > /dev/null && /etc/init.d/syslog-ng reload
}

# Hotplug events are processed one by one, so do what takes time in background
srv_background() {
    (
        exec 9> /var/lock/storage_srv
        flock 9
        "$@" 9>&-
    ) < /dev/null > /dev/null 2>&1 &
}

# The drive disappeared and block-mount unmounted it
srv_lost() {
    srv_ram_on
    srv_ram_clean
    srv_set_lost
    srv_background srv_after_lost
}

srv_after_lost() {
    create_notification -s error "The drive with /srv was disconnected. Until it is back, /srv is empty and what is saved there will be lost."
    srv_changed
    srv_services stop
}

# The drive is connected again and block-mount mounted it, if it could
srv_after_add() {
    local ram holders
    [ "$(srv_state 1)" = lost ] || return 0
    ram="$(srv_state 3)"

    if ! srv_is_mounted; then
        holders="$(srv_holders "$(srv_state 2)")"
        if [ -n "$holders" ]; then
            create_notification -s error "The drive with /srv is back, but it can not be mounted, because these programs still use the old one: $holders. Restart them and connect the drive again, or restart the router."
            return 0
        fi
        # The init script mounts also a drive which is not in fstab yet and it
        # moves the data
        /etc/init.d/srv start || return 0
    fi

    srv_set_mounted
    srv_services restart
    srv_changed
    holders="$(srv_holders "$ram")"
    if [ -z "$holders" ]; then
        create_notification -s news "The drive with /srv is back."
    else
        create_notification -s error "The drive with /srv is back. Restart these programs, they still use files which were there before: $holders."
    fi
}
