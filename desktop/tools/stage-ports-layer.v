// SPDX-License-Identifier: GPL-2.0-or-later
module main

import json2
import os

fn copy_entry(source string, destination string, mode int) ! {
	os.mkdir_all(os.dir(destination))!
	os.cp(source, destination)!
	os.chmod(destination, mode)!
}

fn run_tool(root string, source string, args []string) ! {
	program := root + '/build-support/run-v-tool.sh'
	mut child := os.new_process(program)
	defer { child.close() }
	child.set_args([root + '/' + source, ...args])
	child.wait()
	if child.code != 0 {
		return error('${source} exited with status ${child.code}')
	}
}

fn stage_native_layer() ! {
	if os.args.len != 5 || os.args[1] !in ['x86_64', 'aarch64'] {
		return error('usage: stage-ports-layer.v x86_64|aarch64 VPAC_SYSROOT DESKTOP_BUILD NEW_LAYER')
	}
	arch := os.args[1]
	sysroot := os.real_path(os.args[2])
	build := os.real_path(os.args[3])
	output := os.abs_path(os.args[4])
	if os.exists(output) || os.is_link(output) {
		return error('native layer output already exists')
	}
	if !os.is_file(sysroot + '/usr/lib/libc.a') || !os.is_executable(build + '/vinix-desktop') {
		return error('the signed SDK and built desktop are required')
	}
	runtimes := sysroot + '/usr/lib/gcc/' + arch + '-linux-musl'
	mut versions := os.ls(runtimes)!
	versions.sort()
	installed := versions.filter(os.is_file(runtimes + '/' + it + '/crtbeginT.o'))
	if installed.len == 0 {
		return error('the signed SDK has no static GCC startup objects')
	}
	compiler := os.find_abs_path_of_executable('clang')!
	mut cc := [compiler, '--target=' + arch + '-linux-musl', '--sysroot=' + sysroot,
		'--gcc-install-dir=' + runtimes + '/' + installed.last(), '-fuse-ld=lld',
		'-fno-stack-protector', '-w', '-Wno-error=incompatible-pointer-types']
	if arch == 'aarch64' {
		cc << '-Wl,-z,max-page-size=16384'
	}

	root := os.real_path(os.dir(@FILE) + '/../..')
	temp := os.exec(['mktemp', '-d', os.dir(output) + '/.vinix-native.XXXXXX'])
	if temp.exit_code != 0 {
		return error(temp.output)
	}
	stage := temp.output.trim_space()
	defer { os.rmdir_all(stage) or {} }
	os.chmod(stage, 0o755)!
	copy_entry(build + '/vinix-desktop', stage + '/usr/bin/vinix-desktop', 0o755)!
	run_tool(root, 'tools/accounts/stage.v', ['--arch', arch, '--staging', stage, '--cc-argv',
		json2.encode(cc), '--programs-only'])!
	run_tool(root, 'tools/packages/stage.v', ['--arch', arch, '--staging', stage, '--cc-argv',
		json2.encode(cc)])!
	run_tool(root, 'desktop/tools/build-services.v', ['--install-only', '--output=' + build + '/services',
		'--staging=' + stage])!

	for app in ['files', 'calculator', 'terminal', 'settings', 'activity', 'editor', 'calendar',
		'clock', 'disk-usage', 'preview', 'console', 'system-information', 'archive', 'disk-utility',
		'backup', 'notes', 'reminders', 'grapher', 'color-meter', 'dictionary', 'firefox', 'chromium',
		'gimp', 'libreoffice', 'minecraft', 'capture'] {
		os.symlink('vinix-desktop', stage + '/usr/bin/vinix-' + app)!
	}
	for app in ['terminal', 'settings', 'activity', 'calculator', 'disk_usage', 'editor', 'files',
		'clock', 'calendar', 'capture', 'chromium', 'firefox', 'blender', 'minecraft', 'doom', 'steam'] {
		copy_entry(root + '/desktop/assets/' + app + '.qoi',
			stage + '/usr/share/vinix/icons/' + app + '.qoi', 0o644)!
	}
	for app in ['firefox', 'chromium', 'gimp', 'libreoffice'] {
		copy_entry(root + '/build-support/' + app + '/run-' + app, stage + '/usr/bin/run-' + app,
			0o755)!
	}
	copy_entry(root + '/build-support/vinix-desktop-reload', stage + '/usr/bin/vinix-desktop-reload',
		0o755)!
	copy_entry(root + '/build-support/vinix-version-check', stage + '/usr/libexec/vinix-version-check',
		0o755)!
	if arch == 'aarch64' {
		os.link(stage + '/usr/bin/vinix-desktop', stage + '/usr/libexec/vinix-desktop-system')!
	}
	os.rename(stage, output)!
}

fn main() {
	stage_native_layer() or {
		eprintln('native desktop layer: ${err}')
		exit(1)
	}
}
