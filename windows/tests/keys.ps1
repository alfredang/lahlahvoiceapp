# Presses the hotkeys the way a keyboard does. Dictate is Ctrl+Alt+D (set earlier in the test), paste last is Alt+3.
param([string]$Action)
Add-Type -Namespace Win -Name Keys -MemberDefinition '[DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, System.UIntPtr extra);'
function Down($k) { [Win.Keys]::keybd_event($k, 0, 0, [UIntPtr]::Zero); Start-Sleep -Milliseconds 30 }
function Up($k) { [Win.Keys]::keybd_event($k, 0, 2, [UIntPtr]::Zero); Start-Sleep -Milliseconds 30 }
switch ($Action) {
  'tap'  { Down 0x11; Down 0x12; Down 0x44; Up 0x44; Up 0x12; Up 0x11 }
  'hold' { Down 0x11; Down 0x12; Down 0x44; Start-Sleep -Milliseconds 7500; Up 0x44; Up 0x12; Up 0x11 }
  'last' { Down 0x12; Down 0x33; Up 0x33; Up 0x12 }
}
