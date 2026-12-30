using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;

namespace Dictator
{
    // Records the microphone at 16 kHz mono, in memory only.
    public class Recorder
    {
        [StructLayout(LayoutKind.Sequential, Pack = 1)]
        struct WAVEFORMATEX { public short tag, channels; public int rate, bytesPerSec; public short align, bits, extra; }
        [StructLayout(LayoutKind.Sequential)]
        struct WAVEHDR { public IntPtr data; public int len, recorded; public IntPtr user; public int flags, loops; public IntPtr next, reserved; }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct WAVEINCAPS { public short mid, pid; public int ver; [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string name; public int formats; public short channels, res; }

        [DllImport("winmm.dll")] static extern int waveInGetNumDevs();
        [DllImport("winmm.dll", CharSet = CharSet.Unicode)] static extern int waveInGetDevCapsW(IntPtr id, ref WAVEINCAPS c, int size);
        [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr h, int id, ref WAVEFORMATEX f, IntPtr cb, IntPtr inst, int flags);
        [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr h, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr h, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr h, IntPtr hdr, int size);
        [DllImport("winmm.dll")] static extern int waveInStart(IntPtr h);
        [DllImport("winmm.dll")] static extern int waveInReset(IntPtr h);
        [DllImport("winmm.dll")] static extern int waveInClose(IntPtr h);

        public const int Rate = 16000;
        const int BufBytes = Rate * 2 / 50;  // 20 ms, so the waveform can move smoothly
        static readonly int HdrSize = Marshal.SizeOf(typeof(WAVEHDR));

        IntPtr handle;
        Thread thread;
        AutoResetEvent ready;
        volatile bool stopping;
        MemoryStream pcm;
        public volatile float Level;
        public Action<byte[], int> Heard;     // each piece of sound, as it comes in
        public int Peak { get; private set; }

        public static List<string> Microphones()
        {
            var l = new List<string>();
            int n = waveInGetNumDevs();
            for (int i = 0; i < n; i++)
            {
                var c = new WAVEINCAPS();
                if (waveInGetDevCapsW((IntPtr)i, ref c, Marshal.SizeOf(typeof(WAVEINCAPS))) == 0) l.Add(c.name);
            }
            return l;
        }

        public double Seconds { get { var p = pcm; return p == null ? 0 : p.Length / 2.0 / Rate; } }

        public void Start(string mic)
        {
            pcm = new MemoryStream(); stopping = false; Level = 0; Peak = 0;
            int id = -1;
            if (!string.IsNullOrEmpty(mic)) id = Microphones().IndexOf(mic);  // -1 means the Windows default
            var f = new WAVEFORMATEX { tag = 1, channels = 1, rate = Rate, bytesPerSec = Rate * 2, align = 2, bits = 16 };
            ready = new AutoResetEvent(false);
            int e = waveInOpen(out handle, id, ref f, ready.SafeWaitHandle.DangerousGetHandle(), IntPtr.Zero, 0x50000);
            if (e != 0)
            {
                handle = IntPtr.Zero;
                throw new Exception(waveInGetNumDevs() == 0
                    ? "No microphone found. Plug one in and try again."
                    : "Windows would not open the microphone. Check Settings > Privacy > Microphone.");
            }
            thread = new Thread(Loop) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
            thread.Start();
        }

        void Loop()
        {
            var hdrs = new IntPtr[24];
            for (int i = 0; i < hdrs.Length; i++)
            {
                hdrs[i] = Marshal.AllocHGlobal(HdrSize);
                Marshal.StructureToPtr(new WAVEHDR { data = Marshal.AllocHGlobal(BufBytes), len = BufBytes }, hdrs[i], false);
                waveInPrepareHeader(handle, hdrs[i], HdrSize);
                waveInAddBuffer(handle, hdrs[i], HdrSize);
            }
            waveInStart(handle);
            int next = 0;
            while (!stopping)
            {
                ready.WaitOne(40);
                next = Collect(hdrs, next, true);
            }
            waveInReset(handle);       // hands back what is left
            Collect(hdrs, next, false);
            foreach (var p in hdrs)
            {
                waveInUnprepareHeader(handle, p, HdrSize);
                Marshal.FreeHGlobal(((WAVEHDR)Marshal.PtrToStructure(p, typeof(WAVEHDR))).data);
                Marshal.FreeHGlobal(p);
            }
            waveInClose(handle);
        }

        int Collect(IntPtr[] hdrs, int next, bool requeue)
        {
            var buf = new byte[BufBytes];
            for (int c = 0; c < hdrs.Length; c++)
            {
                var h = (WAVEHDR)Marshal.PtrToStructure(hdrs[next], typeof(WAVEHDR));
                if ((h.flags & 1) == 0) break;   // not finished yet
                if (h.recorded > 0)
                {
                    Marshal.Copy(h.data, buf, 0, h.recorded);
                    lock (pcm) pcm.Write(buf, 0, h.recorded);
                    int max = 0;
                    for (int i = 0; i + 1 < h.recorded; i += 2)
                    {
                        int v = Math.Abs((int)(short)(buf[i] | buf[i + 1] << 8));
                        if (v > max) max = v;
                    }
                    if (max > Peak) Peak = max;
                    var heard = Heard;
                    if (heard != null) { var piece = new byte[h.recorded]; Buffer.BlockCopy(buf, 0, piece, 0, piece.Length); heard(piece, max); }
                    Level = (float)Math.Min(1.0, Math.Pow(max / 32768.0, 0.6) * 1.4);
                }
                if (requeue) { waveInAddBuffer(handle, hdrs[next], HdrSize); }
                next = (next + 1) % hdrs.Length;
            }
            return next;
        }

        public short[] Stop()
        {
            stopping = true;
            if (thread != null) { ready.Set(); thread.Join(1500); thread = null; }
            byte[] b;
            lock (pcm) b = pcm.ToArray();
            var s = new short[b.Length / 2];
            Buffer.BlockCopy(b, 0, s, 0, s.Length * 2);
            return s;
        }
    }

    // Lossless FLAC, so uploads are about half the size of a WAV.
    public static class Flac
    {
        class Bits
        {
            public readonly List<byte> B = new List<byte>();
            int acc, n;
            public void Put(uint v, int count)
            {
                for (int i = count - 1; i >= 0; i--)
                {
                    acc = acc << 1 | (int)(v >> i & 1);
                    if (++n == 8) { B.Add((byte)acc); acc = 0; n = 0; }
                }
            }
            public void Zeros(int c) { while (c-- > 0) Put(0, 1); }
            public void Align() { while (n != 0) Put(0, 1); }
        }

        const int Block = 4096;

        public static byte[] Encode(short[] x, int rate)
        {
            var o = new Bits();
            foreach (char c in "fLaC") o.Put(c, 8);
            o.Put(0x80, 8); o.Put(34, 24);
            o.Put(Block, 16); o.Put(Block, 16); o.Put(0, 24); o.Put(0, 24);
            o.Put((uint)rate, 20); o.Put(0, 3); o.Put(15, 5); o.Put(0, 4); o.Put((uint)x.Length, 32);
            o.Zeros(128);
            uint frame = 0;
            for (int at = 0; at < x.Length; at += Block, frame++)
                o.B.AddRange(Frame(x, at, Math.Min(Block, x.Length - at), frame));
            return o.B.ToArray();
        }

        static List<byte> Frame(short[] x, int at, int n, uint num)
        {
            var o = new Bits();
            o.Put(0x3FFE, 14); o.Put(0, 2);
            o.Put(n == Block ? 12u : 7u, 4);
            o.Put(0, 4);                       // rate is in the file header
            o.Put(0, 4); o.Put(4, 3); o.Put(0, 1);
            if (num < 0x80) o.Put(num, 8);
            else if (num < 0x800) { o.Put(0xC0 | num >> 6, 8); o.Put(0x80 | num & 63, 8); }
            else { o.Put(0xE0 | num >> 12, 8); o.Put(0x80 | num >> 6 & 63, 8); o.Put(0x80 | num & 63, 8); }
            if (n != Block) o.Put((uint)n - 1, 16);
            o.Put(Crc8(o.B), 8);

            int best = 0; int[] res = null; long bestSum = long.MaxValue;
            var d = new int[n];
            for (int i = 0; i < n; i++) d[i] = x[at + i];
            for (int order = 0; order <= 4 && order < n; order++)
            {
                if (order > 0) for (int i = n - 1; i >= order; i--) d[i] -= d[i - 1];
                long sum = 0;
                for (int i = Math.Min(4, n - 1); i < n; i++) sum += Math.Abs((long)d[i]);
                if (sum < bestSum) { bestSum = sum; best = order; res = (int[])d.Clone(); }
            }
            o.Put((uint)(8 | best) << 1, 8);
            for (int i = 0; i < best; i++) o.Put((uint)(x[at + i] & 0xFFFF), 16);
            int po = n == Block ? 4 : 0, parts = 1 << po, len = n >> po;
            o.Put(0, 2); o.Put((uint)po, 4);
            for (int p = 0; p < parts; p++)
            {
                int from = p == 0 ? best : p * len, to = (p + 1) * len;
                long sum = 0;
                for (int i = from; i < to; i++) sum += Zig(res[i]);
                int k = 0; long mean = to > from ? sum / (to - from) : 0;
                while (k < 14 && (1L << k + 1) <= mean + 1) k++;
                o.Put((uint)k, 4);
                for (int i = from; i < to; i++)
                {
                    uint z = Zig(res[i]);
                    o.Zeros((int)(z >> k)); o.Put(1, 1);
                    if (k > 0) o.Put(z & (1u << k) - 1, k);
                }
            }
            o.Align();
            o.Put(Crc16(o.B), 16);
            return o.B;
        }

        static uint Zig(int v) { return (uint)(v << 1 ^ v >> 31); }
        static uint Crc8(List<byte> b)
        {
            int c = 0;
            foreach (byte x in b) { c ^= x; for (int i = 0; i < 8; i++) c = (c & 0x80) != 0 ? (c << 1 ^ 7) & 255 : c << 1 & 255; }
            return (uint)c;
        }
        static uint Crc16(List<byte> b)
        {
            int c = 0;
            foreach (byte x in b) { c ^= x << 8; for (int i = 0; i < 8; i++) c = (c & 0x8000) != 0 ? (c << 1 ^ 0x8005) & 0xFFFF : c << 1 & 0xFFFF; }
            return (uint)c;
        }
    }
}
