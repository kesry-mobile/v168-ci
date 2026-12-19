#!/bin/sh
# udhcpc hook for mt6625_0 on the V168 rootfs (busybox udhcpc, no
# /etc/udhcpc default script is installed).
case "$1" in
deconfig)
    ip addr flush dev "$interface"
    ;;
bound | renew)
    ip addr add "$ip/$mask" dev "$interface"
    ip route replace default via "$router" dev "$interface"
    if [ -n "${dns:-}" ]; then
        : >/etc/resolv.conf
        for s in $dns; do echo "nameserver $s" >>/etc/resolv.conf; done
    fi
    ;;
esac
exit 0
