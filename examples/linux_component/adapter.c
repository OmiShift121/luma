// SPDX-License-Identifier: GPL-2.0
#include <linux/init.h>
#include <linux/module.h>

struct counters {
	s64 read, written;
};

extern s64 accountBytes(s64 address, s64 bytes);
#ifdef LUMA_TEST_ARRAYS
extern s64 slotValue(s64 index, s64 value);
#endif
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
	s64 address = (s64)(unsigned long)&pair;

	BUILD_BUG_ON(sizeof(pair) != 16 || offsetof(struct counters, written) != 8);
	if (accountBytes(0, 16) != -1 ||
	    accountBytes(address, 8) != -1 ||
	    accountBytes(address, sizeof(pair)) != 4608 ||
	    calls != 1 || total != 4608)
		return -EINVAL;
	pair.read = S64_MAX;
	if (accountBytes(address, sizeof(pair)) != -1 || calls != 1)
		return -EINVAL;
#ifdef LUMA_TEST_ARRAYS
	if (slotValue(0, 400) != 410 || slotValue(1, 400) != 535 ||
	    slotValue(2, 400) != 412 || slotValue(3, 400) != 662)
		return -EINVAL;
	pr_info("luma: checked all four array slots\n");
#endif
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
