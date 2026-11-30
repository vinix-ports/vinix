// SPDX-License-Identifier: GPL-2.0-or-later
module main

import os

fn run(args []string) !string {
	result := os.exec(args)
	if result.exit_code != 0 {
		return error(result.output)
	}
	return result.output
}

fn build() ! {
	if os.args.len != 5 {
		return error('usage: build-mbedtls.v MUSL_SYSROOT GCC_RUNTIME OUTPUT_DIRECTORY CLANG')
	}
	sdk := os.real_path(os.args[1])
	gcc := os.real_path(os.args[2])
	out := os.abs_path(os.args[3])
	clang := os.abs_path(os.args[4])
	ar := os.join_path(os.dir(clang), 'llvm-ar')
	resource := run([clang, '-print-resource-dir'])!.trim_space()
	repo := os.real_path(os.dir(@FILE) + '/../..')
	bundle := os.join_path(@VEXEROOT, 'thirdparty', 'mbedtls')
	// Use the same translation units as the V-hosted iOS runner.
	mut sources := []string{}
	mut objects := []string{}
	prefix := '#flag @VEXEROOT/thirdparty/mbedtls/'
	for line in os.read_lines(repo + '/compat/ios/iostls/deps.c.v')! {
		if line.starts_with(prefix) && line.ends_with('.o') {
			relative := line[prefix.len..]
			objects << os.file_name(relative)
			sources << os.join_path(bundle, relative[..relative.len - 2] + '.c')
		}
	}
	if sources.len == 0 {
		return error('the iOS TLS module declares no bundled objects')
	}
	os.mkdir_all(out)!
	os.chdir(out)!
	flags := ['--target=aarch64-linux-musl', '--sysroot=' + sdk, '-nostdinc', '-O2', '-D_GNU_SOURCE',
		'-ffixed-x18', '-fno-stack-protector', '-isystem', repo + '/build-support/aarch64-cc-shim',
		'-isystem', resource + '/include', '-isystem', gcc + '/include', '-isystem',
		sdk + '/usr/include', '-I' + bundle + '/include',
		'-I' + bundle + '/library', '-I' + bundle + '/3rdparty/everest/include',
		'-I' + bundle + '/3rdparty/everest/include/everest',
		'-I' + bundle + '/3rdparty/everest/include/everest/kremlib']
	run([clang, ...flags, '-c', ...sources])!
	archive := 'libvinix-ios-mbedtls.a'
	if os.exists(archive) {
		os.rm(archive)!
	}
	run([ar, 'rcsD', archive, ...objects])!
	println(bundle + '/include')
}

fn main() {
	build() or {
		eprintln(err)
		exit(1)
	}
}
