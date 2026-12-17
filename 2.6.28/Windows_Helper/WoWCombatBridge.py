# -*- coding: utf-8 -*-
"""WoW Combat Bridge 2.6.28 - unified Windows helper (combat + fishing audio monitor).

Manual one-key toggle controls the sender and may start it in combat or with a valid hostile target selected.
A hostile target only grants manual-start permission; changing/clearing a target does not stop an active sender.
Only the end of a real combat session or chat focus automatically stops it. GCD pauses sending and resumes afterward.
"""
from __future__ import annotations

import ctypes
from ctypes import wintypes
from collections import deque
import json
import os
from pathlib import Path
import random
import queue
import subprocess
import tempfile
import shutil
import threading
import time
import traceback
import tkinter as tk
from tkinter import ttk, messagebox, filedialog
from tkinter.scrolledtext import ScrolledText

try:
    from process_audio_capture import ProcessAudioCapture, PacCaptureMode
except Exception as _pac_exc:
    ProcessAudioCapture = None
    PacCaptureMode = None
    PROCESS_AUDIO_IMPORT_ERROR = _pac_exc
else:
    PROCESS_AUDIO_IMPORT_ERROR = None

try:
    from fishing_sound_matcher import load_templates, best_template_match, sample_level_window
except Exception as _fish_match_exc:
    load_templates = best_template_match = sample_level_window = None
    FISH_SOUND_MATCH_IMPORT_ERROR = _fish_match_exc
else:
    FISH_SOUND_MATCH_IMPORT_ERROR = None

if os.name != "nt":
    raise SystemExit("WoW Combat Bridge 仅支持 Windows 10/11。")

# ---- Win32 definitions ----
user32 = ctypes.WinDLL("user32", use_last_error=True)
gdi32 = ctypes.WinDLL("gdi32", use_last_error=True)
kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

ULONG_PTR = ctypes.c_ulonglong if ctypes.sizeof(ctypes.c_void_p) == 8 else ctypes.c_ulong

class KEYBDINPUT(ctypes.Structure):
    _fields_ = [
        ("wVk", wintypes.WORD),
        ("wScan", wintypes.WORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]

class MOUSEINPUT(ctypes.Structure):
    _fields_ = [
        ("dx", wintypes.LONG),
        ("dy", wintypes.LONG),
        ("mouseData", wintypes.DWORD),
        ("dwFlags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]

class HARDWAREINPUT(ctypes.Structure):
    _fields_ = [
        ("uMsg", wintypes.DWORD),
        ("wParamL", wintypes.WORD),
        ("wParamH", wintypes.WORD),
    ]

class INPUT_UNION(ctypes.Union):
    # INPUT is a tagged union; include MOUSEINPUT so sizeof(INPUT) matches
    # the Windows SDK structure on both 32-bit and 64-bit Windows.
    _fields_ = [
        ("mi", MOUSEINPUT),
        ("ki", KEYBDINPUT),
        ("hi", HARDWAREINPUT),
    ]

class INPUT(ctypes.Structure):
    _anonymous_ = ("union",)
    _fields_ = [("type", wintypes.DWORD), ("union", INPUT_UNION)]

INPUT_KEYBOARD = 1
KEYEVENTF_KEYUP = 0x0002
PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
CLR_INVALID = 0xFFFFFFFF

user32.SendInput.argtypes = (wintypes.UINT, ctypes.POINTER(INPUT), ctypes.c_int)
user32.SendInput.restype = wintypes.UINT
user32.GetForegroundWindow.restype = wintypes.HWND
user32.GetWindowThreadProcessId.argtypes = (wintypes.HWND, ctypes.POINTER(wintypes.DWORD))
user32.GetWindowThreadProcessId.restype = wintypes.DWORD
user32.GetDC.argtypes = (wintypes.HWND,)
user32.GetDC.restype = wintypes.HDC
user32.ReleaseDC.argtypes = (wintypes.HWND, wintypes.HDC)
user32.ReleaseDC.restype = ctypes.c_int
gdi32.GetPixel.argtypes = (wintypes.HDC, ctypes.c_int, ctypes.c_int)
gdi32.GetPixel.restype = wintypes.DWORD
user32.GetCursorPos.argtypes = (ctypes.POINTER(wintypes.POINT),)
user32.GetCursorPos.restype = wintypes.BOOL
user32.GetAsyncKeyState.argtypes = (ctypes.c_int,)
user32.GetAsyncKeyState.restype = ctypes.c_short
# Explicit prototypes for the fishing monitor's EnumWindows / PostMessage path.
# Without these, ctypes may narrow HWND/WPARAM/LPARAM values to default c_int on x64.
WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
user32.EnumWindows.argtypes = (WNDENUMPROC, wintypes.LPARAM)
user32.EnumWindows.restype = wintypes.BOOL
user32.IsWindowVisible.argtypes = (wintypes.HWND,)
user32.IsWindowVisible.restype = wintypes.BOOL
user32.GetWindowTextLengthW.argtypes = (wintypes.HWND,)
user32.GetWindowTextLengthW.restype = ctypes.c_int
user32.GetWindowTextW.argtypes = (wintypes.HWND, wintypes.LPWSTR, ctypes.c_int)
user32.GetWindowTextW.restype = ctypes.c_int
user32.PostMessageW.argtypes = (wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM)
user32.PostMessageW.restype = wintypes.BOOL
user32.IsWindow.argtypes = (wintypes.HWND,)
user32.IsWindow.restype = wintypes.BOOL
user32.MapVirtualKeyW.argtypes = (wintypes.UINT, wintypes.UINT)
user32.MapVirtualKeyW.restype = wintypes.UINT
kernel32.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
kernel32.OpenProcess.restype = wintypes.HANDLE
kernel32.QueryFullProcessImageNameW.argtypes = (wintypes.HANDLE, wintypes.DWORD, wintypes.LPWSTR, ctypes.POINTER(wintypes.DWORD))
kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL
kernel32.CloseHandle.argtypes = (wintypes.HANDLE,)

# Keep screen coordinates from GetCursorPos and GetPixel in physical pixels.
try:
    user32.SetProcessDPIAware()
except Exception:
    pass

VK_MAP: dict[str, int] = {}
for ch in "ABCDEFGHIJKLMNOPQRSTUVWXYZ":
    VK_MAP[ch] = ord(ch)
for ch in "0123456789":
    VK_MAP[ch] = ord(ch)
for n in range(1, 25):
    VK_MAP[f"F{n}"] = 0x70 + n - 1
VK_MAP.update({
    "SPACE": 0x20,
    "TAB": 0x09,
    "ENTER": 0x0D,
    "ESC": 0x1B,
    "BACKSPACE": 0x08,
    "DELETE": 0x2E,
    "INSERT": 0x2D,
    "HOME": 0x24,
    "END": 0x23,
    "PAGEUP": 0x21,
    "PAGEDOWN": 0x22,
    "UP": 0x26,
    "DOWN": 0x28,
    "LEFT": 0x25,
    "RIGHT": 0x27,
    "NUMLOCK": 0x90,
    "\\": 0xDC,       # VK_OEM_5: backslash key on standard US/Chinese layouts
    "BACKSLASH": 0xDC,
    "OEM_5": 0xDC,
})

STATUS_MODIFIERS = (0x11, 0x12, 0x10)  # Ctrl, Alt, Shift
STATUS_CHORD_STEP_SECONDS = 0.018
INJECTED_KEY_HOLD_SECONDS = 0.008
MUTEX_NAME = r"Local\WoWCombatBridge_SingleInstance"
VK_F10 = 0x79
VK_F11 = 0x7A
VK_F12 = 0x7B
VK_F8 = 0x77  # addon-only notification chord for successful auto-forward trigger
VK_CONTROL = 0x11
VK_MENU = 0x12
VK_SHIFT = 0x10

# Modifier flags used by the low-level keyboard hook matcher.
MOD_ALT = 0x0001
MOD_CONTROL = 0x0002
MOD_SHIFT = 0x0004
WM_QUIT = 0x0012

class MSG(ctypes.Structure):
    _fields_ = [
        ("hwnd", wintypes.HWND),
        ("message", wintypes.UINT),
        ("wParam", ctypes.c_size_t),
        ("lParam", ctypes.c_ssize_t),
        ("time", wintypes.DWORD),
        ("pt", wintypes.POINT),
        ("lPrivate", wintypes.DWORD),
    ]


class KBDLLHOOKSTRUCT(ctypes.Structure):
    _fields_ = [
        ("vkCode", wintypes.DWORD),
        ("scanCode", wintypes.DWORD),
        ("flags", wintypes.DWORD),
        ("time", wintypes.DWORD),
        ("dwExtraInfo", ULONG_PTR),
    ]

HOOKPROC = ctypes.WINFUNCTYPE(ctypes.c_ssize_t, ctypes.c_int, ctypes.c_size_t, ctypes.c_ssize_t)
WH_KEYBOARD_LL = 13
WM_KEYDOWN = 0x0100
WM_KEYUP = 0x0101
WM_SYSKEYDOWN = 0x0104
WM_SYSKEYUP = 0x0105
VK_LSHIFT, VK_RSHIFT = 0xA0, 0xA1
VK_LCONTROL, VK_RCONTROL = 0xA2, 0xA3
VK_LMENU, VK_RMENU = 0xA4, 0xA5

kernel32.GetModuleHandleW.argtypes = (wintypes.LPCWSTR,)
kernel32.GetModuleHandleW.restype = wintypes.HMODULE
user32.SetWindowsHookExW.argtypes = (ctypes.c_int, HOOKPROC, wintypes.HINSTANCE, wintypes.DWORD)
user32.SetWindowsHookExW.restype = wintypes.HHOOK
user32.UnhookWindowsHookEx.argtypes = (wintypes.HHOOK,)
user32.UnhookWindowsHookEx.restype = wintypes.BOOL
user32.CallNextHookEx.argtypes = (wintypes.HHOOK, ctypes.c_int, ctypes.c_size_t, ctypes.c_ssize_t)
user32.CallNextHookEx.restype = ctypes.c_ssize_t

# Use one shared MSG structure for every user32 message API. Reassigning
# argtypes later to ctypes.wintypes.MSG (a distinct ctypes structure) breaks
# callers that pass this module's MSG instance, even though the layouts match.
user32.GetMessageW.argtypes = (ctypes.POINTER(MSG), wintypes.HWND, wintypes.UINT, wintypes.UINT)
user32.GetMessageW.restype = ctypes.c_int
user32.PeekMessageW.argtypes = (ctypes.POINTER(MSG), wintypes.HWND, wintypes.UINT, wintypes.UINT, wintypes.UINT)
user32.PeekMessageW.restype = wintypes.BOOL
user32.TranslateMessage.argtypes = (ctypes.POINTER(MSG),)
user32.TranslateMessage.restype = wintypes.BOOL
user32.DispatchMessageW.argtypes = (ctypes.POINTER(MSG),)
user32.DispatchMessageW.restype = ctypes.c_ssize_t
user32.PostThreadMessageW.argtypes = (wintypes.DWORD, wintypes.UINT, ctypes.c_size_t, ctypes.c_ssize_t)
user32.PostThreadMessageW.restype = wintypes.BOOL
kernel32.GetCurrentThreadId.restype = wintypes.DWORD
kernel32.CreateMutexW.argtypes = (ctypes.c_void_p, wintypes.BOOL, wintypes.LPCWSTR)
kernel32.CreateMutexW.restype = wintypes.HANDLE

# Prefer the OS-managed global hotkey message over relying solely on a
# low-level keyboard hook. Fall back to WH_KEYBOARD_LL if the key is reserved.
user32.RegisterHotKey.argtypes = (wintypes.HWND, ctypes.c_int, wintypes.UINT, wintypes.UINT)
user32.RegisterHotKey.restype = wintypes.BOOL
user32.UnregisterHotKey.argtypes = (wintypes.HWND, ctypes.c_int)
user32.UnregisterHotKey.restype = wintypes.BOOL
WM_HOTKEY = 0x0312
MOD_NOREPEAT = 0x4000
WCB_HOTKEY_ID = 0x5743
POLL_INTERVAL = 0.02  # 50 Hz polling to preserve 20 ms envelope samples without a Python audio callback


def parse_hotkey(text: str) -> tuple[int, int]:
    """Convert a key or key combination (e.g. F8, G, CTRL+F8) for the keyboard hook."""
    parts = [part.strip().upper() for part in text.split("+") if part.strip()]
    if not parts:
        raise ValueError("请录制一个键或组合键，例如 F8、G、CTRL+F8。")
    mods = 0
    for part in parts[:-1]:
        if part in ("CTRL", "CONTROL"):
            if mods & MOD_CONTROL:
                raise ValueError("快捷键中 Ctrl 不能重复。")
            mods |= MOD_CONTROL
        elif part == "ALT":
            if mods & MOD_ALT:
                raise ValueError("快捷键中 Alt 不能重复。")
            mods |= MOD_ALT
        elif part == "SHIFT":
            if mods & MOD_SHIFT:
                raise ValueError("快捷键中 Shift 不能重复。")
            mods |= MOD_SHIFT
        else:
            raise ValueError(f"不支持的修饰键：{part}。支持 Ctrl、Alt、Shift。")
    key_name = parts[-1]
    if key_name not in VK_MAP:
        raise ValueError(f"不支持的按键：{key_name}。请使用字母、数字、F1-F24（包括 F12）或常用控制键。")
    return mods, VK_MAP[key_name]


class GlobalHotkeyListener:
    """Global toggle listener.

    RegisterHotKey is the primary path: Windows posts WM_HOTKEY to this
    listener thread, avoiding cases where a low-level hook installs but does
    not reliably deliver the selected key. WH_KEYBOARD_LL remains a fallback
    for keys that another process has already registered globally.
    """
    def __init__(self, hotkey: str, event_queue: queue.Queue, event_name: str = "toggle_macro", hotkey_id: int = WCB_HOTKEY_ID):
        self.mods, self.vk = parse_hotkey(hotkey)
        self.event_queue = event_queue
        self.event_name = event_name
        self.hotkey_id = int(hotkey_id)
        self.thread = None
        self.thread_id = 0
        self.ready = threading.Event()
        self.error = None
        self.hook = None
        self.registered_hotkey = False
        self.method = "未注册"
        self.register_error = None
        self.pressed: set[int] = set()
        self._hook_proc = None  # keep callback alive for the entire hook lifetime

    def start(self):
        self.thread = threading.Thread(target=self._run, name="WCB-KeyboardHook", daemon=True)
        self.thread.start()
        if not self.ready.wait(3.0):
            raise RuntimeError("全局键盘监听线程启动超时。")
        if self.error:
            raise RuntimeError(self.error)

    def _queue_toggle(self):
        try:
            self.event_queue.put_nowait(self.event_name)
        except queue.Full:
            pass

    def _current_modifiers(self) -> int:
        keys = self.pressed
        mods = 0
        if any(vk in keys for vk in (VK_CONTROL, VK_LCONTROL, VK_RCONTROL)):
            mods |= MOD_CONTROL
        if any(vk in keys for vk in (VK_MENU, VK_LMENU, VK_RMENU)):
            mods |= MOD_ALT
        if any(vk in keys for vk in (VK_SHIFT, VK_LSHIFT, VK_RSHIFT)):
            mods |= MOD_SHIFT
        return mods

    def _callback(self, n_code, w_param, l_param):
        if n_code >= 0:
            try:
                data = ctypes.cast(l_param, ctypes.POINTER(KBDLLHOOKSTRUCT)).contents
                vk = int(data.vkCode)
                msg = int(w_param)
                if msg in (WM_KEYDOWN, WM_SYSKEYDOWN):
                    was_down = vk in self.pressed
                    self.pressed.add(vk)
                    if vk == self.vk and not was_down and self._current_modifiers() == self.mods:
                        self._queue_toggle()
                elif msg in (WM_KEYUP, WM_SYSKEYUP):
                    self.pressed.discard(vk)
            except Exception:
                # Never break the system keyboard chain because of our handler.
                pass
        return user32.CallNextHookEx(self.hook, n_code, w_param, l_param)

    def _message_loop(self):
        msg = MSG()
        while True:
            result = user32.GetMessageW(ctypes.byref(msg), None, 0, 0)
            if result == 0:
                break
            if result == -1:
                raise ctypes.WinError(ctypes.get_last_error())
            if self.registered_hotkey and msg.message == WM_HOTKEY and int(msg.wParam) == self.hotkey_id:
                self._queue_toggle()

    def _run(self):
        self.thread_id = int(kernel32.GetCurrentThreadId())
        hooked = False
        try:
            msg = MSG()
            # Force creation of this thread's queue before registering a
            # thread-owned hotkey (hWnd=None delivers WM_HOTKEY here).
            user32.PeekMessageW(ctypes.byref(msg), None, 0, 0, 0)

            modifiers = self.mods | MOD_NOREPEAT
            if user32.RegisterHotKey(None, self.hotkey_id, modifiers, self.vk):
                self.registered_hotkey = True
                self.method = "RegisterHotKey（Windows全局快捷键）"
                self.ready.set()
                self._message_loop()
                return

            self.register_error = ctypes.get_last_error()
            # Fallback for keys that Windows or another application already
            # reserved through RegisterHotKey.
            self._hook_proc = HOOKPROC(self._callback)
            module = kernel32.GetModuleHandleW(None)
            self.hook = user32.SetWindowsHookExW(WH_KEYBOARD_LL, self._hook_proc, module, 0)
            if not self.hook:
                hook_error = ctypes.get_last_error()
                raise RuntimeError(
                    f"RegisterHotKey 注册失败（{self.register_error}），"
                    f"低级键盘钩子也失败（{hook_error}）。"
                )
            hooked = True
            self.method = "WH_KEYBOARD_LL（备用监听）"
            self.ready.set()
            self._message_loop()
        except Exception as exc:
            self.error = str(exc)
            self.ready.set()
        finally:
            if self.registered_hotkey:
                user32.UnregisterHotKey(None, self.hotkey_id)
                self.registered_hotkey = False
            if hooked and self.hook:
                user32.UnhookWindowsHookEx(self.hook)
            self.hook = None
            self._hook_proc = None

    def stop(self):
        if self.thread and self.thread.is_alive() and self.thread_id:
            user32.PostThreadMessageW(self.thread_id, WM_QUIT, 0, 0)
            self.thread.join(timeout=1.0)


def _send_inputs(items: list[tuple[int, bool]]) -> bool:
    """Send (virtual-key, key-up?) events. Only call while WoW is foreground."""
    arr_type = INPUT * len(items)
    arr = arr_type()
    for i, (vk, key_up) in enumerate(items):
        arr[i].type = INPUT_KEYBOARD
        arr[i].ki = KEYBDINPUT(
            wVk=vk,
            wScan=0,
            dwFlags=KEYEVENTF_KEYUP if key_up else 0,
            time=0,
            dwExtraInfo=0,
        )
    sent = user32.SendInput(len(items), arr, ctypes.sizeof(INPUT))
    return sent == len(items)


def release_key(vk: int) -> bool:
    """Send an explicit key-up as a fail-safe, even if the key may already be up."""
    return _send_inputs([(vk, True)])


def send_key(vk: int) -> bool:
    """Send a short, explicitly released key tap. The key-up is attempted in finally."""
    down_ok = _send_inputs([(vk, False)])
    if not down_ok:
        # A partial/injected state is unlikely, but still send key-up defensively.
        release_key(vk)
        return False
    up_ok = False
    try:
        time.sleep(INJECTED_KEY_HOLD_SECONDS)
    finally:
        up_ok = release_key(vk)
    return up_ok


def send_internal_status_chord(fn_vk: int) -> bool:
    """Send one addon-only Ctrl+Alt+Shift+Fn binding as paced key events."""
    pressed: list[int] = []
    ok = True
    try:
        for vk in STATUS_MODIFIERS:
            if not _send_inputs([(vk, False)]):
                ok = False
                break
            pressed.append(vk)
            time.sleep(STATUS_CHORD_STEP_SECONDS)
        if ok:
            if not _send_inputs([(fn_vk, False)]):
                ok = False
            else:
                time.sleep(STATUS_CHORD_STEP_SECONDS)
                if not _send_inputs([(fn_vk, True)]):
                    ok = False
    finally:
        for vk in reversed(pressed):
            if not _send_inputs([(vk, True)]):
                ok = False
            time.sleep(0.004)
    return ok


def send_status_chord(running: bool) -> bool:
    return send_internal_status_chord(VK_F11 if running else VK_F10)


def send_fishing_monitor_chord(active: bool) -> bool:
    # Reserved by the addon: Ctrl+Alt+Shift+F7 = monitor on; F6 = monitor off.
    return send_internal_status_chord(0x76 if active else 0x75)


def foreground_process_name() -> str:
    hwnd = user32.GetForegroundWindow()
    if not hwnd:
        return ""
    pid = wintypes.DWORD()
    user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
    if not pid.value:
        return ""
    handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid.value)
    if not handle:
        return ""
    try:
        size = wintypes.DWORD(32768)
        buf = ctypes.create_unicode_buffer(size.value)
        if kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return Path(buf.value).name.lower()
        return ""
    finally:
        kernel32.CloseHandle(handle)


def wow_is_foreground() -> bool:
    # Forever international beta uses WowB.exe; the China beta may use Wow.exe.
    return foreground_process_name() in {"wow.exe", "wowb.exe"}


WM_KEYDOWN = 0x0100
WM_KEYUP = 0x0101
user32.EnumWindows.argtypes = (WNDENUMPROC, wintypes.LPARAM)
user32.EnumWindows.restype = wintypes.BOOL
user32.IsWindowVisible.argtypes = (wintypes.HWND,)
user32.IsWindowVisible.restype = wintypes.BOOL
user32.GetWindowTextLengthW.argtypes = (wintypes.HWND,)
user32.GetWindowTextLengthW.restype = ctypes.c_int
user32.GetWindowTextW.argtypes = (wintypes.HWND, wintypes.LPWSTR, ctypes.c_int)
user32.GetWindowTextW.restype = ctypes.c_int
user32.PostMessageW.argtypes = (wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM)
user32.PostMessageW.restype = wintypes.BOOL
user32.MapVirtualKeyW.argtypes = (wintypes.UINT, wintypes.UINT)
user32.MapVirtualKeyW.restype = wintypes.UINT
user32.IsWindow.argtypes = (wintypes.HWND,)
user32.IsWindow.restype = wintypes.BOOL

def process_name_by_pid(pid: int) -> str:
    handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, int(pid))
    if not handle:
        return ""
    try:
        size = wintypes.DWORD(32768)
        buf = ctypes.create_unicode_buffer(size.value)
        if kernel32.QueryFullProcessImageNameW(handle, 0, buf, ctypes.byref(size)):
            return Path(buf.value).name.lower()
        return ""
    finally:
        kernel32.CloseHandle(handle)

def enumerate_wow_windows() -> list[dict]:
    """Enumerate visible Forever/Retail WoW windows for process audio monitoring."""
    result: list[dict] = []
    foreground = user32.GetForegroundWindow()
    def callback(hwnd, _lparam):
        if not user32.IsWindowVisible(hwnd):
            return True
        length = user32.GetWindowTextLengthW(hwnd)
        title_buf = ctypes.create_unicode_buffer(min(max(length + 1, 2), 1024))
        user32.GetWindowTextW(hwnd, title_buf, len(title_buf))
        pid = wintypes.DWORD(0)
        user32.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if not pid.value:
            return True
        exe = process_name_by_pid(pid.value)
        if exe not in {"wow.exe", "wowb.exe"}:
            return True
        title = title_buf.value.strip() or exe
        result.append({
            "hwnd": int(hwnd), "pid": int(pid.value), "exe": exe, "title": title,
            "display": f"{title} · {exe} · PID {pid.value}",
            "foreground": int(hwnd) == int(foreground or 0),
        })
        return True
    cb = WNDENUMPROC(callback)
    user32.EnumWindows(cb, 0)
    result.sort(key=lambda item: (not item["foreground"], item["title"].lower(), item["pid"]))
    return result

def is_target_window_alive(hwnd: int, pid: int) -> bool:
    """Return True only while the original WoW window still belongs to its PID."""
    try:
        if not hwnd or not user32.IsWindow(wintypes.HWND(hwnd)):
            return False
        current_pid = wintypes.DWORD(0)
        user32.GetWindowThreadProcessId(wintypes.HWND(hwnd), ctypes.byref(current_pid))
        if int(current_pid.value) != int(pid):
            return False
        return process_name_by_pid(int(pid)) in {"wow.exe", "wowb.exe"}
    except Exception:
        return False

def send_window_key(hwnd: int, vk: int) -> tuple[bool, str]:
    """Post a key-down/key-up pair to the selected WoW window, like FishingSpace v7."""
    if not user32.IsWindow(hwnd):
        return False, "目标游戏窗口已不存在，请刷新游戏窗口列表。"
    scan = int(user32.MapVirtualKeyW(int(vk), 0))
    extended = 1 << 24 if int(vk) in {0x21, 0x22, 0x23, 0x24, 0x25, 0x26, 0x27, 0x28, 0x2D, 0x2E} else 0
    down_lparam = 1 | (scan << 16) | extended
    up_lparam = down_lparam | (1 << 30) | (1 << 31)
    ctypes.set_last_error(0)
    down_ok = bool(user32.PostMessageW(hwnd, WM_KEYDOWN, int(vk), down_lparam))
    down_err = ctypes.get_last_error()
    time.sleep(0.035)
    ctypes.set_last_error(0)
    up_ok = bool(user32.PostMessageW(hwnd, WM_KEYUP, int(vk), up_lparam))
    up_err = ctypes.get_last_error()
    if down_ok and up_ok:
        return True, "按键消息已提交；游戏是否处理取决于输入方式。"
    error = down_err or up_err
    if error == 5:
        return False, "Windows 拒绝发送（可能是游戏以管理员权限运行）；请让辅助程序与游戏使用相同权限。"
    return False, f"PostMessage 发送失败，Windows 错误码：{error}"


def get_cursor_pos() -> tuple[int, int] | None:
    pt = wintypes.POINT()
    if user32.GetCursorPos(ctypes.byref(pt)):
        return int(pt.x), int(pt.y)
    return None


def get_screen_pixel(x: int, y: int) -> tuple[int, int, int] | None:
    hdc = user32.GetDC(None)
    if not hdc:
        return None
    try:
        value = int(gdi32.GetPixel(hdc, x, y))
        if value == CLR_INVALID:
            return None
        # COLORREF is 0x00BBGGRR.
        return value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF
    finally:
        user32.ReleaseDC(None, hdc)


def classify_pixel(rgb: tuple[int, int, int] | None) -> str:
    if rgb is None:
        return "unknown"
    r, g, b = rgb

    # Classify by dominant channels, not one brittle fixed cutoff. This also
    # tolerates the lower red values seen in Windows GetPixel samples such as
    # RGB=(144, 34, 40), which previously alternated between idle and unknown.
    # GCD yellow: red + green, with a comparatively low blue channel.
    if r >= 105 and g >= 90 and b <= 110 and r >= g * 0.50 and g >= b * 1.45:
        return "gcd"

    # Real combat green: green is clearly dominant.
    if g >= 110 and g >= r * 1.45 and g >= b * 1.35:
        return "combat"

    # Hostile target outside combat: the addon's dedicated magenta sensor.
    if r >= 105 and b >= 105 and g <= 115 and min(r, b) >= max(g * 1.45, 95):
        return "hostile"

    # Cyan: the addon says our own character is in the fishing-wait phase.
    # Green and blue must both be strong; this remains distinct from pure-blue chat.
    if g >= 130 and b >= 150 and g >= r * 1.45 and b >= r * 1.65 and b >= g * 0.90:
        return "fishing_ready"

    # Chat focus blue: blue is clearly dominant.
    if b >= 115 and b >= r * 1.40 and b >= g * 1.35:
        return "chat"

    # Idle red: use channel dominance and a lower minimum red threshold.
    if r >= 100 and r >= g * 1.50 and r >= b * 1.30 and g <= 120 and b <= 130:
        return "idle"

    return "unknown"


def load_settings(path: Path) -> dict:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else {}
    except (OSError, json.JSONDecodeError):
        return {}


def save_settings(path: Path, data: dict) -> None:
    """Atomically persist settings beside the helper script."""
    path.parent.mkdir(parents=True, exist_ok=True)
    temp_path = path.with_name(path.name + ".tmp")
    payload = json.dumps(data, ensure_ascii=False, indent=2)
    temp_path.write_text(payload, encoding="utf-8")
    os.replace(temp_path, path)


# ---- Standalone pygame/SDL_mixer audio playback ----
# This backend does NOT automate Windows Media Player and does NOT use COM or MCI.
# pygame bundles SDL_mixer and MP3 decoding support in its Windows wheel.
class PygameMusicAudio:
    """Play one local music file in a loop using pygame.mixer (no WMP/COM/MCI)."""
    SUPPORTED_EXTENSIONS = {".mp3", ".wav", ".ogg", ".flac"}

    def __init__(self):
        self.opened_path = None
        self.playing = False
        self.last_volume = 50
        self._pygame = None
        self._lock = threading.RLock()

    def _load_pygame(self):
        if self._pygame is None:
            os.environ.setdefault("PYGAME_HIDE_SUPPORT_PROMPT", "1")
            try:
                import pygame
            except Exception as exc:
                raise RuntimeError(
                    "未找到 pygame 音频引擎。请先运行 Install_Audio_Engine.bat，"
                    "安装完成后重新启动本程序。原有 BGM 文件路径和音量设置无需更改。"
                ) from exc
            self._pygame = pygame
        return self._pygame

    def _ensure_mixer(self):
        pygame = self._load_pygame()
        if not pygame.mixer.get_init():
            # A moderate buffer avoids excessive latency while remaining stable
            # on typical Windows shared-mode audio devices.
            pygame.mixer.init(frequency=44100, size=-16, channels=2, buffer=1024)
        return pygame

    def start_loop(self, filename: str, volume: int):
        path = Path(filename).expanduser()
        if not path.is_file():
            raise FileNotFoundError(f"找不到音频文件：{path}")
        suffix = path.suffix.lower()
        if suffix not in self.SUPPORTED_EXTENSIONS:
            raise ValueError("内置播放器支持 MP3、WAV、OGG 和 FLAC；WMA 暂不支持。")
        path_text = str(path.resolve())
        value = max(0, min(100, int(volume)))

        with self._lock:
            pygame = self._ensure_mixer()
            try:
                if self.playing and self.opened_path == path_text and pygame.mixer.music.get_busy():
                    pygame.mixer.music.set_volume(value / 100.0)
                    self.last_volume = value
                    return

                pygame.mixer.music.stop()
                pygame.mixer.music.load(path_text)
                pygame.mixer.music.set_volume(value / 100.0)
                pygame.mixer.music.play(loops=-1)

                # Confirm the mixer accepted playback. MP3 decoding/device errors
                # are surfaced here instead of claiming success prematurely.
                if not pygame.mixer.music.get_busy():
                    raise RuntimeError(
                        "pygame 已接受播放命令，但音频流未进入播放状态。"
                        "请检查 Windows 输出设备、文件编码以及 pygame 安装。"
                    )
                self.opened_path = path_text
                self.playing = True
                self.last_volume = value
            except Exception:
                try:
                    pygame.mixer.music.stop()
                except Exception:
                    pass
                self.opened_path = None
                self.playing = False
                raise

    def set_volume(self, volume: int):
        value = max(0, min(100, int(volume)))
        with self._lock:
            if self._pygame is not None and self._pygame.mixer.get_init() and self.playing:
                self._pygame.mixer.music.set_volume(value / 100.0)
            self.last_volume = value

    def stop(self):
        with self._lock:
            try:
                if self._pygame is not None and self._pygame.mixer.get_init():
                    self._pygame.mixer.music.stop()
                    self._pygame.mixer.quit()
            finally:
                self.opened_path = None
                self.playing = False

    def host_state(self):
        with self._lock:
            if not self.playing:
                return "stopped", ""
            if self._pygame is None or not self._pygame.mixer.get_init():
                return "failed", "pygame mixer 未初始化。"
            try:
                if self._pygame.mixer.music.get_busy():
                    return "ready", "pygame/SDL_mixer 正在播放"
                return "failed", "pygame mixer 已停止播放；检查音频设备或解码错误。"
            except Exception as exc:
                return "failed", f"pygame mixer 状态检查失败：{exc}"

    def shutdown(self):
        self.stop()

class FishingAudioMonitor(threading.Thread):
    """Monitor only the selected process tree's audio level."""
    def __init__(self, stop_event, out_queue, hwnd, target_pid, threshold_db, jump_db, cooldown_s,
                 trigger_vk, trigger_key_name, trigger_count, trigger_interval_min_s, trigger_interval_max_s,
                 dry_run, detection_mode="sound", match_threshold=0.86, min_gain_db=9.0, fishing_ready_event=None):
        super().__init__(daemon=True)
        self.stop_event = stop_event
        self.out_queue = out_queue
        self.hwnd = hwnd
        self.target_pid = target_pid
        self.threshold_db = threshold_db
        self.jump_db = jump_db
        self.cooldown_s = cooldown_s
        self.trigger_vk = int(trigger_vk)
        self.trigger_key_name = str(trigger_key_name).upper()
        self.trigger_count = int(trigger_count)
        self.trigger_interval_min_s = float(trigger_interval_min_s)
        self.trigger_interval_max_s = float(trigger_interval_max_s)
        self.dry_run = dry_run
        self.detection_mode = str(detection_mode or "sound")
        self.match_threshold = float(match_threshold)
        self.min_gain_db = float(min_gain_db)
        self.fishing_ready_event = fishing_ready_event or threading.Event()
        self._capture = None
        self._audio_level_history = deque(maxlen=900)
        self._audio_level_lock = threading.Lock()

    def _copy_audio_level_history(self):
        with self._audio_level_lock:
            return list(self._audio_level_history)

    def emit(self, kind, *values):
        self.out_queue.put((kind, *values))

    def send_trigger_sequence(self, count=None, source="音量触发"):
        """Send a configurable key sequence; cancel it when this monitor session ends."""
        count = self.trigger_count if count is None else int(count)
        actual_delays = []
        for index in range(count):
            if self.stop_event.is_set() or not is_target_window_alive(self.hwnd, self.target_pid):
                return
            ok, msg = send_window_key(self.hwnd, self.trigger_vk)
            if not ok:
                self.emit("fish_send_result", f"{source}：第 {index + 1}/{count} 次按键发送失败：{msg}")
                return
            if index < count - 1:
                # Draw a fresh delay for every gap in the sequence; it is interruptible.
                delay = random.uniform(self.trigger_interval_min_s, self.trigger_interval_max_s)
                actual_delays.append(delay)
                if self.stop_event.wait(delay):
                    return
        interval_text = (
            f"，随机间隔范围 {self.trigger_interval_min_s*1000:.0f}–{self.trigger_interval_max_s*1000:.0f} ms"
            f"，本次实际间隔 {', '.join(f'{value*1000:.0f}' for value in actual_delays)} ms"
            if actual_delays else ""
        )
        self.emit(
            "fish_send_result",
            f"{source}：已提交 {count} 次 {self.trigger_key_name}{interval_text}。"
            "目标程序是否处理，仍取决于其输入方式。"
        )

    def run(self):
        try:
            if ProcessAudioCapture is None or PacCaptureMode is None:
                raise RuntimeError(f"缺少 process-audio-capture 依赖：{PROCESS_AUDIO_IMPORT_ERROR}")
            if ctypes.sizeof(ctypes.c_void_p) != 8:
                raise RuntimeError("当前 Python 是 32 位版本。进程级音频捕获需要 64 位 Python，请安装 64 位 Python 后重新启动。")
            if not ProcessAudioCapture.is_supported():
                raise RuntimeError("当前 Windows 不支持进程级音频捕获，或 ProcessAudioCapture.dll 未正确安装。请确认使用 Windows 11、64 位 Python，并检查依赖安装日志。")

            templates = []
            if self.detection_mode == "sound":
                if FISH_SOUND_MATCH_IMPORT_ERROR is not None or load_templates is None:
                    raise RuntimeError(f"鱼漂音效识别模块加载失败：{FISH_SOUND_MATCH_IMPORT_ERROR}")
                template_path = Path(__file__).resolve().parent / "fishing_samples" / "fishing_sound_templates.json"
                templates = load_templates(template_path)
            self._capture = ProcessAudioCapture(
                pid=self.target_pid,
                output_path=None,
                mode=PacCaptureMode.INCLUDE,
                # ProcessAudioCapture already exposes the current process-loopback RMS level.
                # Poll it below; no Python audio callback or microphone-input stream is opened.
                level_callback=None,
            )
            self._capture.start()
            mode_label = (
                "闲置超时三段信号 + Forever Fishing 鱼漂音效包络识别"
                if self.detection_mode == "sound"
                else "闲置超时三段信号 + 普通音量跃升备用模式"
            )
            template_note = f"；已加载 {len(templates)} 份真实鱼漂样本" if self.detection_mode == "sound" else ""
            self.emit("fish_started", f"正在监听所选程序音频（PID {self.target_pid}）；模式={mode_label}{template_note}；触发键={self.trigger_key_name}。")

            baseline = None
            sample_count = 0
            last_trigger = -1e9
            latched = False
            below_since = None
            alpha = 0.018  # slow baseline tracking; about 2.3 s time constant

            # Real fish-bite templates remain active alongside the restored
            # addon-generated three-pulse idle-time signal. Ordinary volume mode
            # remains available as a separate backup setting.
            sound_candidate_start = None
            sound_candidate_baseline = -60.0
            sound_candidate_peak = -60.0
            sound_candidate_block_until = 0.0
            sound_latched = False
            sound_last_match_at = -1e9
            sound_window_frames = 100  # 2.0 s at 50 Hz; templates are 1.8 s.

            # Legacy idle-time signal path: the addon plays a private three-pulse
            # cue after the configured idle delay. Recognize that cue separately
            # from real Forever Fishing bite sounds so both modes can coexist.
            fishing_onsets = []
            fishing_pulse_durations = []
            fishing_pulse_start = None
            fishing_high_prev = False
            fishing_signature_lock_until = 0.0
            pending_volume_trigger = None
            fishing_expected_intervals = (0.24, 0.36)
            fishing_interval_tolerances = (0.12, 0.14)
            fishing_high_floor_db = -52.0
            fishing_high_ceiling_db = -24.0
            fishing_relative_threshold_db = 4.5
            fishing_pulse_min_s = 0.055
            fishing_pulse_max_s = 0.23

            def reset_fishing_candidate():
                nonlocal fishing_onsets, fishing_pulse_durations, fishing_pulse_start
                fishing_onsets = []
                fishing_pulse_durations = []
                fishing_pulse_start = None

            def dispatch_volume_trigger(trigger_db, trigger_baseline, trigger_now):
                nonlocal latched, last_trigger, below_since
                if trigger_now - last_trigger < self.cooldown_s:
                    return
                latched = True
                last_trigger = trigger_now
                below_since = None
                if self.dry_run:
                    self.emit(
                        "fish_trigger", trigger_db, trigger_baseline,
                        "模拟模式：检测到所选程序音量跃升，没有发送按键。"
                    )
                else:
                    self.emit(
                        "fish_trigger", trigger_db, trigger_baseline,
                        f"音量触发：发送 {self.trigger_count} 次 {self.trigger_key_name}（每次间隔随机 {self.trigger_interval_min_s*1000:.0f}–{self.trigger_interval_max_s*1000:.0f} ms）。"
                    )
                    threading.Thread(
                        target=self.send_trigger_sequence,
                        kwargs={"count": self.trigger_count, "source": "音量触发"},
                        daemon=True,
                    ).start()

            def dispatch_fishing_trigger(trigger_db, trigger_baseline, trigger_now):
                nonlocal latched, last_trigger, below_since, pending_volume_trigger, fishing_signature_lock_until
                nonlocal sound_candidate_start, sound_candidate_peak, sound_candidate_block_until
                pending_volume_trigger = None
                fishing_signature_lock_until = trigger_now + 0.10
                latched = True
                last_trigger = trigger_now
                below_since = None
                # Discard the synthetic cue from the real-bite envelope matcher.
                sound_candidate_start = None
                sound_candidate_peak = -60.0
                sound_candidate_block_until = trigger_now + 0.55
                if self.dry_run:
                    self.emit(
                        "fish_signal", trigger_db, trigger_baseline,
                        f"测试模式：识别到鱼竿闲置超时专用三段信号；本次应发送 1 次 {self.trigger_key_name}，但未实际发送。"
                    )
                else:
                    self.emit(
                        "fish_signal", trigger_db, trigger_baseline,
                        f"已识别鱼竿闲置超时专用三段信号，发送 1 次 {self.trigger_key_name}。"
                    )
                    threading.Thread(
                        target=self.send_trigger_sequence,
                        kwargs={"count": 1, "source": "鱼竿闲置超时自动触发"},
                        daemon=True,
                    ).start()

            def dispatch_sound_match(trigger_db, trigger_baseline, trigger_now, template_name, score, gain_db):
                nonlocal latched, last_trigger, below_since, sound_latched, sound_last_match_at
                latched = True
                sound_latched = True
                sound_last_match_at = trigger_now
                last_trigger = trigger_now
                below_since = None
                description = (
                    f"匹配样本={template_name}；包络相似度={score:.3f}；"
                    f"相对背景增幅={gain_db:.1f} dB；本轮仅发送 1 次 {self.trigger_key_name}。"
                )
                if self.dry_run:
                    self.emit("fish_sound_match", trigger_db, trigger_baseline, score, gain_db, template_name,
                              "测试模式：" + description + "未实际发送按键。")
                else:
                    self.emit("fish_sound_match", trigger_db, trigger_baseline, score, gain_db, template_name,
                              "已识别鱼漂上钩音效：" + description)
                    threading.Thread(
                        target=self.send_trigger_sequence,
                        kwargs={"count": 1, "source": "鱼漂上钩音效识别"},
                        daemon=True,
                    ).start()

            next_target_check = 0.0
            while not self.stop_event.is_set():
                now_for_target_check = time.monotonic()
                if now_for_target_check >= next_target_check:
                    if not is_target_window_alive(self.hwnd, self.target_pid):
                        self.emit(
                            "fish_disconnected",
                            f"检测到魔兽窗口或进程已退出（原 PID {self.target_pid}）；监控保持开启，正在重新搜索。",
                        )
                        break
                    next_target_check = now_for_target_check + 0.5

                # Poll the native meter directly. It also reports silence (-60 dB),
                # allowing the trigger latch to re-arm after the sound stops.
                current_db = float(self._capture.level_db)
                sample_time = time.monotonic()
                with self._audio_level_lock:
                    self._audio_level_history.append((sample_time, current_db))

                sample_count += 1
                if baseline is None:
                    baseline = current_db
                if sample_count < 20:  # ~1 second warm-up
                    baseline = 0.75 * baseline + 0.25 * current_db
                    self.emit("fish_level", current_db, baseline)
                    self.stop_event.wait(POLL_INTERVAL)
                    continue

                now = sample_time

                # Detect the addon's legacy three-pulse idle-time cue. This is
                # independent of the four real bite templates and sends exactly
                # one configured key for each completed cue.
                fishing_high = (
                    fishing_high_floor_db <= current_db <= fishing_high_ceiling_db
                    and (current_db - baseline) >= fishing_relative_threshold_db
                    and now >= fishing_signature_lock_until
                )

                if fishing_high and not fishing_high_prev:
                    if fishing_onsets:
                        interval_index = len(fishing_onsets) - 1
                        if interval_index >= len(fishing_expected_intervals):
                            reset_fishing_candidate()
                        else:
                            expected = fishing_expected_intervals[interval_index]
                            tolerance = fishing_interval_tolerances[interval_index]
                            actual = now - fishing_onsets[-1]
                            previous_pulse_valid = (
                                len(fishing_pulse_durations) == len(fishing_onsets)
                                and fishing_pulse_min_s <= fishing_pulse_durations[-1] <= fishing_pulse_max_s
                            )
                            if not previous_pulse_valid or abs(actual - expected) > tolerance:
                                reset_fishing_candidate()
                    if not fishing_onsets:
                        fishing_onsets = [now]
                        fishing_pulse_durations = []
                    else:
                        fishing_onsets.append(now)
                    fishing_pulse_start = now

                elif not fishing_high and fishing_high_prev and fishing_pulse_start is not None:
                    pulse_duration = now - fishing_pulse_start
                    fishing_pulse_durations.append(pulse_duration)
                    fishing_pulse_start = None
                    if not (fishing_pulse_min_s <= pulse_duration <= fishing_pulse_max_s):
                        reset_fishing_candidate()

                elif fishing_high and fishing_pulse_start is not None:
                    if now - fishing_pulse_start > fishing_pulse_max_s:
                        reset_fishing_candidate()

                fishing_high_prev = fishing_high

                if fishing_onsets and not fishing_high and fishing_pulse_start is None:
                    expected_index = len(fishing_onsets) - 1
                    if expected_index < len(fishing_expected_intervals):
                        latest_allowed = (
                            fishing_expected_intervals[expected_index]
                            + fishing_interval_tolerances[expected_index]
                        )
                        if now - fishing_onsets[-1] > latest_allowed:
                            reset_fishing_candidate()

                if len(fishing_onsets) == 3 and len(fishing_pulse_durations) == 3:
                    if all(fishing_pulse_min_s <= d <= fishing_pulse_max_s for d in fishing_pulse_durations):
                        dispatch_fishing_trigger(current_db, baseline, now)
                    reset_fishing_candidate()

                is_jump = False
                if self.detection_mode == "sound":
                    # The addon publishes an explicit cyan pixel state while our
                    # character is in its own fishing-wait phase. This gates all
                    # sound matching, eliminating detections while not fishing.
                    fishing_ready = self.fishing_ready_event.is_set()
                    if not fishing_ready:
                        sound_candidate_start = None
                        sound_candidate_peak = -60.0
                        sound_candidate_baseline = baseline
                        sound_candidate_block_until = 0.0
                        sound_latched = False
                    elif (fishing_onsets or fishing_high or now < sound_candidate_block_until):
                        sound_candidate_start = None
                        sound_candidate_peak = -60.0
                    elif not sound_latched:
                        if sound_candidate_start is None:
                            # Start on a modest envelope rise and backdate slightly
                            # to include the soft attack preceding the threshold.
                            if current_db >= -55.0 and (current_db - baseline) >= 2.5:
                                sound_candidate_start = now - 0.08
                                sound_candidate_baseline = baseline
                                sound_candidate_peak = current_db
                        else:
                            sound_candidate_peak = max(sound_candidate_peak, current_db)
                            candidate_age = now - sound_candidate_start
                            if candidate_age >= 2.02 and now >= sound_candidate_block_until:
                                points = self._copy_audio_level_history()
                                input_window = sample_level_window(
                                    points, sound_candidate_start, sound_window_frames
                                ) if sample_level_window else None
                                if input_window is not None:
                                    template_name, score, offset_frames = best_template_match(input_window, templates)
                                    gain_db = sound_candidate_peak - sound_candidate_baseline
                                    if gain_db >= self.min_gain_db and score >= self.match_threshold:
                                        dispatch_sound_match(
                                            current_db, sound_candidate_baseline, now,
                                            template_name or "未知样本", score, gain_db
                                        )
                                    else:
                                        self.emit(
                                            "fish_sound_candidate", score, gain_db, template_name or "无匹配",
                                            f"候选声音未通过过滤（需要相似度≥{self.match_threshold:.2f}、音量优势≥{self.min_gain_db:.1f} dB）。"
                                        )
                                sound_candidate_start = None
                                sound_candidate_peak = -60.0
                                sound_candidate_block_until = now + 0.45
                            elif candidate_age > 2.50:
                                sound_candidate_start = None
                                sound_candidate_peak = -60.0
                                sound_candidate_block_until = now + 0.35
                else:
                    # Backup mode: conventional process-volume jump detection.
                    is_jump = (
                        current_db >= self.threshold_db
                        and (current_db - baseline) >= self.jump_db
                    )
                    if latched:
                        if current_db < (self.threshold_db - 5.0):
                            if below_since is None:
                                below_since = now
                            elif now - below_since >= 0.45:
                                latched = False
                                below_since = None
                        else:
                            below_since = None
                    elif is_jump and (now - last_trigger >= self.cooldown_s):
                        signature_pending = bool(fishing_onsets or fishing_high or fishing_pulse_start is not None)
                        if signature_pending:
                            if pending_volume_trigger is None:
                                pending_volume_trigger = (current_db, baseline)
                        else:
                            if pending_volume_trigger is not None:
                                trigger_db, trigger_baseline = pending_volume_trigger
                                pending_volume_trigger = None
                                dispatch_volume_trigger(trigger_db, trigger_baseline, now)
                            else:
                                dispatch_volume_trigger(current_db, baseline, now)
                    elif (pending_volume_trigger is not None
                          and not (fishing_onsets or fishing_high or fishing_pulse_start is not None)
                          and now - last_trigger >= self.cooldown_s):
                        trigger_db, trigger_baseline = pending_volume_trigger
                        pending_volume_trigger = None
                        dispatch_volume_trigger(trigger_db, trigger_baseline, now)

                if not is_jump:
                    baseline = (1.0 - alpha) * baseline + alpha * current_db
                self.emit("fish_level", current_db, baseline)
                self.stop_event.wait(POLL_INTERVAL)

        except Exception as exc:
            # A process can exit between the liveness check and a native audio read.
            # Treat that as a reconnectable disconnect, not a fatal monitor failure.
            if not self.stop_event.is_set() and not is_target_window_alive(self.hwnd, self.target_pid):
                self.emit(
                    "fish_disconnected",
                    f"魔兽进程（PID {self.target_pid}）在音频监听期间退出；监控保持开启，正在重新搜索。",
                )
            elif not self.stop_event.is_set():
                self.emit("fish_error", f"进程音频监听出错：{exc}\n{traceback.format_exc(limit=3)}")
        finally:
            if self._capture is not None:
                try:
                    self._capture.stop()
                except Exception as exc:
                    # Cleanup noise during a requested stop or process exit should
                    # not turn an otherwise recoverable disconnect into a fatal error.
                    if not self.stop_event.is_set() and is_target_window_alive(self.hwnd, self.target_pid):
                        self.emit("fish_error", f"停止进程音频捕获时出错：{exc}")
            self.emit("fish_finished")


class BridgeApp:
    def __init__(self, root: tk.Tk):
        self.root = root
        root.title("BGM")
        root.geometry("820x980")
        root.minsize(740, 820)

        self.base_dir = Path(__file__).resolve().parent
        self.settings_path = self.base_dir / "settings.json"
        self.settings = load_settings(self.settings_path)

        # Release a possibly-stuck key from an older helper instance.
        startup_key = VK_MAP.get(str(self.settings.get("key", "G")).strip().upper())
        if startup_key is not None:
            release_key(startup_key)

        self.macro_active = False
        self.gcd_paused = False  # Temporary send gate; never clears macro_active.
        self.combat_was_active = False
        self.unknown_since = None  # Briefly tolerate one-off unreadable pixel samples.
        self.last_mode = "unknown"
        self.next_key_at = 0.0
        self.after_id = None
        self.next_state_check = 0.0
        self.auto_forward_enabled_var = tk.BooleanVar(value=bool(self.settings.get("auto_forward_enabled", True)))
        self.auto_forward_hold_var = tk.StringVar(value=str(self.settings.get("auto_forward_hold_s", 0.8)))
        # Match the player's in-game Toggle Autorun binding; default is backslash (\).
        self.auto_forward_key_var = tk.StringVar(value=str(self.settings.get("auto_forward_key", "\\")))
        self.auto_forward_w_started = None
        self.auto_forward_w_was_down = False
        self.auto_forward_s_was_down = False
        self.auto_forward_active = False
        self.auto_forward_hostile_block_logged = False
        # A W hold that overlaps combat/chat/hostile-target state or a focus
        # loss must never be counted after the blocking state ends. Require W
        # to be released first.
        self.auto_forward_blocked_until_w_release = False
        self.calibrating = False
        self.closing = False
        self.last_sent_vk = None
        self.pending_addon_state = False
        self.bgm_player = PygameMusicAudio()
        self.bgm_error_logged = False

        # Integrated FishingSpace/SoundJumpKey process-audio monitor.
        self.fish_events = queue.Queue()
        self.fish_monitor = None
        self.fish_stop_event = None
        self.fish_monitor_active = False
        self.fish_monitor_starting = False
        # requested is the user's intent for this session. It remains True across
        # process exits/restarts, but every manual or combat/chat stop clears it.
        self.fish_monitor_requested = False
        self.fish_monitor_config = None
        self.fish_next_process_scan = 0.0
        self.fish_connection_lost = False
        self.fish_target_pid = None
        self.fish_waiting_logged = False
        self.pending_fishing_status = None
        self.last_fishing_status_notify = 0.0
        self.fish_windows = []
        self.fish_ready_event = threading.Event()
        self.fish_ready_last_state = None

        self.key_var = tk.StringVar(value=str(self.settings.get("key", "G")).upper())
        self.min_var = tk.StringVar(value=str(self.settings.get("min_ms", 97)))
        self.max_var = tk.StringVar(value=str(self.settings.get("max_ms", 128)))
        saved_hotkey = str(self.settings.get("toggle_hotkey", "F8")).strip().upper()
        # Older builds sometimes saved Alt as an apparent mandatory modifier.
        # Migrate that setting once: Alt is optional and is never auto-added.
        saved_parts = [part.strip() for part in saved_hotkey.split("+") if part.strip()]
        if len(saved_parts) > 1 and "ALT" in saved_parts[:-1]:
            saved_parts.remove("ALT")
            saved_hotkey = "+".join(saved_parts)
            self.settings["toggle_hotkey"] = saved_hotkey
        self.toggle_hotkey_var = tk.StringVar(value=saved_hotkey or "F8")
        self.fishing_hotkey_var = tk.StringVar(value=str(self.settings.get("fishing_toggle_hotkey", "F9")).strip().upper() or "F9")
        # Explicit enable switch for the fishing monitor hotkey. The monitor can
        # still be started/stopped with the UI buttons when this is disabled.
        self.fishing_hotkey_enabled_var = tk.BooleanVar(
            value=bool(self.settings.get("fishing_hotkey_enabled", True))
        )
        self.hotkey_queue = queue.Queue()
        self.hotkey_listener = None
        self.fishing_hotkey_listener = None
        self.capture_target = None
        self.x_var = tk.StringVar(value=str(self.settings.get("pixel_x", "")))
        self.y_var = tk.StringVar(value=str(self.settings.get("pixel_y", "")))
        # Calibration is persistent. Validate the saved pair once at startup so
        # the UI does not falsely claim "uncalibrated" when settings.json already
        # contains coordinates from a previous run.
        try:
            saved_pixel_x = int(self.x_var.get().strip())
            saved_pixel_y = int(self.y_var.get().strip())
            self.saved_pixel_coords = (saved_pixel_x, saved_pixel_y)
        except (TypeError, ValueError):
            self.saved_pixel_coords = None
        self.bgm_enabled_var = tk.BooleanVar(value=bool(self.settings.get("bgm_enabled", True)))
        self.bgm_file_var = tk.StringVar(value=str(self.settings.get("bgm_file", "")))
        try:
            saved_volume = int(self.settings.get("bgm_volume", 50))
        except (TypeError, ValueError):
            saved_volume = 50
        self.bgm_volume_var = tk.DoubleVar(value=max(0, min(100, saved_volume)))
        self.bgm_status = tk.StringVar(value="尚未选择音频文件")
        self.mode_text = tk.StringVar(value="尚未读取插件状态")
        self.macro_text = tk.StringVar(value="宏：已停止")
        if self.saved_pixel_coords is not None:
            sx, sy = self.saved_pixel_coords
            self.pixel_text = tk.StringVar(value=f"已加载上次保存的检测点：({sx}, {sy})")
        else:
            self.pixel_text = tk.StringVar(value="检测点：尚未校准（首次校准后会自动保存）")
        self.foreground_text = tk.StringVar(value="游戏窗口：未检测")
        self.hotkey_status = tk.StringVar(value="宏启停键：F8（未确认）")
        self.fishing_hotkey_status = tk.StringVar(value="钓鱼监控键：F9（未确认）")

        self.fish_target_var = tk.StringVar(value=str(self.settings.get("fishing_target_display", "")))
        self.fish_trigger_key_var = tk.StringVar(value=str(self.settings.get("fishing_trigger_key", "SPACE")).upper())
        self.fish_threshold_var = tk.StringVar(value=str(self.settings.get("fishing_threshold_db", -30)))
        self.fish_jump_var = tk.StringVar(value=str(self.settings.get("fishing_jump_db", 12)))
        self.fish_cooldown_var = tk.StringVar(value=str(self.settings.get("fishing_cooldown_s", 3)))
        self.fish_count_var = tk.StringVar(value=str(self.settings.get("fishing_trigger_count", 2)))
        # Fishing repeat delays now use the same millisecond unit and defaults as combat.
        # Migrate the previous seconds-based settings once (0.3s -> 300ms).
        old_fish_min = self.settings.get("fishing_interval_min_ms")
        old_fish_max = self.settings.get("fishing_interval_max_ms")
        if old_fish_min is None:
            try: old_fish_min = round(float(self.settings.get("fishing_interval_min_s", 0.3)) * 1000)
            except (TypeError, ValueError): old_fish_min = 97
        if old_fish_max is None:
            try: old_fish_max = round(float(self.settings.get("fishing_interval_max_s", 0.7)) * 1000)
            except (TypeError, ValueError): old_fish_max = 128
        self.fish_interval_min_var = tk.StringVar(value=str(old_fish_min))
        self.fish_interval_max_var = tk.StringVar(value=str(old_fish_max))
        self.fish_dry_run_var = tk.BooleanVar(value=bool(self.settings.get("fishing_dry_run", False)))
        saved_fishing_mode = str(self.settings.get("fishing_detection_mode", "sound")).lower()
        self.fish_mode_var = tk.StringVar(value=(
            "普通音量触发（备用）" if saved_fishing_mode == "volume" else "鱼漂音效识别（Forever Fishing 推荐）"
        ))
        self.fish_match_var = tk.StringVar(value=str(self.settings.get("fishing_match_threshold", 0.86)))
        self.fish_gain_var = tk.StringVar(value=str(self.settings.get("fishing_min_gain_db", 9.0)))
        self.fish_level_var = tk.StringVar(value="当前游戏音量：-- dBFS")
        self.fish_baseline_var = tk.StringVar(value="背景基线：-- dBFS")
        self.fish_ready_var = tk.StringVar(value="自身钓鱼状态：未就绪")
        self.fish_status_var = tk.StringVar(value="钓鱼监控：已停止")

        self._build_ui()
        self.refresh_fishing_windows(show_dialog=False)
        root.protocol("WM_DELETE_WINDOW", self.close)
        self._log(f"WoW Combat Bridge 2.6.28 已启动（PID={os.getpid()}）。战斗连发与钓鱼音频监控已合并为一个程序。")
        try:
            forward_hold = float(self.auto_forward_hold_var.get().strip())
        except (TypeError, ValueError):
            forward_hold = 0.8
        try:
            forward_vk, forward_key_name = self._get_auto_forward_key()
        except ValueError:
            forward_vk, forward_key_name = VK_MAP["\\"], "\\"
            self.auto_forward_key_var.set("\\")
        self._log(
            f"W 长按持续前进：{'已启用' if self.auto_forward_enabled_var.get() else '已关闭'}；"
            f"触发时间={forward_hold:g}秒；自动奔跑键={forward_key_name}（VK={forward_vk:#04x}，SendInput）。"
        )
        self._log(f"设置文件位置：{self.settings_path}")
        if self.saved_pixel_coords is not None:
            sx, sy = self.saved_pixel_coords
            self._log(f"已从 settings.json 自动加载检测点坐标：({sx}, {sy})；本次启动无需重新校准。")
        else:
            self._log("settings.json 中没有有效的检测点坐标；首次使用需要校准一次，校准后会自动保存。")
        self._apply_hotkeys(show_dialog=False)
        self._log(
            f"按键分离：战斗连发发送键={self.key_var.get().upper()}；"
            f"钓鱼监控触发发送键={self.fish_trigger_key_var.get().upper()}；"
            f"钓鱼监控启停快捷键={self.fishing_hotkey_var.get().upper()}"
            f"（{'已启用' if self.fishing_hotkey_enabled_var.get() else '已关闭'}）。"
        )
        if PROCESS_AUDIO_IMPORT_ERROR is not None:
            self._log(f"钓鱼音频监控依赖未加载：{PROCESS_AUDIO_IMPORT_ERROR}；运行安装启动器后可使用钓鱼监控。")
        self.after_id = root.after(10, self.tick)

    def _build_ui(self):
        outer = ttk.Frame(self.root, padding=12)
        outer.pack(fill="both", expand=True)

        ttk.Label(outer, text="WoW Combat Bridge 2.6.28", font=("Microsoft YaHei UI", 16, "bold")).pack(anchor="w")
        ttk.Label(
            outer,
            text="一个程序整合战斗连发、BGM、钓鱼音效识别和自动钓鱼辅助。",
            foreground="#555555",
        ).pack(anchor="w", pady=(2, 9))

        notebook = ttk.Notebook(outer)
        notebook.pack(fill="both", expand=True)
        macro_tab = ttk.Frame(notebook, padding=10)
        fishing_tab = ttk.Frame(notebook, padding=10)
        notebook.add(macro_tab, text="战斗连发与 BGM")
        notebook.add(fishing_tab, text="钓鱼 / 声音监控")

        # Combat macro tab.
        settings_box = ttk.LabelFrame(macro_tab, text="连发按键与随机延迟", padding=10)
        settings_box.pack(fill="x", pady=(0, 8))
        row = ttk.Frame(settings_box)
        row.pack(fill="x")
        ttk.Label(row, text="发送按键：").pack(side="left")
        self.key_combo = ttk.Combobox(row, textvariable=self.key_var, width=12, values=sorted(VK_MAP.keys()), state="normal")
        self.key_combo.pack(side="left", padx=(0, 16))
        ttk.Label(row, text="最小延迟(ms)：").pack(side="left")
        ttk.Entry(row, textvariable=self.min_var, width=7).pack(side="left", padx=(0, 12))
        ttk.Label(row, text="最大延迟(ms)：").pack(side="left")
        ttk.Entry(row, textvariable=self.max_var, width=7).pack(side="left")
        ttk.Label(settings_box, text="支持字母、数字、F1-F24 和常用控制键；每次间隔在最小值与最大值之间随机抽取。", foreground="#555555").pack(anchor="w", pady=(6, 0))

        hotkey_box = ttk.LabelFrame(macro_tab, text="宏启停快捷键：按一次启动，再按一次停止", padding=10)
        hotkey_box.pack(fill="x", pady=(0, 8))
        hkrow = ttk.Frame(hotkey_box)
        hkrow.pack(fill="x")
        ttk.Label(hkrow, text="宏启停键：").pack(side="left")
        ttk.Entry(hkrow, textvariable=self.toggle_hotkey_var, width=18, state="readonly").pack(side="left", padx=(0, 7))
        ttk.Button(hkrow, text="录制快捷键", command=lambda: self._begin_hotkey_capture("macro")).pack(side="left")
        ttk.Label(hotkey_box, textvariable=self.hotkey_status, foreground="#176b36").pack(anchor="w", pady=(5, 0))

        bgm_box = ttk.LabelFrame(macro_tab, text="背景音乐：连发时循环播放，停止连发时停止", padding=10)
        bgm_box.pack(fill="x", pady=(0, 8))
        bgm_top = ttk.Frame(bgm_box)
        bgm_top.pack(fill="x")
        ttk.Checkbutton(bgm_top, text="连发时播放 BGM", variable=self.bgm_enabled_var, command=self._on_bgm_toggle).pack(side="left")
        ttk.Label(bgm_top, textvariable=self.bgm_status, foreground="#176b36").pack(side="left", padx=(12, 0))
        bgm_file_row = ttk.Frame(bgm_box)
        bgm_file_row.pack(fill="x", pady=(6, 0))
        ttk.Entry(bgm_file_row, textvariable=self.bgm_file_var).pack(side="left", fill="x", expand=True)
        ttk.Button(bgm_file_row, text="选择 BGM 音频…", command=self._browse_bgm).pack(side="left", padx=(8, 0))
        volume_row = ttk.Frame(bgm_box)
        volume_row.pack(fill="x", pady=(6, 0))
        ttk.Label(volume_row, text="音量：").pack(side="left")
        self.bgm_volume_scale = ttk.Scale(volume_row, from_=0, to=100, variable=self.bgm_volume_var, command=self._on_bgm_volume)
        self.bgm_volume_scale.pack(side="left", fill="x", expand=True, padx=(4, 8))
        self.bgm_volume_label = ttk.Label(volume_row, text=f"{int(round(self.bgm_volume_var.get()))}%", width=5)
        self.bgm_volume_label.pack(side="left")
        self.bgm_volume_scale.bind("<ButtonRelease-1>", self._save_bgm_settings)
        self.bgm_volume_scale.bind("<KeyRelease>", self._save_bgm_settings)
        ttk.Label(bgm_box, text="支持 MP3、WAV、OGG、FLAC；使用 pygame/SDL_mixer，不调用 WMP、COM 或 MCI。", foreground="#555555").pack(anchor="w", pady=(5, 0))

        pixel_box = ttk.LabelFrame(macro_tab, text="插件状态检测", padding=10)
        pixel_box.pack(fill="x", pady=(0, 8))
        ttk.Label(pixel_box, textvariable=self.pixel_text).pack(anchor="w")
        p_row = ttk.Frame(pixel_box)
        p_row.pack(fill="x", pady=(5, 0))
        ttk.Button(p_row, text="校准检测点（3秒）", command=self.calibrate).pack(side="left")
        ttk.Button(p_row, text="读取当前像素", command=self.read_pixel_now).pack(side="left", padx=8)
        ttk.Label(pixel_box, text="检测点校准后会保存到 settings.json，下次启动自动加载。", foreground="#555555").pack(anchor="w", pady=(5, 0))

        move_box = ttk.LabelFrame(macro_tab, text="持续前进（W 长按）", padding=10)
        move_box.pack(fill="x", pady=(0, 8))
        move_row = ttk.Frame(move_box)
        move_row.pack(fill="x")
        ttk.Checkbutton(move_row, text="启用 W 长按自动持续前进", variable=self.auto_forward_enabled_var, command=self._save_settings).pack(side="left")
        ttk.Label(move_row, text="长按触发时间（秒）：").pack(side="left", padx=(18, 4))
        ttk.Entry(move_row, textvariable=self.auto_forward_hold_var, width=7).pack(side="left")
        ttk.Button(move_row, text="保存", command=self._save_settings).pack(side="left", padx=(6, 0))
        autorun_key_row = ttk.Frame(move_box)
        autorun_key_row.pack(fill="x", pady=(7, 0))
        ttk.Label(autorun_key_row, text="游戏内自动奔跑绑定键：").pack(side="left")
        ttk.Entry(autorun_key_row, textvariable=self.auto_forward_key_var, width=10).pack(side="left")
        ttk.Button(autorun_key_row, text="保存按键", command=self._save_settings).pack(side="left", padx=(6, 0))
        ttk.Label(autorun_key_row, text="默认 \\；也可填写 NUMLOCK、BACKSLASH 或 OEM_5。", foreground="#555555").pack(side="left", padx=(8, 0))
        ttk.Label(move_box, text="短按 W 正常前进；W 持续按住达到设定时间后发送上方绑定键开启游戏内自动奔跑，松开 W 后继续前进；再次按 W 或按 S 取消。请确保此处按键与魔兽世界「切换自动奔跑」的游戏内绑定完全一致。战斗、聊天/文字输入，或当前选中存活的可攻击敌对目标时不判断；切换/清除敌对目标后，需先松开 W 再重新按下。", foreground="#555555", wraplength=740).pack(anchor="w", pady=(5, 0))

        state_box = ttk.LabelFrame(macro_tab, text="战斗连发状态", padding=10)
        state_box.pack(fill="x")
        for var in (self.macro_text, self.mode_text, self.foreground_text):
            ttk.Label(state_box, textvariable=var, font=("Microsoft YaHei UI", 10)).pack(anchor="w", pady=2)
        controls = ttk.Frame(state_box)
        controls.pack(fill="x", pady=(7, 0))
        ttk.Button(controls, text="启动宏", command=self.request_macro_start).pack(side="left")
        ttk.Button(controls, text="停止宏", command=self.request_macro_stop).pack(side="left", padx=8)
        ttk.Button(controls, text="测试发送一次", command=self.test_key).pack(side="left")

        # Fishing/audio monitor tab: all SoundJumpKey controls live in this same app.
        target_box = ttk.LabelFrame(fishing_tab, text="1. 监听目标：魔兽世界进程音频", padding=10)
        target_box.pack(fill="x", pady=(0, 8))
        target_row = ttk.Frame(target_box)
        target_row.pack(fill="x")
        self.fish_target_label = ttk.Label(target_row, text="自动检测魔兽世界窗口（正式服 / 无限服均可）", width=66)
        self.fish_target_label.pack(side="left", fill="x", expand=True)
        ttk.Button(target_row, text="重新检测游戏窗口", command=self.refresh_fishing_windows).pack(side="left", padx=(8, 0))
        ttk.Label(target_box, text="无需手动选择版本或窗口：自动优先使用当前前台的魔兽世界客户端，否则选择已检测到的客户端。", foreground="#555555").pack(anchor="w", pady=(5, 0))

        output_box = ttk.LabelFrame(fishing_tab, text="2. 声音 / 钓鱼信号触发设置", padding=10)
        output_box.pack(fill="x", pady=(0, 8))
        out_row = ttk.Frame(output_box)
        out_row.pack(fill="x")
        ttk.Label(out_row, text="钓鱼监控触发发送按键：").pack(side="left")
        self.fish_trigger_combo = ttk.Combobox(
            out_row, textvariable=self.fish_trigger_key_var, width=12,
            values=sorted(VK_MAP.keys()), state="normal"
        )
        self.fish_trigger_combo.pack(side="left", padx=(0, 10))
        self.fish_trigger_combo.bind("<<ComboboxSelected>>", lambda _event: self._save_settings())
        self.fish_trigger_combo.bind("<FocusOut>", lambda _event: self._save_settings())
        ttk.Label(
            out_row, text="独立于上方‘连发发送按键’，修改这里不会改变连发按键。",
            foreground="#176b36"
        ).pack(side="left")

        trigger_repeat_row = ttk.Frame(output_box)
        trigger_repeat_row.pack(fill="x", pady=(7, 0))
        ttk.Label(trigger_repeat_row, text="普通音量触发次数：").pack(side="left")
        ttk.Entry(trigger_repeat_row, textvariable=self.fish_count_var, width=5).pack(side="left", padx=(0, 16))
        ttk.Label(trigger_repeat_row, text="随机间隔(ms)：").pack(side="left")
        ttk.Entry(trigger_repeat_row, textvariable=self.fish_interval_min_var, width=6).pack(side="left", padx=(4, 3))
        ttk.Label(trigger_repeat_row, text="至").pack(side="left")
        ttk.Entry(trigger_repeat_row, textvariable=self.fish_interval_max_var, width=6).pack(side="left", padx=(3, 0))

        threshold_row = ttk.Frame(output_box)
        threshold_row.pack(fill="x", pady=(8, 0))
        ttk.Label(threshold_row, text="绝对音量阈值(dBFS)：").pack(side="left")
        ttk.Entry(threshold_row, textvariable=self.fish_threshold_var, width=7).pack(side="left", padx=(4, 16))
        ttk.Label(threshold_row, text="相对背景跃升(dB)：").pack(side="left")
        ttk.Entry(threshold_row, textvariable=self.fish_jump_var, width=7).pack(side="left", padx=(4, 16))
        ttk.Label(threshold_row, text="触发冷却(秒)：").pack(side="left")
        ttk.Entry(threshold_row, textvariable=self.fish_cooldown_var, width=7).pack(side="left", padx=(4, 0))

        recognition_row = ttk.Frame(output_box)
        recognition_row.pack(fill="x", pady=(8, 0))
        ttk.Label(recognition_row, text="检测模式：").pack(side="left")
        self.fish_mode_combo = ttk.Combobox(
            recognition_row, textvariable=self.fish_mode_var, width=34, state="readonly",
            values=("鱼漂音效识别（Forever Fishing 推荐）", "普通音量触发（备用）")
        )
        self.fish_mode_combo.pack(side="left", padx=(4, 12))
        self.fish_mode_combo.bind("<<ComboboxSelected>>", lambda _event: self._save_settings())
        ttk.Label(recognition_row, text="包络匹配阈值：").pack(side="left")
        ttk.Entry(recognition_row, textvariable=self.fish_match_var, width=6).pack(side="left", padx=(4, 12))
        ttk.Label(recognition_row, text="高于背景(dB)：").pack(side="left")
        ttk.Entry(recognition_row, textvariable=self.fish_gain_var, width=6).pack(side="left", padx=(4, 0))
        ttk.Label(output_box, text="推荐模式使用 4 份 OGG 样本进行 RMS 音量时间包络匹配（不是频谱/音源分离），并要求插件报告“自身正在等待鱼漂”且声音比背景突出；Forever Fishing 的自身鱼漂音效增强有助于提高区分度。普通音量模式保留为备用。", foreground="#555555", wraplength=740).pack(anchor="w", pady=(6, 0))

        monitor_box = ttk.LabelFrame(fishing_tab, text="3. 钓鱼监控快捷键与运行状态", padding=10)
        monitor_box.pack(fill="x", pady=(0, 8))
        fish_hk_row = ttk.Frame(monitor_box)
        fish_hk_row.pack(fill="x")
        ttk.Checkbutton(
            fish_hk_row, text="启用钓鱼监控全局快捷键",
            variable=self.fishing_hotkey_enabled_var,
            command=self._on_fishing_hotkey_enabled_changed,
        ).pack(side="left", padx=(0, 12))
        ttk.Label(fish_hk_row, text="监控启停键：").pack(side="left")
        ttk.Entry(fish_hk_row, textvariable=self.fishing_hotkey_var, width=12, state="readonly").pack(side="left", padx=(0, 7))
        ttk.Button(fish_hk_row, text="录制/更改快捷键", command=lambda: self._begin_hotkey_capture("fishing")).pack(side="left")
        ttk.Label(
            monitor_box,
            text="默认 F9：按一次开始监听，再按一次停止。与战斗宏启停键完全独立；关闭此勾选项后仍可用下方按钮操作。",
            foreground="#555555", wraplength=740,
        ).pack(anchor="w", pady=(5, 0))
        ttk.Label(monitor_box, textvariable=self.fishing_hotkey_status, foreground="#176b36").pack(anchor="w", pady=(3, 0))
        actions = ttk.Frame(monitor_box)
        actions.pack(fill="x", pady=(7, 0))
        self.fish_start_button = ttk.Button(actions, text="开始钓鱼 / 声音监控", command=self.start_fishing_monitor)
        self.fish_start_button.pack(side="left")
        self.fish_stop_button = ttk.Button(actions, text="停止监控", command=self.stop_fishing_monitor, state="disabled")
        self.fish_stop_button.pack(side="left", padx=8)
        ttk.Checkbutton(actions, text="测试模式（只记录触发，不发送按键）", variable=self.fish_dry_run_var, command=self._save_settings).pack(side="left", padx=(12, 0))
        ttk.Label(monitor_box, textvariable=self.fish_status_var, font=("Microsoft YaHei UI", 10, "bold")).pack(anchor="w", pady=(7, 2))
        ttk.Label(monitor_box, textvariable=self.fish_level_var, font=("Consolas", 10)).pack(anchor="w")
        ttk.Label(monitor_box, textvariable=self.fish_baseline_var, font=("Consolas", 10)).pack(anchor="w")
        ttk.Label(monitor_box, textvariable=self.fish_ready_var, font=("Microsoft YaHei UI", 9)).pack(anchor="w")
        ttk.Label(monitor_box, text="启动监控后持续搜索魔兽进程。音效识别模式只在插件检测到自身已进入鱼漂等待阶段时工作；战斗、聊天、移动、拾取或未装备鱼竿时会解除待命。", foreground="#555555", wraplength=740).pack(anchor="w", pady=(6, 0))

        log_box = ttk.LabelFrame(outer, text="统一运行日志", padding=6)
        log_box.pack(fill="both", expand=True, pady=(8, 0))
        self.log_widget = ScrolledText(log_box, height=8, wrap="word", font=("Consolas", 9), state="disabled")
        self.log_widget.pack(fill="both", expand=True)

        ttk.Label(outer, text="战斗连发：仅手动启动；真实战斗结束或聊天输入时自动停止；GCD 只暂停发送。钓鱼监控：支持鱼漂声音包络匹配和普通音量备用模式。", foreground="#8A4B08", wraplength=780).pack(anchor="w", pady=(6, 0))

    def _log(self, message: str):
        stamp = time.strftime("%H:%M:%S")
        self.log_widget.configure(state="normal")
        self.log_widget.insert("end", f"[{stamp}] {message}\n")
        self.log_widget.see("end")
        self.log_widget.configure(state="disabled")

    def _save_settings(self):
        try:
            self._get_auto_forward_key()
        except ValueError as exc:
            messagebox.showerror("持续前进按键无效", str(exc))
            return False
        self.settings.update({
            "key": self.key_var.get().strip().upper(),
            "min_ms": self.min_var.get().strip(),
            "max_ms": self.max_var.get().strip(),
            "toggle_hotkey": self.toggle_hotkey_var.get().strip().upper(),
            "pixel_x": self.x_var.get().strip(),
            "pixel_y": self.y_var.get().strip(),
            "auto_forward_enabled": bool(self.auto_forward_enabled_var.get()),
            "auto_forward_hold_s": self.auto_forward_hold_var.get().strip(),
            "auto_forward_key": self.auto_forward_key_var.get().strip(),
            "bgm_enabled": bool(self.bgm_enabled_var.get()),
            "bgm_file": self.bgm_file_var.get().strip(),
            "bgm_volume": int(round(self.bgm_volume_var.get())),
            "fishing_toggle_hotkey": self.fishing_hotkey_var.get().strip().upper(),
            "fishing_hotkey_enabled": bool(self.fishing_hotkey_enabled_var.get()),
            "fishing_target_display": "AUTO",
            "fishing_trigger_key": self.fish_trigger_key_var.get().strip().upper(),
            "fishing_threshold_db": self.fish_threshold_var.get().strip(),
            "fishing_jump_db": self.fish_jump_var.get().strip(),
            "fishing_cooldown_s": self.fish_cooldown_var.get().strip(),
            "fishing_trigger_count": self.fish_count_var.get().strip(),
            "fishing_interval_min_ms": self.fish_interval_min_var.get().strip(),
            "fishing_interval_max_ms": self.fish_interval_max_var.get().strip(),
            "fishing_dry_run": bool(self.fish_dry_run_var.get()),
            "fishing_detection_mode": ("volume" if self.fish_mode_var.get().startswith("普通音量") else "sound"),
            "fishing_match_threshold": self.fish_match_var.get().strip(),
            "fishing_min_gain_db": self.fish_gain_var.get().strip(),
        })
        try:
            save_settings(self.settings_path, self.settings)
            return True
        except OSError as exc:
            self._log(f"保存设置失败（{self.settings_path}）：{exc}")
            return False

    def _on_bgm_volume(self, value):
        volume = max(0, min(100, int(round(float(value)))))
        self.bgm_volume_label.configure(text=f"{volume}%")
        if self.bgm_player.opened_path:
            try:
                self.bgm_player.set_volume(volume)
                self.bgm_error_logged = False
            except Exception as exc:
                if not self.bgm_error_logged:
                    self._log(f"调整 BGM 音量失败：{exc}")
                    self.bgm_error_logged = True

    def _refresh_bgm_health(self):
        if not self.bgm_player.playing:
            return
        state, detail = self.bgm_player.host_state()
        if state == 'ready':
            if self.bgm_status.get() == '正在启动播放器…':
                self.bgm_status.set('正在循环播放')
        elif state == 'failed':
            self.bgm_status.set('播放失败，请检查音频文件')
            if not self.bgm_error_logged:
                self._log(f'BGM 播放器异常：{detail}')
                self.bgm_error_logged = True
            self.bgm_player.playing = False
            self.bgm_player.opened_path = None

    def _save_bgm_settings(self, _event=None):
        self._save_settings()

    def _on_bgm_toggle(self):
        self._save_settings()
        self._sync_bgm()

    def _browse_bgm(self):
        filename = filedialog.askopenfilename(
            title="选择 He's a Pirate 音频文件",
            filetypes=(
                ("支持的音频文件", "*.mp3 *.wav *.ogg *.flac"),
                ("MP3 文件", "*.mp3"),
                ("WAV 文件", "*.wav"),
                ("OGG 文件", "*.ogg"),
                ("FLAC 文件", "*.flac"),
                ("所有文件", "*.*"),
            ),
        )
        if not filename:
            return
        self.bgm_file_var.set(filename)
        self._save_settings()
        self._sync_bgm()

    def _sync_bgm(self):
        should_play = self.macro_active and self.bgm_enabled_var.get()
        filename = self.bgm_file_var.get().strip()
        if not should_play:
            was_open = bool(self.bgm_player.opened_path)
            try:
                self.bgm_player.stop()
            except Exception as exc:
                self._log(f"停止 BGM 时出现问题：{exc}")
            self.bgm_status.set("已关闭" if not self.bgm_enabled_var.get() else "等待连发启动")
            if was_open:
                self._log("BGM 已停止。")
            return

        if not filename:
            self.bgm_status.set("已启用，请先选择音频文件")
            return

        try:
            volume = int(round(self.bgm_volume_var.get()))
            self.bgm_player.start_loop(filename, volume)
            self.bgm_status.set("正在启动播放器…")
            self.bgm_error_logged = False
            self._log(f"已发送 BGM 播放指令：{Path(filename).name}，音量 {volume}%。")
        except Exception as exc:
            try:
                self.bgm_player.stop()
            except Exception:
                pass
            self.bgm_status.set("播放失败，请检查文件")
            self._log(f"BGM 播放失败：{exc}")

    def _begin_hotkey_capture(self, target: str = "macro"):
        if target not in ("macro", "fishing"):
            target = "macro"
        # Suspend only the hotkey being recorded; the other toggle remains active.
        listener = self.hotkey_listener if target == "macro" else self.fishing_hotkey_listener
        if listener:
            listener.stop()
            if target == "macro":
                self.hotkey_listener = None
            else:
                self.fishing_hotkey_listener = None
        self.capture_target = target
        self.capture_prev_down = self._read_capture_down_keys()
        self.capture_after_id = None
        label = "宏启停键" if target == "macro" else "钓鱼监控启停键"
        status = self.hotkey_status if target == "macro" else self.fishing_hotkey_status
        status.set(f"录制中：请按一个键或组合键；Esc 取消（{label}）")
        self._log(f"开始录制{label}。支持 F1-F24、字母、数字及 Ctrl/Alt/Shift 组合。")
        self.root.bind_all("<KeyPress-Escape>", self._capture_hotkey_escape)
        self.root.focus_force()
        self.capture_after_id = self.root.after(5, self._poll_hotkey_capture)

    def _capture_hotkey_escape(self, event):
        if self.capture_target:
            self._cancel_hotkey_capture()
            return "break"

    def _read_capture_down_keys(self):
        keys = set()
        capture_vks = set(VK_MAP.values()) | {
            VK_CONTROL, VK_MENU, VK_SHIFT,
            VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU,
            VK_LSHIFT, VK_RSHIFT,
        }
        for vk in capture_vks:
            if user32.GetAsyncKeyState(vk) & 0x8000:
                keys.add(vk)
        return keys

    def _poll_hotkey_capture(self):
        if not self.capture_target:
            return
        down = self._read_capture_down_keys()
        new_keys = down - self.capture_prev_down
        modifier_vks = {VK_CONTROL, VK_MENU, VK_SHIFT, VK_LCONTROL, VK_RCONTROL,
                        VK_LMENU, VK_RMENU, VK_LSHIFT, VK_RSHIFT}
        main_keys = [vk for vk in new_keys if vk not in modifier_vks]
        if main_keys:
            vk = sorted(main_keys)[0]
            reverse = {}
            for name, code in VK_MAP.items():
                reverse.setdefault(code, name)
            key_name = reverse.get(vk)
            if key_name is None:
                self._log(f"未识别的按键 VK={vk}，请重试。")
            else:
                mods = []
                if any(k in down for k in (VK_CONTROL, VK_LCONTROL, VK_RCONTROL)):
                    mods.append("CTRL")
                if any(k in down for k in (VK_MENU, VK_LMENU, VK_RMENU)):
                    mods.append("ALT")
                if any(k in down for k in (VK_SHIFT, VK_LSHIFT, VK_RSHIFT)):
                    mods.append("SHIFT")
                value = "+".join(mods + [key_name]) if mods else key_name
                target = self.capture_target
                if target == "macro":
                    self.toggle_hotkey_var.set(value)
                    label = "宏启停键"
                else:
                    self.fishing_hotkey_var.set(value)
                    label = "钓鱼监控启停键"
                    self.fishing_hotkey_enabled_var.set(True)
                self._cancel_hotkey_capture(reapply=False)
                self._save_settings()
                self._apply_hotkeys(show_dialog=False)
                self._log(f"{label}已录制并自动应用：{value}。")
                return
        self.capture_prev_down = down
        self.capture_after_id = self.root.after(5, self._poll_hotkey_capture)

    def _cancel_hotkey_capture(self, restore_text: bool = True, reapply: bool = True):
        self.root.unbind_all("<KeyPress-Escape>")
        previous_target = self.capture_target
        self.capture_target = None
        if self.capture_after_id is not None:
            try:
                self.root.after_cancel(self.capture_after_id)
            except tk.TclError:
                pass
            self.capture_after_id = None
        if reapply:
            self._apply_hotkeys(show_dialog=False)
        if restore_text:
            if previous_target == "fishing":
                self.fishing_hotkey_status.set(f"钓鱼监控键：{self.fishing_hotkey_var.get()}（重新注册）")
            else:
                self.hotkey_status.set(f"宏启停键：{self.toggle_hotkey_var.get()}（重新注册）")

    def _apply_hotkeys(self, show_dialog: bool = True):
        """Apply independent macro and fishing-monitor global hotkeys."""
        macro_text = self.toggle_hotkey_var.get().strip().upper()
        fishing_text = self.fishing_hotkey_var.get().strip().upper()
        fishing_enabled = bool(self.fishing_hotkey_enabled_var.get())
        try:
            macro_parsed = parse_hotkey(macro_text)
            fishing_parsed = parse_hotkey(fishing_text) if fishing_enabled else None
            if fishing_enabled and macro_parsed == fishing_parsed:
                raise ValueError("宏启停快捷键与钓鱼监控快捷键不能相同。")
        except ValueError as exc:
            self._log(f"快捷键设置无效：{exc}")
            if show_dialog:
                messagebox.showerror("快捷键设置有误", str(exc))
            return False

        for attr in ("hotkey_listener", "fishing_hotkey_listener"):
            listener = getattr(self, attr)
            if listener:
                listener.stop()
                setattr(self, attr, None)

        macro_listener = GlobalHotkeyListener(macro_text, self.hotkey_queue, "toggle_macro", 0x5743)
        fishing_listener = None
        if fishing_enabled:
            fishing_listener = GlobalHotkeyListener(fishing_text, self.hotkey_queue, "toggle_fishing", 0x5744)
        try:
            macro_listener.start()
            if fishing_listener is not None:
                fishing_listener.start()
        except Exception as exc:
            macro_listener.stop()
            if fishing_listener is not None:
                fishing_listener.stop()
            self._log(f"全局快捷键注册失败：{exc}")
            self.hotkey_status.set(f"宏启停键注册失败：{macro_text}")
            if fishing_enabled:
                self.fishing_hotkey_status.set(f"钓鱼监控键注册失败：{fishing_text}")
            else:
                self.fishing_hotkey_status.set("钓鱼监控快捷键：已关闭")
            if show_dialog:
                messagebox.showerror("快捷键注册失败", f"无法注册快捷键。请检查是否被其他程序占用。\n\n{exc}")
            return False

        self.hotkey_listener = macro_listener
        self.fishing_hotkey_listener = fishing_listener
        self.hotkey_status.set(f"宏启停键已生效：{macro_text}（{macro_listener.method}）")
        if fishing_listener is not None:
            self.fishing_hotkey_status.set(f"钓鱼监控键已生效：{fishing_text}（{fishing_listener.method}）")
        else:
            self.fishing_hotkey_status.set("钓鱼监控快捷键：已关闭；可使用界面按钮手动启停")
        self._save_settings()
        self._log(f"宏启停快捷键已生效：{macro_text}；监听方式={macro_listener.method}。")
        if fishing_listener is not None:
            self._log(f"钓鱼监控启停快捷键已生效：{fishing_text}；监听方式={fishing_listener.method}。")
        else:
            self._log("钓鱼监控全局快捷键已关闭；监控仍可通过界面按钮手动启停。")
        if show_dialog:
            fishing_summary = f"钓鱼监控：{fishing_text}" if fishing_listener is not None else "钓鱼监控：快捷键已关闭（界面按钮仍可用）"
            messagebox.showinfo("快捷键已应用", f"战斗宏：{macro_text}\n{fishing_summary}\n\n两项控制相互独立。")
        return True

    def _on_fishing_hotkey_enabled_changed(self):
        requested = bool(self.fishing_hotkey_enabled_var.get())
        if not self._apply_hotkeys(show_dialog=True):
            # Revert the checkbox to match the listener state if Windows rejected
            # the requested combination or it conflicts with the macro key.
            self.fishing_hotkey_enabled_var.set(not requested)
            self._apply_hotkeys(show_dialog=False)
        else:
            self._save_settings()

    def _handle_hotkey_events(self):
        while True:
            try:
                action = self.hotkey_queue.get_nowait()
            except queue.Empty:
                break
            if action in ("toggle_macro", "toggle"):
                self._log("收到全局宏启停快捷键。")
                self.toggle_macro_request()
            elif action == "toggle_fishing":
                self._log("收到钓鱼监控全局快捷键。")
                self.toggle_fishing_monitor()

    def toggle_macro_request(self):
        if self.macro_active:
            self.request_macro_stop("用户按下切换键")
        else:
            self.request_macro_start("用户按下切换键")

    def refresh_fishing_windows(self, show_dialog: bool = True, log_result: bool = True):
        try:
            previous = {(item.get("pid"), item.get("hwnd")) for item in self.fish_windows}
            self.fish_windows = enumerate_wow_windows()
            if self.fish_windows:
                chosen = next((item for item in self.fish_windows if item.get("foreground")), self.fish_windows[0])
                self.fish_target_var.set(chosen["display"])
                self.fish_target_label.configure(text=f"自动目标：{chosen['title']} · {chosen['exe']} · PID {chosen['pid']}")
            else:
                self.fish_target_var.set("")
                self.fish_target_label.configure(text="未检测到魔兽世界窗口；启动监控后将持续自动搜索")
                if not self.fish_monitor_requested:
                    self.fish_status_var.set("钓鱼监控：未找到魔兽世界窗口")
            self._save_settings()
            if show_dialog and not self.fish_windows:
                messagebox.showwarning("未找到游戏窗口", "当前未检测到魔兽世界窗口。启动钓鱼监控后，程序会持续搜索；游戏启动后将自动连接。")
            elif self.fish_windows and log_result:
                current = {(item.get("pid"), item.get("hwnd")) for item in self.fish_windows}
                if current != previous or show_dialog:
                    self._log(f"已发现 {len(self.fish_windows)} 个魔兽世界窗口；默认优先选择当前前台窗口。")
        except Exception as exc:
            self._log(f"刷新游戏窗口失败：{exc}")
            if show_dialog:
                messagebox.showerror("刷新游戏窗口失败", str(exc))

    def selected_fishing_window(self):
        # Always auto-target WoW, regardless of client version. Prefer foreground.
        if not self.fish_windows:
            return None
        return next((item for item in self.fish_windows if item.get("foreground")), self.fish_windows[0])

    def _read_fishing_config(self):
        try:
            trigger_key = self.fish_trigger_key_var.get().strip().upper()
            if trigger_key not in VK_MAP:
                raise ValueError("监控触发按键不支持。请使用字母、数字、F1-F24 或常用控制键。")
            threshold = float(self.fish_threshold_var.get())
            jump = float(self.fish_jump_var.get())
            cooldown = float(self.fish_cooldown_var.get())
            count = int(self.fish_count_var.get())
            interval_min_ms = float(self.fish_interval_min_var.get())
            interval_max_ms = float(self.fish_interval_max_var.get())
            detection_mode = "volume" if self.fish_mode_var.get().startswith("普通音量") else "sound"
            match_threshold = float(self.fish_match_var.get())
            min_gain_db = float(self.fish_gain_var.get())
            if not -60 <= threshold <= 0:
                raise ValueError("绝对音量阈值应在 -60 到 0 dBFS 之间。")
            if not 1 <= jump <= 60:
                raise ValueError("相对背景跃升应在 1 到 60 dB 之间。")
            if not 0 <= cooldown <= 600:
                raise ValueError("触发冷却应在 0 到 600 秒之间。")
            if not 1 <= count <= 5:
                raise ValueError("普通音量触发次数应在 1 到 5 次之间。")
            if not 1 <= interval_min_ms <= 10000 or not 1 <= interval_max_ms <= 10000 or interval_min_ms > interval_max_ms:
                raise ValueError("随机间隔需满足 1 ≤ 最小值 ≤ 最大值 ≤ 10000 ms。")
            if not 0.60 <= match_threshold <= 0.99:
                raise ValueError("声音匹配阈值应在 0.60 到 0.99 之间。")
            if not 2.0 <= min_gain_db <= 30.0:
                raise ValueError("最低音量优势应在 2 到 30 dB 之间。")
            return (VK_MAP[trigger_key], trigger_key, threshold, jump, cooldown, count,
                    interval_min_ms / 1000.0, interval_max_ms / 1000.0,
                    detection_mode, match_threshold, min_gain_db)
        except ValueError as exc:
            messagebox.showerror("钓鱼监控设置有误", str(exc))
            return None

    def start_fishing_monitor(self):
        if self.fish_monitor_requested:
            self._log("钓鱼 / 声音监控已经开启；程序会持续搜索并自动连接魔兽进程。")
            return
        # Do not overlap a just-stopped worker with a new session. If it has
        # exited, drain its queued terminal events before creating a new worker.
        if self.fish_monitor is not None:
            if self.fish_monitor.is_alive():
                self._log("上一钓鱼监听线程正在退出；请稍后再次手动开启监控。")
                return
            self._handle_fishing_events()
        if PROCESS_AUDIO_IMPORT_ERROR is not None or ProcessAudioCapture is None:
            messagebox.showerror(
                "缺少进程音频监控组件",
                "未能加载 process-audio-capture。请使用本压缩包中的 Start_WoWCombatBridge.bat 启动，让它自动安装依赖。\n\n"
                + str(PROCESS_AUDIO_IMPORT_ERROR or "process_audio_capture 不可用"),
            )
            return
        if ctypes.sizeof(ctypes.c_void_p) != 8 or not ProcessAudioCapture.is_supported():
            messagebox.showerror("不支持的音频捕获环境", "钓鱼监控需要 Windows 11 和 64 位 Python，并要求 ProcessAudioCapture.dll 可用。请检查启动日志。")
            return
        config = self._read_fishing_config()
        if config is None:
            return

        self._save_settings()
        self.fish_monitor_config = config
        self.fish_monitor_requested = True
        self.fish_monitor_active = False
        self.fish_monitor_starting = False
        self.fish_connection_lost = False
        self.fish_target_pid = None
        self.fish_waiting_logged = False
        self.fish_next_process_scan = 0.0
        self.fish_status_var.set("钓鱼监控：正在搜索魔兽世界进程……")
        self.fish_start_button.configure(state="disabled")
        self.fish_stop_button.configure(state="normal")
        self._log("钓鱼 / 声音监控已开启：开始持续搜索 Wow.exe / WowB.exe；检测到游戏后自动连接。")
        self._poll_fishing_process(force=True)

    def _start_fishing_worker(self, target):
        if not self.fish_monitor_requested or self.closing:
            return
        if self.fish_monitor and self.fish_monitor.is_alive():
            return
        if not self.fish_monitor_config:
            self._log("钓鱼监控配置不可用，已取消自动连接。")
            self.fish_monitor_requested = False
            return

        (trigger_vk, trigger_name, threshold, jump, cooldown, count, interval_min, interval_max,
         detection_mode, match_threshold, min_gain_db) = self.fish_monitor_config
        self.fish_stop_event = threading.Event()
        self.fish_connection_lost = False
        self.fish_monitor_starting = True
        self.fish_monitor_active = False
        self.fish_target_pid = int(target["pid"])
        self.fish_status_var.set(f"钓鱼监控：正在连接 {target['exe']}（PID {target['pid']}）……")
        self.fish_target_label.configure(text=f"当前连接：{target['title']} · {target['exe']} · PID {target['pid']}")
        self.fish_start_button.configure(state="disabled")
        self.fish_stop_button.configure(state="normal")
        self.fish_monitor = FishingAudioMonitor(
            self.fish_stop_event, self.fish_events, target["hwnd"], target["pid"],
            threshold, jump, cooldown, trigger_vk, trigger_name, count,
            interval_min, interval_max, bool(self.fish_dry_run_var.get()),
            detection_mode, match_threshold, min_gain_db, self.fish_ready_event,
        )
        self.fish_monitor.start()
        self._log(
            f"正在连接魔兽进程：{target['display']}；触发按键={trigger_name}；阈值 {threshold:g} dBFS，"
            f"跃升 {jump:g} dB，冷却 {cooldown:g}s；检测模式={'鱼漂音效识别' if detection_mode == 'sound' else '普通音量'}；"
            f"匹配阈值={match_threshold:.2f}，最低音量优势={min_gain_db:.1f} dB；"
            + ("测试模式" if self.fish_dry_run_var.get() else "实际发送")
        )

    def _poll_fishing_process(self, force: bool = False):
        """Continuously discover WoW; reconnect only while the user-requested session remains enabled."""
        if not self.fish_monitor_requested or self.closing:
            return
        if self.fish_monitor_starting or self.fish_monitor_active:
            return
        if self.fish_monitor and self.fish_monitor.is_alive():
            return
        now = time.monotonic()
        if not force and now < self.fish_next_process_scan:
            return
        self.fish_next_process_scan = now + 0.8
        try:
            previous_targets = {(item.get("pid"), item.get("hwnd")) for item in self.fish_windows}
            self.fish_windows = enumerate_wow_windows()
            if self.fish_windows:
                chosen = self.selected_fishing_window()
                self.fish_target_var.set(chosen["display"])
                self.fish_target_label.configure(text=f"发现游戏：{chosen['title']} · {chosen['exe']} · PID {chosen['pid']}")
                self.fish_waiting_logged = False
                self._start_fishing_worker(chosen)
            else:
                self.fish_target_var.set("")
                self.fish_target_label.configure(text="未检测到魔兽世界窗口；持续自动搜索中")
                self.fish_status_var.set("钓鱼监控：等待魔兽世界启动，正在持续搜索……")
                if not self.fish_waiting_logged:
                    if self.fish_connection_lost:
                        self._log("当前未检测到魔兽世界窗口；监控保持开启，继续等待游戏重新启动。")
                    else:
                        self._log("尚未检测到魔兽世界窗口；监控保持开启，游戏启动后会自动连接。")
                    self.fish_waiting_logged = True
            current_targets = {(item.get("pid"), item.get("hwnd")) for item in self.fish_windows}
            if current_targets != previous_targets:
                self._save_settings()
        except Exception as exc:
            self._log(f"自动搜索魔兽进程时出错，将继续重试：{exc}")

    def stop_fishing_monitor(self, reason: str = "用户手动停止"):
        was_requested = self.fish_monitor_requested
        was_active = self.fish_monitor_active or self.fish_monitor_starting
        # Clear intent before signaling the worker. This is the latch that prevents
        # combat/chat auto-stop from being undone by the reconnect scanner.
        self.fish_monitor_requested = False
        self.fish_monitor_config = None
        self.fish_connection_lost = False
        self.fish_target_pid = None
        # A pending ON notification must never leak into a future game process
        # after this session was stopped while the old game was in the background.
        self.pending_fishing_status = None
        if self.fish_stop_event and not self.fish_stop_event.is_set():
            self.fish_stop_event.set()
        self.fish_monitor_active = False
        self.fish_monitor_starting = False
        self.fish_ready_event.clear()
        self.fish_ready_var.set("自身钓鱼状态：未就绪")
        self.fish_status_var.set("钓鱼监控：正在停止" if self.fish_monitor and self.fish_monitor.is_alive() else "钓鱼监控：已停止")
        self.fish_start_button.configure(state="normal")
        self.fish_stop_button.configure(state="disabled")
        if was_active:
            self._notify_fishing_monitor(False)
        if was_requested:
            self._log(f"钓鱼 / 声音监控已停止：{reason}。自动进程搜索与重连已关闭；需要手动重新开启。")
        elif self.fish_monitor and self.fish_monitor.is_alive():
            self._log(f"正在请求停止钓鱼 / 声音监控：{reason}。")

    def toggle_fishing_monitor(self):
        if self.fish_monitor_requested or self.fish_monitor_active or self.fish_monitor_starting or (self.fish_monitor and self.fish_monitor.is_alive()):
            self.stop_fishing_monitor("按下钓鱼监控切换键")
        else:
            self.start_fishing_monitor()

    def _notify_fishing_monitor(self, active: bool):
        if not wow_is_foreground():
            self.pending_fishing_status = bool(active)
            return False
        ok = send_fishing_monitor_chord(bool(active))
        if ok:
            self.pending_fishing_status = None
            self.last_fishing_status_notify = time.monotonic()
            self._log("已通知游戏插件：钓鱼监听" + ("已开启。" if active else "已关闭。"))
        else:
            self.pending_fishing_status = bool(active)
            self._log("游戏内钓鱼监控状态通知未被 Windows 完整接受；将在魔兽世界重新成为前台时重试。")
        return ok

    def _handle_fishing_events(self):
        while True:
            try:
                event = self.fish_events.get_nowait()
            except queue.Empty:
                break
            kind = event[0]
            if kind == "fish_started":
                # A late startup event must never revive a session that was stopped meanwhile.
                if (not self.fish_monitor_requested
                        or (self.fish_stop_event is not None and self.fish_stop_event.is_set())):
                    if self.fish_stop_event is not None:
                        self.fish_stop_event.set()
                    self.fish_monitor_starting = False
                    self.fish_monitor_active = False
                    self.fish_status_var.set("钓鱼监控：正在停止")
                    self._log("音频捕获初始化期间收到停止请求；已忽略迟到的启动事件。")
                    continue
                self.fish_monitor_starting = False
                self.fish_monitor_active = True
                self.fish_status_var.set(f"钓鱼监控：已连接并监听魔兽进程（PID {self.fish_target_pid}）")
                self.fish_level_var.set("当前游戏音量：-- dBFS")
                self.fish_baseline_var.set("背景基线：预热中")
                self.fish_waiting_logged = False
                self._notify_fishing_monitor(True)
                self._log(event[1])
            elif kind == "fish_disconnected":
                self.fish_connection_lost = True
                # The old PID is gone; do not replay a queued ON state to the
                # next client. A successful new connection will send a fresh ON.
                self.pending_fishing_status = None
                self.fish_monitor_active = False
                self.fish_monitor_starting = False
                self.fish_target_pid = None
                self.fish_status_var.set("钓鱼监控：游戏进程已退出，正在自动重新搜索……")
                self.fish_level_var.set("当前游戏音量：-- dBFS")
                self.fish_baseline_var.set("背景基线：等待重新连接")
                self.fish_next_process_scan = 0.0
                self._log(event[1])
            elif kind == "fish_level":
                if self.fish_monitor_requested and self.fish_monitor_active:
                    self.fish_level_var.set(f"当前游戏音量：{event[1]:6.1f} dBFS")
                    self.fish_baseline_var.set(f"背景基线：{event[2]:6.1f} dBFS")
            elif kind == "fish_sound_match":
                self._log(
                    f"鱼漂音效识别：样本={event[5]}；相似度={event[3]:.3f}；音量优势={event[4]:.1f} dB。{event[6]}"
                )
            elif kind == "fish_sound_candidate":
                self._log(
                    f"鱼漂音效候选未通过：相似度={event[1]:.3f}；音量优势={event[2]:.1f} dB；{event[4]}"
                )
            elif kind in ("fish_trigger", "fish_signal", "fish_send_result"):
                if kind == "fish_trigger":
                    self._log(f"检测到游戏音量跃升：当前 {event[1]:.1f} dBFS，背景 {event[2]:.1f} dBFS。{event[3]}")
                elif kind == "fish_signal":
                    self._log(f"识别到 FishingSpace 专用信号：当前 {event[1]:.1f} dBFS，背景 {event[2]:.1f} dBFS。{event[3]}")
                else:
                    self._log(event[1])
            elif kind == "fish_error":
                self._log(event[1])
                # Native capture/configuration errors are fatal for this requested
                # session. Only a confirmed process disappearance is auto-retried.
                stopped_during_error = self.fish_stop_event is not None and self.fish_stop_event.is_set()
                if not stopped_during_error:
                    self.fish_monitor_requested = False
                    self.fish_monitor_config = None
                    self.fish_status_var.set("钓鱼监控：启动或运行失败，请查看日志")
                    if self.fish_monitor_active or self.fish_monitor_starting:
                        self._notify_fishing_monitor(False)
                self.fish_monitor_active = False
                self.fish_monitor_starting = False
            elif kind == "fish_finished":
                was_active = self.fish_monitor_active or self.fish_monitor_starting
                connection_lost = self.fish_connection_lost
                self.fish_monitor_active = False
                self.fish_monitor_starting = False
                self.fish_monitor = None
                self.fish_stop_event = None
                if was_active and not connection_lost:
                    self._notify_fishing_monitor(False)
                if self.fish_monitor_requested and connection_lost:
                    self.fish_status_var.set("钓鱼监控：等待魔兽世界重新启动，正在持续搜索……")
                    self.fish_next_process_scan = 0.0
                    self.fish_start_button.configure(state="disabled")
                    self.fish_stop_button.configure(state="normal")
                elif self.fish_monitor_requested:
                    # An unexpected clean worker exit is not allowed to leave a
                    # visually active but non-functional session behind.
                    self.fish_monitor_requested = False
                    self.fish_monitor_config = None
                    self.fish_status_var.set("钓鱼监控：已停止（监听线程意外结束）")
                    self.fish_start_button.configure(state="normal")
                    self.fish_stop_button.configure(state="disabled")
                else:
                    self.fish_start_button.configure(state="normal")
                    self.fish_stop_button.configure(state="disabled")
                    if not self.fish_status_var.get().endswith("失败，请查看日志"):
                        self.fish_status_var.set("钓鱼监控：已停止")
                self.fish_connection_lost = False
                self._log("钓鱼 / 声音监控连接线程已结束。")

    def _get_config(self) -> tuple[int, int, int]:
        key = self.key_var.get().strip().upper()
        if key not in VK_MAP:
            raise ValueError("发送按键不支持。请使用 A-Z、0-9、F1-F24 或下拉列表中的常用按键。")
        try:
            min_ms = int(self.min_var.get())
            max_ms = int(self.max_var.get())
            x = int(self.x_var.get())
            y = int(self.y_var.get())
        except ValueError:
            raise ValueError("延迟和检测点坐标必须是整数；请先完成色块校准。")
        if min_ms < 20 or max_ms > 10000 or min_ms > max_ms:
            raise ValueError("延迟范围须满足：20 ≤ 最小值 ≤ 最大值 ≤ 10000 毫秒。")
        return VK_MAP[key], min_ms, max_ms

    def calibrate(self):
        if self.calibrating:
            return
        self.calibrating = True
        self._log("开始校准：请切回游戏，把鼠标放在插件方块中央并保持不动。")
        self.pixel_text.set("校准中：3 秒后读取鼠标位置……")
        self.root.after(3000, self._finish_calibration)

    def _finish_calibration(self):
        self.calibrating = False
        pos = get_cursor_pos()
        if not pos:
            self.pixel_text.set("校准失败：无法读取鼠标位置")
            return
        x, y = pos
        self.x_var.set(str(x))
        self.y_var.set(str(y))
        saved_ok = self._save_settings()
        rgb = get_screen_pixel(x, y)
        mode = classify_pixel(rgb)
        if saved_ok:
            # Read back from disk to avoid silently claiming persistence when
            # the selected folder is not writable or settings were not updated.
            persisted = load_settings(self.settings_path)
            try:
                persisted_pair = (int(persisted.get("pixel_x")), int(persisted.get("pixel_y")))
            except (TypeError, ValueError):
                persisted_pair = None
            if persisted_pair == (x, y):
                self.saved_pixel_coords = (x, y)
                self.pixel_text.set(f"已保存检测点：({x}, {y})；当前颜色 {rgb}；状态 {mode}")
                self._log(f"校准完成并已写入 settings.json：坐标 ({x}, {y})，RGB={rgb}，状态={mode}。下次启动将自动加载。")
            else:
                self.pixel_text.set(f"检测点：({x}, {y})；保存校验失败")
                self._log(f"校准完成但保存校验失败：文件 {self.settings_path} 中的坐标与 ({x}, {y}) 不一致。")
        else:
            self.pixel_text.set(f"检测点：({x}, {y})；保存失败")
            self._log(f"校准完成但未能保存检测点坐标 ({x}, {y})；请检查文件夹写入权限。")

    def read_pixel_now(self):
        try:
            x = int(self.x_var.get())
            y = int(self.y_var.get())
        except ValueError:
            messagebox.showwarning("尚未校准", "请先点击“校准检测点”。")
            return
        rgb = get_screen_pixel(x, y)
        mode = classify_pixel(rgb)
        self.pixel_text.set(f"检测点：({x}, {y})；当前颜色 {rgb}；状态 {mode}")
        self._log(f"像素读取：RGB={rgb}，分类={mode}。")

    def request_macro_start(self, reason: str = "用户手动启动"):
        """Start only in combat/GCD or while a valid hostile target is selected."""
        if self.last_mode not in ("combat", "gcd", "hostile"):
            if self.last_mode == "chat":
                self._log("聊天输入框当前处于焦点状态，拒绝启动宏。请先关闭聊天输入框。")
            elif self.last_mode == "idle":
                self._log("当前没有战斗或有效敌对目标，拒绝启动宏；选中可攻击的存活敌人后再按快捷键。")
            else:
                self._log("插件检测点状态无法识别，拒绝启动宏；请检查校准坐标和插件状态颜色。")
            return
        if self.macro_active:
            self._log("宏已经处于运行状态。")
            return
        try:
            vk, min_ms, max_ms = self._get_config()
        except ValueError as exc:
            messagebox.showerror("设置有误", str(exc))
            return
        self._save_settings()
        self.macro_active = True
        self._sync_bgm()
        self.next_key_at = time.monotonic() + 0.05
        self.last_sent_vk = vk
        self.macro_text.set("宏：运行中（GCD暂停）" if self.gcd_paused else "宏：运行中")
        self._notify_addon(True)
        self._log(
            f"{reason}：宏已立即启动；发送键={self.key_var.get().upper()}，"
            f"随机间隔={min_ms}～{max_ms}ms。允许在实际战斗或选中有效敌对目标时手动启动；只在真实战斗结束或聊天输入时自动停止，目标切换/取消本身不会停止。"
        )

    def request_macro_stop(self, reason: str = "用户手动停止", sync_addon: bool = True):
        was_active = self.macro_active
        self.macro_active = False
        self.gcd_paused = False
        self.next_key_at = 0.0
        self._sync_bgm()
        self._failsafe_release_key()
        self.macro_text.set("宏：已停止")
        if was_active:
            # When chat owns keyboard focus, injected status chords would go
            # to the edit box instead of the addon's bindings. The addon sets
            # its own macro background to stopped on chat focus.
            if sync_addon:
                self._notify_addon(False)
            self._log(f"宏已停止：{reason}。已发送补充 KeyUp；监控继续运行。")
        else:
            self._log(f"宏本来已停止：{reason}。")

    def _failsafe_release_key(self):
        """Release the current/last configured injected key, even during stop/exit."""
        candidates = set()
        if self.last_sent_vk is not None:
            candidates.add(self.last_sent_vk)
        try:
            configured = VK_MAP.get(self.key_var.get().strip().upper())
            if configured is not None:
                candidates.add(configured)
        except Exception:
            pass
        for vk in candidates:
            try:
                if not release_key(vk):
                    self._log(f"补充 KeyUp 未被 Windows 完整接受（VK={vk}）。")
            except Exception as exc:
                self._log(f"补充 KeyUp 失败（VK={vk}）：{exc}")
        self.last_sent_vk = None

    def _notify_addon(self, running: bool) -> bool:
        # The addon maps these internal status chords to its hidden button clicks.
        # The user does not need to configure the shortcuts manually.
        if not wow_is_foreground():
            self.pending_addon_state = running
            return False
        ok = send_status_chord(running)
        if not ok:
            self.pending_addon_state = running
            self._log("游戏内状态按键未被 Windows 完整接受；将在魔兽世界重新成为前台时重试。")
        else:
            self.pending_addon_state = None
            state_name = "宏运行中（Ctrl+Alt+Shift+F11）" if running else "宏已停止（Ctrl+Alt+Shift+F10）"
            self._log(f"已向游戏发送插件状态通知：{state_name}。注意：SendInput 成功不等于游戏绑定已执行。")
        return ok

    def _set_gcd_paused(self, paused: bool):
        """Pause/resume only the sender; never change the user's macro toggle state."""
        paused = bool(paused)
        if paused == self.gcd_paused:
            return
        self.gcd_paused = paused
        # On either edge, discard the old random-delay deadline. When GCD ends,
        # the sender is eligible on the very next helper tick instead of waiting
        # out a delay that was scheduled before the GCD began.
        self.next_key_at = 0.0
        if self.macro_active:
            self.macro_text.set("宏：运行中（GCD暂停）" if paused else "宏：运行中")
        self._log("检测到 GCD：暂停发送；宏仍保持运行状态。" if paused else
                  "GCD 已结束：恢复发送；宏运行状态未改变。")

    def _process_state(self, force: bool = False):
        fg = wow_is_foreground()
        fg_name = foreground_process_name()
        self.foreground_text.set("游戏窗口：魔兽世界前台" if fg else f"游戏窗口：非前台（{fg_name or '未识别'}）")

        if not fg:
            self.fish_ready_event.clear()
            self.fish_ready_var.set("自身钓鱼状态：游戏不在前台，暂停识别")
            self.mode_text.set("插件状态：等待魔兽世界窗口前台")
            # Unfocused is a separate send gate. Preserve the macro toggle state;
            # once WoW returns to foreground the current sensor pixel is reread.
            self.last_mode = "not_foreground"
            return

        if self.pending_addon_state is not None:
            if send_status_chord(self.pending_addon_state):
                self.pending_addon_state = None
        if self.pending_fishing_status is not None:
            if send_fishing_monitor_chord(self.pending_fishing_status):
                self.pending_fishing_status = None

        try:
            x = int(self.x_var.get())
            y = int(self.y_var.get())
        except ValueError:
            self.fish_ready_event.clear()
            self.fish_ready_var.set("自身钓鱼状态：检测点未校准")
            self.mode_text.set("插件状态：未校准检测点")
            self._set_gcd_paused(False)
            if self.macro_active:
                self.request_macro_stop("检测点未校准")
            self.last_mode = "uncalibrated"
            return

        rgb = get_screen_pixel(x, y)
        sensor_mode = classify_pixel(rgb)
        fishing_ready = sensor_mode == "fishing_ready"
        if fishing_ready:
            self.fish_ready_event.set()
            if self.fish_ready_last_state is not True:
                self._log("插件状态变化：自身鱼漂等待阶段已就绪，音效识别可以工作。")
            self.fish_ready_var.set("自身钓鱼状态：等待鱼漂上钩（已就绪）")
        else:
            self.fish_ready_event.clear()
            if self.fish_ready_last_state is True:
                self._log("插件状态变化：自身钓鱼等待阶段结束，暂停鱼漂音效识别。")
            if sensor_mode == "unknown":
                self.fish_ready_var.set("自身钓鱼状态：检测点状态未知")
            elif sensor_mode == "not_foreground":
                self.fish_ready_var.set("自身钓鱼状态：游戏不在前台")
            elif sensor_mode in ("combat", "chat"):
                self.fish_ready_var.set("自身钓鱼状态：战斗 / 文字输入，已暂停")
            else:
                self.fish_ready_var.set("自身钓鱼状态：未处于鱼漂等待阶段")
        self.fish_ready_last_state = fishing_ready
        # Normalize the yellow GCD marker to combat and the cyan fishing-ready
        # marker to idle so existing macro/auto-forward gates keep their meaning.
        mode = "combat" if sensor_mode == "gcd" else "idle" if fishing_ready else sensor_mode

        # Stop the audio monitor on the addon's dedicated REAL-combat marker
        # or text-input marker. The yellow GCD marker is deliberately excluded:
        # GCD can be independent of combat and must not stop fishing monitoring.
        if sensor_mode == "combat":
            if self.fish_monitor_requested or self.fish_monitor_active or self.fish_monitor_starting:
                self.stop_fishing_monitor("检测到角色进入战斗，自动停止钓鱼监控")
        elif sensor_mode == "chat":
            if self.fish_monitor_requested or self.fish_monitor_active or self.fish_monitor_starting:
                self.stop_fishing_monitor("检测到聊天框或文字输入框获得焦点，自动停止钓鱼监控")

        if sensor_mode != "unknown":
            self.unknown_since = None

        if sensor_mode in ("combat", "gcd"):
            self.combat_was_active = True
            self._set_gcd_paused(sensor_mode == "gcd")
            if sensor_mode == "gcd":
                self.mode_text.set(f"插件状态：战斗中 · GCD暂停发送（RGB={rgb}）")
            else:
                self.mode_text.set(f"插件状态：战斗中（RGB={rgb}）")
        elif mode == "hostile":
            # A hostile target is only permission to MANUALLY start the macro.
            # It is not real combat and must never arm the combat-end stop latch.
            # If we were previously in real combat, switching to hostile means
            # PLAYER_REGEN_ENABLED occurred: stop because the actual combat ended.
            self._set_gcd_paused(False)
            if self.combat_was_active:
                self.combat_was_active = False
                if self.macro_active:
                    self.request_macro_stop("实际战斗结束（当前仍选中敌对目标）")
                else:
                    self._log("检测到实际战斗结束；宏此前已停止。")
            self.mode_text.set(f"插件状态：已选中敌对目标（仅允许手动启动）（RGB={rgb}）")
        elif mode == "chat":
            self._set_gcd_paused(False)
            self.mode_text.set("插件状态：聊天输入框已打开")
            if self.macro_active:
                self.request_macro_stop("检测到聊天输入框获得焦点，自动停止宏", sync_addon=False)
        elif mode == "idle":
            self._set_gcd_paused(False)
            self.mode_text.set("插件状态：钓鱼等待中 · 音效识别待命" if fishing_ready else "插件状态：非战斗")
            # Only a previously observed REAL combat session can end here.
            # Losing/clearing a hostile target outside combat must not stop an
            # already manually-started sender; the user may stop it manually.
            if self.combat_was_active:
                self.combat_was_active = False
                if self.macro_active:
                    self.request_macro_stop("实际战斗结束，自动停止宏")
                else:
                    self._log("检测到实际战斗结束；宏此前已停止，无需执行停止操作。")
        else:
            # Unknown pixels are not evidence that combat ended or that the
            # target changed. Pause key injection until a known state returns,
            # but preserve macro_active, combat_was_active, and GCD pause state.
            if self.macro_active:
                if self.unknown_since is None:
                    self.unknown_since = time.monotonic()
                unknown_age = time.monotonic() - self.unknown_since
                self.mode_text.set(f"插件状态：颜色暂时无法识别，暂停发送但保留宏状态（{unknown_age:.2f}s，RGB={rgb}）")
            else:
                self.unknown_since = None
                self.mode_text.set(f"插件状态：颜色暂时无法识别（RGB={rgb}）")

        if force or mode != self.last_mode:
            self._log(f"插件状态变化：{mode}（传感器={sensor_mode}，RGB={rgb}）")
        self.last_mode = mode

    def test_key(self):
        try:
            vk, _, _ = self._get_config()
        except ValueError as exc:
            messagebox.showerror("设置有误", str(exc))
            return
        if not wow_is_foreground():
            messagebox.showwarning("请先切回游戏", "为了避免按键发送到其他程序，请先让 Wow.exe 成为前台窗口。")
            return
        ok = send_key(vk)
        self._log(f"单次按键测试：{self.key_var.get().upper()}，SendInput={'成功' if ok else '失败'}。")

    def _get_auto_forward_key(self) -> tuple[int, str]:
        """Return the configured WoW Toggle Autorun virtual key and display name."""
        key_name = self.auto_forward_key_var.get().strip().upper()
        if key_name not in VK_MAP:
            raise ValueError("自动奔跑触发键无效。请填写 \\、BACKSLASH、OEM_5、NUMLOCK 或支持的按键名称。")
        return VK_MAP[key_name], key_name

    def _poll_auto_forward(self):
        """Start WoW autorun only when the addon reports an allowed state.

        The helper never sends the autorun toggle key to turn autorun off.
        Once started, WoW's own W/S movement input is responsible for cancelling
        native autorun. Combat/chat/hostile-target states only block a new start.
        """
        w_down = bool(user32.GetAsyncKeyState(ord("W")) & 0x8000)
        s_down = bool(user32.GetAsyncKeyState(ord("S")) & 0x8000)
        in_game = wow_is_foreground()
        mode = self.last_mode
        w_pressed = w_down and not self.auto_forward_w_was_down
        s_pressed = s_down and not self.auto_forward_s_was_down
        hard_block_state = mode in ("combat", "chat", "hostile")
        soft_block_state = mode in ("unknown", "uncalibrated")

        if mode == "hostile":
            if not self.auto_forward_hostile_block_logged:
                self._log("持续前进：当前选中存活的可攻击敌对目标；仅禁止开启新的自动前进，不会发送关闭键。")
                self.auto_forward_hostile_block_logged = True
        else:
            self.auto_forward_hostile_block_logged = False

        # Outside WoW, W/S must never start or cancel autorun. Losing focus only
        # pauses the hold detector; it does not send the configured toggle key.
        if not in_game or mode == "not_foreground":
            self.auto_forward_w_started = None
            self.auto_forward_blocked_until_w_release = w_down
            self.auto_forward_w_was_down = w_down
            self.auto_forward_s_was_down = s_down
            return

        # Unknown/un-calibrated sensor data cannot authorize a new start. It also
        # must not toggle off an autorun that has already been enabled.
        if soft_block_state:
            self.auto_forward_w_started = None
            if w_down:
                self.auto_forward_blocked_until_w_release = True
            elif self.auto_forward_blocked_until_w_release:
                self.auto_forward_blocked_until_w_release = False
            self.auto_forward_w_was_down = w_down
            self.auto_forward_s_was_down = s_down
            return

        # Combat, chat input and a living attackable hostile target are permission
        # gates only: they prevent a NEW W-hold trigger. They never send the
        # autorun toggle key as an automatic stop command.
        if hard_block_state:
            self.auto_forward_w_started = None
            if w_down:
                self.auto_forward_blocked_until_w_release = True
            elif self.auto_forward_blocked_until_w_release:
                self.auto_forward_blocked_until_w_release = False

            # If the user physically moves in the game during combat/hostile
            # mode, WoW handles cancellation natively. Clear only our bookkeeping;
            # do not inject the toggle key. Chat keystrokes are text, not movement.
            if self.auto_forward_active and mode in ("combat", "hostile") and (w_pressed or s_pressed):
                self.auto_forward_active = False
                self._log("持续前进：检测到游戏内 W/S 操作；由魔兽自身移动输入接管，不发送自动奔跑关闭键。")

            self.auto_forward_w_was_down = w_down
            self.auto_forward_s_was_down = s_down
            return

        try:
            hold_s = float(self.auto_forward_hold_var.get().strip())
            if not 0.2 <= hold_s <= 30.0:
                hold_s = 0.8
        except (TypeError, ValueError):
            hold_s = 0.8

        if not self.auto_forward_enabled_var.get():
            self.auto_forward_w_started = None
            self.auto_forward_blocked_until_w_release = False
        elif self.auto_forward_blocked_until_w_release:
            # A hold begun during a blocked state/focus loss is discarded in full.
            self.auto_forward_w_started = None
            if not w_down:
                self.auto_forward_blocked_until_w_release = False
        elif self.auto_forward_active:
            if w_pressed or s_pressed:
                # WoW handles cancelling native autorun when a movement key is
                # pressed. Never send the toggle key a second time.
                self.auto_forward_active = False
                self._log("持续前进：再次操作 W/S，交由魔兽自身移动输入取消自动奔跑；辅助程序未发送关闭键。")
        elif w_down:
            if self.auto_forward_w_started is None:
                self.auto_forward_w_started = time.monotonic()
                self._log("持续前进：检测到 W 按下，开始计算长按时间。")
            elif time.monotonic() - self.auto_forward_w_started >= hold_s:
                # SendInput reaches the foreground game's actual keyboard input
                # path; PostMessage is often ignored by games using raw input.
                try:
                    autorun_vk, autorun_name = self._get_auto_forward_key()
                except ValueError as exc:
                    self._log(str(exc))
                    self.auto_forward_w_started = None
                    self.auto_forward_w_was_down = w_down
                    self.auto_forward_s_was_down = s_down
                    return
                ok = send_key(autorun_vk)
                if ok:
                    self.auto_forward_active = True
                    self._log(
                        f"持续前进：W 已长按 {hold_s:.1f} 秒，已通过 SendInput 发送 {autorun_name}（VK={autorun_vk:#04x}）；"
                        "松开 W 后应继续自动前进。再次按 W 或 S 由游戏自身取消。"
                    )
                    # Notify the addon only after the configured autorun key was
                    # submitted successfully. This chord displays a notice only.
                    notice_ok = send_internal_status_chord(VK_F8)
                    if notice_ok:
                        self._log("持续前进：已向 WoW 插件发送开启提示（Ctrl+Alt+Shift+F8）。")
                    else:
                        self._log("持续前进：自动奔跑键已发送，但插件提示按键发送失败。")
                else:
                    self._log(f"持续前进：已达到长按时间，但 {autorun_name} 输入发送失败；请检查游戏与辅助程序权限是否一致。")
                self.auto_forward_w_started = None
        else:
            self.auto_forward_w_started = None

        self.auto_forward_w_was_down = w_down
        self.auto_forward_s_was_down = s_down

    def tick(self):
        if self.closing:
            return
        try:
            self._refresh_bgm_health()

            now = time.monotonic()
            if now >= self.next_state_check:
                self._process_state()
                self.next_state_check = time.monotonic() + (0.01 if self.macro_active else 0.05)

            # Evaluate a hotkey only after refreshing the sensor state, so a
            # just-selected hostile target is not rejected due to stale idle.
            self._handle_hotkey_events()
            self._handle_fishing_events()
            self._poll_fishing_process()
            self._poll_auto_forward()

            # Reassert the in-game monitoring marker periodically. A /reload
            # resets addon Lua state, while the Windows audio monitor continues.
            if self.fish_monitor_requested and self.fish_monitor_active and wow_is_foreground():
                if time.monotonic() - self.last_fishing_status_notify >= 15.0:
                    self._notify_fishing_monitor(True)

            # A valid combat/hostile state is required only at the manual start
            # request. Once started, target changes or clearing a target do not
            # stop the sender. Automatic stops are limited to actual combat end
            # (detected above) and chat focus. Unknown pixels pause injection
            # without clearing macro_active; GCD pauses/resumes independently.
            send_state_known = self.last_mode not in ("chat", "unknown", "not_foreground", "uncalibrated")
            if self.macro_active and wow_is_foreground() and send_state_known and not self.gcd_paused:
                try:
                    vk, min_ms, max_ms = self._get_config()
                except ValueError:
                    self.request_macro_stop("按键或延迟设置无效")
                else:
                    now = time.monotonic()
                    if now >= self.next_key_at:
                        if send_key(vk):
                            self.last_sent_vk = vk
                            self.next_key_at = time.monotonic() + random.randint(min_ms, max_ms) / 1000.0
                        else:
                            self.request_macro_stop("Windows 键盘输入发送失败")
        except Exception as exc:
            self._log(f"运行错误，已采取停止措施：{exc}")
            self.request_macro_stop("程序运行错误")
        self.after_id = self.root.after(5, self.tick)

    def close(self):
        self.closing = True
        self.request_macro_stop("关闭辅助程序")
        # Do not send the Toggle Autorun key on helper shutdown. The helper
        # only starts native autorun; stopping remains the user's in-game W/S
        # movement action, as requested.
        try:
            self.bgm_player.stop()
            self.bgm_player.shutdown()
        except Exception:
            pass
        self._failsafe_release_key()
        if self.hotkey_listener:
            self.hotkey_listener.stop()
            self.hotkey_listener = None
        if self.fishing_hotkey_listener:
            self.fishing_hotkey_listener.stop()
            self.fishing_hotkey_listener = None
        if self.fish_stop_event:
            self.fish_stop_event.set()
        if self.fish_monitor and self.fish_monitor.is_alive():
            self.fish_monitor.join(timeout=1.0)
        self._notify_fishing_monitor(False)
        self._save_settings()
        if self.after_id:
            try:
                self.root.after_cancel(self.after_id)
            except tk.TclError:
                pass
        self.root.destroy()


def cleanup_stale_bridge_instances():
    """Stop legacy detached helper copies before this instance starts sending keys.

    Earlier launchers used pythonw/start and could leave a hidden helper running
    after its console window disappeared. Match the script basename in command
    lines, but never terminate this process.
    """
    try:
        import subprocess
        marker = 'WoWCombatBridge.py'
        ps = r"""
$marker = '__WCB_MARKER__'
$procs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.ProcessId -ne __WCB_PID__ -and
    ($_.Name -ieq 'python.exe' -or $_.Name -ieq 'pythonw.exe') -and
    $_.CommandLine -and $_.CommandLine.IndexOf($marker, [System.StringComparison]::OrdinalIgnoreCase) -ge 0
}
foreach ($p in $procs) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
""".replace('__WCB_MARKER__', marker).replace('__WCB_PID__', str(os.getpid()))
        subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-Command", ps],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0),
            timeout=8,
            check=False,
        )
    except Exception as exc:
        # Cleanup is best-effort; the UI log explains that older copies may remain.
        print(f"警告：无法自动清理旧版隐藏进程：{exc}")


def acquire_single_instance():
    """Prevent detached/duplicate helper copies from continuing to send keys."""
    ctypes.set_last_error(0)
    handle = kernel32.CreateMutexW(None, True, MUTEX_NAME)
    if not handle:
        raise ctypes.WinError(ctypes.get_last_error())
    if ctypes.get_last_error() == 183:  # ERROR_ALREADY_EXISTS
        kernel32.CloseHandle(handle)
        return None
    return handle


def _startup_diagnostic(message: str) -> None:
    """Append a small boot trace to startup.log, including pre-GUI failures."""
    try:
        log_path = Path(__file__).resolve().with_name("startup.log")
        with log_path.open("a", encoding="utf-8") as stream:
            stream.write(f"[Python startup] {time.strftime('%Y-%m-%d %H:%M:%S')} {message}\n")
            stream.flush()
    except Exception:
        pass


def main():
    _startup_diagnostic(f"Python entry reached; pid={os.getpid()}; executable={os.sys.executable}")
    mutex_handle = None
    try:
        mutex_handle = acquire_single_instance()
        _startup_diagnostic(f"single-instance mutex acquired={bool(mutex_handle)}")
        if not mutex_handle:
            messagebox.showwarning(
                "WoW Combat Bridge 已在运行",
                "检测到另一个 WoW Combat Bridge 实例。为避免多个程序同时发送按键，本次不会重复启动。\n\n请检查任务栏或任务管理器中的旧实例。",
            )
            return

        # Do not automatically kill other Python processes by command-line substring.
        # The named mutex above is the safe duplicate-instance guard; stale-process
        # cleanup could terminate this helper or unrelated Python tools on some setups.
        _startup_diagnostic("creating Tk root; stale-process termination skipped")
        root = tk.Tk()
        _startup_diagnostic("Tk root created; constructing BridgeApp")
        app = BridgeApp(root)
        _startup_diagnostic("BridgeApp initialized; entering Tk mainloop")
        root.mainloop()
        _startup_diagnostic("Tk mainloop exited normally")
    except BaseException as exc:
        _startup_diagnostic(f"FATAL {type(exc).__name__}: {exc}\n{traceback.format_exc()}")
        try:
            messagebox.showerror("WoW Combat Bridge 启动错误", f"{type(exc).__name__}: {exc}\n\n详细信息已写入 startup.log。")
        except Exception:
            pass
        raise
    finally:
        # Final defensive key-up in case shutdown interrupted a send.
        try:
            if 'app' in locals():
                app._failsafe_release_key()
        except Exception:
            pass
        if mutex_handle:
            try:
                kernel32.CloseHandle(mutex_handle)
            except Exception:
                pass

if __name__ == "__main__":
    main()
