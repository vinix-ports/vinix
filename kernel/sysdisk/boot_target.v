// SPDX-License-Identifier: GPL-2.0-or-later
module sysdisk

import block.partition
import devcore
import fs
import lib
import limine
import resource
import sysdisk.disklayout as layout

__global (
	installed_boot_target string
)

// Use the EFI partition of the validated installed disk. Live and legacy
// boots leave this unset. Snapshot rdev so an updater can check the opened
// descriptor even if a device disappears and its pathname is reused.
fn remember_boot_target(disk &fs.VFSNode, extent layout.Extent) {
	esp := partition.ensure_device(disk, extent.index, extent.first, extent.count) or { return }
	mut backend := unsafe { esp.resource }
	if resource.backend_is_read_only(mut backend) || backend.stat.rdev == 0 {
		return
	}
	mut text := lib.new_text(64)
	text.add(if limine.booted_with_uefi64() { 'uefi' } else { 'bios' })
	text.add(' /dev/')
	text.add(esp.name)
	text.add_byte(` `)
	text.add_unsigned(backend.stat.rdev)
	if slot := devcore.boot_option('vinix.boot_slot=') {
		if slot == 'a' || slot == 'b' {
			text.add_byte(` `)
			text.add(slot)
		}
	}
	text.add_byte(`\n`)
	installed_boot_target = lib.finish_text(text)
}

// Publish after the installed root and its sysfs are both in place.
pub fn publish_boot_target() {
	if installed_boot_target.len == 0 {
		return
	}
	if !fs.sysfs_text('firmware/vinix/boot_partition', installed_boot_target) {
		println('sysdisk: could not report the installed boot partition')
	}
	unsafe { installed_boot_target.free() }
	installed_boot_target = ''
}
