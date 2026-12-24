// The few Windows calls the app needs: which window is in front, whether a key is down, and pressing
// Ctrl+V. On other systems (development on a Mac) every call is a harmless stand-in.
import path from "node:path";
import { createRequire } from "node:module";

const VK = { control: 0x11, shift: 0x10, alt: 0x12, lwin: 0x5b, rwin: 0x5c, v: 0x56, mask: 0xe8 };
const KEYUP = 2;

interface User32 {
  GetForegroundWindow(): bigint;
  SetForegroundWindow(handle: bigint): boolean;
  GetAsyncKeyState(key: number): number;
  keybd_event(key: number, scan: number, flags: number, extra: number): void;
  GetWindowThreadProcessId(handle: bigint, pid: number[]): number;
}

let user32: User32 | null = null;

export const isWindows = process.platform === "win32";

export function loadNative(here: string) {
  if (!isWindows) return;
  // build.mjs puts koffi's Windows binary next to the bundle; inside the installed app it sits outside app.asar.
  const file = path.join(here.replace(/app\.asar(?=[\\/])/, "app.asar.unpacked"), "koffi.node");
  const koffi = createRequire(import.meta.url)(file);
  const lib = koffi.load("user32.dll");
  user32 = {
    GetForegroundWindow: lib.func("intptr_t __stdcall GetForegroundWindow()"),
    SetForegroundWindow: lib.func("bool __stdcall SetForegroundWindow(intptr_t hWnd)"),
    GetAsyncKeyState: lib.func("short __stdcall GetAsyncKeyState(int vKey)"),
    keybd_event: lib.func("void __stdcall keybd_event(uint8_t bVk, uint8_t bScan, uint32_t dwFlags, uintptr_t dwExtraInfo)"),
    GetWindowThreadProcessId: lib.func("uint32_t __stdcall GetWindowThreadProcessId(intptr_t hWnd, _Out_ uint32_t *pid)"),
  };
}

export const foregroundWindow = (): bigint => (user32 ? BigInt(user32.GetForegroundWindow()) : 0n);

export function processOf(handle: bigint): number {
  const pid = [0];
  user32?.GetWindowThreadProcessId(handle, pid);
  return pid[0];
}

export const isKeyDown = (key: number): boolean => !!user32 && (user32.GetAsyncKeyState(key) & 0x8000) !== 0;

/**
 * An app that sees Alt go down and up with nothing between opens its menu bar. The hotkey's own key never
 * reaches it, so this presses a key that Windows leaves unassigned.
 */
export function maskAltTap() {
  if (!isKeyDown(VK.alt)) return;
  user32?.keybd_event(VK.mask, 0, 0, 0);
  user32?.keybd_event(VK.mask, 0, KEYUP, 0);
}

const sleep = (ms: number) => new Promise((resolve) => setTimeout(resolve, ms));

/** Presses Ctrl+V in `target`. False if that window is no longer in front. */
export async function pressPaste(target: bigint): Promise<boolean> {
  if (!user32) return false;
  // A held Alt or Shift would turn Ctrl+V into another shortcut.
  for (let i = 0; i < 100 && [VK.control, VK.shift, VK.alt, VK.lwin, VK.rwin].some(isKeyDown); i++) await sleep(20);
  if (foregroundWindow() !== target) {
    user32.SetForegroundWindow(target);
    await sleep(80);
    if (foregroundWindow() !== target) return false;
  }
  user32.keybd_event(VK.control, 0, 0, 0);
  user32.keybd_event(VK.v, 0, 0, 0);
  user32.keybd_event(VK.v, 0, KEYUP, 0);
  user32.keybd_event(VK.control, 0, KEYUP, 0);
  return true;
}

/** The Windows key code for the last part of an accelerator such as "Alt+1". 0 if it isn't one we can follow. */
export function keyCode(accelerator: string): number {
  const key = accelerator.split("+").at(-1) ?? "";
  if (/^[A-Z0-9]$/i.test(key)) return key.toUpperCase().charCodeAt(0);
  const f = /^F(\d{1,2})$/i.exec(key);
  if (f) return 0x6f + Number(f[1]);
  return { Space: 0x20, Insert: 0x2d, Home: 0x24, End: 0x23, PageUp: 0x21, PageDown: 0x22 }[key] ?? 0;
}
