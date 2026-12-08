using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace TernNetease
{
    internal static class Win
    {
        private delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);

        [StructLayout(LayoutKind.Sequential)]
        private struct INPUT
        {
            public uint type;
            public INPUTUNION u;
        }

        [StructLayout(LayoutKind.Explicit)]
        private struct INPUTUNION
        {
            [FieldOffset(0)] public MOUSEINPUT mi;
            [FieldOffset(0)] public KEYBDINPUT ki;
            [FieldOffset(0)] public HARDWAREINPUT hi;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MOUSEINPUT
        {
            public int dx;
            public int dy;
            public uint mouseData;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct KEYBDINPUT
        {
            public ushort wVk;
            public ushort wScan;
            public uint dwFlags;
            public uint time;
            public IntPtr dwExtraInfo;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct HARDWAREINPUT
        {
            public uint uMsg;
            public ushort wParamL;
            public ushort wParamH;
        }

        private const uint INPUT_KEYBOARD = 1;
        private const uint KEYEVENTF_EXTENDEDKEY = 0x0001;
        private const uint KEYEVENTF_KEYUP = 0x0002;
        private const uint MAPVK_VK_TO_VSC = 0;

        private const ushort VkLShift = 0xA0;
        private const ushort VkRShift = 0xA1;
        private const ushort VkLControl = 0xA2;
        private const ushort VkRControl = 0xA3;
        private const ushort VkLMenu = 0xA4;
        private const ushort VkRMenu = 0xA5;
        private const ushort VkLWin = 0x5B;
        private const ushort VkRWin = 0x5C;
        private const int SwRestore = 9;

        // CloudMusic's shell window carries "<song> - <artist>" in its title.
        private const string MainClass = "OrpheusBrowserHost";

        private static readonly ushort[] ModifierKeys = new ushort[]
        {
            VkLShift, VkRShift,
            VkLControl, VkRControl,
            VkLMenu, VkRMenu,
            VkLWin, VkRWin
        };

        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc callback, IntPtr lParam);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hWnd, StringBuilder text, int count);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hWnd, StringBuilder text, int count);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern bool ShowWindow(IntPtr hWnd, int cmd);
        [DllImport("user32.dll")] private static extern bool SetForegroundWindow(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int vKey);
        [DllImport("user32.dll")] private static extern uint MapVirtualKey(uint uCode, uint uMapType);
        [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint nInputs, INPUT[] pInputs, int cbSize);

        public static HashSet<uint> GetCloudMusicPids()
        {
            var pids = new HashSet<uint>();
            Process[] procs = Process.GetProcessesByName("cloudmusic");
            try
            {
                for (int i = 0; i < procs.Length; i++)
                {
                    try { pids.Add((uint)procs[i].Id); } catch { }
                }
            }
            finally
            {
                for (int i = 0; i < procs.Length; i++)
                {
                    if (procs[i] != null) procs[i].Dispose();
                }
            }
            return pids;
        }

        public static IntPtr FindMain(HashSet<uint> pids)
        {
            if (pids == null || pids.Count == 0) return IntPtr.Zero;
            IntPtr visibleTitled = IntPtr.Zero;
            IntPtr anyTitled = IntPtr.Zero;
            IntPtr anyHost = IntPtr.Zero;

            EnumWindows(delegate(IntPtr hWnd, IntPtr lParam)
            {
                uint pid;
                GetWindowThreadProcessId(hWnd, out pid);
                if (!pids.Contains(pid)) return true;

                var cls = new StringBuilder(128);
                GetClassName(hWnd, cls, cls.Capacity);
                if (cls.ToString() != MainClass) return true;

                if (anyHost == IntPtr.Zero) anyHost = hWnd;

                string text = Title(hWnd);
                if (!string.IsNullOrEmpty(text))
                {
                    if (anyTitled == IntPtr.Zero) anyTitled = hWnd;
                    if (IsWindowVisible(hWnd))
                    {
                        visibleTitled = hWnd;
                        return false;
                    }
                }
                return true;
            }, IntPtr.Zero);

            if (visibleTitled != IntPtr.Zero) return visibleTitled;
            if (anyTitled != IntPtr.Zero) return anyTitled;
            return anyHost;
        }

        public static string Title(IntPtr hWnd)
        {
            if (hWnd == IntPtr.Zero) return "";
            var text = new StringBuilder(512);
            GetWindowText(hWnd, text, text.Capacity);
            return text.ToString();
        }

        private static bool IsExtendedKey(ushort vk)
        {
            return vk == 0x25 || vk == 0x26 || vk == 0x27 || vk == 0x28 ||
                   vk == 0x2D || vk == 0x2E || vk == 0x21 || vk == 0x22 ||
                   vk == 0x23 || vk == 0x24 || vk == VkRControl || vk == VkRMenu ||
                   vk == VkLWin || vk == VkRWin;
        }

        private static INPUT KeyInput(ushort vk, bool keyUp)
        {
            uint flags = 0;
            if (IsExtendedKey(vk)) flags |= KEYEVENTF_EXTENDEDKEY;
            if (keyUp) flags |= KEYEVENTF_KEYUP;

            var input = new INPUT();
            input.type = INPUT_KEYBOARD;
            input.u.ki.wVk = vk;
            input.u.ki.wScan = (ushort)MapVirtualKey(vk, MAPVK_VK_TO_VSC);
            input.u.ki.dwFlags = flags;
            input.u.ki.time = 0;
            input.u.ki.dwExtraInfo = IntPtr.Zero;
            return input;
        }

        // CloudMusic exposes no local playback API; its global hotkeys are the control surface.
        public static void Hotkey(params ushort[] keys)
        {
            int inputSize = Marshal.SizeOf(typeof(INPUT));

            var releases = new List<INPUT>();
            for (int i = 0; i < ModifierKeys.Length; i++)
            {
                ushort mod = ModifierKeys[i];
                if ((GetAsyncKeyState(mod) & 0x8000) != 0)
                {
                    releases.Add(KeyInput(mod, true));
                }
            }
            if (releases.Count > 0)
            {
                SendInput((uint)releases.Count, releases.ToArray(), inputSize);
                Thread.Sleep(15);
            }

            var downs = new INPUT[keys.Length];
            for (int i = 0; i < keys.Length; i++)
            {
                downs[i] = KeyInput(keys[i], false);
            }
            SendInput((uint)downs.Length, downs, inputSize);

            Thread.Sleep(50);

            var ups = new INPUT[keys.Length];
            for (int i = 0; i < keys.Length; i++)
            {
                ups[i] = KeyInput(keys[keys.Length - 1 - i], true);
            }
            SendInput((uint)ups.Length, ups, inputSize);
        }

        public static void Show(IntPtr hWnd)
        {
            if (hWnd == IntPtr.Zero) return;
            ShowWindow(hWnd, SwRestore);
            SetForegroundWindow(hWnd);
        }
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    internal class MMDeviceEnumeratorComObject { }

    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
    }

    [Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int Item(int index, out IMMDevice device);
    }

    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
    }

    [Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioSessionManager2
    {
        [PreserveSig] int GetAudioSessionControl(IntPtr groupingParam, int flags, out IntPtr control);
        [PreserveSig] int GetSimpleAudioVolume(IntPtr groupingParam, int flags, out IntPtr volume);
        [PreserveSig] int GetSessionEnumerator(out IAudioSessionEnumerator sessions);
    }

    [Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioSessionEnumerator
    {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetSession(int index, out IAudioSessionControl2 session);
    }

    [Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioSessionControl2
    {
        [PreserveSig] int GetState(out int state);
        [PreserveSig] int GetDisplayName(out IntPtr name);
        [PreserveSig] int SetDisplayName(IntPtr name, ref Guid context);
        [PreserveSig] int GetIconPath(out IntPtr path);
        [PreserveSig] int SetIconPath(IntPtr path, ref Guid context);
        [PreserveSig] int GetGroupingParam(out Guid param);
        [PreserveSig] int SetGroupingParam(ref Guid param, ref Guid context);
        [PreserveSig] int RegisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int UnregisterAudioSessionNotification(IntPtr client);
        [PreserveSig] int GetSessionIdentifier(out IntPtr id);
        [PreserveSig] int GetSessionInstanceIdentifier(out IntPtr id);
        [PreserveSig] int GetProcessId(out uint pid);
    }

    [Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface ISimpleAudioVolume
    {
        [PreserveSig] int SetMasterVolume(float level, ref Guid context);
        [PreserveSig] int GetMasterVolume(out float level);
        [PreserveSig] int SetMute(bool mute, ref Guid context);
        [PreserveSig] int GetMute(out bool mute);
    }

    [Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    internal interface IAudioMeterInformation
    {
        [PreserveSig] int GetPeakValue(out float peak);
    }

    internal struct AudioSnapshot
    {
        public bool HasSession;
        public bool AnyActive;
        public float Peak;
        public float Volume;
        public bool Muted;
    }

    internal static class AppVolume
    {
        private const int RenderFlow = 0;
        private const int DeviceStateActive = 1;
        private const int ClsCtxAll = 23;
        private const int AudioSessionStateActive = 1;

        private static void ReleaseCom(object obj)
        {
            if (obj != null && Marshal.IsComObject(obj))
            {
                try { Marshal.ReleaseComObject(obj); } catch { }
            }
        }

        private static void VisitSessions(HashSet<uint> pids, Action<IAudioSessionControl2> visitor)
        {
            if (pids == null || pids.Count == 0) return;

            IMMDeviceEnumerator enumerator = null;
            IMMDeviceCollection devices = null;
            try
            {
                enumerator = (IMMDeviceEnumerator)new MMDeviceEnumeratorComObject();
                if (enumerator.EnumAudioEndpoints(RenderFlow, DeviceStateActive, out devices) != 0 || devices == null)
                {
                    return;
                }

                int deviceCount;
                if (devices.GetCount(out deviceCount) != 0) return;

                Guid managerId = typeof(IAudioSessionManager2).GUID;
                for (int d = 0; d < deviceCount; d++)
                {
                    IMMDevice device = null;
                    object managerObject = null;
                    IAudioSessionEnumerator sessions = null;
                    try
                    {
                        if (devices.Item(d, out device) != 0 || device == null) continue;
                        if (device.Activate(ref managerId, ClsCtxAll, IntPtr.Zero, out managerObject) != 0 || managerObject == null) continue;
                        var manager = (IAudioSessionManager2)managerObject;
                        if (manager.GetSessionEnumerator(out sessions) != 0 || sessions == null) continue;

                        int sessionCount;
                        if (sessions.GetCount(out sessionCount) != 0) continue;

                        for (int s = 0; s < sessionCount; s++)
                        {
                            IAudioSessionControl2 control = null;
                            try
                            {
                                if (sessions.GetSession(s, out control) != 0 || control == null) continue;
                                uint pid;
                                if (control.GetProcessId(out pid) != 0 || pid == 0) continue;
                                if (!pids.Contains(pid)) continue;
                                visitor(control);
                            }
                            finally
                            {
                                ReleaseCom(control);
                            }
                        }
                    }
                    finally
                    {
                        ReleaseCom(sessions);
                        ReleaseCom(managerObject);
                        ReleaseCom(device);
                    }
                }
            }
            finally
            {
                ReleaseCom(devices);
                ReleaseCom(enumerator);
            }
        }

        public static AudioSnapshot Inspect(HashSet<uint> pids)
        {
            var snap = new AudioSnapshot();
            bool haveVolume = false;

            VisitSessions(pids, delegate(IAudioSessionControl2 control)
            {
                snap.HasSession = true;

                int state;
                if (control.GetState(out state) == 0 && state == AudioSessionStateActive)
                {
                    snap.AnyActive = true;
                }

                var meter = control as IAudioMeterInformation;
                if (meter != null)
                {
                    float peak;
                    if (meter.GetPeakValue(out peak) == 0 && peak > snap.Peak)
                    {
                        snap.Peak = peak;
                    }
                }

                if (!haveVolume)
                {
                    var volume = control as ISimpleAudioVolume;
                    if (volume != null)
                    {
                        float level;
                        bool muted;
                        if (volume.GetMasterVolume(out level) == 0 && volume.GetMute(out muted) == 0)
                        {
                            snap.Volume = level;
                            snap.Muted = muted;
                            haveVolume = true;
                        }
                    }
                }
            });

            if (!haveVolume) snap.HasSession = false;
            if (snap.Peak < 0f) snap.Peak = 0f;
            if (snap.Peak > 1f) snap.Peak = 1f;
            return snap;
        }

        public static int Set(HashSet<uint> pids, float level, int mute)
        {
            var context = Guid.Empty;
            int changed = 0;

            VisitSessions(pids, delegate(IAudioSessionControl2 control)
            {
                var volume = control as ISimpleAudioVolume;
                if (volume == null) return;
                bool ok = true;
                if (level >= 0f)
                {
                    float clamped = Math.Min(1f, Math.Max(0f, level));
                    ok &= volume.SetMasterVolume(clamped, ref context) == 0;
                }
                if (mute >= 0)
                {
                    ok &= volume.SetMute(mute == 1, ref context) == 0;
                }
                if (ok) changed++;
            });

            return changed;
        }
    }

    internal sealed class CommandRequest
    {
        public string Id;
        public string Op;
        public bool HasValue;
        public bool InvalidValue;
        public double Value;
    }

    internal static class Json
    {
        public static bool TryParseFiniteDouble(string raw, out double value)
        {
            return double.TryParse(raw, NumberStyles.Float, CultureInfo.InvariantCulture, out value)
                && !double.IsNaN(value)
                && !double.IsInfinity(value);
        }
        public static string Escape(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            var sb = new StringBuilder(s.Length + 8);
            for (int i = 0; i < s.Length; i++)
            {
                char ch = s[i];
                switch (ch)
                {
                    case '"': sb.Append("\\\""); break;
                    case '\\': sb.Append("\\\\"); break;
                    case '\b': sb.Append("\\b"); break;
                    case '\f': sb.Append("\\f"); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        if (ch < 0x20)
                        {
                            sb.AppendFormat(CultureInfo.InvariantCulture, "\\u{0:x4}", (int)ch);
                        }
                        else
                        {
                            sb.Append(ch);
                        }
                        break;
                }
            }
            return sb.ToString();
        }

        private static void SkipWs(string s, ref int pos)
        {
            while (pos < s.Length && char.IsWhiteSpace(s[pos])) pos++;
        }

        private static string ParseString(string s, ref int pos)
        {
            if (pos >= s.Length || s[pos] != '"') return null;
            pos++;
            var sb = new StringBuilder();
            while (pos < s.Length)
            {
                char ch = s[pos++];
                if (ch == '"') return sb.ToString();
                if (ch == '\\')
                {
                    if (pos >= s.Length) return null;
                    char esc = s[pos++];
                    switch (esc)
                    {
                        case '"': sb.Append('"'); break;
                        case '\\': sb.Append('\\'); break;
                        case '/': sb.Append('/'); break;
                        case 'b': sb.Append('\b'); break;
                        case 'f': sb.Append('\f'); break;
                        case 'n': sb.Append('\n'); break;
                        case 'r': sb.Append('\r'); break;
                        case 't': sb.Append('\t'); break;
                        case 'u':
                            if (pos + 4 > s.Length) return null;
                            int code;
                            if (!int.TryParse(s.Substring(pos, 4), NumberStyles.HexNumber, CultureInfo.InvariantCulture, out code)) return null;
                            sb.Append((char)code);
                            pos += 4;
                            break;
                        default:
                            sb.Append(esc);
                            break;
                    }
                }
                else
                {
                    sb.Append(ch);
                }
            }
            return null;
        }

        private static bool SkipValue(string s, ref int pos)
        {
            SkipWs(s, ref pos);
            if (pos >= s.Length) return false;
            char ch = s[pos];
            if (ch == '"') return ParseString(s, ref pos) != null;
            if (ch == '{' || ch == '[')
            {
                char open = ch;
                char close = ch == '{' ? '}' : ']';
                int depth = 0;
                while (pos < s.Length)
                {
                    if (s[pos] == '"')
                    {
                        if (ParseString(s, ref pos) == null) return false;
                        continue;
                    }
                    if (s[pos] == open) depth++;
                    else if (s[pos] == close)
                    {
                        depth--;
                        pos++;
                        if (depth == 0) return true;
                        continue;
                    }
                    pos++;
                }
                return false;
            }
            int start = pos;
            while (pos < s.Length && s[pos] != ',' && s[pos] != '}' && s[pos] != ']' && !char.IsWhiteSpace(s[pos]))
            {
                pos++;
            }
            return pos > start;
        }

        public static CommandRequest ParseCommand(string line)
        {
            if (string.IsNullOrEmpty(line)) return null;
            int pos = 0;
            SkipWs(line, ref pos);
            if (pos >= line.Length || line[pos] != '{') return null;
            pos++;

            var req = new CommandRequest();
            while (pos < line.Length)
            {
                SkipWs(line, ref pos);
                if (pos < line.Length && line[pos] == '}') return req;

                string key = ParseString(line, ref pos);
                if (key == null) return null;

                SkipWs(line, ref pos);
                if (pos >= line.Length || line[pos] != ':') return null;
                pos++;
                SkipWs(line, ref pos);

                if (key == "id")
                {
                    if (pos < line.Length && line[pos] == '"')
                    {
                        req.Id = ParseString(line, ref pos);
                        if (req.Id == null) return null;
                    }
                    else
                    {
                        if (!SkipValue(line, ref pos)) return null;
                    }
                }
                else if (key == "op")
                {
                    if (pos < line.Length && line[pos] == '"')
                    {
                        req.Op = ParseString(line, ref pos);
                        if (req.Op == null) return null;
                    }
                    else
                    {
                        if (!SkipValue(line, ref pos)) return null;
                    }
                }
                else if (key == "value")
                {
                    if (pos < line.Length && line[pos] == '"')
                    {
                        string raw = ParseString(line, ref pos);
                        if (raw == null) return null;
                        double parsed;
                        if (TryParseFiniteDouble(raw, out parsed))
                        {
                            req.HasValue = true;
                            req.Value = parsed;
                        }
                        else
                        {
                            req.InvalidValue = true;
                        }
                    }
                    else if (pos < line.Length && (line[pos] == '{' || line[pos] == '['))
                    {
                        if (!SkipValue(line, ref pos)) return null;
                        req.InvalidValue = true;
                    }
                    else
                    {
                        int start = pos;
                        while (pos < line.Length && line[pos] != ',' && line[pos] != '}' && !char.IsWhiteSpace(line[pos]))
                        {
                            pos++;
                        }
                        string token = line.Substring(start, pos - start);
                        if (token.Length == 0) return null;
                        if (token != "null")
                        {
                            double parsed;
                            if (TryParseFiniteDouble(token, out parsed))
                            {
                                req.HasValue = true;
                                req.Value = parsed;
                            }
                            else
                            {
                                req.InvalidValue = true;
                            }
                        }
                    }
                }
                else
                {
                    if (!SkipValue(line, ref pos)) return null;
                }

                SkipWs(line, ref pos);
                if (pos < line.Length && line[pos] == ',')
                {
                    pos++;
                    continue;
                }
                if (pos < line.Length && line[pos] == '}')
                {
                    return req;
                }
                return null;
            }
            return null;
        }
    }

    internal static class Program
    {
        private const int PollRunningMs = 250;
        private const int PollStoppedMs = 1500;
        private const long PeakDecayMs = 800;
        private const float PeakThreshold = 0.0005f;

        private const ushort VkControl = 0x11;
        private const ushort VkMenu = 0x12;
        private const ushort VkLeft = 0x25;
        private const ushort VkRight = 0x27;
        private const ushort VkP = 0x50;

        private static readonly string[] IdleTitles = new string[]
        {
            "",
            "\u7F51\u6613\u4E91\u97F3\u4E50",
            "NetEase Cloud Music"
        };

        private static readonly Encoding Utf8 = new UTF8Encoding(false);
        private static readonly object StdoutLock = new object();
        private static StreamWriter _stdout;
        private static StreamWriter _stderr;
        private static readonly Stopwatch Clock = Stopwatch.StartNew();
        private static long _lastLoudAt = -100000;

        private static readonly object QueueLock = new object();
        private static readonly Queue<CommandRequest> CommandQueue = new Queue<CommandRequest>();
        private static readonly AutoResetEvent WakeEvent = new AutoResetEvent(false);
        private static volatile bool _eof;

        [MTAThread]
        public static int Main(string[] args)
        {
            _stdout = new StreamWriter(Console.OpenStandardOutput(), Utf8);
            _stdout.AutoFlush = true;
            _stderr = new StreamWriter(Console.OpenStandardError(), Utf8);
            _stderr.AutoFlush = true;

            if (args == null || args.Length == 0)
            {
                WriteUsage();
                return 2;
            }

            if (args[0] == "--install")
            {
                if (args.Length < 2 || string.IsNullOrEmpty(args[1]))
                {
                    _stderr.WriteLine("Missing destination path for --install.");
                    return 2;
                }
                return InstallSelf(args[1]);
            }

            if (args[0] == "--stdio")
            {
                return RunStdio();
            }

            if (args[0] == "--cmd")
            {
                if (args.Length < 2)
                {
                    _stderr.WriteLine("Missing operation for --cmd.");
                    return 2;
                }
                var req = new CommandRequest();
                req.Id = "cmd";
                req.Op = args[1];
                if (args.Length >= 3)
                {
                    double val;
                    if (!Json.TryParseFiniteDouble(args[2], out val))
                    {
                        _stderr.WriteLine("Invalid numeric value: " + args[2]);
                        return 2;
                    }
                    req.HasValue = true;
                    req.Value = val;
                }
                string err;
                bool ok = ExecuteCommand(req, out err);
                WriteLineStdout(FormatAck(req.Id, ok, err));
                if (!ok)
                {
                    _stderr.WriteLine(err);
                    return 1;
                }
                return 0;
            }

            if (args[0] == "--help" || args[0] == "-h")
            {
                WriteUsage();
                return 0;
            }

            _stderr.WriteLine("Unknown argument: " + args[0]);
            WriteUsage();
            return 2;
        }

        private static int InstallSelf(string destPath)
        {
            string stagePath = null;
            try
            {
                string selfPath = Assembly.GetExecutingAssembly().Location;
                if (string.IsNullOrEmpty(selfPath))
                {
                    selfPath = Environment.GetCommandLineArgs()[0];
                }
                string fullSelf = Path.GetFullPath(selfPath);
                string fullDest = Path.GetFullPath(destPath);
                if (string.Equals(fullSelf, fullDest, StringComparison.OrdinalIgnoreCase))
                {
                    return 0;
                }
                string destDir = Path.GetDirectoryName(fullDest);
                if (!string.IsNullOrEmpty(destDir))
                {
                    Directory.CreateDirectory(destDir);
                }
                if (File.Exists(fullDest))
                {
                    return 0;
                }
                stagePath = fullDest + "." + Guid.NewGuid().ToString("N").Substring(0, 8) + ".stage";
                File.Copy(fullSelf, stagePath, true);
                try
                {
                    File.Move(stagePath, fullDest);
                    stagePath = null;
                }
                catch (IOException)
                {
                    if (!File.Exists(fullDest)) throw;
                }
                return 0;
            }
            catch (Exception ex)
            {
                _stderr.WriteLine("Failed to install helper binary: " + ex.Message);
                return 1;
            }
            finally
            {
                if (!string.IsNullOrEmpty(stagePath) && File.Exists(stagePath))
                {
                    try { File.Delete(stagePath); } catch { }
                }
            }
        }

        private static void WriteUsage()
        {
            _stderr.WriteLine("Usage: tern-netease --stdio | --cmd <play_pause|next|prev|mute|set_volume|volume_step|open_app|ping> [value]");
        }

        private static void WriteLineStdout(string line)
        {
            lock (StdoutLock)
            {
                _stdout.WriteLine(line);
            }
        }

        private static void SplitTitle(string raw, out string title, out string artist)
        {
            title = "";
            artist = "";
            if (string.IsNullOrEmpty(raw)) return;
            string trimmed = raw.Trim();
            for (int i = 0; i < IdleTitles.Length; i++)
            {
                if (trimmed == IdleTitles[i]) return;
            }
            int at = trimmed.LastIndexOf(" - ", StringComparison.Ordinal);
            if (at > 0)
            {
                title = trimmed.Substring(0, at).Trim();
                artist = trimmed.Substring(at + 3).Trim();
            }
            else
            {
                title = trimmed;
                artist = "";
            }
        }

        private static string FormatAck(string id, bool ok, string error)
        {
            var sb = new StringBuilder(128);
            sb.Append("{\"type\":\"ack\",\"id\":\"");
            sb.Append(Json.Escape(id ?? ""));
            sb.Append("\",\"ok\":");
            sb.Append(ok ? "true" : "false");
            if (!string.IsNullOrEmpty(error))
            {
                sb.Append(",\"error\":\"");
                sb.Append(Json.Escape(error));
                sb.Append('"');
            }
            sb.Append('}');
            return sb.ToString();
        }

        private static string PollStateJson(out bool running)
        {
            string problem = "";
            string title = "";
            string artist = "";
            bool playing = false;
            int? volume = null;
            bool? muted = null;
            double peak = 0.0;

            HashSet<uint> pids;
            try
            {
                pids = Win.GetCloudMusicPids();
            }
            catch (Exception ex)
            {
                running = false;
                problem = "Process inspection failed: " + ex.Message;
                return FormatState(false, false, "", "", null, null, 0.0, problem);
            }

            running = pids.Count > 0;
            if (running)
            {
                try
                {
                    IntPtr hWnd = Win.FindMain(pids);
                    SplitTitle(Win.Title(hWnd), out title, out artist);
                }
                catch (Exception ex)
                {
                    problem = "Window inspection failed: " + ex.Message;
                }

                try
                {
                    AudioSnapshot audio = AppVolume.Inspect(pids);
                    long now = Clock.ElapsedMilliseconds;
                    if (audio.Peak > PeakThreshold)
                    {
                        _lastLoudAt = now;
                    }
                    if (audio.HasSession)
                    {
                        volume = (int)Math.Round(audio.Volume * 100.0);
                        muted = audio.Muted;
                    }
                    if (!string.IsNullOrEmpty(title))
                    {
                        if (audio.Peak > PeakThreshold)
                        {
                            playing = true;
                        }
                        else if (audio.AnyActive && (now - _lastLoudAt) < PeakDecayMs)
                        {
                            playing = true;
                        }
                    }
                    peak = Math.Round(audio.Peak, 2);
                }
                catch (Exception ex)
                {
                    if (string.IsNullOrEmpty(problem))
                    {
                        problem = "Audio inspection failed: " + ex.Message;
                    }
                }
            }

            return FormatState(running, playing, title, artist, volume, muted, peak, problem);
        }

        private static string FormatState(
            bool running,
            bool playing,
            string title,
            string artist,
            int? volume,
            bool? muted,
            double peak,
            string problem)
        {
            var sb = new StringBuilder(256);
            sb.Append("{\"type\":\"state\",\"running\":");
            sb.Append(running ? "true" : "false");
            sb.Append(",\"playing\":");
            sb.Append(playing ? "true" : "false");
            sb.Append(",\"title\":\"");
            sb.Append(Json.Escape(title));
            sb.Append("\",\"artist\":\"");
            sb.Append(Json.Escape(artist));
            sb.Append("\",\"volume\":");
            sb.Append(volume.HasValue ? volume.Value.ToString(CultureInfo.InvariantCulture) : "null");
            sb.Append(",\"muted\":");
            sb.Append(muted.HasValue ? (muted.Value ? "true" : "false") : "null");
            sb.Append(",\"peak\":");
            sb.Append(peak.ToString("0.##", CultureInfo.InvariantCulture));
            if (!string.IsNullOrEmpty(problem))
            {
                sb.Append(",\"problem\":\"");
                sb.Append(Json.Escape(problem));
                sb.Append('"');
            }
            sb.Append('}');
            return sb.ToString();
        }

        private static string NormalizeOp(string op)
        {
            if (string.IsNullOrEmpty(op)) return "";
            string lower = op.Trim().ToLowerInvariant();
            if (lower == "toggle") return "play_pause";
            if (lower == "previous") return "prev";
            if (lower == "open") return "open_app";
            if (lower == "volume") return "set_volume";
            return lower;
        }

        private static bool ExecuteCommand(CommandRequest req, out string error)
        {
            error = "";
            string op = NormalizeOp(req.Op);
            if (req.InvalidValue)
            {
                error = "Invalid numeric value";
                return false;
            }
            if (op == "ping")
            {
                return true;
            }

            if (op != "open_app" && op != "play_pause" && op != "next" && op != "prev" &&
                op != "mute" && op != "set_volume" && op != "volume_step")
            {
                error = "Unknown operation: " + op;
                return false;
            }

            HashSet<uint> pids = Win.GetCloudMusicPids();

            if (op == "open_app")
            {
                try
                {
                    IntPtr hWnd = Win.FindMain(pids);
                    if (hWnd != IntPtr.Zero)
                    {
                        Win.Show(hWnd);
                        return true;
                    }
                    var psi = new ProcessStartInfo("orpheus://");
                    psi.UseShellExecute = true;
                    using (Process started = Process.Start(psi)) { }
                    return true;
                }
                catch (Exception ex)
                {
                    error = "Could not open NetEase Cloud Music: " + ex.Message;
                    return false;
                }
            }

            if (pids.Count == 0)
            {
                error = "NetEase Cloud Music is not running";
                return false;
            }

            try
            {
                switch (op)
                {
                    case "play_pause":
                        Win.Hotkey(VkControl, VkMenu, VkP);
                        return true;
                    case "next":
                        Win.Hotkey(VkControl, VkMenu, VkRight);
                        return true;
                    case "prev":
                        Win.Hotkey(VkControl, VkMenu, VkLeft);
                        return true;
                    case "mute":
                    {
                        int targetMute;
                        if (req.HasValue)
                        {
                            targetMute = req.Value != 0.0 ? 1 : 0;
                        }
                        else
                        {
                            AudioSnapshot snap = AppVolume.Inspect(pids);
                            if (!snap.HasSession)
                            {
                                error = "NetEase Cloud Music has no audio yet; start playback first";
                                return false;
                            }
                            targetMute = snap.Muted ? 0 : 1;
                        }
                        if (AppVolume.Set(pids, -1f, targetMute) == 0)
                        {
                            error = "NetEase Cloud Music has no audio yet; start playback first";
                            return false;
                        }
                        return true;
                    }
                    case "set_volume":
                    {
                        if (!req.HasValue)
                        {
                            error = "Missing volume value";
                            return false;
                        }
                        int pct = (int)Math.Round(Math.Min(100.0, Math.Max(0.0, req.Value)));
                        int muteArg = pct > 0 ? 0 : -1;
                        if (AppVolume.Set(pids, pct / 100.0f, muteArg) == 0)
                        {
                            error = "NetEase Cloud Music has no audio yet; start playback first";
                            return false;
                        }
                        return true;
                    }
                    case "volume_step":
                    {
                        double delta = req.HasValue ? req.Value : 5.0;
                        AudioSnapshot snap = AppVolume.Inspect(pids);
                        if (!snap.HasSession)
                        {
                            error = "NetEase Cloud Music has no audio yet; start playback first";
                            return false;
                        }
                        int current = (int)Math.Round(snap.Volume * 100.0);
                        int next = (int)Math.Round(Math.Min(100.0, Math.Max(0.0, current + delta)));
                        int muteArg = (delta > 0.0 && snap.Muted) ? 0 : -1;
                        if (AppVolume.Set(pids, next / 100.0f, muteArg) == 0)
                        {
                            error = "NetEase Cloud Music has no audio yet; start playback first";
                            return false;
                        }
                        return true;
                    }
                    default:
                        error = "Unknown operation: " + op;
                        return false;
                }
            }
            catch (Exception ex)
            {
                error = ex.Message;
                return false;
            }
        }

        private static int RunStdio()
        {
            var readerThread = new Thread(ReadStdinLoop);
            readerThread.IsBackground = true;
            readerThread.Start();

            string lastState = null;
            bool running = false;

            while (true)
            {
                bool forceEmit = false;
                bool eofAndEmpty = false;
                while (true)
                {
                    CommandRequest req = null;
                    lock (QueueLock)
                    {
                        if (CommandQueue.Count > 0)
                        {
                            req = CommandQueue.Dequeue();
                        }
                        else if (_eof)
                        {
                            eofAndEmpty = true;
                        }
                    }
                    if (req == null) break;

                    string err;
                    bool ok = ExecuteCommand(req, out err);
                    WriteLineStdout(FormatAck(req.Id, ok, err));
                    if (NormalizeOp(req.Op) == "ping")
                    {
                        forceEmit = true;
                    }
                }

                if (eofAndEmpty)
                {
                    return 0;
                }

                string stateJson = PollStateJson(out running);
                if (forceEmit || stateJson != lastState)
                {
                    lastState = stateJson;
                    WriteLineStdout(stateJson);
                }

                bool shouldWait;
                lock (QueueLock)
                {
                    shouldWait = CommandQueue.Count == 0 && !_eof;
                }
                if (shouldWait)
                {
                    WakeEvent.WaitOne(running ? PollRunningMs : PollStoppedMs);
                }
            }
        }

        private static void ReadStdinLoop()
        {
            try
            {
                using (var reader = new StreamReader(Console.OpenStandardInput(), Utf8))
                {
                    while (true)
                    {
                        string line = reader.ReadLine();
                        if (line == null)
                        {
                            break;
                        }
                        string trimmed = line.Trim();
                        if (trimmed.Length == 0) continue;

                        CommandRequest req = Json.ParseCommand(trimmed);
                        if (req != null && !string.IsNullOrEmpty(req.Op))
                        {
                            lock (QueueLock)
                            {
                                CommandQueue.Enqueue(req);
                            }
                            WakeEvent.Set();
                        }
                        else
                        {
                            WriteLineStdout(FormatAck("", false, "Malformed JSON command"));
                        }
                    }
                }
            }
            catch
            {
            }
            finally
            {
                lock (QueueLock)
                {
                    _eof = true;
                }
                WakeEvent.Set();
            }
        }
    }
}
