// SPDX-License-Identifier: GPL-2.0-or-later
module proc

fn executable_owner_mapped(process &Process, id u32, group bool) bool {
	visible := visible_id(process.ns.user, id, group)
	if mapped := global_id(process.ns.user, visible, group) {
		return mapped == id
	}
	return false
}

// The executable has been accepted and its replacement map committed. The
// caller holds the process table lock and has stopped sibling threads. Failed
// execs never reach here, and a script's own set-ID bits never reach this ELF
// commit: only the eventual interpreter's identity can be installed.
pub fn install_executable_ids_locked(mut process Process, mode u32, owner u32, group u32, mount_allows bool) {
	old_uid, old_gid := process.euid, process.egid
	if mount_allows && no_new_privs_state(current_thread()) == 0 {
		if mode & 0o4000 != 0 && executable_owner_mapped(process, owner, false) {
			process.euid = owner
		}
		// Without group execute, the setgid bit does not identify a program.
		if mode & 0o2010 == 0o2010 && executable_owner_mapped(process, group, true) {
			process.egid = group
		}
	}
	// Exec always copies effective IDs to the saved and filesystem IDs, even
	// when nosuid/NNP suppressed the file's bits. Real and supplementary IDs
	// are preserved. The ordinary exec capability calculation follows this.
	process.suid = process.euid
	process.sgid = process.egid
	process.fsuid = process.euid
	process.fsgid = process.egid
	if process.euid != old_uid || process.egid != old_gid {
		process.caps.ambient = 0
	}
}
