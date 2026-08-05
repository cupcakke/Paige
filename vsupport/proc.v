module vsupport

import os
import time

// Subprocess runner with resource limits and timeout, mirroring the
// sandboxed code-execution behaviour of the Python worker.

pub struct ExecResult {
pub:
	exit_code  int
	stdout     string
	stderr     string
	timed_out  bool
}

#flag -D_GNU_SOURCE
#include <sys/resource.h>
#include <sys/wait.h>
#include <sys/types.h>
#include <unistd.h>
#include <signal.h>
#include <fcntl.h>
#include <errno.h>

fn C.fork() int
fn C.execvp(file &char, argv &&char) int
fn C.waitpid(pid int, status &int, options int) int
fn C.WEXITSTATUS(status int) int
fn C.WIFEXITED(status int) bool
fn C.WIFSIGNALED(status int) bool
fn C.WTERMSIG(status int) int
fn C.pipe(fds &int) int
fn C.close(fd int) int
fn C.dup2(oldfd int, newfd int) int
fn C.read(fd int, buf voidptr, count usize) isize
fn C.setrlimit(resource int, rlim &C.rlimit) int
fn C.kill(pid int, sig int) int
fn C.chdir(path &char) int
fn C.clearenv() int
fn C.putenv(str &char) int
fn C._exit(code int)
fn C.getpid() int

struct C.rlimit {
mut:
	rlim_cur u64
	rlim_max u64
}

const o_nonblock_value = 0x800

pub fn run_process(cmd string, args []string, env map[string]string, cwd string, timeout_seconds int,
	memory_limit_mb int, cpu_limit_seconds int, process_limit int, disk_quota_mb int) !ExecResult {
	if !cmd.contains('/') {
		resolved := os.find_abs_path_of_executable(cmd) or { return error('Interpreter not found: ${cmd}') }
		if resolved == '' {
			return error('Interpreter not found: ${cmd}')
		}
	}
	mut out_pipe := [2]int{}
	mut err_pipe := [2]int{}
	if C.pipe(&out_pipe[0]) != 0 {
		return error('pipe failed')
	}
	if C.pipe(&err_pipe[0]) != 0 {
		return error('pipe failed')
	}
	out_read := out_pipe[0]
	out_write := out_pipe[1]
	err_read := err_pipe[0]
	err_write := err_pipe[1]

	pid := C.fork()
	if pid == 0 {
		// child
		C.dup2(out_write, 1)
		C.dup2(err_write, 2)
		C.close(out_read)
		C.close(out_write)
		C.close(err_read)
		C.close(err_write)
		if cwd != '' {
			C.chdir(cwd.str)
		}
		mut cenv := map[string]string{}
		for k, v in os.environ() {
			cenv[k] = v
		}
		for k, v in env {
			cenv[k] = v
		}
		C.clearenv()
		for k, v in cenv {
			C.putenv('${k}=${v}'.str)
		}
		if memory_limit_mb > 0 {
			mut rl := C.rlimit{}
			rl.rlim_cur = u64(memory_limit_mb) * 1024 * 1024
			rl.rlim_max = rl.rlim_cur
			C.setrlimit(C.RLIMIT_AS, &rl)
		}
		if cpu_limit_seconds > 0 {
			mut rl := C.rlimit{}
			rl.rlim_cur = u64(cpu_limit_seconds)
			rl.rlim_max = u64(cpu_limit_seconds + 5)
			C.setrlimit(C.RLIMIT_CPU, &rl)
		}
		if process_limit > 0 {
			mut rl := C.rlimit{}
			rl.rlim_cur = u64(process_limit)
			rl.rlim_max = u64(process_limit)
			C.setrlimit(C.RLIMIT_NPROC, &rl)
		}
		if disk_quota_mb > 0 {
			mut rl := C.rlimit{}
			rl.rlim_cur = u64(disk_quota_mb) * 1024 * 1024
			rl.rlim_max = rl.rlim_cur
			C.setrlimit(C.RLIMIT_FSIZE, &rl)
		}
		mut argv := []&char{}
		argv << &char(cmd.str)
		for a in args {
			argv << &char(a.str)
		}
		argv << &char(unsafe { nil })
		C.execvp(cmd.str, argv.data)
		C._exit(127)
	}

	if pid < 0 {
		return error('fork failed')
	}

	C.close(out_write)
	C.close(err_write)

	stdout_chunks := chan []u8{cap: 64}
	stderr_chunks := chan []u8{cap: 64}
	spawn pipe_reader_loop(out_read, stdout_chunks)
	spawn pipe_reader_loop(err_read, stderr_chunks)

	mut stdout_bytes := []u8{}
	mut stderr_bytes := []u8{}
	mut stdout_done := false
	mut stderr_done := false
	deadline := monotonic_ms() + i64(timeout_seconds + 5) * 1000
	for !stdout_done || !stderr_done {
		if monotonic_ms() >= deadline {
			break
		}
		select {
			chunk := <-stdout_chunks {
				if chunk.len == 0 {
					stdout_done = true
				} else {
					stdout_bytes << chunk
				}
			}
			chunk2 := <-stderr_chunks {
				if chunk2.len == 0 {
					stderr_done = true
				} else {
					stderr_bytes << chunk2
				}
			}
			100 * time.millisecond {}
		}
	}
	C.close(out_read)
	C.close(err_read)

	mut status := 0
	mut waited := false
	wait_deadline := monotonic_ms() + i64(timeout_seconds + 5) * 1000
	for monotonic_ms() < wait_deadline {
		wpid := C.waitpid(pid, &status, C.WNOHANG)
		if wpid == pid {
			waited = true
			break
		}
		time.sleep(50 * time.millisecond)
	}
	if !waited {
		C.kill(pid, C.SIGKILL)
		C.waitpid(pid, &status, 0)
		return ExecResult{
			exit_code: -1
			stdout: stdout_bytes.bytestr()
			stderr: 'Execution timed out after ${timeout_seconds}s.'
			timed_out: true
		}
	}

	mut exit_code := 0
	if C.WIFEXITED(status) {
		exit_code = C.WEXITSTATUS(status)
	} else if C.WIFSIGNALED(status) {
		exit_code = 128 + C.WTERMSIG(status)
	}

	return ExecResult{
		exit_code: exit_code
		stdout: stdout_bytes.bytestr()
		stderr: stderr_bytes.bytestr()
		timed_out: false
	}
}

fn pipe_reader_loop(fd int, chunks chan []u8) {
	defer {
		chunks <- []u8{}
	}
	mut buf := []u8{len: 65536}
	for {
		n := C.read(fd, buf.data, 65536)
		if n <= 0 {
			return
		}
		chunks <- buf[..n].clone()
	}
}
