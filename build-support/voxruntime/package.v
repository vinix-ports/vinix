// SPDX-License-Identifier: GPL-2.0-or-later
module voxruntime

import os

pub fn copy_file(source string, destination string) ! {
	os.mkdir_all(os.dir(destination))!
	os.cp(os.real_path(source), destination)!
	os.chmod(destination, int(os.stat(source)!.mode & 0o777))!
}

fn library(name string, roots []string) !string {
	for root in roots {
		for directory in ['usr/lib', 'lib'] {
			path := '${root}/${directory}/${name}'
			if os.is_file(path) {
				return path
			}
		}
	}
	return error('missing Vox runtime library: ${name}')
}

pub fn closure(source string, destination string, guest string, roots []string, mut copied map[string]bool) ! {
	if destination in copied {
		return
	}
	copy_file(source, destination)!
	copied[destination] = true
	llvm := os.getenv_opt('VINIX_VOX_LLVM_BIN') or { '/opt/homebrew/opt/llvm/bin' }
	info := os.exec([llvm + '/llvm-readelf', '-d', source])
	if info.exit_code != 0 {
		return error(info.output)
	}
	for line in info.output.split_into_lines() {
		if !line.contains('(NEEDED)') {
			continue
		}
		name := line.all_after('[').all_before(']')
		if name.starts_with('libX') || name.contains('xcb') || name.contains('wayland')
			|| name.starts_with('libgtk') || name.contains('sokol') {
			return error('unexpected display-server dependency: ${name}')
		}
		closure(library(name, roots)!, guest + '/usr/lib/' + name, guest, roots, mut copied)!
	}
}

pub fn package(repo string, vox string, work string, sdk string, arch string, staging string, fonts_source string, packaged bool) ! {
	private := staging + '/usr/libexec/vinix-vox/root'
	if os.exists(private) {
		os.rmdir_all(private)!
	}
	if packaged {
		copy_file(work + '/vox', private + '/usr/bin/vox')!
	} else {
		roots := [work + '/glvnd', work + '/sysroot', sdk]
		mut copied := map[string]bool{}
		closure(work + '/vox', private + '/usr/bin/vox', private, roots, mut copied)!
		loader := '/lib/ld-musl-${arch}.so.1'
		copy_file(sdk + loader, private + loader)!
		copy_file(work + '/sysroot/etc/fonts/fonts.conf', private + '/etc/fonts/fonts.conf')!
		certificates := '/etc/ssl/certs/ca-certificates.crt'
		copy_file(sdk + certificates, private + certificates)!
	}
	copy_file(work + '/launcher', staging + '/usr/bin/vox')!
	fonts := private + '/usr/share/fonts/vinix'
	for name in ['Roboto-Regular.ttf', 'Roboto-Bold.ttf', 'Roboto-Italic.ttf', 'Roboto-BoldItalic.ttf',
		'RobotoMono-Regular.ttf', 'RobotoMono-Bold.ttf', 'Roboto-OFL.txt', 'RobotoMono-OFL.txt'] {
		copy_file(fonts_source + '/' + name, fonts + '/' + name)!
	}
	font_config := repo + '/build-support/vox/fonts.conf'
	font_config_target := private + '/etc/fonts/vox.conf'
	if packaged {
		config := os.read_file(font_config)!.replace('>fonts.conf</include>',
			'>/etc/fonts/fonts.conf</include>\n  <dir>/usr/libexec/vinix-vox/root/usr/share/fonts/vinix</dir>')
		os.mkdir_all(os.dir(font_config_target))!
		os.write_file(font_config_target, config)!
	} else {
		copy_file(font_config, font_config_target)!
	}
	resources := {
		'adblock/engine.snapshot.bin':        'adblock.snapshot.bin'
		'adblock/engine.snapshot.json.gz':    'adblock.engine.snapshot.json.gz'
		'adblock/engine.js.gz':               'adblock.engine.js.gz'
		'libjs/intl_data/locales.dat':        'intl/locales.dat'
		'libjs/intl_collation_data/root.dat': 'intl/collation-root.dat'
	}
	for source, target in resources {
		copy_file(vox + '/' + source, private + '/usr/Resources/' + target)!
	}
	for name in ['LICENSE', 'THIRD_PARTY_NOTICES.md'] {
		copy_file(vox + '/' + name, private + '/usr/share/licenses/vox/' + name)!
	}
}
