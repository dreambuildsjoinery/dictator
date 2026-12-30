using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace Dictator
{
    public class Chip
    {
        public string Text;
        public Action Do;
        public bool Active, Strong, Close;
        public RectangleF R;
        public float Hot;       // 0 to 1, how lit up it is under the mouse
    }

    // The small floating bar. It never takes the typing cursor away from your text box.
    // Drawn once per screen refresh while something moves, and not at all while it is still.
    public class Bar : Form
    {
        [StructLayout(LayoutKind.Sequential)] struct SIZE { public int w, h; }
        [StructLayout(LayoutKind.Sequential, Pack = 1)] struct BLEND { public byte op, flags, alpha, fmt; }
        [StructLayout(LayoutKind.Sequential)] struct BMI { public int size, w, h; public short planes, bits; public int comp, image, xp, yp, used, imp, c; }
        [DllImport("user32.dll", SetLastError = true)] static extern bool UpdateLayeredWindow(IntPtr h, IntPtr dst, ref PT pos, ref SIZE size, IntPtr src, ref PT from, int key, ref BLEND b, int flags);
        [DllImport("gdi32.dll")] static extern IntPtr CreateCompatibleDC(IntPtr dc);
        [DllImport("gdi32.dll")] static extern IntPtr CreateDIBSection(IntPtr dc, ref BMI b, int use, out IntPtr bits, IntPtr sec, int off);
        [DllImport("gdi32.dll")] static extern IntPtr SelectObject(IntPtr dc, IntPtr o);
        [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
        [DllImport("gdi32.dll")] static extern bool DeleteDC(IntPtr o);
        [DllImport("user32.dll")] static extern bool SetWindowDisplayAffinity(IntPtr h, int a);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
        [DllImport("user32.dll")] static extern IntPtr MonitorFromPoint(PT p, int f);
        [DllImport("shcore.dll")] static extern int GetDpiForMonitor(IntPtr m, int t, out int x, out int y);
        [DllImport("dwmapi.dll")] static extern int DwmFlush();
        [DllImport("winmm.dll")] static extern int timeBeginPeriod(int ms);
        [DllImport("winmm.dll")] static extern int timeEndPeriod(int ms);

        static readonly Color Ink = Color.FromArgb(27, 28, 32), Edge = Color.FromArgb(62, 64, 72), ChipC = Color.FromArgb(43, 45, 52),
            Hover = Color.FromArgb(70, 73, 84), Paper = Color.FromArgb(244, 242, 237), Muted = Color.FromArgb(172, 174, 184),
            Grey = Color.FromArgb(128, 131, 142), Rec = Color.FromArgb(255, 98, 77), RecHot = Color.FromArgb(255, 128, 110);

        // what is shown
        string label = "";
        bool listening, dots;
        List<Chip> chips = new List<Chip>();
        public Func<float> Level;           // how loud, 0 to 1
        public Func<double> Seconds;        // how long
        public Action Tick;                 // runs once a frame
        string words = "", hint = "";
        int solid;                          // how many letters of words are settled

        // place
        Rectangle caret, box, window; Point mouseAt; bool fresh = true; float lastLeft, k = 1;
        float W, H; RectangleF now, goal; bool shown, closing;
        Rectangle placed;

        // motion
        readonly Stopwatch watch = Stopwatch.StartNew();
        double t, before; float alpha, content = 1;
        const int Bars = 26; readonly float[] wave = new float[Bars + 1]; float phase, loud;
        string clock = "0:00", clockOld = "0:00"; double clockAt = -9;
        float scroll, sweep; string measured = ""; int measuredSolid = -1; float wordsW, solidW;
        Chip hover;
        Font font, live; RectangleF wordsR, waveR, clockR, labelR;
        readonly AutoResetEvent wake = new AutoResetEvent(false);
        volatile bool moving; int pending;
        static readonly StringFormat exact = new StringFormat(StringFormat.GenericTypographic) { FormatFlags = StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap, LineAlignment = StringAlignment.Center };

        public Bar()
        {
            FormBorderStyle = FormBorderStyle.None; ShowInTaskbar = false; StartPosition = FormStartPosition.Manual; TopMost = true;
            AutoScaleMode = AutoScaleMode.None;
            new Thread(Pace) { IsBackground = true, Priority = ThreadPriority.AboveNormal }.Start();
        }

        // Asks for a new frame each time the screen refreshes.
        void Pace()
        {
            var w = Stopwatch.StartNew();
            while (true)
            {
                if (!moving) wake.WaitOne();
                timeBeginPeriod(1);
                while (moving)
                {
                    double a = w.Elapsed.TotalMilliseconds;
                    int r = -1; try { r = DwmFlush(); } catch { }
                    double took = w.Elapsed.TotalMilliseconds - a;
                    if (r != 0 || took < 3) Thread.Sleep(Math.Max(1, 15 - (int)took));
                    if (Interlocked.CompareExchange(ref pending, 1, 0) == 0)
                    {
                        try { BeginInvoke((Action)Frame); } catch { pending = 0; }
                    }
                }
                timeEndPeriod(1);
            }
        }

        void Go() { if (!moving) { before = watch.Elapsed.TotalSeconds; moving = true; wake.Set(); } }

        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams
        {
            get { var c = base.CreateParams; c.ExStyle |= 0x08000000 | 0x80 | 0x80000 | 0x8; return c; }
        }
        protected override void WndProc(ref Message m)
        {
            if (m.Msg == 0x21) { m.Result = (IntPtr)3; return; }   // clicks do not activate the bar
            base.WndProc(ref m);
        }
        protected override void OnHandleCreated(EventArgs e)
        {
            base.OnHandleCreated(e);
            SetWindowDisplayAffinity(Handle, 0x11);   // stays out of the conversation picture
        }

        // ---------- what to show ----------

        public void Place(Anchor a, Point mouse)
        {
            fresh = true; caret = a.Caret; box = a.Box; window = a.Window; mouseAt = mouse;
            if (shown && !closing) { Layout2(); Go(); }
        }

        // The text grew: slide down with it, but do not move sideways.
        public void Follow(Anchor a)
        {
            if (!shown || closing || a.Caret.IsEmpty && a.Box.IsEmpty) return;
            caret = a.Caret; box = a.Box; window = a.Window;
            Layout2(); Go();
        }

        public void Listen(string note, IEnumerable<Chip> items)
        {
            if (!listening) { Array.Clear(wave, 0, wave.Length); loud = phase = 0; words = ""; solid = 0; scroll = sweep = 0; clock = clockOld = "0:00"; clockAt = -9; }
            Set(note, true, false, items);
        }

        public void Words(string text, int settled, string placeholder)
        {
            words = text; solid = Math.Min(settled, text.Length); hint = placeholder ?? "";
        }

        public void Display(string text, bool showDots, IEnumerable<Chip> items) { Set(text, false, showDots, items); }

        void Set(string text, bool hear, bool showDots, IEnumerable<Chip> items)
        {
            if (hear != listening || chips.Count > 0 || !shown) content = 0;
            label = text ?? ""; listening = hear; dots = showDots;
            chips = new List<Chip>(items); hover = null;
            closing = false;
            Layout2();
            if (!shown) { shown = true; now = goal; now.Y += 8 * k; alpha = 0; }
            Go();
            if (!Visible) { t = watch.Elapsed.TotalSeconds; before = t; Render(); ShowWindow(Handle, 8); Visible = true; }
        }

        public void Dismiss() { if (shown && !closing) { closing = true; hover = null; Go(); } }
        public bool Holds(int x, int y) { return shown && !closing && placed.Contains(x, y); }

        // ---------- layout ----------

        Point Around { get { return !caret.IsEmpty ? caret.Location : !box.IsEmpty ? new Point(box.Left + 20, box.Bottom - 2) : mouseAt; } }

        void Layout2()
        {
            float want = 1;
            try
            {
                int x, y; var a = Around;
                if (GetDpiForMonitor(MonitorFromPoint(new PT { x = a.X, y = a.Y }, 2), 0, out x, out y) == 0) want = x / 96f;
            }
            catch { }
            if (font == null || Math.Abs(want - k) > 0.01)
            {
                k = want; measuredSolid = -1;
                font = new Font("Segoe UI", 13.5f * k, FontStyle.Regular, GraphicsUnit.Pixel);
                live = new Font("Segoe UI", 15f * k, FontStyle.Regular, GraphicsUnit.Pixel);
            }
            float pad = 7 * k, ch = 30 * k, gap = 5 * k;
            var wa = Screen.FromPoint(Around).WorkingArea;
            float maxW = Math.Min(750 * k, wa.Width - 40), cx = pad, cy = pad;
            wordsR = waveR = clockR = labelR = RectangleF.Empty;
            using (var tmp = new Bitmap(1, 1))
            using (var g = Graphics.FromImage(tmp))
            {
                g.TextRenderingHint = TextRenderingHint.AntiAlias;
                Func<Chip, float> wide = c => c.Close ? 28 * k : g.MeasureString(c.Text, font).Width + 16 * k;
                if (listening)
                {
                    W = Math.Min(470 * k, maxW);
                    wordsR = new RectangleF(pad + 7 * k, cy, W - 2 * pad - 14 * k, ch); cy += ch + 3 * k;
                    waveR = new RectangleF(pad + 7 * k, cy, Bars * 4 * k, ch);
                    clockR = new RectangleF(waveR.Right + 10 * k, cy, 50 * k, ch);
                    float right = W - pad;
                    for (int i = chips.Count - 1; i >= 0; i--) { float w = wide(chips[i]); chips[i].R = new RectangleF(right - w, cy, w, ch); right -= w + gap; }
                    labelR = new RectangleF(clockR.Right, cy, right - clockR.Right, ch);
                    H = cy + ch + pad;
                }
                else
                {
                    float used = 0, rowH = ch;
                    if (dots) { waveR = new RectangleF(cx + 6 * k, cy, 26 * k, ch); cx = waveR.Right + 4 * k; }
                    if (label.Length > 0)
                    {
                        var sz = g.MeasureString(label, font, (int)(maxW - 60 * k));
                        rowH = Math.Max(ch, sz.Height + 6 * k);
                        labelR = new RectangleF(cx + 4 * k, cy, sz.Width + 2, rowH); cx = labelR.Right + 6 * k;
                        if (rowH > ch) { cx = pad; cy += rowH + gap; }
                    }
                    used = Math.Max(cx, labelR.Right + 6 * k);
                    float firstY = cy, room = maxW - 33 * k;      // the X always sits at the end of the first row
                    foreach (var c in chips)
                    {
                        if (c.Close) continue;
                        float w = wide(c);
                        if (cx + w + pad > room && cx > pad) { cx = pad; cy += ch + gap; }
                        c.R = new RectangleF(cx, cy, w, ch); cx += w + gap; used = Math.Max(used, cx - gap);
                    }
                    foreach (var c in chips)
                    {
                        if (!c.Close) continue;
                        if (chips.Count == 1 && labelR.Width > 0) firstY = pad;
                        c.R = new RectangleF(used + gap, firstY, 28 * k, ch); used += gap + 28 * k;
                    }
                    if (chips.Count == 1 && labelR.Height > ch) cy = pad + labelR.Height - ch;
                    W = used + pad; H = cy + ch + pad;
                }
            }

            // where: under the text, or above the box when there is no room below
            float left, top, under, above;
            if (!caret.IsEmpty)
            {
                bool inBox = !box.IsEmpty && box.Contains(caret.X, caret.Y + 1), small = inBox && box.Height < 260 * k;
                under = small ? box.Bottom : caret.Bottom; above = small ? box.Top : caret.Top;
                left = inBox ? box.Left : caret.Left - 40 * k;
            }
            else if (!box.IsEmpty) { left = box.Left; under = box.Bottom; above = box.Top; }
            else { left = mouseAt.X - W / 3; under = mouseAt.Y + 14 * k; above = mouseAt.Y - 8 * k; }
            top = under + 8 * k;
            if (top + H > wa.Bottom - 4) top = above - H - 8 * k;
            if (top < wa.Top + 4) top = wa.Bottom - H - 12 * k;
            if (!fresh) left = lastLeft;
            if (window.Width > W + 24) left = Math.Max(window.Left + 12, Math.Min(left, window.Right - W - 12));
            left = Math.Max(wa.Left + 8, Math.Min(left, wa.Right - W - 8));
            fresh = false; lastLeft = left;
            goal = new RectangleF(left, top, W, H);
        }

        // ---------- motion ----------

        static float Near(float from, float to, double dt, double time)     // glide towards a value
        {
            float v = to + (from - to) * (float)Math.Exp(-dt / time);
            return Math.Abs(v - to) < 0.004f ? to : v;
        }
        static float Slide(float from, float to, double dt)
        {
            float v = Near(from, to, dt, 0.055);
            return Math.Abs(v - to) < 0.25f ? to : v;
        }

        void Frame()
        {
            pending = 0;
            if (!shown) { moving = false; return; }
            t = watch.Elapsed.TotalSeconds;
            double dt = Math.Min(0.05, t - before);
            if (dt < 0.004) return;
            before = t;
            if (listening && !closing && Tick != null) Tick();

            alpha = closing ? Math.Max(0, alpha - (float)(dt / 0.11)) : Math.Min(1, alpha + (float)(dt / 0.12));
            content = Math.Min(1, content + (float)(dt / 0.14));
            now = new RectangleF(Slide(now.X, goal.X, dt), Slide(now.Y, goal.Y, dt), Slide(now.Width, goal.Width, dt), Slide(now.Height, goal.Height, dt));
            bool busy = listening || dots || alpha < 1 || content < 1 || now != goal;
            foreach (var c in chips)
            {
                float to = c == hover ? 1 : 0;
                if (c.Hot != to) { c.Hot = Near(c.Hot, to, dt, 0.045); busy = true; }
            }
            if (listening) Hear(dt);

            if (closing && alpha <= 0)
            {
                shown = closing = moving = listening = dots = false; chips.Clear();
                Hide(); return;
            }
            Render();
            if (!busy && !closing) moving = false;
        }

        void Hear(double dt)
        {
            float l = Level == null ? 0 : Level();
            loud = Near(loud, l, dt, l > loud ? 0.022 : 0.09);
            wave[Bars] = Math.Max(wave[Bars], loud);
            phase += (float)(dt / 0.052);
            while (phase >= 1)
            {
                Array.Copy(wave, 1, wave, 0, Bars);
                wave[Bars] = loud; phase -= 1;
            }
            int s = Seconds == null ? 0 : (int)Seconds();
            string c = s / 60 + ":" + (s % 60).ToString("00");
            if (c != clock) { clockOld = clock; clock = c; clockAt = t; }

            // trim very long text from the front without a jump
            if (words != measured || solid != measuredSolid)
            {
                using (var tmp = new Bitmap(1, 1)) using (var g = Graphics.FromImage(tmp))
                {
                    g.TextRenderingHint = TextRenderingHint.AntiAlias;
                    wordsW = Wide(g, words); solidW = Wide(g, words.Substring(0, solid));
                }
                measured = words; measuredSolid = solid;
            }
            float want = Math.Max(0, wordsW - wordsR.Width);
            scroll = Near(scroll, want, dt, 0.09);
            sweep = Near(sweep, solidW, dt, 0.10);
        }

        float Wide(Graphics g, string s) { return s.Length == 0 ? 0 : g.MeasureString(s, live, 99999, exact).Width; }

        // ---------- drawing ----------

        IntPtr dc, dib, oldObj; Bitmap canvas; int canvasW, canvasH;
        Bitmap back; int backW, backH; float backK;

        void Canvas(int w, int h)
        {
            if (canvas != null && w <= canvasW && h <= canvasH) return;
            if (canvas != null) { canvas.Dispose(); SelectObject(dc, oldObj); DeleteObject(dib); DeleteDC(dc); }
            canvasW = Math.Max(canvasW, (w + 127) / 64 * 64); canvasH = Math.Max(canvasH, (h + 63) / 64 * 64);
            var b = new BMI { size = 40, w = canvasW, h = -canvasH, planes = 1, bits = 32 };
            IntPtr bits;
            dc = CreateCompatibleDC(IntPtr.Zero);
            dib = CreateDIBSection(dc, ref b, 0, out bits, IntPtr.Zero, 0);
            oldObj = SelectObject(dc, dib);
            canvas = new Bitmap(canvasW, canvasH, canvasW * 4, PixelFormat.Format32bppPArgb, bits);
        }

        Color A(Color c, float a) { return Color.FromArgb(Math.Max(0, Math.Min(255, (int)(255 * a))), c); }
        static Color Mix(Color a, Color b, float f)
        {
            return Color.FromArgb((int)(a.R + (b.R - a.R) * f), (int)(a.G + (b.G - a.G) * f), (int)(a.B + (b.B - a.B) * f));
        }

        void Render()
        {
            float off = 10 * k;
            int cw = (int)Math.Ceiling(now.Width), chh = (int)Math.Ceiling(now.Height), bw = (int)(cw + off * 2 + 1), bh = (int)(chh + off * 2 + 1);
            Canvas(bw, bh);
            if (back == null || backW != cw || backH != chh || backK != k)      // shadow and body only change with the size
            {
                if (back != null) back.Dispose();
                back = new Bitmap(bw, bh, PixelFormat.Format32bppPArgb); backW = cw; backH = chh; backK = k;
                using (var g = Graphics.FromImage(back))
                {
                    g.SmoothingMode = SmoothingMode.AntiAlias;
                    for (int i = 6; i > 0; i--)
                        Fill(g, Color.FromArgb(9, 0, 0, 0), new RectangleF(off - i * k, off - i * k + 3 * k, cw + 2 * i * k, chh + 2 * i * k), (14 + i) * k);
                    var body = new RectangleF(off, off, cw, chh);
                    Fill(g, Edge, body, 14 * k); body.Inflate(-1, -1); Fill(g, Ink, body, 13 * k);
                }
            }
            using (var g = Graphics.FromImage(canvas))
            {
                g.CompositingMode = CompositingMode.SourceCopy;
                g.DrawImageUnscaled(back, 0, 0);
                g.CompositingMode = CompositingMode.SourceOver;
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.PixelOffsetMode = PixelOffsetMode.Half;
                g.TextRenderingHint = TextRenderingHint.AntiAlias;
                g.TranslateTransform(off, off);
                g.SetClip(new RectangleF(2, 2, cw - 4, chh - 4));
                if (listening) { DrawWords(g); DrawWave(g); DrawClock(g); }
                else if (dots) DrawDots(g);
                using (var br = new SolidBrush(A(listening ? Muted : Paper, content)))
                using (var f = new StringFormat { LineAlignment = StringAlignment.Center })
                    if (label.Length > 0) g.DrawString(label, font, br, labelR, f);
                foreach (var c in chips) DrawChip(g, c);
            }
            var pos = new PT { x = (int)Math.Round(now.X - off), y = (int)Math.Round(now.Y - off) }; var from = new PT();
            var size = new SIZE { w = bw, h = bh };
            float e = alpha * alpha * (3 - 2 * alpha);
            var blend = new BLEND { alpha = (byte)(255 * e), fmt = 1 };
            placed = new Rectangle(pos.x, pos.y, bw, bh);
            UpdateLayeredWindow(Handle, IntPtr.Zero, ref pos, ref size, dc, ref from, 0, ref blend, 2);
        }

        void DrawChip(Graphics g, Chip c)
        {
            Color bg = c.Active ? Paper : c.Strong ? Mix(Rec, RecHot, c.Hot) : Mix(c.Close ? Ink : ChipC, Hover, c.Hot);
            Fill(g, A(bg, content), c.R, 9 * k);
            Color fg = c.Active || c.Strong ? Ink : c.Close ? Mix(Muted, Paper, c.Hot) : Paper;
            if (c.Close)
            {
                float mx = c.R.X + c.R.Width / 2, my = c.R.Y + c.R.Height / 2, d = 4.5f * k;
                using (var p = new Pen(A(fg, content), 1.6f * k)) { g.DrawLine(p, mx - d, my - d, mx + d, my + d); g.DrawLine(p, mx - d, my + d, mx + d, my - d); }
                return;
            }
            using (var f = new StringFormat { LineAlignment = StringAlignment.Center, Alignment = StringAlignment.Center, FormatFlags = StringFormatFlags.NoWrap })
            using (var br = new SolidBrush(A(fg, content))) g.DrawString(c.Text, font, br, c.R, f);
        }

        // Grey words are still being worked out. They turn white as Gemini settles them.
        void DrawWords(Graphics g)
        {
            var r = wordsR; var keep = g.Save();
            g.IntersectClip(r);
            if (words.Length == 0)
            {
                float pulse = 0.65f + 0.35f * (float)Math.Sin(t * 3.2);
                using (var b = new SolidBrush(A(Grey, content * pulse))) g.DrawString(hint, live, b, new RectangleF(r.X, r.Y, 9999, r.Height), exact);
            }
            else
            {
                var at = new RectangleF(r.X - scroll, r.Y, 99999, r.Height);
                float edge = at.X + sweep;
                var inner = g.Save();
                g.IntersectClip(new RectangleF(r.X, r.Y, Math.Max(0, edge - r.X), r.Height));
                using (var b = new SolidBrush(Paper)) g.DrawString(words, live, b, at, exact);
                g.Restore(inner);
                g.IntersectClip(new RectangleF(edge, r.Y, 99999, r.Height));
                using (var b = new SolidBrush(Grey)) g.DrawString(words, live, b, at, exact);
            }
            g.Restore(keep);
            if (scroll > 0.5f)     // soft edge where the older words slide away
                using (var b = new LinearGradientBrush(new RectangleF(r.X - 1, r.Y, 34 * k, r.Height), Ink, Color.FromArgb(0, Ink), 0f))
                    g.FillRectangle(b, r.X, r.Y, 32 * k, r.Height);
        }

        void DrawWave(Graphics g)
        {
            var r = waveR; float step = 4 * k;
            for (int i = 0; i <= Bars; i++)
            {
                float pos = i - phase, h = Math.Max(2.6f * k, wave[i] * 25 * k), a = 1;
                if (i == Bars) { a = phase; h = Math.Max(2.6f * k, loud * 25 * k); }
                a *= Math.Max(0, Math.Min(1, (pos + 1) / 4));      // fades out on the left
                if (a <= 0) continue;
                using (var b = new SolidBrush(A(Rec, a * content)))
                using (var p = Round(new RectangleF(r.X + pos * step, r.Y + (r.Height - h) / 2, 2.5f * k, h), 1.25f * k)) g.FillPath(b, p);
            }
        }

        // Digits roll up when they change.
        void DrawClock(Graphics g)
        {
            var r = clockR; float x = r.X, cell = 8.2f * k;
            float p = (float)Math.Min(1, (t - clockAt) / 0.28); p = 1 - (1 - p) * (1 - p) * (1 - p);
            using (var f = new StringFormat(exact) { Alignment = StringAlignment.Center })
                for (int i = 0; i < clock.Length; i++)
                {
                    char c = clock[i], o = clockOld.Length == clock.Length ? clockOld[i] : c;
                    float w = c == ':' ? 4.5f * k : cell;
                    var at = new RectangleF(x - 4 * k, r.Y, w + 8 * k, r.Height);
                    if (c == o || p >= 1) using (var b = new SolidBrush(A(Paper, content))) g.DrawString(c.ToString(), font, b, at, f);
                    else
                    {
                        var up = at; up.Y -= p * 11 * k; var dn = at; dn.Y += (1 - p) * 11 * k;
                        using (var b = new SolidBrush(A(Paper, content * (1 - p)))) g.DrawString(o.ToString(), font, b, up, f);
                        using (var b = new SolidBrush(A(Paper, content * p))) g.DrawString(c.ToString(), font, b, dn, f);
                    }
                    x += w;
                }
        }

        void DrawDots(Graphics g)
        {
            for (int i = 0; i < 3; i++)
            {
                double f = (Math.Sin(t * 7 - i * 0.9) + 1) / 2;
                using (var b = new SolidBrush(A(Paper, content * (0.3f + 0.7f * (float)f))))
                    g.FillEllipse(b, waveR.X + i * 8 * k, waveR.Y + waveR.Height / 2 - 2.5f * k - (float)f * 2 * k, 5 * k, 5 * k);
            }
        }

        static GraphicsPath Round(RectangleF r, float rad)
        {
            var p = new GraphicsPath(); float d = Math.Min(rad * 2, Math.Min(r.Width, r.Height));
            p.AddArc(r.X, r.Y, d, d, 180, 90); p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90); p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure(); return p;
        }
        static void Fill(Graphics g, Color c, RectangleF r, float rad)
        {
            using (var b = new SolidBrush(c)) using (var p = Round(r, rad)) g.FillPath(b, p);
        }

        // ---------- mouse ----------

        Chip At(Point p) { float off = 10 * k; return closing ? null : chips.Find(c => c.R.Contains(p.X - off, p.Y - off)); }
        protected override void OnMouseMove(MouseEventArgs e)
        {
            var h = At(e.Location);
            Cursor = h == null ? Cursors.Default : Cursors.Hand;
            if (h != hover) { hover = h; Go(); }
        }
        protected override void OnMouseLeave(EventArgs e) { if (hover != null) { hover = null; Go(); } }
        protected override void OnMouseUp(MouseEventArgs e)
        {
            var c = At(e.Location);
            if (c != null && e.Button == MouseButtons.Left && c.Do != null) c.Do();
        }
    }
}
