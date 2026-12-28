import 'dart:convert';
import 'dart:io';

import '../models/shutdown_rule.dart';

class WindowsPowerService {
  final Map<String, DateTime> _lastFileModified = {};
  String? _telemetryScriptPath;

  /// Ensures our lightweight Windows telemetry PowerShell script exists in temp.
  Future<String> _ensureTelemetryScript() async {
    if (_telemetryScriptPath != null && File(_telemetryScriptPath!).existsSync()) {
      return _telemetryScriptPath!;
    }
    final dir = Directory.systemTemp;
    final file = File('${dir.path}\\shutdown_buddy_telemetry_v1.ps1');
    const script = r'''
$ErrorActionPreference = 'SilentlyContinue'

# 1. User Idle (AFK) seconds via Win32 GetLastInputInfo
# 2. Core Audio peak meter via COM IAudioMeterInformation
Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;

public static class BuddyWinSensors {
    [StructLayout(LayoutKind.Sequential)]
    struct LASTINPUTINFO {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    public static int GetIdleSeconds() {
        LASTINPUTINFO lii = new LASTINPUTINFO();
        lii.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref lii)) return 0;
        uint idleTicks = unchecked((uint)Environment.TickCount - lii.dwTime);
        return (int)(idleTicks / 1000);
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumerator {}

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        int NotImpl1();
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppDevice);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioMeterInformation {
        [PreserveSig] int GetPeakValue(out float pfPeak);
    }

    public static bool IsAudioPlaying() {
        try {
            var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumerator());
            IMMDevice device;
            int hr = enumerator.GetDefaultAudioEndpoint(0, 1, out device);
            if (hr != 0 || device == null) return false;
            Guid iid = typeof(IAudioMeterInformation).GUID;
            object meterObj;
            hr = device.Activate(ref iid, 23, IntPtr.Zero, out meterObj);
            if (hr != 0 || meterObj == null) return false;
            var meter = (IAudioMeterInformation)meterObj;
            float peak = 0;
            meter.GetPeakValue(out peak);
            return peak > 0.001f;
        } catch {
            return false;
        }
    }
}
"@

$cpu = (Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average).Average
if ($null -eq $cpu) { $cpu = 0 }

$netSample = (Get-Counter '\Network Interface(*)\Bytes Total/sec' -ErrorAction SilentlyContinue).CounterSamples
$netBytes = ($netSample | Measure-Object -Property CookedValue -Sum).Sum
if ($null -eq $netBytes) { $netBytes = 0 }
$netKbps = [math]::Round(($netBytes / 1024), 1)

$bat = Get-CimInstance Win32_Battery | Select-Object -First 1
$batPct = if ($bat) { [int]$bat.EstimatedChargeRemaining } else { $null }
$charging = if ($bat) { $bat.BatteryStatus -eq 2 } else { $true }

$idleSec = [BuddyWinSensors]::GetIdleSeconds()
$audio = [BuddyWinSensors]::IsAudioPlaying()

$procs = Get-Process | Where-Object { $_.MainWindowTitle -ne '' } | Select-Object -First 8 -ExpandProperty ProcessName

@{
    cpu = [math]::Round($cpu, 1)
    netKbps = $netKbps
    audio = $audio
    battery = $batPct
    charging = $charging
    idleSec = $idleSec
    procs = @($procs)
} | ConvertTo-Json -Compress
''';
    await file.writeAsString(script);
    _telemetryScriptPath = file.path;
    return file.path;
  }

  /// Samples live Windows CPU, Network, Audio, Battery, Idle time, and open apps.
  Future<SystemTelemetry> sampleTelemetry() async {
    if (!Platform.isWindows) return SystemTelemetry.empty();
    try {
      final scriptPath = await _ensureTelemetryScript();
      final result = await Process.run(
        'powershell',
        ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', scriptPath],
      );
      if (result.exitCode != 0) return SystemTelemetry.empty();
      final raw = (result.stdout as String).trim();
      if (raw.isEmpty) return SystemTelemetry.empty();
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final procsRaw = map['procs'] as List<dynamic>? ?? const [];
      return SystemTelemetry(
        cpuPercent: (map['cpu'] as num?)?.toDouble() ?? 0,
        networkKbps: (map['netKbps'] as num?)?.toDouble() ?? 0,
        isAudioPlaying: map['audio'] as bool? ?? false,
        batteryPercent: (map['battery'] as num?)?.toInt(),
        isCharging: map['charging'] as bool? ?? true,
        userIdleSeconds: (map['idleSec'] as num?)?.toInt() ?? 0,
        topProcesses: procsRaw.map((e) => e.toString()).toList(),
        updatedAt: DateTime.now(),
      );
    } catch (_) {
      return SystemTelemetry.empty();
    }
  }

  /// Executes the requested Windows power action.
  Future<String> executeAction(
    PowerAction action, {
    bool dryRun = true,
    int warningSeconds = 60,
  }) async {
    if (dryRun) {
      return '[DRY RUN] Would execute ${action.name.toUpperCase()} '
          '(with ${warningSeconds}s warning).';
    }

    if (!Platform.isWindows) {
      return 'Power actions are only supported on Windows.';
    }

    switch (action) {
      case PowerAction.shutdown:
        await Process.run('shutdown', ['/s', '/t', '$warningSeconds']);
        return 'Shutdown scheduled in ${warningSeconds}s. Click Abort to cancel.';
      case PowerAction.restart:
        await Process.run('shutdown', ['/r', '/t', '$warningSeconds']);
        return 'Restart scheduled in ${warningSeconds}s. Click Abort to cancel.';
      case PowerAction.sleep:
        await Process.run(
          'rundll32.exe',
          ['powrprof.dll,SetSuspendState', '0,1,0'],
        );
        return 'Putting PC to sleep...';
      case PowerAction.hibernate:
        await Process.run('shutdown', ['/h']);
        return 'Hibernating PC...';
      case PowerAction.lock:
        await Process.run('rundll32.exe', ['user32.dll,LockWorkStation']);
        return 'Locking workstation...';
      case PowerAction.cancel:
        await Process.run('shutdown', ['/a']);
        return 'Scheduled Windows shutdown/restart canceled.';
      case PowerAction.none:
        return 'No action taken.';
    }
  }

  Future<bool> doesFileExist(String filePath) async {
    if (filePath.trim().isEmpty) return false;
    return File(filePath.trim()).exists();
  }

  Future<bool> isFileUnchanged(String filePath, int sustainSeconds) async {
    final cleaned = filePath.trim();
    if (cleaned.isEmpty) return false;
    final file = File(cleaned);
    if (!await file.exists()) return false;
    final stat = await file.stat();
    final prev = _lastFileModified[cleaned];
    if (prev == null || stat.modified != prev) {
      _lastFileModified[cleaned] = stat.modified;
      return false;
    }
    return DateTime.now().difference(stat.modified).inSeconds >= sustainSeconds;
  }

  Future<bool> isProcessClosed(String processName) async {
    final cleaned = processName.trim().toLowerCase();
    if (cleaned.isEmpty || !Platform.isWindows) return false;
    final exeName = cleaned.endsWith('.exe') ? cleaned : '$cleaned.exe';
    try {
      final result = await Process.run(
        'tasklist',
        ['/FI', 'IMAGENAME eq $exeName', '/NH'],
      );
      final output = (result.stdout as String).toLowerCase();
      return !output.contains(exeName);
    } catch (_) {
      return false;
    }
  }

  Future<bool> isWindowTitleMissing(String titleSubstring) async {
    final cleaned = titleSubstring.trim();
    if (cleaned.isEmpty || !Platform.isWindows) return false;
    try {
      final safe = cleaned.replaceAll("'", "''");
      final result = await Process.run(
        'powershell',
        [
          '-NoProfile',
          '-Command',
          "(Get-Process | Where-Object { \$_.MainWindowTitle -like '*$safe*' }).Count",
        ],
      );
      final count = int.tryParse((result.stdout as String).trim()) ?? 0;
      return count == 0;
    } catch (_) {
      return false;
    }
  }
}
