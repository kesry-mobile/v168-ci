/*
 * adbd-pollshim.c -- R189: make adbd's UsbFfs monitor able to give up.
 *
 * Root cause (captured with gdb on the device, /var/log/adbd-deadlock.txt):
 *   usb.cpp StartMonitor():  int timeout_ms = bound ? -1 : 1000;
 *   Once the monitor has seen FUNCTIONFS_BIND it polls ep0 with an INFINITE
 *   timeout.  If the host deconfigures and reconfigures the device and the
 *   ENABLE event does not reach this ep0 file (race after a disconnect), the
 *   monitor blocks in poll() forever:
 *     UsbFfs-monitor  poll()                 <- infinite
 *     usb ffs open    std::future::wait()    <- waits for the connection to die
 *   so adbd never re-opens ep0 and adb stays offline until the gadget is rebuilt.
 *
 * Fix: hand adbd a poll() that never waits forever.  A timed-out poll makes the
 * monitor break out, the connection is destroyed, the open thread re-opens
 * /dev/usb-ffs/adb/ep0, and the kernel replays BIND/ENABLE for the current
 * state -- which is exactly the reconnect the design intends.
 *
 * Only polls with a negative timeout are touched; everything else is passed
 * through unchanged.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <poll.h>
#include <sys/types.h>

#ifndef SHIM_TIMEOUT_MS
#define SHIM_TIMEOUT_MS 3000
#endif

typedef int (*poll_fn)(struct pollfd *, nfds_t, int);

int poll(struct pollfd *fds, nfds_t nfds, int timeout)
{
	static poll_fn real_poll;

	if (!real_poll) {
		real_poll = (poll_fn)dlsym(RTLD_NEXT, "poll");
		if (!real_poll)
			return -1;
	}
	if (timeout < 0)
		timeout = SHIM_TIMEOUT_MS;
	return real_poll(fds, nfds, timeout);
}
