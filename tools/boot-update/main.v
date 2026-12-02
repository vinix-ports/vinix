// SPDX-License-Identifier: GPL-2.0-or-later
module main

import bootslots
import os
import strconv

#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>

struct C.stat {
	st_mode u32
	st_size i64
	st_rdev u64
}

fn C.fstat(i32, &C.stat) i32
fn C.open(&char, i32, ...int) i32
fn C.close(i32) i32
fn C.flock(i32, i32) i32
fn C.S_ISBLK(u32) i32
fn C.geteuid() u32

const target_file = '/sys/firmware/vinix/boot_partition'
const package_kernel = '/usr/lib/vinix/boot/vinix'
const lock_file = '/run/vinix-boot-update.lock'
const selection_offset = bootslots.marker.len + bootslots.selector.len
const timeout_offset = selection_offset + 2 + bootslots.timeout.len

fn kernel_elf(data []u8, machine u8) bool {
	return data.len >= 64 && data[..7] == [u8(0x7f), `E`, `L`, `F`, 2, 1, 1]
		&& data[16..20] == [u8(2), 0, machine, 0]
}

fn count_entry(body string, letter string) bool {
	return body.count('\n/Vinix (${letter})\n') == 1
		&& body.count('\n    kernel_path: boot():/boot/vinix-${letter}\n') == 1
		&& body.count(' vinix.boot_slot=${letter}\n') == 1
}

fn select_slot(fd int, start int, mut config []u8, slot int, show_menu bool) ! {
	next := u8(`1` + slot)
	delay := if show_menu { u8(`5`) } else { u8(`0`) }
	if config[selection_offset] == next && config[timeout_offset] == delay {
		return
	}
	config[selection_offset] = next
	config[timeout_offset] = delay
	write_at(fd, start, config[..sector])!
	if read_at(fd, start, sector)! != config[..sector] {
		return error('could not verify the selected boot slot')
	}
}

fn update_kernel(fd int, running int, machine u8, kernel []u8) !bool {
	if running !in [0, 1] || !kernel_elf(kernel, machine) || kernel.len > bootslots.slot_bytes {
		return error('packaged kernel does not fit the installed boot slot or targets a different architecture')
	}
	files := read_boot_files(fd)!
	mut config := read_at(fd, files.config.start, files.config.len)!
	body := config[..files.length].bytestr()
	if !body.starts_with(bootslots.marker + bootslots.selector)
		|| body.len <= timeout_offset + 1 || config[selection_offset] !in [`1`, `2`]
		|| config[timeout_offset] !in [`0`, `5`] || config[timeout_offset + 1] != `\n`
		|| body[selection_offset + 1..timeout_offset] != '\n' + bootslots.timeout
		|| !count_entry(body, 'a') || !count_entry(body, 'b') {
		return error('installed Limine configuration does not describe the Vinix boot slots')
	}
	active := files.slots[running]
	other := 1 - running
	next := files.slots[other]
	old := read_at(fd, active.start, active.len)!
	if !kernel_elf(old, machine) {
		return error('running boot slot has no usable kernel')
	}
	mut padded := []u8{len: bootslots.slot_bytes}
	copy(mut padded, kernel)
	existing := read_at(fd, next.start, next.len)!
	if old == padded {
		select_slot(fd, files.config.start, mut config, running, kernel_elf(existing, machine))!
		return false
	}
	if existing != padded {
		// If the user selected the previous kernel, first make it the default.
		// The next boot can still choose it if this write is interrupted.
		select_slot(fd, files.config.start, mut config, running, false)!
		write_at(fd, next.start, padded)!
		if read_at(fd, next.start, next.len)! != padded {
			return error('could not verify the replacement kernel')
		}
	}
	select_slot(fd, files.config.start, mut config, other, true)!
	return true
}

fn install() ! {
	if !os.exists(target_file) {
		// An ISO or an SDK can install the package into a different root.
		return
	}
	if C.geteuid() != 0 {
		return error('updating the installed boot partition requires root')
	}
	target := os.read_file(target_file)!.fields()
	if target.len != 4 || target[0] !in ['bios', 'uefi'] || !target[1].starts_with('/dev/')
		|| os.dir(target[1]) != '/dev' || target[3] !in ['a', 'b'] {
		return error('installed system has no managed Vinix boot slots')
	}
	rdev := strconv.parse_uint(target[2], 10, 64)!
	if rdev == 0 {
		return error('invalid boot partition device number')
	}
	guard := C.open(lock_file.str, C.O_CREAT | C.O_RDWR | C.O_NOFOLLOW | C.O_CLOEXEC, 0o600)
	if guard < 0 {
		return error('could not open the boot update lock: ${os.last_error()}')
	}
	defer { C.close(guard) }
	if C.flock(guard, C.LOCK_EX) != 0 {
		return error('could not acquire the boot update lock: ${os.last_error()}')
	}
	path := target[1]
	fd := C.open(path.str, C.O_RDWR | C.O_NOFOLLOW | C.O_CLOEXEC | C.O_NONBLOCK)
	if fd < 0 {
		return error('could not open ${path}: ${os.last_error()}')
	}
	defer { C.close(fd) }
	mut info := C.stat{}
	if C.fstat(fd, &info) != 0 || C.S_ISBLK(info.st_mode) == 0 || info.st_rdev != rdev
		|| info.st_size != volume_bytes {
		return error('${path} no longer matches the installed boot partition')
	}
	running := if target[3] == 'a' { 0 } else { 1 }
	machine := if os.uname().machine == 'aarch64' { u8(183) } else { u8(62) }
	if update_kernel(fd, running, machine, os.read_bytes(package_kernel)!)! {
		println('Installed the new Vinix kernel. The previously booted kernel is still in the boot menu.')
	}
}

fn main() {
	if os.args.len != 1 {
		eprintln('usage: vinix-boot-update')
		exit(2)
	}
	install() or {
		eprintln('vinix-boot-update: ${err}')
		exit(1)
	}
}
