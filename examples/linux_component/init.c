// SPDX-License-Identifier: GPL-2.0
// PID 1 inside the disposable QEMU initramfs. Never run this on the host.
#include "nolibc.h"

int main(void)
{
	int i;

	if (getpid() != 1)
		return 1;
	for (i = 0; i < 3; i++) {
		int fd = open("/luma_account.ko", O_RDONLY);
		long rc;

		if (fd < 0)
			break;
		rc = my_syscall3(__NR_finit_module, fd, "", 0);
		close(fd);
		if (rc || my_syscall2(__NR_delete_module, "luma_account", O_NONBLOCK))
			break;
	}
	if (i == 3)
		puts("luma: userspace verified three module cycles");
	else
		puts("luma: module cycle failed");
	reboot(LINUX_REBOOT_CMD_RESTART);
	return 1;
}
