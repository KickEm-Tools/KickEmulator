# SPDX-License-Identifier: AGPL-3.0-or-later
"""kickem_platform: what differs between POSIX and Windows for `kickem` and `kickem_ctl`:
processes, file locks, the console, and the compiler's environment. Python 3.8+ standard library
only.

On Windows never use os.kill(pid, 0) to look whether a process runs: signal 0 is CTRL_C_EVENT
there, and any other number terminates the process.
"""

import os
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time

IS_WINDOWS = os.name == "nt"

if IS_WINDOWS:
    import ctypes
    import msvcrt
    from ctypes import wintypes

    _k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _k32.OpenProcess.restype = wintypes.HANDLE
    _k32.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
    _k32.WaitForSingleObject.restype = wintypes.DWORD
    _k32.WaitForSingleObject.argtypes = (wintypes.HANDLE, wintypes.DWORD)
    _k32.TerminateProcess.argtypes = (wintypes.HANDLE, wintypes.UINT)
    _k32.CloseHandle.argtypes = (wintypes.HANDLE,)
    _k32.GetStdHandle.restype = wintypes.HANDLE
    _k32.GetStdHandle.argtypes = (wintypes.DWORD,)
    _k32.GetConsoleMode.argtypes = (wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD))
    _k32.SetConsoleMode.argtypes = (wintypes.HANDLE, wintypes.DWORD)
    _SYNCHRONIZE, _TERMINATE = 0x00100000, 0x0001
    _WAIT_TIMEOUT, _ACCESS_DENIED = 0x102, 5
else:
    import fcntl


# --- Processes --------------------------------------------------------------------------------
def alive(pid):
    if not pid:
        return False
    if IS_WINDOWS:
        h = _k32.OpenProcess(_SYNCHRONIZE, False, pid)
        if not h:
            return ctypes.get_last_error() == _ACCESS_DENIED
        try:
            return _k32.WaitForSingleObject(h, 0) == _WAIT_TIMEOUT
        finally:
            _k32.CloseHandle(h)
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True


def terminate(pid, force=False):
    """Asks PID to end (SIGTERM; SIGKILL with FORCE). Windows has only the forced way for a
    process without a window of its own. Raises ProcessLookupError when it is gone."""
    if not IS_WINDOWS:
        os.kill(pid, signal.SIGKILL if force else signal.SIGTERM)
        return
    h = _k32.OpenProcess(_TERMINATE, False, pid)
    if not h:
        if ctypes.get_last_error() == _ACCESS_DENIED:
            raise PermissionError("cannot stop pid %d" % pid)
        raise ProcessLookupError(pid)
    try:
        _k32.TerminateProcess(h, 1)
    finally:
        _k32.CloseHandle(h)


def detached():
    """Popen arguments for a program that outlives kickem and does not get its Ctrl-C."""
    if IS_WINDOWS:
        return {"creationflags": subprocess.CREATE_NEW_PROCESS_GROUP | subprocess.CREATE_NO_WINDOW}
    return {"start_new_session": True}


def pids_named(name):
    """Pids of the processes whose program is called NAME (without .exe)."""
    if IS_WINDOWS:
        out = subprocess.run(["tasklist", "/FI", "IMAGENAME eq %s.exe" % name, "/FO", "CSV", "/NH"], stdout=subprocess.PIPE,
                             stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, text=True, errors="replace").stdout
        rows = [line.strip().strip('"').split('","') for line in out.splitlines()]
        return [int(r[1]) for r in rows if len(r) > 1 and r[0].lower() == name.lower() + ".exe" and r[1].isdigit()]
    try:
        out = subprocess.run(["pgrep", "-x", name], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True).stdout
    except FileNotFoundError:
        return []
    return [int(p) for p in out.split()]


# --- Files ------------------------------------------------------------------------------------
def lock_file(f):
    """Takes an exclusive lock on the open file F, waiting for it."""
    if not IS_WINDOWS:
        fcntl.flock(f, fcntl.LOCK_EX)
        return
    while True:
        try:
            f.seek(0)
            msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
            return
        except OSError:
            time.sleep(0.2)


def unlock_file(f):
    if not IS_WINDOWS:
        fcntl.flock(f, fcntl.LOCK_UN)
        return
    f.seek(0)
    msvcrt.locking(f.fileno(), msvcrt.LK_UNLCK, 1)


def rmtree(path):
    """shutil.rmtree that also removes read-only files (git's objects, on Windows)."""
    def writable(func, p, _):
        os.chmod(p, stat.S_IWRITE)
        func(p)
    if IS_WINDOWS and os.path.isdir(path):
        shutil.rmtree(path, onerror=writable)
    else:
        shutil.rmtree(path)


def cache_base():
    if os.environ.get("XDG_CACHE_HOME"):
        return os.environ["XDG_CACHE_HOME"]
    if IS_WINDOWS and os.environ.get("LOCALAPPDATA"):
        return os.environ["LOCALAPPDATA"]
    return os.path.join(os.path.expanduser("~"), ".cache")


def temp_dir():
    return tempfile.gettempdir() if IS_WINDOWS else "/tmp"


# --- The console ------------------------------------------------------------------------------
def enable_ansi():
    """Turns on escape sequences in the Windows 10 console host; returns what restores it."""
    if not IS_WINDOWS:
        return lambda: None
    saved = []
    for which in (-11, -12):  # stdout, stderr
        h, mode = _k32.GetStdHandle(which & 0xFFFFFFFF), wintypes.DWORD()
        if _k32.GetConsoleMode(h, ctypes.byref(mode)):
            saved.append((h, mode.value))
            _k32.SetConsoleMode(h, mode.value | 0x0004)  # ENABLE_VIRTUAL_TERMINAL_PROCESSING

    def restore():
        for h, mode in reversed(saved):
            _k32.SetConsoleMode(h, mode)
    return restore


def utf8_output():
    """Redirected output is in the ANSI code page on Windows by default, with CR LF; use UTF-8 and LF as
    elsewhere, which scripts (checks/) rely on."""
    if IS_WINDOWS:
        for f in (sys.stdout, sys.stderr):
            if f is not None and hasattr(f, "reconfigure"):
                f.reconfigure(encoding="utf-8", errors="replace", newline="\n")


# --- The compiler -----------------------------------------------------------------------------
class NoCompiler(Exception):
    pass


INSTALL_HINT = ('winget install Microsoft.VisualStudio.2022.BuildTools --override "--passive '
                '--add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"')


def find_visual_studio():
    """The newest Visual Studio or Build Tools installation with the x64 C++ compiler, or None."""
    vswhere = os.path.join(os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)"),
                           "Microsoft Visual Studio", "Installer", "vswhere.exe")
    if not os.path.exists(vswhere):
        return None
    out = subprocess.run([vswhere, "-latest", "-products", "*", "-requires", "Microsoft.VisualStudio.Component.VC.Tools.x86.x64",
                          "-property", "installationPath", "-utf8"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout
    path = out.decode("utf-8", "replace").strip().splitlines()
    return path[0] if path else None


def msvc_env(env):
    """ENV with the x64 MSVC compiler, CMake and Ninja on the PATH, as a "x64 Native Tools" prompt
    has them. An environment that already has cl, cmake and ninja is returned as it is."""
    def missing(e):
        return [t for t in ("cl", "cmake", "ninja") if shutil.which(t, path=e.get("PATH", e.get("Path", ""))) is None]
    if not missing(env):
        return env
    vs = find_visual_studio()
    if vs is None:
        raise NoCompiler("no Visual C++ compiler found. Install the Visual Studio 2022 Build Tools with \"Desktop development "
                         "with C++\":\n  " + INSTALL_HINT)
    bat = os.path.join(vs, "VC", "Auxiliary", "Build", "vcvars64.bat")
    # `set` in the code page of the batch file; the marker skips the banner.
    r = subprocess.run('cmd /d /u /c ""%s" >nul && echo KICKEM_ENV&& set"' % bat, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                       stdin=subprocess.DEVNULL)
    text = r.stdout.decode("utf-16-le", "replace")
    if "KICKEM_ENV" not in text:
        raise NoCompiler("%s failed (exit %d)" % (bat, r.returncode))
    new = {}
    for line in text.split("KICKEM_ENV", 1)[1].splitlines():
        k, eq, v = line.partition("=")
        if eq and k:
            new[k.upper()] = v
    tools = os.path.join(vs, "Common7", "IDE", "CommonExtensions", "Microsoft", "CMake")
    new["PATH"] = os.pathsep.join([new.get("PATH", ""), os.path.join(tools, "CMake", "bin"), os.path.join(tools, "Ninja")])
    if missing(new):
        raise NoCompiler("%s has no %s. Add \"C++ CMake tools for Windows\" in the Visual Studio Installer, or run\n  %s"
                         % (vs, " or ".join(missing(new)), INSTALL_HINT))
    return new
