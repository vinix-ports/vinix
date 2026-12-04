module main

import crypto.sha256
import os

struct Dependency {
	name   string
	url    string
	commit string
}

fn checked(args []string) !string {
	println('+ ' + args.map(os.quoted_path(it)).join(' '))
	r := os.exec(args)
	if r.exit_code != 0 { return error(r.output) }
	return r.output.trim_space()
}

fn checkout(cache string, dep Dependency) !string {
	path := cache + '/' + dep.name
	if !os.exists(path) {
		checked(['timeout', '240', 'git', 'clone', '--no-checkout', dep.url, path])!
	}
	if !os.is_dir(path + '/.git') { return error('not a dependency Git checkout: ' + path) }
	checked(['timeout', '240', 'git', '-C', path, 'checkout', '--detach', dep.commit])!
	assert checked(['git', '-C', path, 'rev-parse', 'HEAD'])! == dep.commit
	assert checked(['git', '-C', path, 'status', '--porcelain', '--untracked-files=no'])! == ''
	return path
}

fn link_directory(source string, target string) ! {
	if os.is_link(target) {
		assert os.readlink(target)! == source
		return
	}
	if os.exists(target) { return error('refusing to replace existing dependency: ' + target) }
	os.symlink(source, target)!
}

fn runtime_directory(source string, target string, cache string) ! {
	// The kernel's cp -r preserves a dependency symlink. A real, pristine
	// source directory is needed so each architecture gets its own outputs.
	if os.is_link(target) {
		assert os.readlink(target)! == source
		os.rm(target)!
	}
	if !os.exists(target) {
		archive := cache + '/cc-runtime-source.tar'
		checked(['git', '-C', source, 'archive', '--format=tar', '--output=' + archive, 'HEAD'])!
		os.mkdir_all(target)!
		checked(['tar', '-xf', archive, '-C', target])!
	}
	mut expected := checked(['git', '-C', source, 'ls-files'])!.split_into_lines()
	mut actual := os.walk_ext(target, '', hidden: true).map(it[target.len + 1..])
	expected.sort()
	actual.sort()
	assert actual == expected
	for relative in expected {
		assert sha256.hexhash(os.read_file(source + '/' + relative)!) == sha256.hexhash(os.read_file(target + '/' + relative)!)
	}
}

fn prepare(tree string, cache string) ! {
	assert os.is_abs_path(tree) && os.is_abs_path(cache)
	kernel := tree + '/kernel'
	declared := os.read_file(kernel + '/get-deps')!
	deps := [
		Dependency{'freestnd-c-hdrs', 'https://codeberg.org/osdev/freestnd-c-hdrs-0bsd.git', 'a87c192f3eb66b0806740dc67325f9ad23fc2d0b'},
		Dependency{'cc-runtime', 'https://codeberg.org/osdev/cc-runtime.git', '576a01179f3298a4795b92f42c088f9f8800b56b'},
		Dependency{'flanterm', 'https://codeberg.org/mintsuki/flanterm.git', '9d0f67b89db1d83236f9ac291339248ba3d5f479'},
		Dependency{'uacpi', 'https://github.com/uACPI/uACPI.git', '4ab3a78006a930e2cda5a92f33fc84e1ec6b4a3d'},
		Dependency{'lwip', 'https://github.com/lwip-tcpip/lwip.git', '77dcd25a72509eb83f72b033d219b1d40cd8eb95'},
	]
	os.mkdir_all(cache)!
	mut sources := map[string]string{}
	for dep in deps {
		assert declared.contains(dep.url) && declared.contains(dep.commit)
		sources[dep.name] = checkout(cache, dep)!
	}
	link_directory(sources['freestnd-c-hdrs'], kernel + '/freestnd-c-hdrs')!
	runtime_directory(sources['cc-runtime'], kernel + '/cc-runtime', cache)!
	link_directory(sources['flanterm'], kernel + '/c/flanterm')!
	link_directory(sources['uacpi'], kernel + '/uacpi-repository')!
	link_directory(sources['lwip'], kernel + '/lwip-repository')!
	generated := cache + '/generated'
	if !os.exists(generated) {
		os.mkdir_all(generated + '/uacpi')!
		os.cp_all(sources['uacpi'] + '/include/uacpi', generated + '/uacpi', true)!
		os.cp_all(sources['uacpi'] + '/source', generated + '/uacpi', true)!
		os.mkdir_all(generated + '/lwip')!
		os.cp_all(sources['lwip'] + '/src/include', generated + '/lwip/include', false)!
		for relative in ['core', 'core/ipv4', 'core/ipv6', 'netif'] {
			os.mkdir_all(generated + '/lwip/' + relative)!
			for name in os.ls(sources['lwip'] + '/src/' + relative)! {
				if !name.ends_with('.c') || (relative == 'netif' && name != 'ethernet.c') {
					continue
				}
				os.cp(sources['lwip'] + '/src/' + relative + '/' + name, generated + '/lwip/' + relative + '/' + name)!
			}
		}
	}
	link_directory(generated + '/uacpi', kernel + '/c/uacpi')!
	link_directory(generated + '/lwip', kernel + '/c/lwip')!
	url := 'https://raw.githubusercontent.com/charlesnicholson/nanoprintf/0281ccf0b4105b194d5afb2cbb3cf308b9129d3a/nanoprintf.h'
	assert declared.contains(url)
	header := cache + '/nanoprintf_orig.h'
	if !os.is_file(header) {
		checked(['curl', '-fsSL', '--retry', '2', '--max-time', '120', '-o', header, url])!
	}
	assert sha256.hexhash(os.read_file(header)!) == 'cb4f3b6fdb061c204fc641a3fd950d89daae1097bb1585f881cff056f775f6f1'
	os.cp(header, kernel + '/c/nanoprintf_orig.h')!
	filtered := os.read_lines(header)!.filter(!it.contains('NPF_WRITEBACK(LONG_DOUBLE')).join('\n') + '\n'
	os.write_file(kernel + '/c/nanoprintf.h', filtered)!
	println('Pinned kernel dependencies ready in isolated worktree: ' + tree)
}

fn main() {
	if os.args.len != 3 {
		eprintln('usage: prepare-setid-kernel WORKTREE SHARED_DEPENDENCY_CACHE')
		exit(2)
	}
	prepare(os.args[1], os.args[2]) or {
		eprintln(err)
		exit(1)
	}
}
