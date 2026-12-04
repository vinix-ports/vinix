module main

import os

#flag -D_GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

fn C.open(path &char, flags int, ...) int
fn C.fcntl(fd int, command int, ...) int
fn C.pipe(fds &i32) int
fn C.fork() int
fn C.waitpid(pid int, status &i32, options int) int
fn C.dup2(fd int, target int) int
fn C.read(fd int, data voidptr, size u64) i64
fn C.write(fd int, data voidptr, size u64) i64
fn C.syscall(number i64, ...) i64
fn C.reboot(command int) int
fn C._exit(code int)

fn await_release(ready chan bool, release chan bool) {
	ready <- true
	_ := <-release
}

fn test_ranges() {
	assert os.uname().sysname == 'Vinix'
	fd := C.open(c'/dev/null', C.O_RDWR)
	assert fd >= 0
	high := C.fcntl(fd, C.F_DUPFD, int(40))
	assert high >= 40
	assert C.syscall(C.SYS_close_range, u32(high), u32(high), u32(6)) == 0
	assert C.fcntl(high, C.F_GETFD) & C.FD_CLOEXEC != 0
	assert C.fcntl(fd, C.F_GETFD) >= 0
	assert C.syscall(C.SYS_close_range, u32(high), u32(high), u32(16)) == -1 && C.errno == C.EINVAL
	assert C.fcntl(high, C.F_GETFD) >= 0
	println('VINIX CLOSE RANGE CASE private-cloexec-and-invalid PASS')
	mut channel := [2]i32{}
	assert C.pipe(&channel[0]) == 0
	pid := C.fork()
	assert pid >= 0
	if pid == 0 {
		C.close(channel[0])
		assert C.dup2(channel[1], 1) == 1
		assert C.syscall(C.SYS_close_range, u32(3), ~u32(0), u32(2)) == 0
		assert C.fcntl(high, C.F_GETFD) == -1 && C.errno == C.EBADF
		token := u8(1)
		assert C.write(1, &token, 1) == 1
		C._exit(0)
	}
	C.close(channel[1])
	mut token := u8(0)
	assert C.read(channel[0], &token, 1) == 1 && token == 1
	C.close(channel[0])
	mut status := i32(0)
	assert C.waitpid(pid, &status, 0) == pid && status == 0
	assert C.fcntl(high, C.F_GETFD) >= 0 && C.fcntl(fd, C.F_GETFD) >= 0
	println('VINIX CLOSE RANGE CASE fork-child-close-parent-preserved PASS')
	ready := chan bool{cap: 1}
	release := chan bool{cap: 1}
	worker := spawn await_release(ready, release)
	_ := <-ready
	assert C.syscall(C.SYS_close_range, u32(high), ~u32(0), u32(2)) == -1 && C.errno == C.ENOTSUP
	assert C.fcntl(high, C.F_GETFD) >= 0
	release <- true
	worker.wait()
	println('VINIX CLOSE RANGE CASE shared-table-fails-before-close PASS')
	C.close(high)
	C.close(fd)
}

fn main() {
	serial := C.open(c'/dev/com1', C.O_WRONLY)
	assert serial >= 0 && C.dup2(serial, 1) == 1 && C.dup2(serial, 2) == 2
	if serial > 2 { C.close(serial) }
	test_ranges()
	println('VINIX CLOSE RANGE PASS')
	C.reboot(C.RB_POWER_OFF)
}
