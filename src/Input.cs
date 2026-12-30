using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace Dictator
{
    // Pretend key presses and the clipboard. Everything here runs on the main thread.
    public static class Input
    {
        [StructLayout(LayoutKind.Sequential)] struct MOUSEINPUT { public int dx, dy, data, flags, time; public IntPtr extra; }
        [StructLayout(LayoutKind.Sequential)] struct KEYBDINPUT { public short vk, scan; public int flags, time; public IntPtr extra; }
        [StructLayout(LayoutKind.Explicit)] struct UNION { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
        [StructLayout(LayoutKind.Sequential)] struct INPUT { public int type; public UNION u; }

        [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, INPUT[] i, int size);
        [DllImport("user32.dll")] static extern int MapVirtualKey(int vk, int type);
        [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
        [DllImport("user32.dll")] static extern uint GetClipboardSequenceNumber();
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
        [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int c);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
        [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool on);
        [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);

        public static readonly IntPtr Tag = (IntPtr)0x44494354;  // marks our own key presses

        const int LEFT = 0x25, RIGHT = 0x27, SHIFT = 0x10, CTRL = 0x11, BACK = 0x08;

        static INPUT Key(int vk, bool up)
        {
            bool ext = vk == LEFT || vk == RIGHT;
            var i = new INPUT { type = 1 };
            i.u.ki = new KEYBDINPUT { vk = (short)vk, scan = (short)MapVirtualKey(vk, 0), flags = (ext ? 1 : 0) | (up ? 2 : 0), extra = Tag };
            return i;
        }
        static void Send(List<INPUT> l) { if (l.Count > 0) SendInput((uint)l.Count, l.ToArray(), Marshal.SizeOf(typeof(INPUT))); }

        static void Combo(params int[] vks)
        {
            var l = new List<INPUT>();
            foreach (int v in vks) l.Add(Key(v, false));
            for (int i = vks.Length - 1; i >= 0; i--) l.Add(Key(vks[i], true));
            Send(l);
        }

        public static void Dummy() { Combo(0xE8); }   // an unassigned key

        static readonly int[] mods = { 0xA0, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0x5B, 0x5C };
        public static bool ModifierHeld()
        {
            foreach (int m in mods) if ((GetAsyncKeyState(m) & 0x8000) != 0) return true;
            return false;
        }

        public static void TypeLetters(string s)
        {
            var l = new List<INPUT>();
            foreach (char c in s)
            {
                var a = new INPUT { type = 1 }; a.u.ki = new KEYBDINPUT { scan = (short)c, flags = 4, extra = Tag };
                var b = a; b.u.ki.flags = 6;
                l.Add(a); l.Add(b);
            }
            Send(l);
        }

        public static void Click()
        {
            var a = new INPUT { type = 0 }; a.u.mi = new MOUSEINPUT { flags = 2, extra = Tag };
            var b = new INPUT { type = 0 }; b.u.mi = new MOUSEINPUT { flags = 4, extra = Tag };
            Send(new List<INPUT> { a, b });
        }

        public static async Task ModifiersUp()
        {
            for (int t = 0; t < 60; t++)
            {
                if (!ModifierHeld()) return;
                await Task.Delay(25);
            }
            var l = new List<INPUT>();
            foreach (int m in mods) if ((GetAsyncKeyState(m) & 0x8000) != 0) l.Add(Key(m, true));
            Send(l);
        }

        public static async Task<bool> BringBack(IntPtr h)
        {
            if (h == IntPtr.Zero || !IsWindow(h)) return false;
            if (GetForegroundWindow() == h) return true;
            if (IsIconic(h)) ShowWindow(h, 9);
            uint me = GetCurrentThreadId(), fg = GetWindowThreadProcessId(GetForegroundWindow(), IntPtr.Zero);
            Dummy();
            AttachThreadInput(me, fg, true);
            SetForegroundWindow(h);
            AttachThreadInput(me, fg, false);
            for (int i = 0; i < 20; i++)
            {
                if (GetForegroundWindow() == h) { await Task.Delay(120); return true; }
                await Task.Delay(25);
            }
            return false;
        }

        public static string ClassOf(IntPtr h) { var s = new StringBuilder(128); GetClassName(h, s, 128); return s.ToString(); }

        public static bool IsTerminal(IntPtr h)
        {
            string c = ClassOf(h);
            return c == "ConsoleWindowClass" || c == "CASCADIA_HOSTING_WINDOW_CLASS" || c == "mintty" || c == "PuTTY";
        }

        // ---- clipboard: what was there before is put back afterwards ----

        static DataObject Backup()
        {
            var keep = new DataObject(); bool any = false;
            try
            {
                var d = Clipboard.GetDataObject();
                if (d == null) return null;
                foreach (string f in new[] { DataFormats.UnicodeText, DataFormats.Html, DataFormats.Rtf, DataFormats.FileDrop, DataFormats.Bitmap })
                {
                    try
                    {
                        if (!d.GetDataPresent(f)) continue;
                        object o = d.GetData(f);
                        if (o != null) { keep.SetData(f, o); any = true; }
                    }
                    catch { }
                }
            }
            catch { }
            return any ? keep : null;
        }

        static void Restore(DataObject old)
        {
            try { if (old == null) Clipboard.Clear(); else Clipboard.SetDataObject(old, true, 10, 30); } catch { }
        }

        public static bool SetText(string s, bool hidden)
        {
            try
            {
                var d = new DataObject();
                d.SetData(DataFormats.UnicodeText, s);
                if (hidden)
                {
                    // keeps it out of the Win+V history and cloud clipboard
                    d.SetData("ExcludeClipboardContentFromMonitorProcessing", new MemoryStream(new byte[4]));
                    d.SetData("CanIncludeInClipboardHistory", new MemoryStream(new byte[4]));
                    d.SetData("CanUploadToCloudClipboard", new MemoryStream(new byte[4]));
                }
                Clipboard.SetDataObject(d, true, 10, 30);
                return true;
            }
            catch { return false; }
        }

        static async Task<string> CopySelection(int patience)
        {
            uint before = GetClipboardSequenceNumber();
            Combo(CTRL, 0x43);
            for (int i = 0; i < 24 + patience / 25; i++)
            {
                await Task.Delay(25);
                if (GetClipboardSequenceNumber() == before) continue;
                await Task.Delay(30);
                for (int t = 0; t < 5; t++)
                {
                    try { return Clipboard.ContainsText() ? Clipboard.GetText() : ""; }
                    catch { }
                    await Task.Delay(30);
                }
                return "";
            }
            return "";
        }

        static async Task PasteText(string s)
        {
            if (!SetText(s, true)) throw new GeminiException("Another program is using the clipboard. Try again.");
            await Task.Delay(40);
            Combo(CTRL, 0x56);
        }

        public static async Task<bool> Insert(IntPtr window, string text)
        {
            if (!await BringBack(window)) return false;
            await ModifiersUp();
            var old = Backup();
            await PasteText(text);
            await Task.Delay(450);      // slow apps read the clipboard late
            Restore(old);
            return true;
        }

        // Asks the program for the selected text by copying it. The clipboard is put back.
        public static async Task<string> Peek()
        {
            for (int i = 0; i < 16 && ModifierHeld(); i++) await Task.Delay(25);
            if (ModifierHeld()) return "";
            var old = Backup();
            uint before = GetClipboardSequenceNumber();
            string s = await CopySelection(-300);
            if (GetClipboardSequenceNumber() == before) return "";
            Restore(old);
            // some editors copy the whole line when nothing is selected
            string t = s.TrimEnd('\r', '\n');
            return t.Length < s.Length && t.IndexOf('\n') < 0 ? "" : s;
        }

        // Puts new text over the selected text, after checking that it is still the same selection.
        public static async Task<bool> ReplaceSelected(IntPtr window, string was, string text)
        {
            if (!await BringBack(window)) return false;
            await ModifiersUp();
            var old = Backup();
            try
            {
                if (Squash(await CopySelection(400)) != Squash(was)) return false;
                await PasteText(text);
                await Task.Delay(450);
                return true;
            }
            finally { Restore(old); }
        }

        static string Squash(string s)
        {
            var b = new StringBuilder();
            foreach (char c in s ?? "") if (!char.IsWhiteSpace(c) && c != '\u200B' && c != '\uFEFF') b.Append(c);
            return b.ToString();
        }

        static int Steps(string s) { return new StringInfo(s.Replace("\r\n", "\n")).LengthInTextElements; }

        static async Task Repeat(int vk, int n, bool shift)
        {
            while (n > 0)
            {
                int c = Math.Min(n, 100);
                var l = new List<INPUT>();
                if (shift) l.Add(Key(SHIFT, false));
                for (int i = 0; i < c; i++) { l.Add(Key(vk, false)); l.Add(Key(vk, true)); }
                if (shift) l.Add(Key(SHIFT, true));
                Send(l);
                n -= c;
                await Task.Delay(n > 0 ? 25 : 60);
            }
        }

        // Swaps the text we typed before for a new version. It first selects the old text and
        // checks that it really is that text, so nothing else can be overwritten.
        public static async Task<bool> Replace(IntPtr window, string oldText, string newText)
        {
            // only touch the part that is different, from the start of the first changed word
            int cut = 0, n = Math.Min(oldText.Length, newText.Length);
            for (int i = 0; i < n && oldText[i] == newText[i]; i++) if (oldText[i] == ' ' || oldText[i] == '\n') cut = i + 1;
            if (oldText == newText) return true;
            if (newText.Length > oldText.Length && newText.StartsWith(oldText, StringComparison.Ordinal))
                return await Insert(window, newText.Substring(oldText.Length));
            if (cut >= newText.Length) cut = 0;
            oldText = oldText.Substring(cut); newText = newText.Substring(cut);
            if (oldText.Trim().Length == 0) return await Insert(window, newText);

            if (!await BringBack(window)) return false;
            await ModifiersUp();
            var old = Backup();
            try
            {
                if (IsTerminal(window))
                {
                    await Repeat(BACK, Steps(oldText), false);
                }
                else
                {
                    string want = Squash(oldText);
                    int steps = Steps(oldText);
                    bool ok = false;
                    {
                        // Programs count emoji and line breaks differently, so look at what
                        // got selected and stretch or shrink it until it matches.
                        await Repeat(LEFT, steps, true);
                        int net = steps;
                        for (int t = 0; t < 5; t++)
                        {
                            string raw = await CopySelection(Math.Min(8000, steps * 6)), got = Squash(raw);
                            if (got == want)
                            {
                                int lead = Steps(raw) - Steps(raw.TrimStart());
                                if (lead > 0) await Repeat(RIGHT, lead, true);   // keep the space before it
                                ok = true; break;
                            }
                            if (got.Length == 0) break;
                            int fix;
                            if (want.EndsWith(got, StringComparison.Ordinal))
                                fix = Steps(want.Substring(0, want.Length - got.Length));
                            else if (got.EndsWith(want, StringComparison.Ordinal))
                                fix = -Steps(got.Substring(0, got.Length - want.Length));
                            else break;
                            await Repeat(fix > 0 ? LEFT : RIGHT, Math.Abs(fix), true);
                            net += fix;
                        }
                        if (!ok) await Repeat(RIGHT, net, true);   // put the cursor back where it was
                    }
                    if (!ok) return false;
                }
                if (newText.Length == 0) { if (!IsTerminal(window)) Combo(BACK); await Task.Delay(60); return true; }
                await PasteText(newText);
                await Task.Delay(450);
                return true;
            }
            finally { Restore(old); }
        }
    }
}
