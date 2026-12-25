// SPDX-License-Identifier: GPL-2.0-only
/*
 * HID-BPF report descriptor fixup for the Apple TV Siri Remote (3rd
 * generation, A2854, Bluetooth 004C:0315).
 *
 * The descriptor the remote publishes declares one input and one feature
 * report, neither of which it uses. The reports it does send (buttons, touch,
 * microphone) are not in it, so the HID core drops them before they reach
 * hidraw. This replaces the descriptor with one that declares every report
 * the remote exposes over GATT, as opaque vendor bytes: nothing here gives
 * them a meaning, the daemon reading hidraw does that.
 *
 * Self-contained on purpose (no kernel or libbpf headers): libbpf matches the
 * struct_ops members and the kfunc by name against the running kernel's BTF.
 */

typedef unsigned char __u8;
typedef unsigned int __u32;
typedef int __s32;

#define SEC(name) __attribute__((section(name), used))

struct hid_device;

struct hid_bpf_ctx {
	struct hid_device *hid;
	__u32 allocated_size;
	__s32 retval;
} __attribute__((preserve_access_index));

/* Only the members used here; hid_id is the first member in the kernel too. */
struct hid_bpf_ops {
	int hid_id;
	int (*hid_rdesc_fixup)(struct hid_bpf_ctx *ctx);
};

extern __u8 *hid_bpf_get_data(struct hid_bpf_ctx *ctx, unsigned int offset,
			      const unsigned long rdwr_buf_size)
	__attribute__((section(".ksyms")));

#define HID_MAX_DESCRIPTOR_SIZE 4096

#define INPUT(id, usage, bytes)   0x85, id, 0x09, usage, 0x95, bytes, 0x81, 0x02
#define FEATURE(id, usage, bytes) 0x85, id, 0x09, usage, 0x95, bytes, 0xb1, 0x02

static const __u8 rdesc[] = {
	0x06, 0x00, 0xff,		/* Usage Page (Vendor 0xff00) */
	0x09, 0x0b,			/* Usage (0x0b) */
	0xa1, 0x01,			/* Collection (Application) */
	0x15, 0x00,			/*   Logical Minimum (0) */
	0x26, 0xff, 0x00,		/*   Logical Maximum (255) */
	0x75, 0x08,			/*   Report Size (8) */
	INPUT(0xfb, 0x01, 2),		/*   buttons */
	INPUT(0xfc, 0x02, 18),		/*   touch: 4 + 7 per finger, two fingers */
	INPUT(0xfa, 0x03, 99),		/*   microphone */
	INPUT(0x60, 0x04, 16),
	INPUT(0xfd, 0x05, 1),
	INPUT(0xfe, 0x06, 4),
	INPUT(0x04, 0x07, 17),		/*   from the original descriptor */
	FEATURE(0xf0, 0x08, 2),		/*   enable */
	FEATURE(0xf1, 0x09, 2),
	FEATURE(0xb8, 0x0a, 38),	/*   from the original descriptor */
	0xc0,				/* End Collection */
};

SEC("struct_ops/hid_rdesc_fixup")
int siri_remote_rdesc(unsigned long long *ctx)
{
	struct hid_bpf_ctx *hctx = (struct hid_bpf_ctx *)ctx[0];
	__u8 *data = hid_bpf_get_data(hctx, 0, HID_MAX_DESCRIPTOR_SIZE);

	if (!data)
		return 0;

	__builtin_memcpy(data, rdesc, sizeof(rdesc));
	return sizeof(rdesc);
}

SEC(".struct_ops.link")
struct hid_bpf_ops siri_remote = {
	.hid_rdesc_fixup = (void *)siri_remote_rdesc,
};

char _license[] SEC("license") = "GPL";
