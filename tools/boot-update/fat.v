// SPDX-License-Identifier: GPL-2.0-or-later
module main

import bootslots
import encoding.binary
import os

#include <unistd.h>

fn C.pread(i32, voidptr, uint, i64) i64
fn C.pwrite(i32, voidptr, uint, i64) i64
fn C.fsync(i32) i32

const volume_bytes = 64 * 1024 * 1024
const sector = bootslots.sector_bytes
const transfer_bytes = 1024 * 1024
const fat_end = u32(0x0ffffff8)

struct Extent {
	start int
	len   int
}

fn (a Extent) overlaps(b Extent) bool {
	return a.start < b.start + b.len && b.start < a.start + a.len
}

struct Volume {
	fd            int
	fat           []u8
	cluster_bytes int
	data_start    int
	max_cluster   u32
}

fn read_at(fd int, offset int, length int) ![]u8 {
	mut bytes := []u8{len: length}
	mut done := 0
	for done < length {
		count := if length - done > transfer_bytes { transfer_bytes } else { length - done }
		n := C.pread(fd, unsafe { &bytes[done] }, uint(count), i64(offset + done))
		if n <= 0 || n > count || n % sector != 0 {
			return error('boot partition read failed at byte ${offset + done}')
		}
		done += int(n)
	}
	return bytes
}

fn write_at(fd int, offset int, bytes []u8) ! {
	mut done := 0
	for done < bytes.len {
		count := if bytes.len - done > transfer_bytes { transfer_bytes } else { bytes.len - done }
		n := C.pwrite(fd, unsafe { &bytes[done] }, uint(count), i64(offset + done))
		if n <= 0 || n > count || n % sector != 0 {
			return error('boot partition write failed at byte ${offset + done}')
		}
		done += int(n)
	}
	if C.fsync(fd) != 0 {
		return error('could not flush the boot partition: ${os.last_error()}')
	}
}

fn read_volume(fd int) !(Volume, u32) {
	bpb := read_at(fd, 0, sector)!
	per_cluster := int(bpb[13])
	reserved := int(binary.little_endian_u16_at(bpb, 14))
	fat_sectors := int(binary.little_endian_u32_at(bpb, 36))
	total := volume_bytes / sector
	if bpb[82..90].bytestr() != 'FAT32   ' || bpb[510..] != [u8(0x55), 0xaa]
		|| binary.little_endian_u16_at(bpb, 11) != sector || bpb[16] != 2
		|| binary.little_endian_u32_at(bpb, 32) != total || reserved < 2 || reserved >= total
		|| fat_sectors < 1 || fat_sectors >= (total - reserved) / 2 || per_cluster == 0
		|| per_cluster & (per_cluster - 1) != 0 || per_cluster * sector > 32768
		|| binary.little_endian_u16_at(bpb, 40) & 0x80 != 0 {
		return error('unsupported FAT32 geometry on the Vinix boot partition')
	}
	first := reserved + 2 * fat_sectors
	max_cluster := u32(1 + (total - first) / per_cluster)
	fat_bytes := fat_sectors * sector
	if u64(max_cluster + 1) * 4 > fat_bytes {
		return error('FAT32 table is too short')
	}
	fat := read_at(fd, reserved * sector, fat_bytes)!
	if fat != read_at(fd, (reserved + fat_sectors) * sector, fat_bytes)! {
		return error('boot partition FAT copies disagree')
	}
	return Volume{
		fd:            fd
		fat:           fat
		cluster_bytes: per_cluster * sector
		data_start:    first * sector
		max_cluster:   max_cluster
	}, binary.little_endian_u32_at(bpb, 44)
}

fn (volume Volume) extent(first u32, length int) !Extent {
	count := (length + volume.cluster_bytes - 1) / volume.cluster_bytes
	if first < 2 || first > volume.max_cluster || count == 0
		|| u64(first) + u64(count) - 1 > volume.max_cluster {
		return error('invalid boot file cluster range')
	}
	for i in 0 .. count {
		cluster := first + u32(i)
		next := binary.little_endian_u32_at(volume.fat, int(cluster) * 4) & 0x0fffffff
		if (i == count - 1 && next < fat_end) || (i != count - 1 && next != cluster + 1) {
			return error('boot file does not occupy its reserved contiguous space')
		}
	}
	return Extent{volume.data_start + int(first - 2) * volume.cluster_bytes, count * volume.cluster_bytes}
}

struct Entry {
	cluster u32
	length  int
}

fn (volume Volume) entry(dir Extent, short_name string, want_directory bool) !Entry {
	data := read_at(volume.fd, dir.start, dir.len)!
	mut found := Entry{}
	for offset := 0; offset < data.len; offset += 32 {
		row := data[offset..offset + 32]
		if row[0] == 0 {
			break
		}
		if row[0] == 0xe5 || row[11] & 8 != 0 || row[..11].bytestr() != short_name {
			continue
		}
		if found.cluster != 0 || (row[11] & 16 != 0) != want_directory {
			return error('invalid directory entry for ${short_name}')
		}
		cluster := (u32(binary.little_endian_u16_at(row, 20)) << 16) | binary.little_endian_u16_at(row, 26)
		if cluster < 2 {
			return error('missing boot file cluster for ${short_name}')
		}
		found = Entry{cluster, int(binary.little_endian_u32_at(row, 28))}
	}
	if found.cluster == 0 {
		return error('missing ${short_name} on Vinix boot partition')
	}
	return found
}

struct BootFiles {
	config Extent
	length int
	slots  [2]Extent
}

fn read_boot_files(fd int) !BootFiles {
	volume, root_cluster := read_volume(fd)!
	root := volume.extent(root_cluster, volume.cluster_bytes)!
	boot_dir := volume.entry(root, 'BOOT       ', true)!
	boot := volume.extent(boot_dir.cluster, volume.cluster_bytes)!
	// limine.conf needs a VFAT long name. The installer creates its only
	// short alias, and the updater checks the contents before touching it.
	config := volume.entry(root, 'LIMINE~1CON', false)!
	a := volume.entry(boot, 'VINIX-A    ', false)!
	b := volume.entry(boot, 'VINIX-B    ', false)!
	if a.length != bootslots.slot_bytes || b.length != bootslots.slot_bytes
		|| config.length < bootslots.marker.len + bootslots.selector.len + 2 || config.length > 32768 {
		return error('unexpected Vinix boot slot or config size')
	}
	config_area := volume.extent(config.cluster, config.length)!
	slots := [volume.extent(a.cluster, a.length)!, volume.extent(b.cluster, b.length)!]!
	extents := [root, boot, config_area, slots[0], slots[1]]!
	for i in 1 .. extents.len {
		for earlier in 0 .. i {
			if extents[i].overlaps(extents[earlier]) {
				return error('overlapping Vinix boot files')
			}
		}
	}
	return BootFiles{config_area, config.length, slots}
}
