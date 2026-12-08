// SPDX-License-Identifier: GPL-2.0
/*
 * gt-be98-buttons: the box's WPS push button -> `gt-be98-wps button`.
 *
 *   gt-be98-buttons [-d DEVICE] [-c COMMAND] [-g SECONDS] [-n]
 *
 * The button is SoC GPIO 12, active low (stock nvram btn_wps_gpio=4108 =
 * the 0x1000 active-low flag + pin 12), declared by the OS device tree as a
 * gpio-keys-polled key KEY_WPS_BUTTON (board/gt-be98-mainline/post-image.sh).
 * This reads the input device that reports that key (the first
 * /dev/input/event* whose key bitmap has KEY_WPS_BUTTON, or -d) and, on each
 * press, runs COMMAND (default "/usr/sbin/gt-be98-wps button": a 2-minute
 * push-button session, as the REGISTRAR on the network that runs WPS, or,
 * in client or mesh-leaf mode (a station= whose link is down, or no WPS
 * network), as the ENROLLEE: the station joins by WPS and keeps the
 * credential (gt-be98-wps join; lane wps-sta 12-08). Refused and logged by
 * the helper when neither applies). A press within SECONDS (default 3) of
 * the last accepted one is ignored: one session per press, a bouncing or
 * held button does not restart it.
 *
 * -d DEVICE  read this file instead (no capability check: a FIFO or a
 *            regular file of struct input_event records works; the offline
 *            test uses one); the end of the file ends the program
 * -n         print the command instead of running it (the offline test)
 * Exit: 0 at the end of a -d file, 1 no device / read error, 2 usage.
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <syslog.h>
#include <time.h>
#include <unistd.h>

#define BITS_PER_LONG (8 * sizeof(long))
#define NLONGS(n) (((n) + BITS_PER_LONG - 1) / BITS_PER_LONG)

static int has_wps_key(int fd)
{
	unsigned long bits[NLONGS(KEY_MAX + 1)];

	memset(bits, 0, sizeof(bits));
	if (ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(bits)), bits) < 0)
		return 0;
	return !!(bits[KEY_WPS_BUTTON / BITS_PER_LONG] & (1UL << (KEY_WPS_BUTTON % BITS_PER_LONG)));
}

static int find_device(char *path, size_t n)
{
	DIR *d = opendir("/dev/input");
	struct dirent *e;
	int fd = -1;

	if (!d)
		return -1;
	while ((e = readdir(d))) {
		if (strncmp(e->d_name, "event", 5))
			continue;
		snprintf(path, n, "/dev/input/%s", e->d_name);
		fd = open(path, O_RDONLY | O_CLOEXEC);
		if (fd < 0)
			continue;
		if (has_wps_key(fd))
			break;
		close(fd);
		fd = -1;
	}
	closedir(d);
	return fd;
}

static double now_s(void)
{
	struct timespec t;

	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec / 1e9;
}

static void run(const char *cmd, int dry)
{
	pid_t p;

	if (dry) {
		printf("run %s\n", cmd);
		fflush(stdout);
		return;
	}
	syslog(LOG_NOTICE, "WPS button pressed: %s", cmd);
	p = fork();
	if (p == 0) {
		setsid();
		execl("/bin/sh", "sh", "-c", cmd, (char *)NULL);
		_exit(127);
	}
	if (p < 0)
		syslog(LOG_ERR, "fork: %s", strerror(errno));
}

int main(int argc, char **argv)
{
	const char *dev = NULL, *cmd = "/usr/sbin/gt-be98-wps button";
	double guard = 3, last = -1e9;
	char path[300];
	struct input_event ev;
	int o, fd, dry = 0;

	while ((o = getopt(argc, argv, "d:c:g:n")) != -1) {
		switch (o) {
		case 'd': dev = optarg; break;
		case 'c': cmd = optarg; break;
		case 'g': guard = atof(optarg); break;
		case 'n': dry = 1; break;
		default:
			fprintf(stderr, "usage: gt-be98-buttons [-d DEVICE] [-c COMMAND] [-g SECONDS] [-n]\n");
			return 2;
		}
	}
	openlog("gt-be98-buttons", LOG_PID, LOG_DAEMON);
	signal(SIGCHLD, SIG_IGN);	/* no zombies: the helper's status is its own log */
	if (dev) {
		fd = open(dev, O_RDONLY | O_CLOEXEC);
		snprintf(path, sizeof(path), "%s", dev);
	} else {
		fd = find_device(path, sizeof(path));
	}
	if (fd < 0) {
		fprintf(stderr, "gt-be98-buttons: no input device with KEY_WPS_BUTTON%s%s\n",
			dev ? ": " : "", dev ? dev : "");
		syslog(LOG_ERR, "no input device with KEY_WPS_BUTTON");
		return 1;
	}
	syslog(LOG_INFO, "WPS button on %s", path);
	for (;;) {
		ssize_t r = read(fd, &ev, sizeof(ev));

		if (r == 0 && dev)
			return 0;
		if (r < 0 && errno == EINTR)
			continue;
		if (r != (ssize_t)sizeof(ev)) {
			syslog(LOG_ERR, "read %s: %s", path, r < 0 ? strerror(errno) : "short record");
			return 1;
		}
		if (ev.type != EV_KEY || ev.code != KEY_WPS_BUTTON || ev.value != 1)
			continue;
		{
			/* the event's own time for a -d file (the test replays a timeline) */
			double t = dev ? ev.input_event_sec + ev.input_event_usec / 1e6 : now_s();

			if (t - last < guard)
				continue;
			last = t;
		}
		run(cmd, dry);
	}
}
