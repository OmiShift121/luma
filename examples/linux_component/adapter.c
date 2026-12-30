// SPDX-License-Identifier: GPL-2.0
#include <linux/init.h>
#include <linux/module.h>

struct counters {
	s64 read, written;
};

extern s64 accountBytes(const struct counters *pair, s64 bytes);
s64 recordTotal(s64 bytes);

static unsigned int calls;
static s64 total;

s64 recordTotal(s64 bytes)
{
	calls++;
	total = bytes;
	return bytes;
}

static int __init luma_check(void)
{
	struct counters pair = { 4096, 512 };

	BUILD_BUG_ON(sizeof(pair) != 16 || offsetof(struct counters, written) != 8);
	if (accountBytes(NULL, 16) != -1 ||
	    accountBytes(&pair, 8) != -1 ||
	    accountBytes(&pair, sizeof(pair)) != 4608 ||
	    calls != 1 || total != 4608)
		return -EINVAL;
	pair.read = S64_MAX;
	if (accountBytes(&pair, sizeof(pair)) != -1 || calls != 1)
		return -EINVAL;
#ifdef MODULE
	pr_info("luma: module verified 4608 bytes\n");
#else
	pr_info("luma: built-in verified 4608 bytes\n");
#endif
	return 0;
}

static void __exit luma_exit(void)
{
	pr_info("luma: module unloaded\n");
}

module_init(luma_check);
module_exit(luma_exit);
MODULE_LICENSE("GPL");
