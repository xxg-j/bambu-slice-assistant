# ============================================================
# 拓竹切片助手 - Bambu Slicing Assistant (v2)
# 批量切片 STL/STEP 为 3MF，自动朝向、截图、另存为、一键发送打印
# 运行：双击 启动拓竹切片助手.bat
# ============================================================

param([switch]$Test, [string]$TestFile)

$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

# ---------- 配置 ----------
# 技能脚本目录（可选，不影响主流程）
$script:Skill    = ''
$script:BambuExe = ''
$script:PresetNames = @('0.20mm Standard @BBL A1', '0.20mm Standard @BBL A1M')
$script:PresetRoots = @()

# 参考窗口几何（坐标在该窗口下标定，运行时按实际窗口尺寸缩放，适配不同分辨率）
$script:RefL = -10
$script:RefT = -10
$script:RefW = 2580
$script:RefH = 1548
$script:PatternMap  = @{ '螺旋体'='gyroid'; '螺旋'='spiral'; '网格'='grid'; '直线'='rectilinear'; '八芒星螺旋'='octagram-spiral'; '蜂窝'='honeycomb' }
$script:SupportMap  = @{ '树状(自动)'='tree(auto)'; '普通(自动)'='normal(auto)' }
$script:WallMap     = @{ '内墙/外墙'='inner wall/outer wall'; '外墙/内墙'='outer wall/inner wall'; '内墙/外墙/内墙'='inner wall/outer wall/inner wall' }
$script:BrimMap     = @{ '自动'='auto_brim'; '绘制'='painted'; '仅外侧'='outer_only'; '仅内侧'='inner_only'; '内侧和外侧'='outer_and_inner'; '无brim'='no_brim' }

# 打印机型号配置：工艺预设 / 机器配置 / 匹配关键字
$script:ModelMap = @{
  'A1'  = @{ Preset = '0.20mm Standard @BBL A1';   Machine = 'Bambu Lab A1 0.4 nozzle';         Match = 'Bambu Lab A1'; MiniBad = $true }
  'X1C' = @{ Preset = '0.20mm Standard @BBL X1C'; Machine = 'Bambu Lab X1 Carbon 0.4 nozzle'; Match = 'Bambu Lab X1 Carbon'; MiniBad = $false }
}

# 自动化坐标（最大化窗口后）
$script:XY = @{
  Canvas     = @(1600, 800)   # 3D 视口中心（点击模型选中）
  AutoOrient = @(1040, 137)   # 视口顶部工具栏第 1 个图标（带 AUTO 文字）：自动朝向（全局整理左边）
  Slice      = @(2215, 75)    # 切片单盘
  Print      = @(2423, 75)    # 打印单盘
  Send       = @(1704, 1210)  # 发送打印任务对话框的发送按钮
}

# ---------- Bambu Studio 自动检测 ----------
function Find-BambuStudio {
  $candidates = @(
    (Join-Path $env:LOCALAPPDATA 'Programs\Bambu Studio\bambu-studio.exe'),
    (Join-Path $env:ProgramFiles 'Bambu Studio\bambu-studio.exe'),
    (Join-Path $env:ProgramFiles 'BambuLab\Bambu Studio\bambu-studio.exe'),
    (Join-Path $env:ProgramFiles 'BambuStudio\bambu-studio.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Bambu Studio\bambu-studio.exe'),
    'D:\BambuStudio\bambu-studio.exe',
    'D:\Codex\Bambu Studio\bambu-studio.exe'
  )
  $uninst = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
  )
  foreach ($r in $uninst) {
    try {
      $items = Get-ItemProperty -Path $r -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -match 'Bambu' -and $_.DisplayName -match 'Studio' }
      foreach ($it in $items) {
        if ($it.InstallLocation) {
          $p = Join-Path $it.InstallLocation 'bambu-studio.exe'
          if (Test-Path -LiteralPath $p) { return $p }
        }
      }
    } catch { }
  }
  foreach ($c in $candidates) {
    if (Test-Path -LiteralPath $c) { return $c }
  }
  return $null
}

$script:BambuExe = Find-BambuStudio
if (-not $script:BambuExe) {
  $script:BambuExe = (Join-Path ${env:ProgramFiles} 'Bambu Studio\bambu-studio.exe')
}
$script:BambuRoot = Split-Path -Parent $script:BambuExe
$script:PresetRoots = @()
$pAppData = Join-Path $env:APPDATA 'BambuStudio\system\BBL\process'
if (Test-Path -LiteralPath $pAppData) { $script:PresetRoots += $pAppData }
$pInstall = Join-Path $script:BambuRoot 'resources\profiles\BBL\process'
if (Test-Path -LiteralPath $pInstall) { $script:PresetRoots += $pInstall }
if ($script:PresetRoots.Count -eq 0) {
  $script:PresetRoots = @($pAppData, $pInstall)
}

if (-not (Test-Path -LiteralPath $script:BambuExe)) {
  Add-Type -AssemblyName System.Windows.Forms
  [System.Windows.Forms.MessageBox]::Show(
    '未检测到 Bambu Studio，请先在本机安装 Bambu Studio 再运行本软件。',
    '拓竹切片助手',
    'OK',
    'Warning'
  ) | Out-Null
}

# ---------- C# 辅助 ----------
Add-Type @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class BA {
  public delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
  public delegate bool EnumChildProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr hWndParent, EnumChildProc lpEnumFunc, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int X, int Y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint dwFlags, uint dx, uint dy, uint dwData, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr hWndInsertAfter, int X, int Y, int cx, int cy, uint uFlags);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
  [DllImport("user32.dll")] public static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr hWnd, StringBuilder lpClassName, int nMaxCount);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr SendMessage(IntPtr hWnd, uint Msg, IntPtr wParam, string lParam);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
  [StructLayout(LayoutKind.Sequential)] public struct INPUT { public uint type; public InputUnion U; }
  [StructLayout(LayoutKind.Explicit)] public struct InputUnion { [FieldOffset(0)] public KEYBDINPUT ki; }
  [StructLayout(LayoutKind.Sequential)] public struct KEYBDINPUT { public ushort wVk; public ushort wScan; public uint dwFlags; public uint time; public IntPtr dwExtraInfo; }

  public static void TypeUnicode(string text) {
    foreach (char c in text) { SendKey(c, false); SendKey(c, true); }
  }
  private static void SendKey(char c, bool keyUp) {
    INPUT[] inputs = new INPUT[1];
    inputs[0].type = 1;
    inputs[0].U.ki.wVk = 0;
    inputs[0].U.ki.wScan = (ushort)c;
    inputs[0].U.ki.dwFlags = 0x0004u | (keyUp ? 0x0002u : 0u);
    inputs[0].U.ki.time = 0;
    inputs[0].U.ki.dwExtraInfo = IntPtr.Zero;
    SendInput(1, inputs, Marshal.SizeOf(typeof(INPUT)));
  }
  public static void Tap(byte vk) { keybd_event(vk, 0, 0, UIntPtr.Zero); keybd_event(vk, 0, 2, UIntPtr.Zero); }
  public static void TapDown(byte vk) { keybd_event(vk, 0, 0, UIntPtr.Zero); }
  public static void TapUp(byte vk) { keybd_event(vk, 0, 2, UIntPtr.Zero); }
  public static void Click(int x, int y) {
    SetCursorPos(x, y);
    System.Threading.Thread.Sleep(120);
    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
  }
  public static string[] WindowList() {
    List<string> r = new List<string>();
    EnumWindows(delegate(IntPtr h, IntPtr l) {
      StringBuilder sb = new StringBuilder(512);
      GetWindowText(h, sb, 512);
      uint pid;
      GetWindowThreadProcessId(h, out pid);
      r.Add(h.ToInt64() + "|" + pid + "|" + (IsWindowVisible(h) ? "1" : "0") + "|" + sb.ToString());
      return true;
    }, IntPtr.Zero);
    return r.ToArray();
  }
  public static int[] WindowRect(IntPtr h) {
    RECT r; GetWindowRect(h, out r);
    return new int[] { r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top };
  }
  public static string[] ChildList(IntPtr parent) {
    List<string> r = new List<string>();
    EnumChildWindows(parent, delegate(IntPtr h, IntPtr l) {
      StringBuilder t = new StringBuilder(512);
      StringBuilder c = new StringBuilder(256);
      GetWindowText(h, t, 512);
      GetClassName(h, c, 256);
      RECT rc; GetWindowRect(h, out rc);
      r.Add(h.ToInt64() + "|" + c.ToString() + "|" + t.ToString() + "|" + (rc.Right - rc.Left) + "|" + (rc.Bottom - rc.Top));
      return true;
    }, IntPtr.Zero);
    return r.ToArray();
  }
  public static void MsgClick(IntPtr h, int x, int y) {
    IntPtr lp = (IntPtr)((y << 16) | (x & 0xFFFF));
    SendMessage(h, 0x0200, (IntPtr)1, lp);
    System.Threading.Thread.Sleep(60);
    SendMessage(h, 0x0201, (IntPtr)1, lp);
    System.Threading.Thread.Sleep(100);
    SendMessage(h, 0x0202, (IntPtr)0, lp);
  }
  public static void Wheel(int x, int y, int delta) {
    SetCursorPos(x, y);
    mouse_event(0x0800, 0, (uint)delta, 0, UIntPtr.Zero);
  }
}
"@

# ---------- 窗口/输入辅助 ----------
function Find-WindowByTitle {
  param([string]$TitleLike)
  $rows = [BA]::WindowList()
  foreach ($row in $rows) {
    $parts = $row.Split('|')
    if ($parts[3] -like "*$TitleLike*" -and $parts[2] -eq '1') {
      return [pscustomobject]@{ Hwnd = [IntPtr][long]$parts[0]; Pid = [int]$parts[1]; Title = $parts[3] }
    }
  }
  return $null
}

function Find-BambuWindows {
  $bambuPid = (Get-Process -Name 'bambu-studio' -ErrorAction SilentlyContinue | Select-Object -First 1).Id
  if (-not $bambuPid) { return @() }
  $rows = [BA]::WindowList()
  $out = @()
  foreach ($row in $rows) {
    $parts = $row.Split('|')
    if ([int]$parts[1] -eq $bambuPid -and $parts[2] -eq '1') {
      $out += [pscustomobject]@{ Hwnd = [IntPtr][long]$parts[0]; Title = $parts[3] }
    }
  }
  return $out
}

function Find-MainWindow {
  $ws = Find-BambuWindows
  return ($ws | Where-Object { $_.Title -like '*BambuStudio*' -and $_.Title -notlike '*Warning*' } | Select-Object -First 1)
}

function Minimize-MainWindow {
  $m = Find-MainWindow
  if ($m) { [BA]::ShowWindow($m.Hwnd, 6) | Out-Null }   # SW_MINIMIZE
}

function Restore-MainWindow {
  $m = Find-MainWindow
  if ($m) {
    [BA]::ShowWindow($m.Hwnd, 9) | Out-Null             # SW_RESTORE
    Start-Sleep -Milliseconds 300
    [BA]::ShowWindow($m.Hwnd, 3) | Out-Null             # SW_MAXIMIZE
    Start-Sleep -Milliseconds 400
  }
}

# 关闭当前项目，并处理“是否保存”提示
function Close-Project {
  $m = Find-MainWindow
  if (-not $m) { return }
  Restore-MainWindow
  Send-ClickMain 1600 800
  Start-Sleep -Milliseconds 400
  Send-CtrlW
  Start-Sleep -Seconds 1
  # 处理可能的保存/确认提示（点“否 / 不保存 / 取消”）
  for ($i = 0; $i -lt 3; $i++) {
    $dlg = $null
    foreach ($t in @('保存', '确认')) {
      $dlg = Find-WindowByTitle -TitleLike $t
      if ($dlg) { break }
    }
    if (-not $dlg) { break }
    Raise-Window $dlg.Hwnd
    Start-Sleep -Milliseconds 300
    if (Click-DialogButton -DialogHwnd $dlg.Hwnd -ButtonText '否') { }
    elseif (Click-DialogButton -DialogHwnd $dlg.Hwnd -ButtonText '不保存') { }
    else { Click-DialogButton -DialogHwnd $dlg.Hwnd -ButtonText '取消' | Out-Null }
    Start-Sleep -Seconds 1
  }
  Minimize-MainWindow
}

function Raise-Window {
  param([IntPtr]$Hwnd)
  [BA]::SetWindowPos($Hwnd, [IntPtr](-2), 0, 0, 0, 0, 0x0003) | Out-Null
  [BA]::SetForegroundWindow($Hwnd) | Out-Null
  Start-Sleep -Milliseconds 400
  [BA]::SetWindowPos($Hwnd, [IntPtr](-3), 0, 0, 0, 0, 0x0003) | Out-Null
}

function Send-Click { param([int]$X, [int]$Y) [BA]::Click($X, $Y); Start-Sleep -Milliseconds 200 }

# 按当前 Bambu 主窗口尺寸缩放参考坐标后点击（适配不同分辨率/显示器）
function Send-ClickMain {
  param([int]$RefX, [int]$RefY)
  $m = Find-MainWindow
  if (-not $m) { return }
  $rect = [BA]::WindowRect($m.Hwnd)
  if ($rect[2] -le 0 -or $rect[3] -le 0) { return }
  $ax = [int]($rect[0] + ($RefX - $script:RefL) * $rect[2] / $script:RefW)
  $ay = [int]($rect[1] + ($RefY - $script:RefT) * $rect[3] / $script:RefH)
  [BA]::Click($ax, $ay)
  Start-Sleep -Milliseconds 200
}
function Send-Text { param([string]$Text, [switch]$Enter) [BA]::TypeUnicode($Text); if ($Enter) { [BA]::Tap(0x0D) } }
function Send-SaveAs { [BA]::TapDown(0x11); [BA]::TapDown(0x10); [BA]::Tap(0x53); [BA]::TapUp(0x10); [BA]::TapUp(0x11) }
function Send-AltS { [BA]::TapDown(0x12); [BA]::Tap(0x53); [BA]::TapUp(0x12) }
function Send-CtrlW { [BA]::TapDown(0x11); [BA]::Tap(0x57); [BA]::TapUp(0x11) }

function Wait-TopWindow {
  param([string]$TitleLike, [int]$TimeoutSec = 60)
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    $w = Find-WindowByTitle -TitleLike $TitleLike
    if ($w) { return $w }
    Start-Sleep -Seconds 1
  }
  return $null
}

function Wait-WindowGone {
  param([string]$TitleLike, [int]$TimeoutSec = 20)
  $deadline = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $deadline) {
    if (-not (Find-WindowByTitle -TitleLike $TitleLike)) { return $true }
    Start-Sleep -Seconds 1
  }
  return $false
}

function Click-UIAButton {
  param([IntPtr]$WindowHwnd, [string]$ButtonName)
  $root = [System.Windows.Automation.AutomationElement]::FromHandle($WindowHwnd)
  $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $ButtonName)
  $el = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
  if (-not $el) { return $false }
  $r = $el.Current.BoundingRectangle
  if ($r.Width -le 0 -or $r.Height -le 0) { return $false }
  [BA]::Click([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2))
  Start-Sleep -Milliseconds 300
  return $true
}

# 通过消息点击对话框按钮（不受窗口遮挡影响）
function Click-DialogButton {
  param([IntPtr]$DialogHwnd, [string]$ButtonText)
  $children = [BA]::ChildList($DialogHwnd)
  foreach ($row in $children) {
    $parts = $row.Split('|')
    if ($parts[2] -like "*$ButtonText*") {
      $w = [int]$parts[3]
      $h = [int]$parts[4]
      if ($w -gt 0 -and $h -gt 0) {
        [BA]::MsgClick([IntPtr][long]$parts[0], [int]($w / 2), [int]($h / 2))
        return $true
      }
    }
  }
  return $false
}

# ---------- 参数写入工艺预设 ----------
function Set-JsonProp {
  param($Obj, [string]$Name, $Value)
  if ($Obj.PSObject.Properties[$Name]) {
    $Obj.$Name = $Value
  } else {
    $Obj | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
  }
}

function Update-Presets {
  param(
    [double]$LayerHeight = 0.2,
    [int]$InfillDensity = 30,
    [string]$PatternZh = '螺旋体',
    [bool]$Support = $true,
    [string]$SupportTypeZh = '树状(自动)',
    [string]$WallZh = '内墙/外墙',
    [bool]$SupportPlateOnly = $false,
    [bool]$SupportCritical = $false,
    [string]$BrimZh = '自动',
    [string]$BrimWidth = '15',
    [string]$Model = 'A1'
  )
  $presetName = $script:ModelMap[$Model].Preset
  if (-not $presetName) { throw "未知打印机型号: $Model" }
  $pattern = $script:PatternMap[$PatternZh]
  if (-not $pattern) { throw "未知填充图案: $PatternZh" }
  if ($InfillDensity -ge 100) {
    $pattern = 'rectilinear'
    $PatternZh = '直线'
  }
  $stype = $script:SupportMap[$SupportTypeZh]
  if (-not $stype) { throw "未知支撑类型: $SupportTypeZh" }
  $wall = $script:WallMap[$WallZh]
  if (-not $wall) { throw "未知墙顺序: $WallZh" }
  $brim = $script:BrimMap[$BrimZh]
  if (-not $brim) { throw "未知 Brim 类型: $BrimZh" }
  $density = "$InfillDensity%"

  $updated = 0
  foreach ($root in $script:PresetRoots) {
    $files = Get-ChildItem -Path $root -Filter ($presetName + '.json') -File -ErrorAction SilentlyContinue
    foreach ($f in $files) {
      $path = $f.FullName
      try {
        if (-not (Test-Path -LiteralPath ($path + '.bak'))) {
          Copy-Item -LiteralPath $path -Destination ($path + '.bak') -Force
        }
        $text = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8)
        $json = $text | ConvertFrom-Json
        Set-JsonProp $json 'layer_height' ([string]$LayerHeight)
        Set-JsonProp $json 'sparse_infill_density' $density
        Set-JsonProp $json 'sparse_infill_pattern' $pattern
        Set-JsonProp $json 'enable_support' $(if ($Support) { '1' } else { '0' })
        Set-JsonProp $json 'support_type' $stype
        Set-JsonProp $json 'wall_sequence' $wall
        Set-JsonProp $json 'support_on_build_plate_only' $(if ($SupportPlateOnly) { '1' } else { '0' })
        Set-JsonProp $json 'support_critical_regions_only' $(if ($SupportCritical) { '1' } else { '0' })
        Set-JsonProp $json 'brim_type' $brim
        if ($BrimWidth -match '^\d+(\.\d+)?$') { Set-JsonProp $json 'brim_width' ([string]$BrimWidth) }
        $out = $json | ConvertTo-Json -Depth 10
        [System.IO.File]::WriteAllText($path, $out, (New-Object System.Text.UTF8Encoding($false)))
        $updated++
      } catch {
        # 个别预设写失败（如安装目录只读）时跳过，AppData 副本是软件实际加载的
      }
    }
  }
  if ($updated -eq 0) {
    throw '未找到可写入的工艺预设，请确认 Bambu Studio 已安装 A1 工艺预设'
  }
}

# ---------- 截图 ----------
function Capture-MainWindow {
  param([string]$OutPath)
  $main = Find-MainWindow
  if (-not $main) { return $false }
  $el = [System.Windows.Automation.AutomationElement]::FromHandle($main.Hwnd)
  $r = $el.Current.BoundingRectangle
  if ($r.Width -le 0 -or $r.Height -le 0) { return $false }
  $bmp = New-Object System.Drawing.Bitmap([int]$r.Width, [int]$r.Height)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen([int]$r.X, [int]$r.Y, 0, 0, $bmp.Size)
  $g.Dispose()
  $ms = New-Object System.IO.MemoryStream
  $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  [System.IO.File]::WriteAllBytes($OutPath, $ms.ToArray())
  $ms.Dispose()
  $bmp.Dispose()
  return $true
}

# ---------- OCR 识别（定位下拉列表项） ----------
function Invoke-OcrRegion {
  param([int]$X, [int]$Y, [int]$W, [int]$H)
  $rows = @()
  try {
    Add-Type -AssemblyName System.Drawing
    Add-Type -AssemblyName System.Runtime.WindowsRuntime

    $asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
      $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    })[0]
    function Await {
      param($WinRtTask, $ResultType)
      $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
      $netTask = $asTask.Invoke($null, @($WinRtTask))
      $netTask.Wait(-1) | Out-Null
      return $netTask.Result
    }

    $bmp = New-Object System.Drawing.Bitmap($W, $H)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($X, $Y, 0, 0, (New-Object System.Drawing.Size($W, $H)))
    $g.Dispose()

    $png = Join-Path $env:TEMP ('ocr_' + [guid]::NewGuid().ToString('N') + '.png')
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    [System.IO.File]::WriteAllBytes($png, $ms.ToArray())
    $ms.Dispose()
    $bmp.Dispose()

    [Windows.Storage.StorageFile, Windows.Storage, ContentType = WindowsRuntime] | Out-Null
    [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType = WindowsRuntime] | Out-Null
    [Windows.Graphics.Imaging.BitmapDecoder, Windows.Graphics, ContentType = WindowsRuntime] | Out-Null
    [Windows.Storage.Streams.RandomAccessStream, Windows.Storage.Streams, ContentType = WindowsRuntime] | Out-Null
    [Windows.Globalization.Language, Windows.Globalization, ContentType = WindowsRuntime] | Out-Null

    $file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($png)) ([Windows.Storage.StorageFile])
    $ras = Await ($file.OpenReadAsync()) ([Windows.Storage.Streams.IRandomAccessStreamWithContentType])
    $decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($ras)) ([Windows.Graphics.Imaging.BitmapDecoder])
    $bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('zh-CN'))
    if (-not $engine) { $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages() }
    if ($engine) {
      $result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
      foreach ($line in $result.Lines) {
        foreach ($word in $line.Words) {
          $r = $word.BoundingRect
          $rows += [pscustomobject]@{
            Text = $word.Text
            X = [double]$r.X
            Y = [double]$r.Y
            W = [double]$r.Width
            H = [double]$r.Height
          }
        }
      }
    }
    Remove-Item -LiteralPath $png -Force -ErrorAction SilentlyContinue
  } catch { }
  return $rows
}

# 在下拉弹窗 OCR 结果中定位目标机型行，返回绝对屏幕点击点；找不到返回 $null
function Find-OcrModelRow {
  param([object[]]$Words, [int]$PopupX, [int]$PopupY, [string]$Model)
  $cfg = $script:ModelMap[$Model]
  if (-not $cfg) { return $null }

  # 按行分组（纵向距离 <= 16px 视为同一行，容纳圆点等小偏移）
  $sorted = $Words | Sort-Object Y, X
  $lines = @()
  foreach ($w in $sorted) {
    $placed = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
      if ([Math]::Abs($w.Y - $lines[$i].Y) -le 16) {
        $lines[$i].Words += $w
        $lines[$i].Y = [Math]::Min($lines[$i].Y, $w.Y)
        $placed = $true
        break
      }
    }
    if (-not $placed) { $lines += [pscustomobject]@{ Y = $w.Y; Words = @($w) } }
  }

  foreach ($ln in $lines) {
    $text = ((($ln.Words | Sort-Object X | ForEach-Object { $_.Text }) -join '') -replace '．', '.' -replace '·', '.').ToLower()
    $ok = $false
    if ($Model -eq 'A1') {
      $ok = ($text -match 'bambu' -and $text -match 'a1|ai' -and $text -match '0\.?4' -and $text -match 'nozzle' -and $text -notmatch 'mini')
    } elseif ($Model -eq 'X1C') {
      $ok = ($text -match 'bambu' -and $text -match 'x1|xi' -and $text -match 'carbon' -and $text -match '0\.?4' -and $text -match 'nozzle')
    }
    if ($ok) {
      $minX = ($ln.Words | Measure-Object -Property X -Minimum).Minimum
      $maxRight = ($ln.Words | Measure-Object -Property X -Maximum).Maximum + ($ln.Words | Measure-Object -Property W -Maximum).Maximum
      $minY = ($ln.Words | Measure-Object -Property Y -Minimum).Minimum
      $maxBottom = ($ln.Words | Measure-Object -Property Y -Maximum).Maximum + ($ln.Words | Measure-Object -Property H -Maximum).Maximum
      return [pscustomobject]@{
        X = $PopupX + [int](($minX + $maxRight) / 2)
        Y = $PopupY + [int](($minY + $maxBottom) / 2)
        Text = $text
      }
    }
  }
  return $null
}

# 在 OCR 结果中按目标文本定位一行（模糊匹配，容错 OCR 的 1/l、0/o 混淆）
function Find-OcrTextRow {
  param([object[]]$Words, [int]$PopupX, [int]$PopupY, [string]$Target)
  if (-not $Target) { return $null }
  function Norm-Text {
    param([string]$s)
    $t = $s.ToLower() -replace 'l', '1' -replace 'o', '0'
    # 只保留数字、字母和中文，去除 OCR 噪声字符（《 ． 等）
    return (($t -replace '[^0-9a-z\u4e00-\u9fff]', ''))
  }
  $targetNorm = Norm-Text $Target

  $sorted = $Words | Sort-Object Y, X
  $lines = @()
  foreach ($w in $sorted) {
    $placed = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
      if ([Math]::Abs($w.Y - $lines[$i].Y) -le 16) {
        $lines[$i].Words += $w
        $lines[$i].Y = [Math]::Min($lines[$i].Y, $w.Y)
        $placed = $true
        break
      }
    }
    if (-not $placed) { $lines += [pscustomobject]@{ Y = $w.Y; Words = @($w) } }
  }

  foreach ($ln in $lines) {
    $text = (($ln.Words | Sort-Object X | ForEach-Object { $_.Text }) -join '')
    $norm = Norm-Text $text
    if ($norm -eq $targetNorm -or ($norm.Contains($targetNorm) -and $targetNorm.Length -ge 3)) {
      $minX = ($ln.Words | Measure-Object -Property X -Minimum).Minimum
      $maxRight = ($ln.Words | Measure-Object -Property X -Maximum).Maximum + ($ln.Words | Measure-Object -Property W -Maximum).Maximum
      $minY = ($ln.Words | Measure-Object -Property Y -Minimum).Minimum
      $maxBottom = ($ln.Words | Measure-Object -Property Y -Maximum).Maximum + ($ln.Words | Measure-Object -Property H -Maximum).Maximum
      return [pscustomobject]@{
        X = $PopupX + [int](($minX + $maxRight) / 2)
        Y = $PopupY + [int](($minY + $maxBottom) / 2)
        Text = $norm
      }
    }
  }
  return $null
}

# 读取发送对话框中当前选中的设备名
function Get-SelectedDevice {
  param([IntPtr]$DialogHwnd)
  $rootD = [System.Windows.Automation.AutomationElement]::FromHandle($DialogHwnd)
  $els = $rootD.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  foreach ($el in $els) {
    try {
      $n = $el.Current.Name
      $r = $el.Current.BoundingRectangle
      if ($n -and $n -ne 'panel' -and -not [double]::IsNaN($r.X) -and $r.Height -ge 70 -and $r.Height -le 100 -and $r.Width -ge 380 -and $r.Width -le 560 -and $r.X -gt 900) {
        return $n
      }
    } catch { }
  }
  return ''
}

# ---------- 打开文件并自动朝向 ----------
$script:PrinterChecked = $false

function Get-CurrentPrinter {
  $main = Find-MainWindow
  if (-not $main) { return '' }
  $root = [System.Windows.Automation.AutomationElement]::FromHandle($main.Hwnd)
  $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, '-31842')
  $el = $root.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
  if ($el) { return $el.Current.Name }
  return ''
}

function Set-PrinterModel {
  param([string]$Model = 'A1', [scriptblock]$Log)
  function Log-Msg { param([string]$m) if ($Log) { & $Log $m } }
  $cfg = $script:ModelMap[$Model]
  if (-not $cfg) { Log-Msg ("未知打印机型号: $Model"); return $false }
  Log-Msg ("切换打印机为 " + $cfg.Machine + " ...")
  Send-ClickMain 292 177
  $dlg = Wait-TopWindow -TitleLike '打印机设置' -TimeoutSec 15
  if (-not $dlg) {
    $main = Find-MainWindow
    if ($main) { Raise-Window $main.Hwnd; Start-Sleep -Seconds 1 }
    Send-ClickMain 292 177
    $dlg = Wait-TopWindow -TitleLike '打印机设置' -TimeoutSec 15
  }
  if (-not $dlg) { Log-Msg '打印机设置对话框未出现'; return $false }
  Raise-Window $dlg.Hwnd
  Start-Sleep -Milliseconds 400
  Send-ClickMain 1205 396
  Start-Sleep -Milliseconds 1000
  $popup = Find-BambuWindows | Where-Object { $_.Title -eq 'panel' } | Select-Object -First 1
  if (-not $popup) { Log-Msg '打印机列表未出现'; return $false }

  # OCR 在列表中定位目标机型行：当前可见区域查找，每页 OCR 重试一次
  $rect = [BA]::WindowRect($popup.Hwnd)
  $clickPoint = $null
  for ($page = 0; $page -lt 6 -and -not $clickPoint; $page++) {
    $words = Invoke-OcrRegion -X $rect[0] -Y $rect[1] -W $rect[2] -H $rect[3]
    $clickPoint = Find-OcrModelRow -Words $words -PopupX $rect[0] -PopupY $rect[1] -Model $Model
    if (-not $clickPoint) {
      Start-Sleep -Milliseconds 400
      $words2 = Invoke-OcrRegion -X $rect[0] -Y $rect[1] -W $rect[2] -H $rect[3]
      $clickPoint = Find-OcrModelRow -Words $words2 -PopupX $rect[0] -PopupY $rect[1] -Model $Model
    }
    if (-not $clickPoint -and $page -lt 5) {
      [BA]::Wheel(($rect[0] + $rect[2] / 2), ($rect[1] + $rect[3] - 15), -120)
      Start-Sleep -Milliseconds 900
    }
  }
  if (-not $clickPoint) {
    Log-Msg '未在列表中找到目标机型，请手动在 Bambu Studio 中选择'
    [BA]::PostMessage($dlg.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    return $false
  }
  Log-Msg ("已定位机型: " + $clickPoint.Text)
  [BA]::Click($clickPoint.X, $clickPoint.Y)
  Start-Sleep -Milliseconds 900

  Send-ClickMain 1658 396                      # 保存图标
  $save = Wait-TopWindow -TitleLike '保存预设' -TimeoutSec 8
  if ($save) {
    Raise-Window $save.Hwnd
    Start-Sleep -Milliseconds 300
    Send-ClickMain 1307 843                    # 项目预设
    Start-Sleep -Milliseconds 300
    Send-ClickMain 1382 884                    # 确认
    Start-Sleep -Seconds 1
  }
  [BA]::PostMessage($dlg.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
  Start-Sleep -Seconds 1
  $cur = Get-CurrentPrinter
  Log-Msg ("当前打印机: {0}" -f $cur)
  return ($cur -like ($cfg.Match + '*') -and -not ($cfg.MiniBad -and $cur -like '*mini*'))
}

function Open-And-Orient {
  param([string]$InputFile, [string]$Model = 'A1', [scriptblock]$Log, [scriptblock]$Node)
  function Log-Msg { param([string]$m) if ($Log) { & $Log $m } }
  function Set-Node { param([int]$i, [string]$s) if ($Node) { & $Node $i $s } }

  # 彻底关闭已有 Bambu，确保每个文件从全新实例开始（避免切错模型）
  Get-Process -Name 'bambu-studio' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 4

  Log-Msg '正在打开模型...'
  Start-Process -FilePath $InputFile | Out-Null

  # 循环关闭所有警告框
  $warn = Wait-TopWindow -TitleLike 'BambuStudio Warning' -TimeoutSec 90
  if ($warn) {
    while ($warn) {
      Raise-Window $warn.Hwnd
      Start-Sleep -Milliseconds 300
      if (-not (Click-DialogButton -DialogHwnd $warn.Hwnd -ButtonText 'OK')) {
        Click-UIAButton -WindowHwnd $warn.Hwnd -ButtonName 'OK' | Out-Null
      }
      Start-Sleep -Seconds 1
      $warn = Find-WindowByTitle -TitleLike 'BambuStudio Warning'
    }
  }

  $main = $null
  $deadline = (Get-Date).AddSeconds(120)
  while ((Get-Date) -lt $deadline -and -not $main) {
    $main = Find-MainWindow
    if (-not $main) { Start-Sleep -Seconds 2 }
  }
  if (-not $main) { throw '主窗口未出现' }
  Raise-Window $main.Hwnd
  [BA]::ShowWindow($main.Hwnd, 3) | Out-Null
  Start-Sleep -Seconds 1

  # 打印机检查（按所选型号确保机器配置正确）
  $cur = Get-CurrentPrinter
  $mcfg = $script:ModelMap[$Model]
  if ($mcfg -and ($cur -notlike ($mcfg.Match + '*') -or ($mcfg.MiniBad -and $cur -like '*mini*'))) {
    Set-PrinterModel -Model $Model -Log $Log | Out-Null
    $cur2 = Get-CurrentPrinter
    if ($cur2 -notlike ($mcfg.Match + '*') -or ($mcfg.MiniBad -and $cur2 -like '*mini*')) {
      throw ("未能自动切换到 " + $mcfg.Machine + "（当前: " + $cur2 + "）。请在 Bambu Studio 顶部把打印机手动选为 " + $mcfg.Machine + " 后重新点「开始」")
    }
  } else {
    Log-Msg "当前打印机已是 $cur"
  }
  Start-Sleep -Seconds 1

  # 选中模型并执行自动朝向
  Set-Node 3 '进行中'
  Log-Msg '正在选中模型...'
  Send-ClickMain 1600 800          # 点击画布
  Start-Sleep -Milliseconds 500
  [BA]::TapDown(0x11); [BA]::Tap(0x41); [BA]::TapUp(0x11)   # Ctrl+A 全选所有对象
  Start-Sleep -Seconds 2
  Log-Msg '正在执行自动朝向...'
  Send-ClickMain 1040 137          # 视口顶部工具栏第一个图标：自动朝向
  Start-Sleep -Seconds 3
  Log-Msg '自动朝向已执行'
  Set-Node 3 '完成'
  Minimize-MainWindow           # 转到后台
}

# ---------- 切片 + 截图 + 另存为 ----------
function Slice-Save-One {
  param(
    [string]$InputFile,
    [string]$OutputDir,
    [scriptblock]$Log,
    [scriptblock]$Node,
    [int]$SliceWaitSec = 25
  )
  function Log-Msg { param([string]$m) if ($Log) { & $Log $m } }
  function Set-Node { param([int]$i, [string]$s) if ($Node) { & $Node $i $s } }

  $file = Get-Item -LiteralPath $InputFile
  $srcDir = $file.DirectoryName
  $base = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
  $targetName = "${base}已切片.3mf"
  $targetPath = Join-Path $OutputDir $targetName
  $shotPath = Join-Path $OutputDir ("${base}已切片.png")
  if (-not (Test-Path -LiteralPath $OutputDir)) {
    New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
  }

  $backupDir = Join-Path ([System.IO.Path]::GetTempPath()) ('bambu_backup_' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
  $before = @{}
  Get-ChildItem -LiteralPath $srcDir -Filter '*.3mf' -ErrorAction SilentlyContinue | ForEach-Object {
    $before[$_.Name] = $_.LastWriteTime
    Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $backupDir $_.Name) -Force
  }

  try {
    Log-Msg '正在切片...'
    Set-Node 4 '进行中'
    Restore-MainWindow
    Send-ClickMain 2215 75
    Log-Msg "等待切片完成（最多 $SliceWaitSec 秒）..."
    Minimize-MainWindow           # 后台切片
    Start-Sleep -Seconds $SliceWaitSec
    Set-Node 4 '完成'

    Log-Msg '正在保存截图...'
    Set-Node 5 '进行中'
    Restore-MainWindow
    Capture-MainWindow -OutPath $shotPath | Out-Null
    Set-Node 5 '完成'

    Log-Msg '正在保存 3MF...'
    Set-Node 6 '进行中'
    Send-ClickMain 1600 800
    Start-Sleep -Milliseconds 500
    Send-SaveAs
    $dlg = Wait-TopWindow -TitleLike '文件另存为' -TimeoutSec 15
    if (-not $dlg) { throw '另存为对话框未出现' }
    Raise-Window $dlg.Hwnd
    Start-Sleep -Milliseconds 400
    Send-AltS
    Start-Sleep -Seconds 1

    $confirm = Wait-TopWindow -TitleLike '确认另存为' -TimeoutSec 5
    if ($confirm) {
      Raise-Window $confirm.Hwnd
      Start-Sleep -Milliseconds 300
      if (-not (Click-DialogButton -DialogHwnd $confirm.Hwnd -ButtonText '是')) {
        Click-UIAButton -WindowHwnd $confirm.Hwnd -ButtonName '是(Y)' | Out-Null
      }
    }
    Wait-WindowGone -TitleLike '文件另存为' -TimeoutSec 20 | Out-Null

    $new = $null
    $deadline = (Get-Date).AddSeconds(15)
    while ((Get-Date) -lt $deadline -and -not $new) {
      $new = Get-ChildItem -LiteralPath $srcDir -Filter '*.3mf' -ErrorAction SilentlyContinue |
        Where-Object { (-not $before.ContainsKey($_.Name)) -or $before[$_.Name] -ne $_.LastWriteTime } |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
      if (-not $new) { Start-Sleep -Seconds 1 }
    }
    if (-not $new) { throw '未找到保存的 3MF 文件' }

    if (-not (Test-Path -LiteralPath $OutputDir)) { New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null }
    if (Test-Path -LiteralPath $targetPath) { Remove-Item -LiteralPath $targetPath -Force }
    Move-Item -LiteralPath $new.FullName -Destination $targetPath -Force
    Log-Msg "OK -> $targetPath"

    Get-ChildItem -LiteralPath $backupDir -Filter '*.3mf' -ErrorAction SilentlyContinue | ForEach-Object {
      $orig = Join-Path $srcDir $_.Name
      if (Test-Path -LiteralPath $orig) {
        Copy-Item -LiteralPath $_.FullName -Destination $orig -Force
      }
    }

    Set-Node 6 '完成'
    # 关闭 Bambu，保证下一个文件全新启动
    Get-Process -Name 'bambu-studio' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
  }
  finally {
    Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
  }
  return $targetPath
}

# ---------- 一键发送打印 ----------
function Send-Print {
  param([string]$File3mf, [string]$DeviceName = '')

  if (-not $File3mf -or -not (Test-Path -LiteralPath $File3mf)) {
    Log '未找到已保存的切片文件，请先完成切片'
    return
  }
  Log ("准备发送: " + [System.IO.Path]::GetFileName($File3mf))

  # 确保 Bambu Studio 全新启动，并重新打开已切片 3mf
  Get-Process -Name 'bambu-studio' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 4
  Log '正在重新打开切片文件...'
  Start-Process -FilePath $File3mf | Out-Null

  # 循环关闭所有警告框
  $warn = Wait-TopWindow -TitleLike 'BambuStudio Warning' -TimeoutSec 90
  if ($warn) {
    while ($warn) {
      Raise-Window $warn.Hwnd
      Start-Sleep -Milliseconds 300
      if (-not (Click-DialogButton -DialogHwnd $warn.Hwnd -ButtonText 'OK')) {
        Click-UIAButton -WindowHwnd $warn.Hwnd -ButtonName 'OK' | Out-Null
      }
      Start-Sleep -Seconds 1
      $warn = Find-WindowByTitle -TitleLike 'BambuStudio Warning'
    }
  }

  # 等待主窗口出现并最大化
  $main = $null
  $deadline = (Get-Date).AddSeconds(120)
  while ((Get-Date) -lt $deadline -and -not $main) {
    $main = Find-MainWindow
    if (-not $main) { Start-Sleep -Seconds 2 }
  }
  if (-not $main) { Log 'Bambu Studio 主窗口未出现'; return }
  Raise-Window $main.Hwnd
  [BA]::ShowWindow($main.Hwnd, 3) | Out-Null
  Start-Sleep -Seconds 3

  # 等待模型加载完成（标题包含文件名）
  $name = [System.IO.Path]::GetFileNameWithoutExtension($File3mf)
  $titleDeadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $titleDeadline) {
    $proc = Get-Process -Name 'bambu-studio' -ErrorAction SilentlyContinue |
      Where-Object { $_.MainWindowTitle -match [regex]::Escape($name) } | Select-Object -First 1
    if ($proc) { break }
    Start-Sleep -Seconds 2
  }
  Start-Sleep -Seconds 2

  # 尝试直接打开打印对话框（已切片文件可直接弹出）
  Log '正在打开打印...'
  Send-ClickMain 2423 75
  $dlg = Wait-TopWindow -TitleLike '发送打印任务' -TimeoutSec 12

  # 若没有弹出，说明文件尚未切片，先切片再重试
  if (-not $dlg) {
    Log '文件尚未切片，正在切片...'
    Send-ClickMain 2215 75
    Start-Sleep -Seconds 2
    Minimize-MainWindow
    $pollDeadline = (Get-Date).AddSeconds(150)
    while ((Get-Date) -lt $pollDeadline -and -not $dlg) {
      Start-Sleep -Seconds 5
      Restore-MainWindow
      Start-Sleep -Seconds 2
      Send-ClickMain 2423 75
      $dlg = Wait-TopWindow -TitleLike '发送打印任务' -TimeoutSec 4
      if (-not $dlg) { Minimize-MainWindow }
    }
  }

  if (-not $dlg) {
    Log '打印对话框未出现，请确认切片已完成'
    return
  }
  Raise-Window $dlg.Hwnd
  Start-Sleep -Seconds 2

  # 日志输出对话框中的设备信息（便于确认目标打印机）
  try {
    $root = [System.Windows.Automation.AutomationElement]::FromHandle($dlg.Hwnd)
    $texts = $root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) |
      ForEach-Object { $_.Current.Name } | Where-Object { $_ -and $_ -match '[a-zA-Z0-9]' } | Select-Object -Unique
    if ($texts) { Log ('打印对话框: ' + (($texts | Select-Object -First 12) -join ' | ')) }
  } catch { }

  # 发送前按设备名选择目标打印机（多台打印机时防止发错）
  if (-not $DeviceName) {
    Log '未填写目标打印机名称，已取消发送（避免发错打印机）。请在「目标打印机」里填写设备名后重试'
    [BA]::PostMessage($dlg.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    return
  }

  Log ("正在选择目标打印机: " + $DeviceName)
  # 1. 点击当前设备卡片，弹出设备列表
  $rootD = [System.Windows.Automation.AutomationElement]::FromHandle($dlg.Hwnd)
  $els = $rootD.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  $printerLabel = $null
  foreach ($el in $els) { if ($el.Current.Name -eq '打印机') { $printerLabel = $el; break } }
  if ($printerLabel) {
    $lr = $printerLabel.Current.BoundingRectangle
    [BA]::Click([int]($lr.X + 253), [int]($lr.Y + 89))
  } else {
    $dlgRect = [BA]::WindowRect($dlg.Hwnd)
    [BA]::Click([int]($dlgRect[0] + $dlgRect[2] * 0.62), [int]($dlgRect[1] + $dlgRect[3] * 0.40))
  }
  Start-Sleep -Milliseconds 1500

  # 2. 在设备列表弹窗中 OCR 定位目标设备行并点击
  $popup = Find-BambuWindows | Where-Object { $_.Title -eq 'panel' } | Select-Object -First 1
  $selected = $false
  if ($popup) {
    $prect = [BA]::WindowRect($popup.Hwnd)
    $words = Invoke-OcrRegion -X $prect[0] -Y $prect[1] -W $prect[2] -H $prect[3]
    $pt = Find-OcrTextRow -Words $words -PopupX $prect[0] -PopupY $prect[1] -Target $DeviceName
    if ($pt) {
      [BA]::Click($pt.X, $pt.Y)
      Start-Sleep -Seconds 2
      $selName = Get-SelectedDevice -DialogHwnd $dlg.Hwnd
      $selNorm = (($selName.ToLower() -replace 'l', '1' -replace 'o', '0' -replace '[^0-9a-z\u4e00-\u9fff]', ''))
      $targetNorm = (($DeviceName.ToLower() -replace 'l', '1' -replace 'o', '0' -replace '[^0-9a-z\u4e00-\u9fff]', ''))
      if ($selName -and ($selNorm -eq $targetNorm -or $selNorm.Contains($targetNorm))) {
        Log ("已选择目标打印机: " + $selName)
        $selected = $true
      } else {
        Log ("选择目标打印机后校验失败（当前: " + $selName + "）")
      }
    }
  }
  if (-not $selected) {
    Log ("未在设备列表中找到目标打印机: " + $DeviceName + "，已取消发送。请确认设备名与 Bambu Studio 中显示的名称一致")
    [BA]::PostMessage($dlg.Hwnd, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null
    return
  }

  Log '正在发送打印任务...'
  if (-not (Click-DialogButton -DialogHwnd $dlg.Hwnd -ButtonText '发送')) {
    Click-UIAButton -WindowHwnd $dlg.Hwnd -ButtonName '发送' | Out-Null
  }
  Start-Sleep -Seconds 2
  Log '已发送打印任务'
}

# ---------- 日志 ----------
$script:LogBox = $null
function Log {
  param([string]$Text)
  if ($script:LogBox) {
    $script:LogBox.AppendText(("[{0}] {1}`r`n" -f (Get-Date -Format 'HH:mm:ss'), $Text))
    $script:LogBox.SelectionStart = $script:LogBox.TextLength
    $script:LogBox.ScrollToCaret()
  }
}

$script:NodeList = $null
function Set-NodeUi {
  param([int]$Index, [string]$Status)
  if ($script:NodeList -and $Index -ge 1 -and $Index -le $script:NodeList.Items.Count) {
    $script:NodeList.Items[$Index - 1].SubItems[1].Text = $Status
    $script:NodeList.Refresh()
  }
}

# ---------- GUI ----------
function Show-Gui {
  $form = New-Object System.Windows.Forms.Form
  $form.Text = '拓竹切片助手'
  $form.Size = New-Object System.Drawing.Size(680, 1000)
  $form.StartPosition = 'CenterScreen'
  $form.MinimumSize = New-Object System.Drawing.Size(600, 940)

  $y = 12
  # 层高
  $lbl = New-Object System.Windows.Forms.Label; $lbl.Text = '层高 (mm):'; $lbl.Location = New-Object System.Drawing.Point(15, ($y + 4)); $lbl.AutoSize = $true; $form.Controls.Add($lbl)
  $cmbLayer = New-Object System.Windows.Forms.ComboBox; $cmbLayer.DropDownStyle = 'DropDownList'
  $cmbLayer.Items.AddRange(@('0.08','0.12','0.16','0.2','0.28')); $cmbLayer.SelectedItem = '0.2'
  $cmbLayer.Location = New-Object System.Drawing.Point(110, $y); $cmbLayer.Width = 70; $form.Controls.Add($cmbLayer)
  $lbl2 = New-Object System.Windows.Forms.Label; $lbl2.Text = '填充密度:'; $lbl2.Location = New-Object System.Drawing.Point(210, ($y + 4)); $lbl2.AutoSize = $true; $form.Controls.Add($lbl2)
  $y += 36
  $trkDensity = New-Object System.Windows.Forms.TrackBar; $trkDensity.Minimum = 0; $trkDensity.Maximum = 100; $trkDensity.Value = 30
  $trkDensity.Location = New-Object System.Drawing.Point(110, $y); $trkDensity.Width = 240; $form.Controls.Add($trkDensity)
  $lblDensity = New-Object System.Windows.Forms.Label; $lblDensity.Text = '30%'; $lblDensity.Location = New-Object System.Drawing.Point(360, ($y + 8)); $lblDensity.AutoSize = $true; $form.Controls.Add($lblDensity)
  $lblNote = New-Object System.Windows.Forms.Label; $lblNote.Text = '（密度为100%时填充图案自动改为直线）'; $lblNote.Location = New-Object System.Drawing.Point(110, ($y + 26)); $lblNote.AutoSize = $true; $lblNote.ForeColor = [System.Drawing.Color]::Gray; $form.Controls.Add($lblNote)
  $y += 58

  # 填充图案 / 墙顺序
  $lbl3 = New-Object System.Windows.Forms.Label; $lbl3.Text = '填充图案:'; $lbl3.Location = New-Object System.Drawing.Point(15, ($y + 4)); $lbl3.AutoSize = $true; $form.Controls.Add($lbl3)
  $cmbPattern = New-Object System.Windows.Forms.ComboBox; $cmbPattern.DropDownStyle = 'DropDownList'
  $cmbPattern.Items.AddRange(@('螺旋体','螺旋','网格','直线','八芒星螺旋','蜂窝')); $cmbPattern.SelectedIndex = 0
  $cmbPattern.Location = New-Object System.Drawing.Point(110, $y); $cmbPattern.Width = 110; $form.Controls.Add($cmbPattern)
  $lbl4 = New-Object System.Windows.Forms.Label; $lbl4.Text = '墙的顺序:'; $lbl4.Location = New-Object System.Drawing.Point(260, ($y + 4)); $lbl4.AutoSize = $true; $form.Controls.Add($lbl4)
  $cmbWall = New-Object System.Windows.Forms.ComboBox; $cmbWall.DropDownStyle = 'DropDownList'
  $cmbWall.Items.AddRange(@('内墙/外墙','外墙/内墙','内墙/外墙/内墙')); $cmbWall.SelectedIndex = 0
  $cmbWall.Location = New-Object System.Drawing.Point(340, $y); $cmbWall.Width = 150; $form.Controls.Add($cmbWall)
  $y += 36

  # 支撑
  $chkSupport = New-Object System.Windows.Forms.CheckBox; $chkSupport.Text = '生成支撑'; $chkSupport.Checked = $true
  $chkSupport.Location = New-Object System.Drawing.Point(110, $y); $form.Controls.Add($chkSupport)
  $lblS = New-Object System.Windows.Forms.Label; $lblS.Text = '支撑类型:'; $lblS.Location = New-Object System.Drawing.Point(260, ($y + 3)); $lblS.AutoSize = $true; $form.Controls.Add($lblS)
  $cmbSupport = New-Object System.Windows.Forms.ComboBox; $cmbSupport.DropDownStyle = 'DropDownList'
  $cmbSupport.Items.AddRange(@('树状(自动)','普通(自动)')); $cmbSupport.SelectedIndex = 0
  $cmbSupport.Location = New-Object System.Drawing.Point(340, $y); $cmbSupport.Width = 130; $form.Controls.Add($cmbSupport)
  $y += 30
  $chkPlate = New-Object System.Windows.Forms.CheckBox; $chkPlate.Text = '仅在打印板生成支撑'; $chkPlate.Location = New-Object System.Drawing.Point(110, $y); $form.Controls.Add($chkPlate)
  $chkCritical = New-Object System.Windows.Forms.CheckBox; $chkCritical.Text = '仅支撑关键区域'; $chkCritical.Location = New-Object System.Drawing.Point(300, $y); $form.Controls.Add($chkCritical)
  $y += 36

  # 热床粘接
  $lblB = New-Object System.Windows.Forms.Label; $lblB.Text = '热床粘接 Brim:'; $lblB.Location = New-Object System.Drawing.Point(15, ($y + 4)); $lblB.AutoSize = $true; $form.Controls.Add($lblB)
  $cmbBrim = New-Object System.Windows.Forms.ComboBox; $cmbBrim.DropDownStyle = 'DropDownList'
  $cmbBrim.Items.AddRange(@('自动','绘制','仅外侧','仅内侧','内侧和外侧','无brim')); $cmbBrim.SelectedIndex = 0
  $cmbBrim.Location = New-Object System.Drawing.Point(140, $y); $cmbBrim.Width = 110; $form.Controls.Add($cmbBrim)
  $lblBw = New-Object System.Windows.Forms.Label; $lblBw.Text = 'Brim 宽度:'; $lblBw.Location = New-Object System.Drawing.Point(270, ($y + 4)); $lblBw.AutoSize = $true; $form.Controls.Add($lblBw)
  $txtBrim = New-Object System.Windows.Forms.TextBox; $txtBrim.Text = '15'; $txtBrim.Location = New-Object System.Drawing.Point(350, $y); $txtBrim.Width = 50; $form.Controls.Add($txtBrim)
  $y += 36

  # 打印机型号 / 目标打印机
  $lblM = New-Object System.Windows.Forms.Label; $lblM.Text = '打印机型号:'; $lblM.Location = New-Object System.Drawing.Point(15, ($y + 4)); $lblM.AutoSize = $true; $form.Controls.Add($lblM)
  $cmbModel = New-Object System.Windows.Forms.ComboBox; $cmbModel.DropDownStyle = 'DropDownList'
  $cmbModel.Items.AddRange(@('X1C','A1')); $cmbModel.SelectedItem = 'X1C'
  $cmbModel.Location = New-Object System.Drawing.Point(110, $y); $cmbModel.Width = 70; $form.Controls.Add($cmbModel)
  $lblDv = New-Object System.Windows.Forms.Label; $lblDv.Text = '目标打印机:'; $lblDv.Location = New-Object System.Drawing.Point(210, ($y + 4)); $lblDv.AutoSize = $true; $form.Controls.Add($lblDv)
  $txtDevice = New-Object System.Windows.Forms.TextBox; $txtDevice.Text = ''; $txtDevice.Location = New-Object System.Drawing.Point(300, $y); $txtDevice.Width = 210; $form.Controls.Add($txtDevice)
  $lblDvNote = New-Object System.Windows.Forms.Label; $lblDvNote.Text = '（发送时按此设备名选择目标，多台不会发错）'; $lblDvNote.Location = New-Object System.Drawing.Point(15, ($y + 24)); $lblDvNote.AutoSize = $true; $lblDvNote.ForeColor = [System.Drawing.Color]::Gray; $form.Controls.Add($lblDvNote)
  $y += 56

  # 输出目录
  $lblOut = New-Object System.Windows.Forms.Label; $lblOut.Text = '输出目录:'; $lblOut.Location = New-Object System.Drawing.Point(15, ($y + 4)); $lblOut.AutoSize = $true; $form.Controls.Add($lblOut)
  $txtOut = New-Object System.Windows.Forms.TextBox; $txtOut.Location = New-Object System.Drawing.Point(110, $y); $txtOut.Width = 400; $form.Controls.Add($txtOut)
  $btnBrowse = New-Object System.Windows.Forms.Button; $btnBrowse.Text = '浏览...'; $btnBrowse.Location = New-Object System.Drawing.Point(520, ($y - 2)); $btnBrowse.Width = 90; $form.Controls.Add($btnBrowse)
  $y += 40

  # 文件列表
  $lblFiles = New-Object System.Windows.Forms.Label; $lblFiles.Text = '文件列表（拖入 STL/STEP 文件，可多选）:'; $lblFiles.Location = New-Object System.Drawing.Point(15, $y); $lblFiles.AutoSize = $true; $form.Controls.Add($lblFiles)
  $y += 24
  $list = New-Object System.Windows.Forms.ListBox; $list.Location = New-Object System.Drawing.Point(15, $y); $list.Size = New-Object System.Drawing.Size(595, 130); $list.AllowDrop = $true; $form.Controls.Add($list)
  $list.Add_DragEnter({ param($s, $e) if ($e.Data.GetDataPresent('FileDrop')) { $e.Effect = [System.Windows.Forms.DragDropEffects]::Copy } })
  $list.Add_DragDrop({ param($s, $e)
    $files = $e.Data.GetData('FileDrop')
    foreach ($f in $files) {
      $ext = [System.IO.Path]::GetExtension($f).ToLower()
      if ($ext -in @('.stl', '.step', '.stp', '.3mf', '.obj')) {
        if (-not $list.Items.Contains($f)) { $list.Items.Add($f) | Out-Null }
      }
    }
  })
  $y += 140
  $btnAdd = New-Object System.Windows.Forms.Button; $btnAdd.Text = '添加文件'; $btnAdd.Location = New-Object System.Drawing.Point(15, $y); $btnAdd.Width = 90; $form.Controls.Add($btnAdd)
  $btnClear = New-Object System.Windows.Forms.Button; $btnClear.Text = '清空'; $btnClear.Location = New-Object System.Drawing.Point(115, $y); $btnClear.Width = 70; $form.Controls.Add($btnClear)
  $y += 42

  # 按钮行：开始 / 确认 / 查看截图 / 一键发送打印
  $btnStart = New-Object System.Windows.Forms.Button; $btnStart.Text = '开始'; $btnStart.Location = New-Object System.Drawing.Point(15, $y); $btnStart.Size = New-Object System.Drawing.Size(110, 34); $form.Controls.Add($btnStart)
  $btnRegen = New-Object System.Windows.Forms.Button; $btnRegen.Text = '重新生成参数'; $btnRegen.Enabled = $false; $btnRegen.Location = New-Object System.Drawing.Point(135, $y); $btnRegen.Size = New-Object System.Drawing.Size(110, 34); $form.Controls.Add($btnRegen)
  $btnConfirm = New-Object System.Windows.Forms.Button; $btnConfirm.Text = '确认参数'; $btnConfirm.Enabled = $false; $btnConfirm.Location = New-Object System.Drawing.Point(255, $y); $btnConfirm.Size = New-Object System.Drawing.Size(110, 34); $form.Controls.Add($btnConfirm)
  $btnView = New-Object System.Windows.Forms.Button; $btnView.Text = '查看截图'; $btnView.Enabled = $false; $btnView.Location = New-Object System.Drawing.Point(375, $y); $btnView.Size = New-Object System.Drawing.Size(110, 34); $form.Controls.Add($btnView)
  $btnPrint = New-Object System.Windows.Forms.Button; $btnPrint.Text = '一键发送打印'; $btnPrint.Enabled = $false; $btnPrint.Location = New-Object System.Drawing.Point(495, $y); $btnPrint.Size = New-Object System.Drawing.Size(115, 34); $form.Controls.Add($btnPrint)
  $y += 44

  $prog = New-Object System.Windows.Forms.ProgressBar; $prog.Location = New-Object System.Drawing.Point(15, $y); $prog.Width = 595; $prog.Height = 20; $form.Controls.Add($prog)
  $y += 30

  # 节点列表
  $lblNodes = New-Object System.Windows.Forms.Label; $lblNodes.Text = '处理节点:'; $lblNodes.Location = New-Object System.Drawing.Point(15, $y); $lblNodes.AutoSize = $true; $form.Controls.Add($lblNodes)
  $y += 22
  $nodeList = New-Object System.Windows.Forms.ListView
  $nodeList.View = 'Details'
  $nodeList.HeaderStyle = 'Nonclickable'
  $nodeList.Columns.Add('节点', 220) | Out-Null
  $nodeList.Columns.Add('状态', 140) | Out-Null
  $nodeList.Location = New-Object System.Drawing.Point(15, $y)
  $nodeList.Size = New-Object System.Drawing.Size(595, 140)
  $nodeList.FullRowSelect = $true
  foreach ($n in @('1. 写入参数', '2. 打开文件', '3. 自动朝向', '4. 切片', '5. 截图', '6. 另存为')) {
    $it = $nodeList.Items.Add($n)
    $it.SubItems.Add('等待') | Out-Null
  }
  $form.Controls.Add($nodeList)
  $script:NodeList = $nodeList
  $y += 150

  $lblLog = New-Object System.Windows.Forms.Label; $lblLog.Text = '日志:'; $lblLog.Location = New-Object System.Drawing.Point(15, $y); $lblLog.AutoSize = $true; $form.Controls.Add($lblLog)
  $y += 22
  $logBox = New-Object System.Windows.Forms.TextBox; $logBox.Multiline = $true; $logBox.ReadOnly = $true; $logBox.ScrollBars = 'Vertical'
  $logBox.Location = New-Object System.Drawing.Point(15, $y); $logBox.Size = New-Object System.Drawing.Size(595, 120); $form.Controls.Add($logBox)
  $script:LogBox = $logBox

  # 状态变量
  $script:Files = @()
  $script:CurrentIndex = 0
  $script:OutputDir = ''
  $script:Params = $null
  $script:LastShot = ''
  $script:Last3mf = ''
  $script:CurrentFile = ''

  $btnBrowse.Add_Click({ $d = New-Object System.Windows.Forms.FolderBrowserDialog; if ($d.ShowDialog() -eq 'OK') { $txtOut.Text = $d.SelectedPath } })
  $btnAdd.Add_Click({ $d = New-Object System.Windows.Forms.OpenFileDialog; $d.Multiselect = $true; $d.Filter = '模型文件|*.stl;*.step;*.stp;*.3mf;*.obj'; if ($d.ShowDialog() -eq 'OK') { foreach ($f in $d.FileNames) { if (-not $list.Items.Contains($f)) { $list.Items.Add($f) | Out-Null } } } })
  $btnClear.Add_Click({ $list.Items.Clear() })

  $trkDensity.Add_Scroll({
    $lblDensity.Text = "$($trkDensity.Value)%"
    if ($trkDensity.Value -ge 100) {
      $cmbPattern.SelectedItem = '直线'
      $lblNote.Text = '密度100%：填充图案已自动改为直线'
    } else {
      $lblNote.Text = '（密度为100%时填充图案自动改为直线）'
    }
  })

  # 开始：写入参数 → 打开第一个文件 → 自动朝向 → 等待确认
  $btnStart.Add_Click({
    $script:Files = @($list.Items)
    if ($script:Files.Count -eq 0) { Log '请先添加文件'; return }
    $outDir = $txtOut.Text.Trim()
    if (-not $outDir) { Log '请选择输出目录'; return }
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $script:OutputDir = $outDir

    # 重置节点状态
    for ($i = 1; $i -le 6; $i++) { Set-NodeUi $i '等待' }
    Set-NodeUi 1 '进行中'

    $layer = [double]$cmbLayer.SelectedItem
    $density = [int]$trkDensity.Value
    $pattern = $cmbPattern.SelectedItem.ToString()
    $wall = $cmbWall.SelectedItem.ToString()
    $support = $chkSupport.Checked
    $stype = $cmbSupport.SelectedItem.ToString()
    $plateOnly = $chkPlate.Checked
    $critical = $chkCritical.Checked
    $brim = $cmbBrim.SelectedItem.ToString()
    $brimW = $txtBrim.Text.Trim()
    $model = $cmbModel.SelectedItem.ToString()
    $device = $txtDevice.Text.Trim()
    $script:Params = @{ Layer = $layer; Density = $density; Pattern = $pattern; Wall = $wall; Support = $support; SType = $stype; PlateOnly = $plateOnly; Critical = $critical; Brim = $brim; BrimW = $brimW; Model = $model; Device = $device }

    Log "参数: 层高 $layer, 密度 $density%, 图案 $pattern, 墙顺序 $wall, 支撑 $support ($stype), 仅打印板 $plateOnly, 仅关键区 $critical, Brim $brim 宽度 $brimW, 机型 $model, 目标打印机 $device"
    try {
      Update-Presets -LayerHeight $layer -InfillDensity $density -PatternZh $pattern -Support $support -SupportTypeZh $stype -WallZh $wall -SupportPlateOnly $plateOnly -SupportCritical $critical -BrimZh $brim -BrimWidth $brimW -Model $model
      Log '------------------ 已修改参数 ------------------'
      Log ("层高 = $layer mm")
      Log ("填充密度 = $density%")
      Log ("填充图案 = $pattern")
      Log ("墙的顺序 = $wall")
      Log ("生成支撑 = $(if ($support) { '开启' } else { '关闭' })，支撑类型 = $stype")
      Log ("仅在打印板生成 = $(if ($plateOnly) { '是' } else { '否' })")
      Log ("仅支撑关键区域 = $(if ($critical) { '是' } else { '否' })")
      Log ("Brim 类型 = $brim，Brim 宽度 = $brimW")
      Log ("打印机型号 = $model，目标打印机 = $device")
      Log '------------------------------------------------'
      Log '请核对以上参数，无误后点击「确认参数」继续'
    } catch {
      Log ('预设更新失败: ' + $_.Exception.Message)
      Set-NodeUi 1 '失败'
      return
    }
    Set-NodeUi 1 '完成'

    $btnStart.Enabled = $false
    $btnConfirm.Enabled = $true
    $btnRegen.Enabled = $true
    $script:CurrentIndex = 0
    $script:CurrentFile = $script:Files[0]
    try {
      Open-And-Orient -InputFile $script:Files[0] -Model $model -Log { param($m) Log $m } -Node { param($i, $s) Set-NodeUi $i $s }
      Log '文件已打开并完成自动朝向，请点击「确认参数」继续'
    } catch {
      Log ('打开失败: ' + $_.Exception.Message)
      Set-NodeUi 2 '失败'
      Set-NodeUi 3 '失败'
      $btnStart.Enabled = $true
      $btnConfirm.Enabled = $false
      $btnRegen.Enabled = $false
    }
  })

  # 重新生成参数：重写预设并重新打开当前文件
  $btnRegen.Add_Click({
    $btnRegen.Enabled = $false
    if (-not $script:CurrentFile -or -not $script:Params) { Log '没有可重新生成的文件'; $btnRegen.Enabled = $true; return }
    Log '重新生成参数并重新打开文件...'
    $p = $script:Params
    try {
      Set-NodeUi 1 '进行中'
      Update-Presets -LayerHeight $p.Layer -InfillDensity $p.Density -PatternZh $p.Pattern -Support $p.Support -SupportTypeZh $p.SType -WallZh $p.Wall -SupportPlateOnly $p.PlateOnly -SupportCritical $p.Critical -BrimZh $p.Brim -BrimWidth $p.BrimW -Model $p.Model
      Log '工艺预设已重新生成'
      Set-NodeUi 1 '完成'
      Open-And-Orient -InputFile $script:CurrentFile -Model $p.Model -Log { param($m) Log $m } -Node { param($i, $s) Set-NodeUi $i $s }
      Log '文件已重新打开并应用参数，请核对后点击「确认参数」'
    } catch {
      Log ('重新生成失败: ' + $_.Exception.Message)
    }
    $btnRegen.Enabled = $true
    $btnConfirm.Enabled = $true
  })

  # 确认：处理全部文件（切片→截图→另存为）
  $btnConfirm.Add_Click({
    $btnConfirm.Enabled = $false
    $btnRegen.Enabled = $false
    $prog.Maximum = $script:Files.Count
    $prog.Value = 0
    $results = @()
    $i = 0
    foreach ($f in $script:Files) {
      $i++
      $prog.Value = $i
      $form.Refresh()
      Set-NodeUi 2 '进行中'
      if ($i -gt 1) {
        Log ("处理: $f")
        try {
          Open-And-Orient -InputFile $f -Model $script:Params.Model -Log { param($m) Log $m } -Node { param($i, $s) Set-NodeUi $i $s }
          Set-NodeUi 2 '完成'
        } catch {
          Log ('打开失败: ' + $_.Exception.Message)
          Set-NodeUi 2 '失败'
          continue
        }
      } else {
        Set-NodeUi 2 '完成'
      }
      try {
        $out = Slice-Save-One -InputFile $f -OutputDir $script:OutputDir -Log { param($m) Log $m } -Node { param($i, $s) Set-NodeUi $i $s } -SliceWaitSec 25
        $results += [pscustomobject]@{
          Input = $f
          Output3mf = $out
          Screenshot = Join-Path $script:OutputDir ("$([System.IO.Path]::GetFileNameWithoutExtension($f))已切片.png")
          Status = '成功'
        }
        if (-not $script:Last3mf) { $script:Last3mf = $out }
      } catch {
        Log ("失败: $f -> " + $_.Exception.Message)
        $results += [pscustomobject]@{ Input = $f; Output3mf = ''; Screenshot = ''; Status = '失败' }
      }
    }
    $prog.Value = $script:Files.Count
    $script:LastShot = Join-Path $script:OutputDir ("$([System.IO.Path]::GetFileNameWithoutExtension($script:Files[0]))已切片.png")
    $btnView.Enabled = $true
    $btnPrint.Enabled = $true
    $btnStart.Enabled = $true
    Log '全部完成'

    # 输出自动化结果清单
    try {
      $manifest = [ordered]@{
        时间 = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        参数 = $script:Params
        输出目录 = $script:OutputDir
        结果 = $results
      }
      $manifestPath = Join-Path $script:OutputDir '切片结果.json'
      $manifest | ConvertTo-Json -Depth 5 | Out-File -FilePath $manifestPath -Encoding UTF8
      Log "结果清单已生成: $manifestPath"
    } catch {
      Log ('结果清单写入失败: ' + $_.Exception.Message)
    }
  })

  $btnView.Add_Click({
    if ($script:LastShot -and (Test-Path -LiteralPath $script:LastShot)) {
      Start-Process $script:LastShot
    } else {
      Log '没有可查看的截图'
    }
  })

  $btnPrint.Add_Click({
    $dev = ''
    if ($script:Params -and $script:Params.Device) { $dev = $script:Params.Device }
    Send-Print -File3mf $script:Last3mf -DeviceName $dev
  })

  [System.Windows.Forms.Application]::Run($form)
}

if ($Test -or $TestFile) {
  Update-Presets -LayerHeight 0.12 -InfillDensity 35 -PatternZh '螺旋体' -Support $true -SupportTypeZh '树状(自动)' -WallZh '内墙/外墙' -SupportPlateOnly $false -SupportCritical $false -BrimZh '仅外侧' -BrimWidth '15'
  Write-Output 'PRESETS UPDATED'
  if ($TestFile) {
    Open-And-Orient -InputFile $TestFile -Log { param($m) Write-Output $m }
    $outDir = Join-Path ([System.IO.Path]::GetDirectoryName($TestFile)) 'test_out'
    Slice-Save-One -InputFile $TestFile -OutputDir $outDir -Log { param($m) Write-Output $m } -SliceWaitSec 25
    Write-Output 'PIPELINE DONE'
  }
} else {
  Show-Gui
}
