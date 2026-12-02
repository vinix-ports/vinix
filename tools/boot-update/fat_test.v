// SPDX-License-Identifier: GPL-2.0-or-later
module main

import bootslots
import os

fn checked(args []string) ! {
	result := os.exec(args)
	if result.exit_code != 0 {
		return error(result.output)
	}
}

fn kernel_fixture(machine u8, variant u8) []u8 {
	mut bytes := []u8{len: sector}
	copy(mut bytes, [u8(0x7f), `E`, `L`, `F`, 2, 1, 1])
	bytes[16] = 2
	bytes[18] = machine
	bytes[64] = variant
	return bytes
}

fn make_fat_fixture(dir string, old []u8) !string {
	image := os.join_path(dir, 'esp.img')
	a := os.join_path(dir, 'vinix-a')
	b := os.join_path(dir, 'vinix-b')
	config := os.join_path(dir, 'limine.conf')
	os.write_file_array(a, old)!
	os.write_file(config, bootslots.initial_config(' extra=option'))!
	for slot in [a, b] {
		checked(['truncate', '-s', bootslots.slot_bytes.str(), slot])!
	}
	checked(['truncate', '-s', volume_bytes.str(), image])!
	checked(['mformat', '-i', image, '-F', '-T', (volume_bytes / sector).str(), '::'])!
	checked(['mmd', '-i', image, '::/EFI', '::/EFI/BOOT', '::/boot'])!
	checked(['mcopy', '-i', image, a, b, '::/boot/'])!
	checked(['mcopy', '-i', image, config, '::/limine.conf'])!
	return image
}

fn test_update_preserves_the_kernel_that_reached_userspace() ! {
	dir := os.join_path(os.temp_dir(), 'vinix-boot-update-${os.getpid()}')
	os.mkdir(dir)!
	defer { os.rmdir_all(dir) or {} }
	old := kernel_fixture(183, 1)
	image := make_fat_fixture(dir, old)!
	fd := C.open(image.str, C.O_RDWR | C.O_CLOEXEC)
	assert fd >= 0
	defer { C.close(fd) }
	locations := read_boot_files(fd)!
	check := kernel_fixture(183, 2)
	assert update_kernel(fd, 0, 183, check)!
	assert read_at(fd, locations.slots[0].start, sector)! == old
	assert read_at(fd, locations.slots[1].start, sector)! == check
	assert read_at(fd, locations.config.start, sector)![selection_offset] == `2`
	assert update_kernel(fd, 0, 183, check)!
	assert read_at(fd, locations.slots[1].start, sector)! == check

	// Choosing the fallback and trying another package keeps that fallback.
	third := kernel_fixture(183, 3)
	assert update_kernel(fd, 0, 183, third)!
	assert read_at(fd, locations.slots[0].start, sector)! == old
	assert read_at(fd, locations.slots[1].start, sector)! == third

	// After booting the replacement, the other slot now receives updates.
	assert update_kernel(fd, 1, 183, check)!
	assert read_at(fd, locations.slots[0].start, sector)! == check
	assert read_at(fd, locations.slots[1].start, sector)! == third
	selected := read_at(fd, locations.config.start, sector)!
	assert selected[selection_offset] == `1`
	assert selected[timeout_offset] == `5`

	update_kernel(fd, 1, 183, kernel_fixture(62, 4)) or {
		assert read_at(fd, locations.config.start, sector)! == selected
		return
	}
	assert false, 'wrong-architecture kernel was accepted'
}
