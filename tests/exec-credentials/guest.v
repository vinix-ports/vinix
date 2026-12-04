module main

import os

#flag -D_GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <signal.h>
#include <sys/auxv.h>
#include <sys/fsuid.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.open(path &char, flags int, ...) int
fn C.read(fd int, data voidptr, size u64) i64
fn C.pipe(fds &i32) int
fn C.fork() int
fn C.waitpid(pid int, status &i32, options int) int
fn C.dup2(oldfd int, newfd int) int
fn C.setgroups(count u64, groups &u32) int
fn C.getgroups(count int, groups &u32) int
fn C.setresuid(real u32, effective u32, saved u32) int
fn C.setresgid(real u32, effective u32, saved u32) int
fn C.getresuid(real &u32, effective &u32, saved &u32) int
fn C.getresgid(real &u32, effective &u32, saved &u32) int
fn C.setfsuid(id u32) int
fn C.setfsgid(id u32) int
fn C.getauxval(kind u64) u64
fn C.prctl(option int, ...) int
fn C.mount(source &char, target &char, kind &char, flags u64, data voidptr) int
fn C.execve(path &char, argv &&char, envp &&char) int
fn C.syscall(number i64, ...) i64
fn C.alarm(seconds u32) u32
fn C.reboot(command int) int
fn C._exit(code int)

struct Case {
	name         string
	path         string
	euid         u32 = 1000
	egid         u32 = 1000
	suid         u32 = 1000
	sgid         u32 = 1000
	secure       u32
	no_new_privs bool
	saved_ids    bool
	bad_exec     bool
	by_fd        bool
	preload      bool
}

fn require(ok bool, message string) ! {
	if !ok { return error(message) }
}

fn can_read(path string) int {
	fd := C.open(&char(path.str), C.O_RDONLY)
	if fd < 0 { return 0 }
	C.close(fd)
	return 1
}

fn snapshot() string {
	mut uid := [3]u32{}
	mut gid := [3]u32{}
	mut groups := [32]u32{}
	assert C.getresuid(&uid[0], &uid[1], &uid[2]) == 0
	assert C.getresgid(&gid[0], &gid[1], &gid[2]) == 0
	count := C.getgroups(32, &groups[0])
	assert count == 1 && groups[0] == 444
	return [uid[0].str(), uid[1].str(), uid[2].str(), C.setfsuid(u32(-1)).str(), gid[0].str(),
		gid[1].str(), gid[2].str(), C.setfsgid(u32(-1)).str(), C.getauxval(C.AT_SECURE).str(),
		C.getauxval(C.AT_UID).str(), C.getauxval(C.AT_EUID).str(), C.getauxval(C.AT_GID).str(),
		C.getauxval(C.AT_EGID).str(), can_read('/root-only').str(), can_read('/supp-only').str()].join(' ')
}

fn expected(plan Case) string {
	aux_uid := if plan.bad_exec { u32(0) } else { u32(1000) }
	aux_euid := if plan.bad_exec { u32(0) } else { plan.euid }
	aux_egid := if plan.bad_exec { u32(0) } else { plan.egid }
	return ['1000', plan.euid.str(), plan.suid.str(), plan.euid.str(), '1000', plan.egid.str(),
		plan.sgid.str(), plan.egid.str(), plan.secure.str(), aux_uid.str(), aux_euid.str(),
		aux_uid.str(), aux_egid.str(), if plan.euid == 0 { '1' } else { '0' }, '1'].join(' ')
}

fn run_case(plan Case) ! {
	mut output := [2]i32{}
	require(C.pipe(&output[0]) == 0, 'cannot create result pipe')!
	pid := C.fork()
	require(pid >= 0, 'cannot fork credential fixture')!
	if pid == 0 {
		C.close(output[0])
		if C.dup2(output[1], 1) < 0 || C.dup2(output[1], 2) < 0 { C._exit(120) }
		C.close(output[1])
		C.alarm(15)
		group := u32(444)
		if C.setgroups(1, &group) != 0
			|| C.setresgid(1000, 1000, if plan.saved_ids { u32(600) } else { u32(1000) }) != 0
			|| C.setresuid(1000, 1000, if plan.saved_ids { u32(500) } else { u32(1000) }) != 0 {
			C._exit(121)
		}
		if plan.no_new_privs && C.prctl(C.PR_SET_NO_NEW_PRIVS, u64(1), u64(0), u64(0), u64(0)) != 0 {
			C._exit(122)
		}
		if plan.preload {
			os.setenv('LD_LIBRARY_PATH', '/must-not-search', true)
			os.setenv('LD_PRELOAD', '/must-not-load.so', true)
		}
		if plan.bad_exec || plan.by_fd {
			argv := [&char(plan.path.str), c'--probe', unsafe { &char(nil) }]!
			envp := [unsafe { &char(nil) }]!
			if plan.by_fd {
				fd := C.open(&char(plan.path.str), C.O_RDONLY)
				if fd < 0 { C._exit(123) }
				C.syscall(C.SYS_execveat, int(fd), c'', &argv[0], &envp[0], int(C.AT_EMPTY_PATH))
				C._exit(124)
			}
			C.execve(&char(plan.path.str), &argv[0], &envp[0])
			if C.errno != C.ENOEXEC { C._exit(125) }
			println(snapshot())
			C._exit(0)
		}
		os.execvp(plan.path, ['--probe']) or {
			eprintln(err)
			C._exit(126)
		}
		C._exit(127)
	}
	C.close(output[1])
	mut text := []u8{}
	mut block := [256]u8{}
	for {
		got := C.read(output[0], &block[0], sizeof(block))
		if got == 0 { break }
		require(got > 0 && text.len + got <= 4096, 'invalid child result')!
		text << block[..int(got)]
	}
	C.close(output[0])
	mut status := i32(0)
	require(C.waitpid(pid, &status, 0) == pid, 'cannot reap fixture')!
	actual := text.bytestr().trim_space()
	eprintln('VINIX EXEC CASE ' + plan.name + ' status=' + status.str() + ': ' + actual)
	require(status == 0 && actual == expected(plan), 'unexpected credentials for ' + plan.name + '; expected ' + expected(plan))!
}

fn identity(path string, uid u32, gid u32, mode int) ! {
	os.chown(path, int(uid), int(gid))!
	os.chmod(path, mode)!
}

fn verify() ! {
	require(os.uname().sysname == 'Vinix' && C.getuid() == 0 && C.geteuid() == 0, 'requires native root init')!
	for path in ['/plain', '/suid', '/sgid', '/both', '/group-not-executable'] {
		os.cp('/sbin/init', path)!
	}
	identity('/plain', 0, 0, 0o755)!
	identity('/suid', 0, 0, 0o4755)!
	identity('/sgid', 0, 77, 0o2755)!
	identity('/both', 0, 77, 0o6755)!
	identity('/group-not-executable', 0, 77, 0o2745)!
	identity('/dynamic', 0, 0, 0o4755)!
	os.write_file('/setid-script', '#!/plain --probe\n')!
	identity('/setid-script', 0, 77, 0o6755)!
	os.write_file('/bad-format', 'invalid executable\n')!
	identity('/bad-format', 0, 77, 0o6755)!
	os.write_file('/root-only', 'fixture\n')!
	identity('/root-only', 0, 0, 0o600)!
	os.write_file('/supp-only', 'fixture\n')!
	identity('/supp-only', 0, 444, 0o640)!
	os.mkdir_all('/nosuid')!
	require(C.mount(c'tmpfs', c'/nosuid', c'tmpfs', C.MS_NOSUID | C.MS_NODEV, unsafe { nil }) == 0, 'cannot mount nosuid fixture')!
	os.cp('/sbin/init', '/nosuid/both')!
	identity('/nosuid/both', 0, 77, 0o6755)!
	for plan in [
		Case{ name: 'ordinary', path: '/plain' },
		Case{ name: 'setuid', path: '/suid', euid: 0, suid: 0, secure: 1 },
		Case{ name: 'setgid', path: '/sgid', egid: 77, sgid: 77, secure: 1 },
		Case{ name: 'both', path: '/both', euid: 0, suid: 0, egid: 77, sgid: 77, secure: 1 },
		Case{ name: 'no-new-privs', path: '/both', no_new_privs: true },
		Case{ name: 'nosuid-path', path: '/nosuid/both' },
		Case{ name: 'nosuid-descriptor', path: '/nosuid/both', by_fd: true },
		Case{ name: 'setuid-descriptor', path: '/suid', by_fd: true, euid: 0, suid: 0, secure: 1 },
		Case{ name: 'group-execute-required', path: '/group-not-executable' },
		Case{ name: 'saved-ids-replaced', path: '/plain', saved_ids: true },
		Case{ name: 'failed-exec-rollback', path: '/bad-format', saved_ids: true, bad_exec: true, suid: 500, sgid: 600 },
		Case{ name: 'script-bits-ignored', path: '/setid-script' },
		Case{ name: 'dynamic-secure-loader', path: '/dynamic', preload: true, euid: 0, suid: 0, secure: 1 },
	] {
		run_case(plan)!
	}
}

fn main() {
	if os.args.len >= 2 && os.args[1] == '--probe' {
		println(snapshot())
		return
	}
	fd := C.open(c'/dev/com1', C.O_WRONLY)
	if fd < 0 || C.dup2(fd, 1) < 0 || C.dup2(fd, 2) < 0 { C._exit(122) }
	if fd > 2 { C.close(fd) }
	verify() or {
		eprintln('VINIX EXEC CREDENTIALS FAIL: ' + err.msg())
		C.reboot(C.RB_POWER_OFF)
		C._exit(1)
	}
	eprintln('VINIX EXEC CREDENTIALS PASS')
	C.reboot(C.RB_POWER_OFF)
}
