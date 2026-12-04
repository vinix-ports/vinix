module main

import os

fn checked(args []string, output string) ! {
	mut log := os.open_append(output + '/commands.log')!
	log.writeln(args.map(os.quoted_path(it)).join(' '))!
	log.close()
	result := os.exec(args)
	if result.exit_code != 0 { return error(args[0] + ' failed: ' + result.output) }
}

fn copy_entry(source string, target string) ! {
	os.mkdir_all(os.dir(target))!
	if os.is_link(source) {
		if os.exists(target) || os.is_link(target) { os.rm(target)! }
		os.symlink(os.readlink(source)!, target)!
	} else {
		os.cp(source, target)!
		os.chmod(target, int(os.stat(source)!.mode) & 0o7777)!
	}
}

fn libraries(source string, target string) ! {
	for path in os.walk_ext(source, '') {
		if !os.is_file(path) && !os.is_link(path) { continue }
		name := os.base(path)
		if name.ends_with('.so') || name.contains('.so.') {
			copy_entry(path, target + path[source.len..])!
		}
	}
}

fn boot(args []string) ! {
	if args.len != 6 {
		return error('usage: setid-boot KERNEL BOOT_BASE SDK_ROOT STATIC_INIT DYNAMIC_PROBE NEW_OUTPUT')
	}
	kernel, base, sdk, init, dynamic, output := args[0], args[1], args[2], args[3], args[4], args[5]
	if os.exists(output) || os.is_link(output) {
		return error('requires a new external evidence directory')
	}
	for path in [kernel, base + '/limine-bios.sys', base + '/limine-bios-cd.bin', init, dynamic,
		sdk + '/lib/ld-musl-x86_64.so.1'] {
		if !os.is_file(path) { return error('missing fixture input: ' + path) }
	}
	os.mkdir_all(output + '/image/boot')!
	os.mkdir_all(output + '/root')!
	os.write_file(output + '/commands.log', '')!
	root := output + '/root'
	for dir in ['dev', 'proc', 'sys', 'tmp', 'run', 'etc', 'usr/lib'] {
		os.mkdir_all(root + '/' + dir)!
	}
	libraries(sdk + '/lib', root + '/lib')!
	libraries(sdk + '/usr/lib', root + '/usr/lib')!
	copy_entry(init, root + '/sbin/init')!
	copy_entry(dynamic, root + '/dynamic')!
	os.chmod(root + '/tmp', 0o1777)!
	os.write_file(root + '/etc/passwd', 'root:x:0:0:root:/root:/bin/false\nfixture:x:1000:1000:fixture:/tmp:/bin/false\n')!
	os.write_file(root + '/etc/group', 'root:x:0:\nfixture:x:1000:\nextra:x:444:fixture\n')!
	image := output + '/image'
	os.cp(kernel, image + '/boot/vinix')!
	for name in ['limine-bios.sys', 'limine-bios-cd.bin'] {
		os.cp(base + '/' + name, image + '/boot/' + name)!
	}
	os.write_file(image + '/boot/limine.conf', 'timeout: 0\nserial: yes\nverbose: yes\n/Native executable credentials\n' +
		'    protocol: limine\n    kernel_path: boot():/boot/vinix\n    resolution: 1024x768x32\n' +
		'    kaslr: no\n    module_path: boot():/boot/initramfs.tar.gz\n    cmdline: vinix.disk=live\n')!
	checked(['tar', '--format=ustar', '--owner=0', '--group=0', '-czf',
		image + '/boot/initramfs.tar.gz', '-C', root, '.'], output)!
	checked(['xorriso', '-as', 'mkisofs', '-R', '-r', '-b', 'boot/limine-bios-cd.bin', '-no-emul-boot',
		'-boot-load-size', '4', '-boot-info-table', '-o', output + '/guest.iso', image], output)!
	log := output + '/serial.log'
	checked(['timeout', '120s', 'qemu-system-x86_64', '-machine', 'q35', '-vga', 'std', '-cdrom',
		output + '/guest.iso', '-boot', 'd', '-accel', 'kvm', '-cpu', 'host', '-m', '2048', '-smp',
		'1', '-nic', 'none', '-display', 'none', '-monitor',
		'unix:' + output + '/monitor.sock,server=on,wait=off', '-serial', 'file:' + log, '-no-reboot'], output)!
	text := os.read_file(log)!
	lines := text.split_into_lines().map(it.trim_space())
	range_fixture := os.getenv('VINIX_EXEC_FIXTURE') == 'close-range'
	passed := if range_fixture {
		'VINIX CLOSE RANGE PASS' in lines && lines.filter(it.starts_with('VINIX CLOSE RANGE CASE ')).len == 3
	} else {
		'VINIX EXEC CREDENTIALS PASS' in lines && lines.filter(it.starts_with('VINIX EXEC CASE ')).len == 13
	}
	if !passed || text.contains('KERNEL PANIC') || text.contains('VINIX EXEC CREDENTIALS FAIL') {
		return error('actual Vinix executable credential qualification failed: ' + log)
	}
	println(if range_fixture {
		'All native descriptor range cases passed: ' + log
	} else {
		'All 13 actual Vinix executable credential cases passed: ' + log
	})
}

fn main() {
	boot(os.args[1..]) or {
		eprintln(err)
		exit(1)
	}
}
