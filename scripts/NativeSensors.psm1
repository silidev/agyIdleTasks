Set-StrictMode -Version Latest

if (-not ('AgyIdleNative' -as [type])) {
    Add-Type -Language CSharp @"
using System;
using System.Runtime.InteropServices;

public static class AgyIdleNative {
    [StructLayout(LayoutKind.Sequential)]
    private struct LASTINPUTINFO {
        public uint cbSize;
        public uint dwTime;
    }

    [DllImport("user32.dll")]
    private static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr OpenInputDesktop(uint dwFlags, bool fInherit, uint dwDesiredAccess);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool CloseDesktop(IntPtr hDesktop);

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorComObject {}

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator {
        int EnumAudioEndpoints(int dataFlow, int dwStateMask, out IntPtr ppDevices);
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice ppEndpoint);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice {
        int Activate(ref Guid iid, int dwClsCtx, IntPtr pActivationParams, [MarshalAs(UnmanagedType.IUnknown)] out object ppInterface);
    }

    [Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioMeterInformation {
        int GetPeakValue(out float pfPeak);
    }

    public static long GetIdleMilliseconds() {
        LASTINPUTINFO lii = new LASTINPUTINFO();
        lii.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
        if (!GetLastInputInfo(ref lii)) return -1;
        uint tick = (uint)Environment.TickCount;
        return (long)(unchecked(tick - lii.dwTime));
    }

    public static bool IsInputDesktopAccessible() {
        IntPtr hDesktop = OpenInputDesktop(0, false, 0x0001); // DESKTOP_READOBJECTS
        if (hDesktop == IntPtr.Zero) return false;
        CloseDesktop(hDesktop);
        return true;
    }

    public static float GetMasterAudioPeak() {
        try {
            var enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
            IMMDevice device;
            int hr = enumerator.GetDefaultAudioEndpoint(0, 1, out device);
            if (hr != 0 || device == null) return 0f;
            Guid iid = typeof(IAudioMeterInformation).GUID;
            object obj;
            hr = device.Activate(ref iid, 23, IntPtr.Zero, out obj);
            if (hr != 0 || obj == null) return 0f;
            var meter = (IAudioMeterInformation)obj;
            float peak;
            hr = meter.GetPeakValue(out peak);
            return hr == 0 ? peak : 0f;
        } catch {
            return 0f;
        }
    }
}
"@
}

if (-not ('AgyLoadSampler' -as [type])) {
    Add-Type -Language CSharp @"
using System;
using System.Runtime.InteropServices;

public sealed class AgyLoadSampler : IDisposable {
    [StructLayout(LayoutKind.Sequential)]
    private struct FILETIME {
        public uint dwLowDateTime;
        public uint dwHighDateTime;
    }

    [StructLayout(LayoutKind.Explicit)]
    private struct PDH_FMT_COUNTERVALUE {
        [FieldOffset(0)] public uint CStatus;
        [FieldOffset(8)] public double doubleValue;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetSystemTimes(out FILETIME lpIdleTime, out FILETIME lpKernelTime, out FILETIME lpUserTime);

    [DllImport("pdh.dll")]
    private static extern uint PdhOpenQuery(string szDataSource, IntPtr dwUserData, out IntPtr phQuery);

    [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
    private static extern uint PdhAddEnglishCounterW(IntPtr hQuery, string szFullCounterPath, IntPtr dwUserData, out IntPtr phCounter);

    [DllImport("pdh.dll")]
    private static extern uint PdhCollectQueryData(IntPtr hQuery);

    [DllImport("pdh.dll")]
    private static extern uint PdhGetFormattedCounterValue(IntPtr hCounter, uint dwFormat, out uint lpdwType, out PDH_FMT_COUNTERVALUE pValue);

    [DllImport("pdh.dll")]
    private static extern uint PdhCloseQuery(IntPtr hQuery);

    private const uint PDH_FMT_DOUBLE = 0x00000200;

    private ulong _prevIdle;
    private ulong _prevKernel;
    private ulong _prevUser;
    private bool _hasCpuBaseline;

    private IntPtr _pdhQuery = IntPtr.Zero;
    private IntPtr _diskCounter = IntPtr.Zero;
    private bool _hasDiskBaseline;

    public AgyLoadSampler() {
        IntPtr q;
        if (PdhOpenQuery(null, IntPtr.Zero, out q) == 0) {
            IntPtr c;
            if (PdhAddEnglishCounterW(q, "\\PhysicalDisk(_Total)\\% Idle Time", IntPtr.Zero, out c) == 0) {
                _pdhQuery = q;
                _diskCounter = c;
                PdhCollectQueryData(_pdhQuery);
            } else {
                PdhCloseQuery(q);
            }
        }
    }

    private static ulong FileTimeToUInt64(FILETIME ft) {
        return (((ulong)ft.dwHighDateTime) << 32) | (ulong)ft.dwLowDateTime;
    }

    private static double ClampPercent(double value) {
        if (value < 0.0) return 0.0;
        if (value > 100.0) return 100.0;
        return value;
    }

    public void Sample(out double cpuPercent, out double diskActivePercent) {
        cpuPercent = 0.0;
        diskActivePercent = 0.0;

        FILETIME ftIdle, ftKernel, ftUser;
        if (GetSystemTimes(out ftIdle, out ftKernel, out ftUser)) {
            ulong idle = FileTimeToUInt64(ftIdle);
            ulong kernel = FileTimeToUInt64(ftKernel);
            ulong user = FileTimeToUInt64(ftUser);
            if (_hasCpuBaseline) {
                ulong idleDelta = idle - _prevIdle;
                ulong totalDelta = (kernel - _prevKernel) + (user - _prevUser);
                if (totalDelta > 0) {
                    double busy = (double)(totalDelta - idleDelta) / (double)totalDelta * 100.0;
                    cpuPercent = ClampPercent(busy);
                }
            }
            _prevIdle = idle;
            _prevKernel = kernel;
            _prevUser = user;
            _hasCpuBaseline = true;
        }

        if (_pdhQuery != IntPtr.Zero && _diskCounter != IntPtr.Zero) {
            if (PdhCollectQueryData(_pdhQuery) == 0) {
                if (_hasDiskBaseline) {
                    uint dtype;
                    PDH_FMT_COUNTERVALUE val;
                    if (PdhGetFormattedCounterValue(_diskCounter, PDH_FMT_DOUBLE, out dtype, out val) == 0 && val.CStatus == 0) {
                        diskActivePercent = ClampPercent(100.0 - val.doubleValue);
                    }
                }
                _hasDiskBaseline = true;
            }
        }
    }

    public void Dispose() {
        if (_pdhQuery != IntPtr.Zero) {
            PdhCloseQuery(_pdhQuery);
            _pdhQuery = IntPtr.Zero;
            _diskCounter = IntPtr.Zero;
        }
    }
}
"@
}

function Get-UserIdleSeconds {
    <#
    .SYNOPSIS
    Returns seconds since the last mouse or keyboard input.
    #>
    $ms = [AgyIdleNative]::GetIdleMilliseconds()
    if ($ms -lt 0) { return 0.0 }
    return [math]::Round($ms / 1000.0, 2)
}

function Get-UserIdleMinutes {
    <#
    .SYNOPSIS
    Returns minutes since the last mouse or keyboard input.
    #>
    $ms = [AgyIdleNative]::GetIdleMilliseconds()
    if ($ms -lt 0) { return 0.0 }
    return [math]::Round($ms / 60000.0, 2)
}

function Get-MasterAudioPeak {
    <#
    .SYNOPSIS
    Returns the current Core Audio master render peak (0.0 to 1.0).
    #>
    return [double][AgyIdleNative]::GetMasterAudioPeak()
}

function Test-IsSessionLocked {
    <#
    .SYNOPSIS
    Returns true when the Windows lock screen is active or the input desktop is inaccessible.
    #>
    if (-not [AgyIdleNative]::IsInputDesktopAccessible()) {
        return $true
    }
    $logonUi = @(Get-Process -Name 'LogonUI' -ErrorAction SilentlyContinue)
    return ($logonUi.Count -gt 0)
}

function Test-SystemLoadIdle {
    <#
    .SYNOPSIS
    Samples CPU and PhysicalDisk active % once per second for DurationSeconds, aborting early if user returns or load exceeds thresholds.
    #>
    param(
        [double]$MaxCpuPercent = 70.0,
        [double]$MaxDiskPercent = 70.0,
        [int]$DurationSeconds = 60,
        [double]$MinUserIdleMinutes = 5.0
    )

    $ticks = [math]::Max(1, $DurationSeconds)
    $sampler = New-Object AgyLoadSampler
    $lastCpu = 0.0
    $lastDisk = 0.0
    try {
        [double]$initCpu = 0.0
        [double]$initDisk = 0.0
        $sampler.Sample([ref]$initCpu, [ref]$initDisk)

        for ($i = 0; $i -lt $ticks; $i++) {
            Start-Sleep -Milliseconds 1000
            if ((Get-UserIdleMinutes) -lt $MinUserIdleMinutes) {
                return [pscustomobject]@{
                    IsIdle      = $false
                    Reason      = 'user-active'
                    CpuPercent  = [math]::Round($lastCpu, 1)
                    DiskPercent = [math]::Round($lastDisk, 1)
                }
            }
            [double]$cpu = 0.0
            [double]$disk = 0.0
            $sampler.Sample([ref]$cpu, [ref]$disk)
            $lastCpu = $cpu
            $lastDisk = $disk
            if ($cpu -ge $MaxCpuPercent -or $disk -ge $MaxDiskPercent) {
                return [pscustomobject]@{
                    IsIdle      = $false
                    Reason      = 'system-busy'
                    CpuPercent  = [math]::Round($cpu, 1)
                    DiskPercent = [math]::Round($disk, 1)
                }
            }
        }

        return [pscustomobject]@{
            IsIdle      = $true
            Reason      = 'idle'
            CpuPercent  = [math]::Round($lastCpu, 1)
            DiskPercent = [math]::Round($lastDisk, 1)
        }
    } finally {
        $sampler.Dispose()
    }
}

Export-ModuleMember -Function Get-UserIdleSeconds, Get-UserIdleMinutes, Get-MasterAudioPeak, Test-IsSessionLocked, Test-SystemLoadIdle
