// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os
import strconv

const target_file = '/sys/firmware/vinix/boot_partition'

struct Upgrade {
	updater string
	kernel  string
}

fn run(args []string) ! {
	result := os.exec(args)
	if result.exit_code != 0 {
		return error('${args[0]} failed: ${result.output}')
	}
}

fn make_root(root string, packages string, arch string, device string, upgrade Upgrade) ! {
	for dir in ['bin', 'dev', 'etc', 'proc', 'run', 'sbin', 'tmp'] {
		os.mkdir_all(os.join_path(root, dir))!
	}
	os.cp(os.join_path(packages, 'bin/busybox'), os.join_path(root, 'bin/busybox'))!
	os.chmod(os.join_path(root, 'bin/busybox'), 0o755)!
	os.symlink('busybox', os.join_path(root, 'bin/sh'))!
	os.symlink('/bin/busybox', os.join_path(root, 'sbin/init'))!
	console := if arch == 'aarch64' { 'console' } else { 'com1' }
	mut updater := ''
	if upgrade.updater != '' {
		os.mkdir_all(os.join_path(root, 'usr/libexec'))!
		os.mkdir_all(os.join_path(root, 'usr/lib/vinix/boot'))!
		command := 'usr/libexec/vinix-boot-update'
		os.cp(upgrade.updater, os.join_path(root, command))!
		os.chmod(os.join_path(root, command), 0o755)!
		os.cp(upgrade.kernel, os.join_path(root, 'usr/lib/vinix/boot/vinix'))!
		updater = '${console}::sysinit:/${command}\n'
	}
	os.write_file(os.join_path(root, 'etc/inittab'), '${console}::sysinit:/bin/busybox cat ${target_file}\n' +
		'${console}::sysinit:/bin/busybox stat -c BOOT-RDEV=%t:%T ${device}\n' +
		updater + '${console}::sysinit:/bin/busybox poweroff -f\n')!
}

fn make_installer(repo string, arch string, kernel string, packages string, state string, device string, upgrade Upgrade) !string {
	root := os.join_path(state, 'root')
	make_root(root, packages, arch, device, upgrade)!
	initramfs := os.join_path(state, 'initramfs.tar')
	run(['tar', '--format=ustar', '--owner=0', '--group=0', '-cf', initramfs, '-C', root, '.'])!
	iso := os.join_path(state, 'base.iso')
	target := if arch == 'aarch64' { 'AARCH64' } else { 'AMD64' }
	os.setenv('VINIX_LIMINE_DIR', os.join_path(packages, 'usr/lib/vinix/boot/limine'), true)
	os.setenv('VINIX_${target}_ISO_BUILD_DIR', os.join_path(state, 'assemble'), true)
	os.setenv('VINIX_${target}_ISO', iso, true)
	os.setenv('VINIX_${target}_INITRAMFS', initramfs, true)
	os.setenv('VINIX_${target}_KERNEL', kernel, true)
	run([os.join_path(repo, 'build-support/build-${target.to_lower()}-iso.sh')])!

	config := os.join_path(state, 'limine.conf')
	os.write_file(config, 'timeout: 0\nserial: yes\n/Vinix install fixture\n' +
		'    protocol: limine\n    kernel_path: boot():/boot/vinix\n    kaslr: no\n' +
		'    module_path: boot():/boot/initramfs.tar.gz\n' +
		'    module_path: boot():/boot/install-disk.gz\n    module_cmdline: vinix-install-disk\n' +
		'    cmdline: vinix.disk=install\n')!
	installer := os.join_path(state, 'installer.iso')
	// Replaying a hybrid ISO can warn about its MBR partition proposal. The
	// fixture boots through El Torito, and checks the installed GPT separately.
	run(['xorriso', '-return_with', 'FAILURE', '32', '-indev', iso, '-outdev', installer, '-boot_image',
		'any', 'replay', '-map', config, '/boot/limine.conf'])!
	return installer
}

fn boot_args(arch string, firmware string, state string, disk string) ![]string {
	if arch == 'aarch64' {
		code := os.getenv_opt('AARCH64_EFI_CODE') or { return error('set AARCH64_EFI_CODE') }
		template := os.getenv_opt('AARCH64_EFI_VARS') or { return error('set AARCH64_EFI_VARS') }
		vars := os.join_path(state, 'vars.fd')
		os.cp(template, vars)!
		return ['qemu-system-aarch64', '-machine', 'virt,gic-version=3', '-accel', 'tcg', '-cpu',
			'max', '-drive', 'if=pflash,format=raw,readonly=on,file=${code}', '-drive',
			'if=pflash,format=raw,file=${vars}', '-drive', 'file=${disk},format=raw,if=none,id=target',
			'-device', 'virtio-blk-device,drive=target', '-device', 'ramfb']
	}
	mut args := ['qemu-system-x86_64', '-machine', 'q35', '-accel', 'tcg', '-cpu', 'max', '-drive',
		'file=${disk},format=raw,if=ide']
	if firmware == 'uefi' {
		code := os.getenv_opt('X86_64_EFI_CODE') or { return error('set X86_64_EFI_CODE') }
		args << ['-drive', 'if=pflash,format=raw,readonly=on,file=${code}']
	}
	return args
}

fn boot(arch string, firmware string, state string, disk string, iso string, label string) !string {
	log := os.join_path(state, '${label}.log')
	mut args := boot_args(arch, firmware, state, disk)!
	if iso != '' {
		if arch == 'aarch64' {
			args << ['-device', 'virtio-scsi-pci,id=scsi0', '-drive',
				'if=none,id=cd0,media=cdrom,readonly=on,file=${iso}', '-device',
				'scsi-cd,drive=cd0,bus=scsi0.0,bootindex=1']
		} else {
			args << ['-cdrom', iso, '-boot', 'order=d']
		}
	}
	args << ['-m', '1024', '-smp', '2', '-nic', 'none', '-display', 'none', '-monitor', 'none',
		'-serial', 'file:${log}', '-no-reboot']
	run(['timeout', '240s', ...args])!
	return os.read_file(log)!
}

fn check_identity(serial string, mode string, device string, slot string) ! {
	prefix := '${mode} ${device} '
	fields := serial.all_after(prefix).all_before('\n').trim_space().fields()
	number := strconv.parse_uint(fields[0] or { '' }, 10, 64) or { 0 }
	// Linux's dev_t encoding, as printed by BusyBox stat's two formats.
	major := ((number >> 8) & 0xfff) | ((number >> 32) & 0xfffff000)
	minor := (number & 0xff) | ((number >> 12) & 0xffffff00)
	if !serial.contains(prefix) || number == 0 || (fields[1] or { '' }) != slot
		|| !serial.contains('BOOT-RDEV=${major:x}:${minor:x}') {
		return error('expected ${mode} boot from slot ${slot} on ${device}')
	}
	println('${mode} slot ${slot} on ${device} rdev ${number}')
}

fn copy_esp(esp string, relative string, dest string) ! {
	run(['mcopy', '-i', esp, '::/${relative}', dest])!
}

fn inspect_upgrade(esp string, arch string, packages string, state string, original string, upgrade Upgrade) ! {
	for slot, kernel in {
		'a': original
		'b': upgrade.kernel
	} {
		dest := os.join_path(state, 'slot-${slot}')
		copy_esp(esp, 'boot/vinix-${slot}', dest)!
		expected := os.read_bytes(kernel)!
		actual := os.read_bytes(dest)!
		if actual.len < expected.len || actual[..expected.len] != expected
			|| actual[expected.len..].any(it != 0) {
			return error('boot slot ${slot} differs from its kernel')
		}
	}
	efi := if arch == 'aarch64' { 'BOOTAA64.EFI' } else { 'BOOTX64.EFI' }
	mut loaders := {
		'EFI/BOOT/${efi}': efi
	}
	if arch == 'x86_64' {
		loaders['limine-bios.sys'] = 'limine-bios.sys'
	}
	for relative, name in loaders {
		dest := os.join_path(state, name)
		copy_esp(esp, relative, dest)!
		if os.read_bytes(dest)! != os.read_bytes(os.join_path(packages, 'usr/lib/vinix/boot/limine',
			name))! {
			return error('installed bootloader ${name} differs from its package')
		}
	}
}

fn check(repo string, arch string, kernel string, packages string, state string, upgrade Upgrade) ! {
	if arch !in ['x86_64', 'aarch64'] {
		return error('architecture must be x86_64 or aarch64')
	}
	os.mkdir(state)!
	device := if arch == 'aarch64' { '/dev/vda-1' } else { '/dev/sd0-1' }
	iso := make_installer(repo, arch, kernel, packages, state, device, upgrade)!
	disk := os.join_path(state, 'disk.img')
	run(['truncate', '-s', '4G', disk])!
	firmware := if arch == 'aarch64' { 'uefi' } else { 'bios' }
	install := boot(arch, firmware, state, disk, iso, 'install')!
	if install.contains('${firmware} ${device} ') {
		return error('installer exposed an installed boot target; see install.log')
	}
	run([os.join_path(repo, 'build-support/run-v-tool.sh'), os.join_path(repo,
		'build-support/isoboot/check.v'), disk])!
	// The ISO installer puts the EFI partition at LBA 4096.
	esp := '${disk}@@${4096 * 512}'
	slot := if upgrade.updater != '' { 'b' } else { 'a' }
	if upgrade.updater != '' {
		first := boot(arch, firmware, state, disk, '', 'first-installed')!
		check_identity(first, firmware, device, 'a')!
		if !first.contains('Installed the new Vinix kernel.') {
			return error('updater did not activate a new kernel; see first-installed.log')
		}
		inspect_upgrade(esp, arch, packages, state, kernel, upgrade)!
	}
	for mode in if arch == 'aarch64' { ['uefi'] } else { ['bios', 'uefi'] } {
		serial := boot(arch, mode, state, disk, '', mode)!
		check_identity(serial, mode, device, slot) or { return error('${err}; see ${mode}.log') }
	}
	if upgrade.updater != '' {
		// Select the retained entry in this disposable disk, then boot it.
		config := os.join_path(state, 'fallback.conf')
		copy_esp(esp, 'limine.conf', config)!
		saved := os.read_file(config)!
		if !saved.contains('default_entry: 2\n') {
			return error('replacement is not selected by Limine')
		}
		os.write_file(config, saved.replace('default_entry: 2\n', 'default_entry: 1\n'))!
		run(['mcopy', '-o', '-i', esp, config, '::/limine.conf'])!
		serial := boot(arch, firmware, state, disk, '', 'fallback')!
		check_identity(serial, firmware, device, 'a')!
	}
}

fn main() {
	if os.args.len !in [6, 8] {
		eprintln('usage: run.v VINIX_SOURCE ARCH KERNEL PACKAGE_ROOT NEW_STATE_DIR [UPDATER NEW_KERNEL]')
		exit(2)
	}
	upgrade := if os.args.len == 8 {
		Upgrade{os.real_path(os.args[6]), os.real_path(os.args[7])}
	} else {
		Upgrade{}
	}
	check(os.real_path(os.args[1]), os.args[2], os.real_path(os.args[3]), os.real_path(os.args[4]),
		os.abs_path(os.args[5]), upgrade) or {
		eprintln(err)
		exit(1)
	}
}
