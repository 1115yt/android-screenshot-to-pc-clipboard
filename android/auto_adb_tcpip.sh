#!/system/bin/sh
# Auto-enable wireless ADB (TCP 5555) on boot for KernelSU / Magisk service.d
# Place at: /data/adb/service.d/auto_adb_tcpip.sh  (chmod 0755, chown root:root)

LOG="/data/local/tmp/auto_adb_tcpip.log"
PORT=5555

(
    # Wait for Android boot completion (max 120s)
    i=0
    while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 60 ]; do
        sleep 2
        i=$((i + 1))
    done

    # Wait a few seconds for init/adbd and settings to settle
    sleep 5

    # Respect user's USB debugging switch
    adb_on="$(settings get global adb_enabled 2>/dev/null)"
    if [ "$adb_on" = "0" ]; then
        echo "$(date '+%Y-%m-%d %H:%M:%S') skipped: adb_enabled=0" > "$LOG"
        exit 0
    fi

    cur_port="$(getprop service.adb.tcp.port)"
    if [ "$cur_port" != "$PORT" ]; then
        setprop service.adb.tcp.port "$PORT"
        stop adbd
        sleep 1
        start adbd
        echo "$(date '+%Y-%m-%d %H:%M:%S') enabled wireless ADB on port $PORT (was: ${cur_port:-unset})" > "$LOG"
    else
        echo "$(date '+%Y-%m-%d %H:%M:%S') already enabled on port $PORT" > "$LOG"
    fi
) </dev/null >/dev/null 2>&1 &
