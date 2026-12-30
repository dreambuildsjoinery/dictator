using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;

namespace Dictator
{
    // ---- the parts of Windows UI Automation that we need (order matters) ----
    [ComImport, Guid("ff48dba4-60ef-4201-aa87-54103eef594e")] class CUIAutomation { }

    [StructLayout(LayoutKind.Sequential)] public struct PT { public int x, y; }

    [ComImport, Guid("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUIAutomation
    {
        void _1(); void _2(); void _3(); void _4();
        IUIElement ElementFromPoint(PT p);
        IUIElement GetFocusedElement();
        void _7(); void _8(); void _9(); void _10(); void _11();
        IUIWalker ControlViewWalker();
    }
    [ComImport, Guid("4042c624-389c-4afc-a630-9df854a541fc"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUIWalker { IUIElement GetParentElement(IUIElement e); }
    [ComImport, Guid("d22108aa-8ac5-49a5-837b-37bbb3d7591e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUIElement
    {
        void _1(); void _2(); void _3(); void _4(); void _5(); void _6(); void _7();
        [return: MarshalAs(UnmanagedType.Struct)] object GetCurrentPropertyValue(int id);
        void _9(); void _10(); void _11(); void _12(); void _13();
        [return: MarshalAs(UnmanagedType.IUnknown)] object GetCurrentPattern(int id);
    }
    [ComImport, Guid("506a921a-fcc9-409f-b23b-37eb74106872"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUITextPattern2
    {
        void _1(); void _2(); void _3(); void _4(); void _5(); void _6(); void _7();
        IUIRange GetCaretRange(out int active);
    }
    [ComImport, Guid("a543cc6a-f4ae-494b-8239-c814481187a8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUIRange
    {
        IUIRange Clone(); void _2(); void _3();
        void ExpandToEnclosingUnit(int unit);
        void _5(); void _6(); void _7();
        [return: MarshalAs(UnmanagedType.SafeArray, SafeArraySubType = VarEnum.VT_R8)] double[] GetBoundingRectangles();
        void _9();
        [return: MarshalAs(UnmanagedType.BStr)] string GetText(int max);
        void _11();
        int MoveEndpointByUnit(int endpoint, int unit, int count);
    }

    [ComImport, Guid("32eba289-3583-42c9-9c59-3b6d9a1e9b6a"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUITextPattern { void _1(); void _2(); IUIRanges GetSelection(); }
    [ComImport, Guid("ce4ae76a-e717-4c98-81ea-47371d028eb6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IUIRanges { int Length(); IUIRange GetElement(int i); }

    public class Anchor
    {
        public Rectangle Caret = Rectangle.Empty;
        public Rectangle Box = Rectangle.Empty;
        public Rectangle Window = Rectangle.Empty;
        public bool NeedSpace;      // the character before the caret is not a space
        public bool Password;
    }

    // Finds the text box: which one the mouse is over, and where the typing cursor is.
    public static class Focus
    {
        [StructLayout(LayoutKind.Sequential)] struct RECT { public int l, t, r, b; public Rectangle R { get { return Rectangle.FromLTRB(l, t, r, b); } } }
        [StructLayout(LayoutKind.Sequential)] struct GUI { public int size, flags; public IntPtr active, focus, capture, menu, move, caret; public RECT rc; }
        [StructLayout(LayoutKind.Sequential)] struct CURSORINFO { public int size, flags; public IntPtr cursor; public PT p; }
        [DllImport("user32.dll")] static extern bool GetGUIThreadInfo(uint tid, ref GUI g);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out int pid);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref PT p);
        [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CURSORINFO c);
        [DllImport("user32.dll")] static extern IntPtr LoadCursor(IntPtr i, int id);
        [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(PT p);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, int f);
        [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int a, out RECT r, int size);
        [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr h, uint obj, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out Accessibility.IAccessible a);

        static IUIAutomation uia;
        static IUIAutomation Uia { get { return uia ?? (uia = (IUIAutomation)new CUIAutomation()); } }

        static async Task<T> Limit<T>(Func<T> f, int ms, T other)
        {
            var t = Task.Run(() => { try { return f(); } catch { return other; } });
            return await Task.WhenAny(t, Task.Delay(ms)) == t ? t.Result : other;
        }

        static object Prop(IUIElement e, int id) { try { return e.GetCurrentPropertyValue(id); } catch { return null; } }

        static bool Editable(IUIElement e)
        {
            object t = Prop(e, 30003);
            int type = t is int ? (int)t : 0;
            bool hasValue = true.Equals(Prop(e, 30043)), readOnly = true.Equals(Prop(e, 30046));
            if (type == 50004) return !(hasValue && readOnly);
            if (type == 50030 && hasValue && !readOnly) return true;
            if ((Prop(e, 30012) as string) == "_WwG") return true;       // Microsoft Word page
            return (Prop(e, 30101) as string ?? "").StartsWith("textbox");
        }

        static Rectangle Bounds(IUIElement e)
        {
            var d = Prop(e, 30001) as double[];
            return d != null && d.Length == 4 && d[2] > 0 && d[2] < 1e5 && d[3] > 0 && d[3] < 1e5
                ? new Rectangle((int)d[0], (int)d[1], (int)d[2], (int)d[3]) : Rectangle.Empty;
        }

        // Should we click to put the typing cursor in the box under the mouse?
        // Never clicks on buttons, links or anything that is not a place to type.
        public static Task<bool> ShouldClickHere()
        {
            var ci = new CURSORINFO { size = Marshal.SizeOf(typeof(CURSORINFO)) };
            if (!GetCursorInfo(ref ci)) return Task.FromResult(false);
            IntPtr under = GetAncestor(WindowFromPoint(ci.p), 2);
            int pid; GetWindowThreadProcessId(under, out pid);
            if (under == IntPtr.Zero || pid == System.Diagnostics.Process.GetCurrentProcess().Id) return Task.FromResult(false);
            bool front = under == GetForegroundWindow();
            bool textCursor = ci.cursor == LoadCursor(IntPtr.Zero, 32513);

            // classic text boxes can be recognised by name straight away
            IntPtr child = WindowFromPoint(ci.p);
            var cls = new StringBuilder(128); GetClassName(child, cls, 128);
            string c = cls.ToString().ToLowerInvariant();
            if (c == "edit" || c.StartsWith("richedit") || c == "scintilla")
            {
                var g = new GUI { size = Marshal.SizeOf(typeof(GUI)) };
                bool has = front && GetGUIThreadInfo(GetWindowThreadProcessId(under, out pid), ref g) && g.focus == child;
                return Task.FromResult(!has);
            }

            return Limit(() =>
            {
                IUIElement focused = null; bool focusEdits = false;
                if (front)
                {
                    try { focused = Uia.GetFocusedElement(); } catch { }
                    if (focused != null)
                    {
                        focusEdits = Editable(focused);
                        if (focusEdits && Bounds(focused).Contains(ci.p.x, ci.p.y)) return false;  // already typing here
                    }
                }
                try
                {
                    var e = Uia.ElementFromPoint(ci.p);
                    var walk = Uia.ControlViewWalker();
                    for (int i = 0; i < 6 && e != null; i++)
                    {
                        if (Editable(e)) return true;
                        e = walk.GetParentElement(e);
                    }
                }
                catch { }
                return textCursor && (!front || focused != null && !focusEdits);
            }, 600, textCursor && !front);    // too slow to ask: trust the text cursor over another window
        }

        // The first question to Windows is slow, so ask one early.
        public static void Warm() { Task.Run(() => { try { Uia.GetFocusedElement(); } catch { } }); }

        // Is the mouse over the window you are working in?
        public static bool MouseInFront()
        {
            var p = System.Windows.Forms.Cursor.Position;
            IntPtr under = GetAncestor(WindowFromPoint(new PT { x = p.X, y = p.Y }), 2);
            int pid; GetWindowThreadProcessId(under, out pid);      // our own bar may be under the mouse
            return under == GetForegroundWindow() || pid == System.Diagnostics.Process.GetCurrentProcess().Id;
        }

        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);

        // Is the typing cursor in a place where text can go?
        public static Task<bool> CanTypeHere(bool unsure)
        {
            return Limit(() =>
            {
                IntPtr fg = GetForegroundWindow(); int pid;
                var title = new StringBuilder(300); GetWindowText(fg, title, 300);
                if (title.ToString().Contains("Google Docs")) return true;
                var g = new GUI { size = Marshal.SizeOf(typeof(GUI)) };
                if (GetGUIThreadInfo(GetWindowThreadProcessId(fg, out pid), ref g) && g.focus != IntPtr.Zero)
                {
                    string c = Input.ClassOf(g.focus).ToLowerInvariant();
                    if (c == "edit" || c.StartsWith("richedit") || c == "scintilla") return true;
                }
                return Editable(Uia.GetFocusedElement());
            }, 700, unsure);
        }

        // The selected text. "" means nothing is selected, null means Windows could not say.
        public static Task<string> Selected()
        {
            return Limit(() =>
            {
                var title = new StringBuilder(300); GetWindowText(GetForegroundWindow(), title, 300);
                if (title.ToString().Contains("Google Docs")) return null;      // draws its own page, so only a copy can tell
                var e = Uia.GetFocusedElement();
                if (true.Equals(Prop(e, 30019))) return "";                     // never a password
                var walk = Uia.ControlViewWalker();
                for (int up = 0; up < 5 && e != null; up++)
                {
                    var tp = e.GetCurrentPattern(10014) as IUITextPattern;
                    if (tp != null)
                    {
                        var r = tp.GetSelection();
                        var all = new StringBuilder();
                        for (int i = 0, n = r == null ? 0 : r.Length(); i < n; i++) all.Append(r.GetElement(i).GetText(30000));
                        return all.ToString();
                    }
                    e = walk.GetParentElement(e);
                }
                return null;
            }, 500, (string)null);
        }

        // Programs where a copy without selected text would do something else.
        public static bool CopyIsSafe()
        {
            var title = new StringBuilder(300); GetWindowText(GetForegroundWindow(), title, 300);
            string c = Input.ClassOf(GetForegroundWindow());
            return !title.ToString().Contains("Google Sheets") && !Input.IsTerminal(GetForegroundWindow())
                && c != "XLMAIN" && c != "CabinetWClass" && c != "Progman" && c != "WorkerW";
        }

        static readonly Anchor none = new Anchor();

        public static Task<Anchor> Find() { return Limit(FindNow, 700, none); }

        static Anchor FindNow()
        {
            var a = new Anchor();
            IntPtr fg = GetForegroundWindow();
            RECT wr; if (GetWindowRect(fg, out wr)) a.Window = wr.R;
            int pid; uint tid = GetWindowThreadProcessId(fg, out pid);
            var g = new GUI { size = Marshal.SizeOf(typeof(GUI)) };
            bool gui = GetGUIThreadInfo(tid, ref g);
            if (gui && g.caret != IntPtr.Zero && g.rc.b > g.rc.t)
            {
                var p = new PT { x = g.rc.l, y = g.rc.t };
                ClientToScreen(g.caret, ref p);
                a.Caret = new Rectangle(p.x, p.y, 2, g.rc.b - g.rc.t);
            }
            if (a.Caret.IsEmpty)
            {
                try
                {
                    var iid = new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
                    Accessibility.IAccessible acc;
                    IntPtr h = gui && g.focus != IntPtr.Zero ? g.focus : fg;
                    if (AccessibleObjectFromWindow(h, 0xFFFFFFF8, ref iid, out acc) == 0 && acc != null)
                    {
                        int l, t, w, ht; acc.accLocation(out l, out t, out w, out ht, 0);
                        if (ht > 0 && ht < 300 && (l != 0 || t != 0)) a.Caret = new Rectangle(l, t, Math.Max(w, 1), ht);
                    }
                }
                catch { }
            }
            try
            {
                var e = Uia.GetFocusedElement();
                a.Password = true.Equals(Prop(e, 30019));
                if (Editable(e)) a.Box = Bounds(e);
                var tp = e.GetCurrentPattern(10024) as IUITextPattern2;
                if (tp != null)
                {
                    int act; var r = tp.GetCaretRange(out act);
                    var before = r.Clone();
                    if (before.MoveEndpointByUnit(0, 0, -1) != 0)
                    {
                        string s = before.GetText(2);
                        a.NeedSpace = !string.IsNullOrEmpty(s) && !char.IsWhiteSpace(s[0]) && "([{\"'\u201C\u2018/\uFFFC\u200B".IndexOf(s[0]) < 0;
                    }
                    if (a.Caret.IsEmpty)
                    {
                        var d = r.GetBoundingRectangles();
                        if (d == null || d.Length < 4) { r.ExpandToEnclosingUnit(0); d = r.GetBoundingRectangles(); }
                        if (d != null && d.Length >= 4 && d[3] > 0) a.Caret = new Rectangle((int)d[0], (int)d[1], Math.Max(1, (int)d[2]), (int)d[3]);
                    }
                }
            }
            catch { }
            return a;
        }

        // A picture of one window only, never the whole screen.
        public static byte[] Picture(IntPtr window)
        {
            RECT r;
            if (DwmGetWindowAttribute(window, 9, out r, Marshal.SizeOf(typeof(RECT))) != 0 || r.r <= r.l) GetWindowRect(window, out r);
            var b = Rectangle.Intersect(r.R, System.Windows.Forms.SystemInformation.VirtualScreen);
            if (b.Width < 40 || b.Height < 40) return null;
            using (var full = new Bitmap(b.Width, b.Height, PixelFormat.Format24bppRgb))
            {
                using (var g = Graphics.FromImage(full)) g.CopyFromScreen(b.Location, Point.Empty, b.Size);
                double k = Math.Min(1, 1600.0 / Math.Max(b.Width, b.Height));
                using (var small = new Bitmap((int)(b.Width * k), (int)(b.Height * k), PixelFormat.Format24bppRgb))
                {
                    using (var g = Graphics.FromImage(small))
                    {
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.DrawImage(full, 0, 0, small.Width, small.Height);
                    }
                    var ms = new MemoryStream();
                    var q = new EncoderParameters(1); q.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, 82L);
                    foreach (var c in ImageCodecInfo.GetImageEncoders())
                        if (c.MimeType == "image/jpeg") { small.Save(ms, c, q); break; }
                    return ms.ToArray();
                }
            }
        }
    }
}
