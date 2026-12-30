using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace Dictator
{
    // A keyboard key or mouse button, with optional Ctrl / Alt / Shift / Win.
    public class Hotkey
    {
        public bool Ctrl, Alt, Shift, Win;
        public int Vk;      // keyboard key, or 0
        public int Mouse;   // 3 = middle, 4 = back, 5 = forward, or 0

        public static Hotkey Parse(string s)
        {
            if (string.IsNullOrEmpty(s)) return null;
            var h = new Hotkey();
            foreach (string p in s.Split('+'))
            {
                int n;
                if (p == "C") h.Ctrl = true;
                else if (p == "A") h.Alt = true;
                else if (p == "S") h.Shift = true;
                else if (p == "W") h.Win = true;
                else if (p.Length > 1 && int.TryParse(p.Substring(1), out n))
                {
                    if (p[0] == 'K') h.Vk = n; else if (p[0] == 'M') h.Mouse = n;
                }
            }
            return h.Vk == 0 && h.Mouse == 0 ? null : h;
        }

        public override string ToString()
        {
            return (Ctrl ? "C+" : "") + (Alt ? "A+" : "") + (Shift ? "S+" : "") + (Win ? "W+" : "") +
                   (Mouse != 0 ? "M" + Mouse : "K" + Vk);
        }

        public string Display
        {
            get
            {
                string m = (Ctrl ? "Ctrl + " : "") + (Alt ? "Alt + " : "") + (Shift ? "Shift + " : "") + (Win ? "Win + " : "");
                if (Mouse == 3) return m + "Mouse wheel click";
                if (Mouse == 4) return m + "Mouse back button";
                if (Mouse == 5) return m + "Mouse forward button";
                if (Vk >= 0x30 && Vk <= 0x39) return m + (char)Vk;
                switch (Vk)
                {
                    case 0x20: return m + "Space";
                    case 0xC0: return m + "`";
                    case 0x14: return m + "Caps Lock";
                    case 0x21: return m + "Page Up";
                    case 0x22: return m + "Page Down";
                    case 0x91: return m + "Scroll Lock";
                }
                return m + ((Keys)Vk);
            }
        }

        // Keys that people type with need a Ctrl, Alt or Win beside them.
        public bool TooEasyToHit
        {
            get
            {
                if (Mouse != 0 || Ctrl || Alt || Win) return false;
                bool alone = (Vk >= 0x70 && Vk <= 0x87) || Vk == 0x13 || Vk == 0x91 || Vk == 0x2D || Vk == 0x14 || Vk == 0x5D || Vk >= 0xA6 && Vk <= 0xB7;
                return !alone;
            }
        }
    }

    // Watches keyboard and mouse for the dictate button. Runs on its own thread so
    // the mouse never lags, and never stores or logs what is typed.
    public class Hooks
    {
        delegate IntPtr HookProc(int code, IntPtr w, IntPtr l);
        [DllImport("user32.dll", SetLastError = true)] static extern IntPtr SetWindowsHookEx(int id, HookProc p, IntPtr mod, uint thread);
        [DllImport("user32.dll")] static extern bool UnhookWindowsHookEx(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int code, IntPtr w, IntPtr l);
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern IntPtr GetModuleHandle(string n);

        [StructLayout(LayoutKind.Sequential)] struct KBD { public int vk, scan, flags, time; public IntPtr extra; }
        [StructLayout(LayoutKind.Sequential)] struct MSL { public int x, y, data, flags, time; public IntPtr extra; }

        public event Action Down, Up;           // the dictate button
        public event Action Typed;              // some other key was pressed
        public event Action<int, int> Clicked;  // left or right click, screen position

        volatile Hotkey[] keys = new Hotkey[0];
        volatile Action<Hotkey> capture;
        Hotkey held;                 // which hotkey is down now
        int swallowUpVk, swallowUpMouse;
        HookProc kp, mp;             // kept alive for Windows
        IntPtr kh, mh;
        Thread thread;
        ApplicationContext ctx;

        public void SetKeys(params Hotkey[] k)
        {
            var l = new List<Hotkey>();
            foreach (var h in k) if (h != null) l.Add(h);
            keys = l.ToArray();
        }

        public void Capture(Action<Hotkey> done) { capture = done; }

        public void Start()
        {
            thread = new Thread(() =>
            {
                kp = Kbd; mp = Mse;
                IntPtr mod = GetModuleHandle(null);
                kh = SetWindowsHookEx(13, kp, mod, 0);
                mh = SetWindowsHookEx(14, mp, mod, 0);
                ctx = new ApplicationContext();
                Application.Run(ctx);
                UnhookWindowsHookEx(kh); UnhookWindowsHookEx(mh);
            });
            thread.IsBackground = true;
            thread.Priority = ThreadPriority.Highest;
            thread.SetApartmentState(ApartmentState.STA);
            thread.Start();
        }

        public void Stop() { if (ctx != null) ctx.ExitThread(); }

        static bool Pressed(int vk) { return (GetAsyncKeyState(vk) & 0x8000) != 0; }
        static bool IsMod(int vk) { return vk >= 0x10 && vk <= 0x12 || vk >= 0xA0 && vk <= 0xA5 || vk == 0x5B || vk == 0x5C; }

        static Hotkey Now(int vk, int mouse)
        {
            return new Hotkey
            {
                Ctrl = Pressed(0x11), Alt = Pressed(0x12), Shift = Pressed(0x10),
                Win = Pressed(0x5B) || Pressed(0x5C), Vk = vk, Mouse = mouse
            };
        }

        Hotkey Match(int vk, int mouse)
        {
            var ks = keys;
            Hotkey now = null;
            foreach (var h in ks)
            {
                if (h.Vk != vk || h.Mouse != mouse) continue;
                if (now == null) now = Now(vk, mouse);
                if (h.Ctrl == now.Ctrl && h.Alt == now.Alt && h.Shift == now.Shift && h.Win == now.Win) return h;
            }
            return null;
        }

        static void Fire(Action a) { if (a != null) a(); }

        // returns true when the press belongs to us and must not reach other apps
        bool Press(int vk, int mouse)
        {
            var cap = capture;
            if (cap != null)
            {
                capture = null;
                swallowUpVk = vk; swallowUpMouse = mouse;
                cap(vk == 0x1B ? null : Now(vk, mouse));
                return true;
            }
            if (held != null && held.Vk == vk && held.Mouse == mouse) return true;  // key repeat
            var h = Match(vk, mouse);
            if (h == null) return false;
            held = h;
            if (h.Alt || h.Win) Input.Dummy();   // stops the Start menu or menu bar opening
            Fire(Down);
            return true;
        }

        bool Release(int vk, int mouse)
        {
            if (held != null && held.Vk == vk && held.Mouse == mouse)
            {
                held = null;
                Fire(Up);
                return true;
            }
            if (vk != 0 && swallowUpVk == vk) { swallowUpVk = 0; return true; }
            if (mouse != 0 && swallowUpMouse == mouse) { swallowUpMouse = 0; return true; }
            return false;
        }

        IntPtr Kbd(int code, IntPtr w, IntPtr l)
        {
            if (code >= 0)
            {
                var k = (KBD)Marshal.PtrToStructure(l, typeof(KBD));
                if (k.extra != Input.Tag)
                {
                    int msg = w.ToInt32();
                    bool down = msg == 0x100 || msg == 0x104;
                    if (!IsMod(k.vk))
                    {
                        if (down ? Press(k.vk, 0) : Release(k.vk, 0)) return (IntPtr)1;
                        if (down) Fire(Typed);
                    }
                }
            }
            return CallNextHookEx(kh, code, w, l);
        }

        IntPtr Mse(int code, IntPtr w, IntPtr l)
        {
            int msg = w.ToInt32();
            if (code >= 0 && msg != 0x200 && msg != 0x20A && msg != 0x20E)
            {
                var m = (MSL)Marshal.PtrToStructure(l, typeof(MSL));
                if (m.extra != Input.Tag)
                {
                    int b = 0; bool down = false;
                    if (msg == 0x207 || msg == 0x208) { b = 3; down = msg == 0x207; }
                    else if (msg == 0x20B || msg == 0x20C) { b = (m.data >> 16) == 1 ? 4 : 5; down = msg == 0x20B; }
                    if (b != 0)
                    {
                        if (down ? Press(0, b) : Release(0, b)) return (IntPtr)1;
                    }
                    else if (msg == 0x201 || msg == 0x204)
                    {
                        var c = Clicked; if (c != null) c(m.x, m.y);
                    }
                }
            }
            return CallNextHookEx(mh, code, w, l);
        }
    }
}
