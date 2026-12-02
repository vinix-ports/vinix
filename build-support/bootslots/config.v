// SPDX-License-Identifier: GPL-2.0-or-later
module bootslots

pub const sector_bytes = 512
pub const slot_bytes = 30 * 1024 * 1024
pub const marker = '# Vinix boot slots v1\n'
pub const selector = 'default_entry: '
pub const timeout = 'timeout: '

pub fn kernel_entry(slot u8, extra string) string {
	return '/Vinix (${slot.ascii_str()})\n    protocol: limine\n' +
		'    kernel_path: boot():/boot/vinix-${slot.ascii_str()}\n' +
		'    resolution: 1024x768x32\n    kaslr: no\n' +
		'    cmdline: vinix.disk=installed${extra} vinix.boot_slot=${slot.ascii_str()}\n'
}

pub fn initial_config(extra string) string {
	return marker + selector + '1\n' + timeout + '0\nverbose: yes\n\n' +
		kernel_entry(`a`, extra) + '\n' + kernel_entry(`b`, extra)
}
