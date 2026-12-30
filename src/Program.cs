using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Media;
using System.Net;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Threading;
using System.Threading.Tasks;
using System.Windows.Forms;

[assembly: AssemblyTitle("Dictator")]
[assembly: AssemblyProduct("Dictator")]
[assembly: AssemblyDescription("Talk instead of typing, anywhere in Windows")]
[assembly: System.Runtime.Versioning.TargetFramework(".NETFramework,Version=v4.7.2")]

namespace Dictator
{
    static class Program
    {
        [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
        [DllImport("user32.dll")] static extern bool SetProcessDPIAware();

        // Errors only. What you say or type is never written here.
        public static void Log(Exception e)
        {
            try
            {
                Directory.CreateDirectory(Settings.Folder);
                string f = Path.Combine(Settings.Folder, "errors.txt");
                if (File.Exists(f) && new FileInfo(f).Length > 200000) File.Delete(f);
                File.AppendAllText(f, DateTime.Now + "  " + e.GetType().Name + "  " + e.Message + "\r\n" + e.StackTrace + "\r\n\r\n");
            }
            catch { }
        }

        [STAThread]
        static void Main(string[] args)
        {
            bool first, updated = Array.IndexOf(args, "--updated") >= 0, back = Array.IndexOf(args, "--back") >= 0;
            using (var one = new Mutex(true, "Dictator.OnlyOne", out first))
            {
                var show = new EventWaitHandle(false, EventResetMode.AutoReset, "Dictator.ShowSettings");
                if (!first && (updated || back)) { try { first = one.WaitOne(15000); } catch (AbandonedMutexException) { first = true; } }
                if (!first) { show.Set(); return; }
                try { if (!SetProcessDpiAwarenessContext((IntPtr)(-4))) SetProcessDPIAware(); } catch { try { SetProcessDPIAware(); } catch { } }
                ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                ServicePointManager.Expect100Continue = false;
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException);
                Application.ThreadException += (o, e) => Log(e.Exception);
                Settings.Load();
                Application.Run(new App(show, updated));
                one.ReleaseMutex();
            }
            Updater.Swap();     // does nothing unless a new version is waiting
        }
    }

    class App : ApplicationContext
    {
        const string SuggestName = "Suggest reply";
        enum State { Idle, Pending, Talking, Explaining, Working, Tones, Message, Placing }

        // The text we put in a box, and its versions.
        class Session
        {
            public IntPtr Window;
            public string Original, Current;
            public string Active;       // tone name, or null for the words as said
            public string ReplyTo;      // the selected message this answers
            public bool Picked;         // text you selected yourself
            public bool Untouched;      // it is still selected, nothing swapped yet
            public string Lead = "", Trail = "";    // spaces around the selected words
            public string Wrap(string t) { return Lead + t + Trail; }
            public bool Suggested;      // a reply worked out from the conversation
            public bool Composed;       // written by Gemini, not dictated
            public string BaseTone;
            public byte[] Picture;
            public Dictionary<string, string> Versions = new Dictionary<string, string>();
        }

        class Start { public string Selected = ""; public bool CanType = true; public Typist Half; public IntPtr Window; public Anchor Where; public Point Mouse; public byte[] Picture; }

        readonly Hooks hooks = new Hooks();
        readonly Recorder rec = new Recorder();
        readonly Bar bar = new Bar();
        readonly NotifyIcon tray = new NotifyIcon();
        readonly Control ui = new Control();
        readonly System.Windows.Forms.Timer hold = new System.Windows.Forms.Timer { Interval = 350 };
        readonly System.Windows.Forms.Timer hide = new System.Windows.Forms.Timer { Interval = 5000 };
        SettingsForm settings;

        State state = State.Idle;
        Session session;
        Live live;                  // words arriving while you talk
        Typist typist;              // puts them in your box
        readonly Stopwatch talked = new Stopwatch();
        string lastDraft = "", steady = ""; int seen = -1; bool looking; double lookedAt;
        Task<Start> starting;
        bool adding;                // this dictation continues the last one
        DateTime downAt;
        CancellationTokenSource cancel;
        int job;                    // goes up each time, so late answers are ignored
        string lastText = "";
        Func<Task> again;           // what "Try again" does

        public App(EventWaitHandle show, bool updated)
        {
            var h = ui.Handle; h = bar.Handle;
            bar.Level = () => rec.Level;
            hold.Tick += (s, e) => { hold.Stop(); if (state == State.Pending) { state = State.Explaining; ShowListening(); } };
            bar.Seconds = () => talked.Elapsed.TotalSeconds;
            bar.Tick = EachFrame;
            rec.Heard = (b, peak) => { var l = live; if (l != null) l.Push(b, peak); };
            hide.Tick += (s, e) => { hide.Stop(); if (state == State.Message) Close(); };

            hooks.Down += () => Ui(ButtonDown);
            hooks.Up += () => Ui(ButtonUp);
            hooks.Typed += () => { Touch(); if (state == State.Tones || state == State.Message || state == State.Placing) Ui(() => { if (state == State.Tones || state == State.Message || state == State.Placing) Close(); }); };
            hooks.Clicked += (x, y) => { if (!bar.Holds(x, y)) Touch(); if (state == State.Placing) Ui(() => { if (state == State.Placing && !bar.Holds(x, y)) PlaceReply(); }); if (state == State.Tones || state == State.Message) Ui(() => { if ((state == State.Tones || state == State.Message) && !bar.Holds(x, y)) Close(); }); };
            hooks.Start();
            Focus.Warm();
            UseKeys();

            tray.Icon = Icon.ExtractAssociatedIcon(Assembly.GetExecutingAssembly().Location);
            tray.Text = "Dictator " + Updater.Current.ToString(3);
            tray.Visible = true;
            tray.MouseClick += (s, e) => { if (e.Button == MouseButtons.Left) OpenSettings(); };
            var menu = new ContextMenuStrip();
            menu.Items.Add("Settings", null, (s, e) => OpenSettings());
            menu.Items.Add("Copy last text", null, (s, e) => { if (lastText.Length > 0) Input.SetText(lastText, false); });
            var look = new ToolStripMenuItem("Look at my conversation");
            look.Click += (s, e) => { Settings.Data.LookAtConversation = !Settings.Data.LookAtConversation; Settings.Save(); if (settings != null) settings.Reload(); };
            menu.Items.Add(look);
            menu.Items.Add("Check for updates", null, (s, e) => CheckUpdate(true));
            menu.Items.Add(new ToolStripSeparator());
            menu.Items.Add("Close Dictator", null, (s, e) => { Updater.Forget(); Quit(); });
            menu.Opening += (s, e) => look.Checked = Settings.Data.LookAtConversation;
            tray.ContextMenuStrip = menu;

            Ui(() =>        // the message loop is running, so this version works
            {
                if (updated) { Updater.SayReady(); tray.ShowBalloonTip(5000, "Dictator was updated", "You now have version " + Updater.Current.ToString(3) + ".", ToolTipIcon.Info); }
                Updater.CleanUp();
            });
            updates.Tick += (s, e) =>
            {
                if (Updater.Waiting && state == State.Idle && settings == null && (DateTime.UtcNow - lastUse).TotalSeconds > 20) { Quit(); return; }
                if (Settings.Data.AutoUpdate && !Updater.Waiting && (DateTime.UtcNow - lastCheck).TotalMinutes > 180) CheckUpdate(false);
            };
            updates.Start();
            ThreadPool.RegisterWaitForSingleObject(show, (s, t) => Ui(OpenSettings), null, -1, false);
            if (Settings.FirstRun || Settings.Secret.Length == 0) Ui(OpenSettings);
        }

        readonly System.Windows.Forms.Timer updates = new System.Windows.Forms.Timer { Interval = 5000 };
        DateTime lastCheck = DateTime.MinValue, lastUse = DateTime.MinValue;

        void Quit() { tray.Visible = false; hooks.Stop(); ExitThread(); }

        // Finds and downloads a new version. It goes in while you are not dictating.
        async void CheckUpdate(bool asked)
        {
            lastCheck = DateTime.UtcNow;
            string r = await Updater.Check(asked);
            if (asked) tray.ShowBalloonTip(5000, "Dictator", r, ToolTipIcon.Info);
        }

        void Ui(Action a) { try { ui.BeginInvoke(a); } catch { } }

        void UseKeys() { hooks.SetKeys(Hotkey.Parse(Settings.Data.Button1), Hotkey.Parse(Settings.Data.Button2)); }

        void OpenSettings()
        {
            if (settings == null)
            {
                settings = new SettingsForm(hooks);
                settings.FormClosed += (s, e) => { settings = null; UseKeys(); };
                settings.Saved += UseKeys;
                settings.Show();
            }
            settings.Activate();
        }

        void Touch() { var t = typist; if (t != null) t.Touched = true; }

        // Runs on every screen refresh while you talk.
        void EachFrame()
        {
            if (state != State.Pending && state != State.Talking && state != State.Explaining) return;
            if (talked.Elapsed.TotalSeconds > 570) { Finish(); return; }     // Google's live limit is ten minutes
            var l = live;
            if (l == null || l.Failed) { bar.Words("", 0, "Listening. The words come when you stop"); return; }
            if (l.Version != seen)
            {
                seen = l.Version;
                string done, draft; l.Read(out done, out draft);
                steady = Steady(lastDraft, draft); lastDraft = draft;
                string flat = done.Replace('\n', ' ');
                string solid = Live.Join(flat, steady), all = Live.Join(flat, draft);
                if (!all.StartsWith(solid)) solid = flat;
                // only the last part fits in the bar
                int from = 0;
                if (all.Length > 260) { from = (all.Length - 200) / 60 * 60; while (from > 0 && all[from - 1] != ' ') from--; }
                bar.Words(all.Substring(from), Math.Max(0, solid.Length - from), "");
                if (typist != null)
                {
                    typist.Aim(solid);
                    // A sentence just settled and differs from the draft in the box: correct it now.
                    if (draft.Length == 0 && typist.Changed && state == State.Talking && !typist.Busy
                        && Focus.GetForegroundWindow() == typist.Window && !Input.ModifierHeld()) typist.Mend(flat);
                }
            }
            else if (seen <= 0) bar.Words("", 0, "Listening");
            if (typist != null && state == State.Talking) typist.Step(false);

            // follow the text as it grows
            double now = talked.Elapsed.TotalSeconds;
            if (typist != null && state == State.Talking && !looking && now - lookedAt > 0.35) FollowText();
        }

        async void FollowText()
        {
            looking = true; lookedAt = talked.Elapsed.TotalSeconds;
            try { var a = await Focus.Find(); if (state == State.Talking && typist != null && Focus.GetForegroundWindow() == typist.Window) bar.Follow(a); }
            finally { looking = false; }
        }

        // The words two drafts in a row agree on, except the newest one.
        static string Steady(string before, string now)
        {
            int n = Math.Min(before.Length, now.Length), i = 0;
            while (i < n && before[i] == now[i]) i++;
            int cut = i >= now.Length ? i - 1 : i;
            while (cut > 0 && now[cut] != ' ') cut--;
            return cut <= 0 ? "" : now.Substring(0, cut);
        }

        void StartLive()
        {
            lastDraft = steady = ""; seen = -1; lookedAt = 0; typist = null; live = null;
            if (!Live.Available) return;
            live = new Live();
            live.Start(Settings.Secret, Settings.Shared, Settings.Data.Words);
        }

        async Task DropLive(bool erase)
        {
            var l = live; live = null; if (l != null) l.Abort();
            var t = typist; typist = null;
            if (!erase || t == null) return;
            if (t.Mending != null) await t.Mending;
            if (t.Typed.Length > 0 && !t.Touched && !t.Broken && Focus.GetForegroundWindow() == t.Window) await t.Mend("");
        }

        // ---------- the button ----------

        void ButtonDown()
        {
            if (state == State.Talking) { Finish(); return; }
            if (state != State.Idle && state != State.Tones && state != State.Message && state != State.Placing) return;
            if (Settings.Secret.Length == 0) { OpenSettings(); return; }

            adding = state == State.Tones && session != null && !session.Composed && !session.Picked && Focus.GetForegroundWindow() == session.Window;
            hide.Stop();
            lastUse = downAt = DateTime.UtcNow;
            NewJob();
            StartLive();
            try { rec.Start(Settings.Data.Microphone); }
            catch (Exception e) { DropLive(false); bar.Place(new Anchor(), Cursor.Position); Say(e.Message, null); return; }
            state = State.Pending; talked.Restart();
            hold.Stop(); hold.Start();
            starting = Prepare(adding, false);
            ShowWhenPlaced(job);
        }

        // "Dictate instead" on selected text: your words replace the selection.
        void DictateOver()
        {
            NewJob(); hide.Stop(); adding = false; lastUse = downAt = DateTime.UtcNow;
            StartLive();
            try { rec.Start(Settings.Data.Microphone); }
            catch (Exception e) { DropLive(false); Say(e.Message, null); return; }
            state = State.Talking; talked.Restart();
            starting = Prepare(false, true);
            ShowWhenPlaced(job);
        }

        void ButtonUp()
        {
            hold.Stop();
            if (state == State.Pending) { state = State.Talking; if (!TakeSelected()) ShowListening(); }
            else if (state == State.Explaining) Finish();
        }

        async void ShowWhenPlaced(int mine)
        {
            var at = await starting;
            if (mine != job) return;
            if (at.Selected.Length == 0) Beep(true);
            if (state == State.Talking && TakeSelected()) return;
            if ((state == State.Pending || state == State.Talking || state == State.Explaining)) ShowListening();
        }

        // Text was selected when you pressed: offer tones for it instead of listening.
        bool TakeSelected()
        {
            if (!starting.IsCompleted || starting.Result.Selected.Length == 0) return false;
            var at = starting.Result;
            rec.Stop(); DropLive(false); NewJob();
            string all = at.Selected, core = all.Trim();
            if (core.Length > 12000) { Say("That is a lot of text. Select a smaller part.", null); return true; }
            int from = all.IndexOf(core, StringComparison.Ordinal);
            session = new Session
            {
                Window = at.Window, Original = core, Picked = true, Untouched = true, Picture = null,
                Lead = all.Substring(0, from), Trail = all.Substring(from + core.Length), Current = all
            };
            adding = false;
            ShowTones(false);
            return true;
        }

        // Puts the cursor in the box under the mouse and notes where everything is.
        async Task<Start> Prepare(bool continuing, bool ignoreSelected)
        {
            var s = new Start { Mouse = Cursor.Position };
            try
            {
                bool front = Focus.MouseInFront();
                if (!ignoreSelected && front)       // look before any click, because a click would unselect it
                {
                    string sel = await Focus.Selected();
                    if (sel == null) sel = Focus.CopyIsSafe() ? await Input.Peek() : "";
                    if (sel.Trim().Length > 1) s.Selected = sel;
                }
                if (s.Selected.Length > 0) { adding = false; continuing = true; }
                if (!continuing && !ignoreSelected && Settings.Data.ClickIntoBox && await Focus.ShouldClickHere())
                {
                    Input.Click();
                    await Task.Delay(120);
                }
                s.Window = Focus.GetForegroundWindow();
                s.Where = await Focus.Find();
                if (Settings.Data.LookAtConversation && !s.Where.Password)
                    s.Picture = await Task.Run(() => { try { return Focus.Picture(s.Window); } catch { return null; } });
            }
            catch { }
            if (s.Where == null) s.Where = new Anchor();
            if (s.Selected.Length > 0 || ignoreSelected) s.Where.NeedSpace = false;
            bar.Place(s.Where, s.Mouse);
            return s;
        }

        void ShowListening()
        {
            if (!starting.IsCompleted) return;
            if (state == State.Explaining)
            {
                bar.Listen("Say what you want to write, then let go", new Chip[0]);
                return;
            }
            if (state == State.Talking && typist == null && Settings.Data.TypeLive && live != null)
            {
                var at = starting.Result;
                typist = new Typist(at.Window, adding ? (session != null && session.Current.EndsWith("\n") ? "" : " ") : at.Where.NeedSpace ? " " : "");
            }
            var c = new List<Chip>();
            if (Settings.Data.LookAtConversation) c.Add(new Chip { Text = "Suggest reply", Do = Suggest });
            c.Add(new Chip { Text = "Done", Strong = true, Do = Finish });
            c.Add(new Chip { Close = true, Do = Stop });
            bar.Listen("", c);
        }

        void NewJob()
        {
            job++;
            if (cancel != null) cancel.Cancel();
            cancel = new CancellationTokenSource();
        }

        void Close() { lastUse = DateTime.UtcNow; DropLive(false); NewJob(); hide.Stop(); state = State.Idle; session = null; again = null; bar.Dismiss(); }

        void Stop()     // the X while listening
        {
            if (state == State.Pending || state == State.Talking || state == State.Explaining) { hold.Stop(); rec.Stop(); DropLive(true); }
            Close();
        }

        // ---------- turning speech into text ----------

        async void Finish()
        {
            if (state != State.Talking && state != State.Explaining && state != State.Pending) return;
            bool explain = state == State.Explaining;
            bool twice = !explain && (DateTime.UtcNow - downAt).TotalMilliseconds < 600;
            hold.Stop();
            state = State.Working;
            int mine = job;
            short[] sound = rec.Stop();
            Beep(false);
            var at = await starting;
            if (mine != job) return;

            if (twice)
            {
                DropLive(true);
                // two quick presses: suggest a reply
                if (Settings.Data.LookAtConversation) RunSuggest(at, null); else Close();
                return;
            }
            if (rec.Peak < 150) { DropLive(true); Say("I didn't hear anything. Check your microphone in Settings.", null); return; }

            // The live words are nearly all here already, so this is quick.
            var l = live; var typing = typist; string heard = null;
            if (l != null)
            {
                bar.Display(explain ? "Writing it for you" : "Finishing", true, new[] { new Chip { Close = true, Do = Close } });
                heard = await l.Finish();
                if (typing != null && typing.Mending != null) await typing.Mending;
                live = null; typist = null;
                if (mine != job) return;
            }
            if (heard != null && !explain)
            {
                await Try(() => PutLive(at, heard, typing));
                return;
            }
            if (heard == null && typing != null && typing.Typed.Length > 0) at.Half = typing;    // live broke off: swap in the full version

            byte[] flac = await Task.Run(() => Flac.Encode(sound, Recorder.Rate));
            if (mine != job) return;
            Func<Task> work = async () =>
            {
                Working(explain ? "Writing it for you" : "Writing it down");
                int me = job; var tone = Settings.DefaultTone;
                string text = explain ? await Gemini.Compose(flac, heard, tone, at.Picture, cancel.Token) : await Gemini.Dictate(flac, cancel.Token);
                if (me != job) return;
                if (text.Length == 0) { Say("I didn't hear any words.", null); return; }
                if (explain) await PutNew(at, text, tone, at.Picture);
                else await PutDictated(at, text);
            };
            await Try(work);
        }

        void Working(string what)
        {
            state = State.Working;
            bar.Display(what, true, new[] { new Chip { Close = true, Do = Close } });
        }

        // Problems with a message written for the user pass through GeminiException.
        async Task Try(Func<Task> work)
        {
            int mine = job;
            again = work;
            try { await work(); }
            catch (OperationCanceledException) { }
            catch (GeminiException e) { if (mine == job) Say(e.Message, e.BadKey ? "Settings" : "Try again"); }
            catch (Exception e) { Program.Log(e); if (mine == job) Say("Something went wrong. Your last text is under Copy last text in the tray menu.", "Try again"); }
        }

        // The words are already in the box. Make sure they are all right, then offer the tones.
        async Task PutLive(Start at, string text, Typist typing)
        {
            int mine = job;
            text = text.Replace("\r", "").Replace("\n", "\r\n");
            if (typing == null) { await PutDictated(at, text); if (mine == job) Proofread(session); return; }
            state = State.Working;
            lastText = text;
            typing.Aim(text);
            if (!await Input.BringBack(typing.Window)) { NoPlace(); return; }
            await Input.ModifiersUp();
            await typing.Settle();
            if (mine != job) return;
            if (typing.Typed != typing.Target)
            {
                Input.SetText(text, false);
                Say(typing.Touched ? "You moved the cursor, so I stopped typing. The full text is copied."
                    : "This box changed what I typed. The correct text is copied, so you can paste it.", null);
                return;
            }
            string typed = typing.Typed;
            if (adding && session != null)
            {
                string sep = session.Current.EndsWith("\n") ? "" : " ";
                bool same = session.Current == session.Original;
                session.Original += sep + text; session.Current += sep + typed;
                session.Versions.Clear();
                if (!same) session.Active = "";
                text = same ? session.Original : session.Current;
            }
            else session = new Session { Window = typing.Window, Original = text, Current = typed, Picture = at.Picture };
            var s = session;
            if (typing.Touched) s.Current = typed;
            if (s.Current != text && text.Contains("\n"))      // line breaks are pasted, because Enter could send your message
            {
                if (await Input.Replace(s.Window, s.Current, text)) s.Current = text;
                if (mine != job) return;
            }
            await ShowTones(true);
            if (mine == job) Proofread(s);
        }

        // A last look at the whole text while you are already free to go on.
        async void Proofread(Session s)
        {
            if (s == null || s.Active != null || s.Original.Split(' ').Length < 5) return;
            int mine = job; string was = s.Original;
            try
            {
                var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel.Token); limit.CancelAfter(7000);
                string better = await Gemini.Proofread(was, limit.Token);
                if (better == null || mine != job || state != State.Tones || session != s || s.Current != was) return;
                state = State.Working;
                bool ok = await Input.Replace(s.Window, s.Current, better);
                if (ok) { s.Original = s.Current = lastText = better; s.Versions.Clear(); }
                if (mine == job) await ShowTones(ok);
            }
            catch { }       // the text is already there, so nothing is lost
        }

        async Task PutDictated(Start at, string text)
        {
            if (at.Half != null)
            {
                var h = at.Half; at.Half = null;
                if (!h.Touched && !h.Broken && await Input.Replace(h.Window, h.Typed, text))
                {
                    lastText = text;
                    session = new Session { Window = h.Window, Original = text, Current = text, Picture = at.Picture };
                    await ShowTones(true); return;
                }
            }
            if (adding && session != null)
            {
                string sep = session.Current.EndsWith("\n") ? "" : " ";
                lastText = session.Current + sep + text;
                if (!await Input.Insert(session.Window, sep + text)) { NoPlace(); return; }
                bool same = session.Current == session.Original;
                session.Original += sep + text; session.Current += sep + text;
                session.Versions.Clear();
                if (!same) session.Active = "";      // part old tone, part plain
            }
            else
            {
                lastText = text;
                session = new Session { Window = at.Window, Original = text, Current = text, Picture = at.Picture };
                if (!await Input.Insert(at.Window, (at.Where.NeedSpace ? " " : "") + text)) { NoPlace(); return; }
            }
            await ShowTones(true);
        }

        async Task PutNew(Start at, string text, Tone tone, byte[] picture, bool suggested = false)
        {
            lastText = text;
            session = new Session { Window = at.Window, Original = text, Current = text, Picture = picture, Composed = true, Suggested = suggested, BaseTone = tone.Name, Active = tone.Name };
            if (!await Input.Insert(at.Window, (at.Where.NeedSpace ? " " : "") + text)) { NoPlace(); return; }
            await ShowTones(true);
        }

        void NoPlace()
        {
            Input.SetText(lastText, false);
            Say("That window is gone, so I copied the text. Press Ctrl + V where you want it.", null);
        }

        // ---------- tones ----------

        async Task ShowTones(bool move)
        {
            int mine = job;
            if (move)
            {
                var a = await Focus.Find();
                if (mine != job) return;
                if (!a.Caret.IsEmpty || !a.Box.IsEmpty) bar.Place(a, Cursor.Position);
            }
            state = State.Tones;
            var c = new List<Chip>();
            if (!session.Composed) c.Add(new Chip { Text = session.Picked ? "As it was" : "As I said it", Active = session.Active == null, Do = () => Change(null) });
            foreach (var t in Settings.Tones)
            {
                var tone = t;
                c.Add(new Chip { Text = t.Name, Active = session.Active == t.Name, Do = () => Change(tone) });
            }
            if (session.Picked && session.Untouched)
            {
                string message = session.Original;
                c.Add(new Chip { Text = SuggestName, Do = () => { if (state == State.Tones) AnswerSelected(message, null); } });
                c.Add(new Chip { Text = "Dictate instead", Do = DictateOver });
            }
            if (session.Suggested) c.Add(new Chip { Text = "Another idea", Do = SuggestAgain });
            else if (!session.Composed && session.Picture != null)
                c.Add(new Chip { Text = SuggestName, Active = session.Active == SuggestName, Do = SuggestAgain });
            c.Add(new Chip { Close = true, Do = Close });
            bar.Display("", false, c);
        }

        async void Change(Tone tone)
        {
            if (state != State.Tones) return;
            string name = tone == null ? null : tone.Name;
            if (session.Active == name) return;
            NewJob();
            await Try(async () =>
            {
                int mine = job; var s = session; string next;
                if (tone == null || s.Composed && name == s.BaseTone) next = s.Original;
                else if (!s.Versions.TryGetValue(name, out next))
                {
                    Working(name);
                    next = await Gemini.Rewrite(s.Original, tone, cancel.Token);
                    if (mine != job) return;
                    if (next.Length == 0) throw new GeminiException("Gemini sent back nothing. Try again.");
                    s.Versions[name] = next;
                }
                state = State.Working;
                await Swap(s, next, name, mine);
            });
        }

        async Task Swap(Session s, string next, string name, int mine)
        {
            lastText = next;
            if (s.Untouched && !await Focus.CanTypeHere(true))
            {
                if (mine != job) return;        // you selected text that cannot be changed, like someone's message
                waitingFor = null; waitingTone = Settings.Tones.Find(t => t.Name == name) ?? Settings.DefaultTone;
                HoldUp(next, null);
                return;
            }
            string full = s.Wrap(next);
            bool ok = s.Untouched ? await Input.ReplaceSelected(s.Window, s.Current, full) : await Input.Replace(s.Window, s.Current, full);
            if (!ok)
            {
                Input.SetText(next, false);
                Say(s.Untouched ? "The text is no longer selected. The new version is copied." : "Your text changed, so I left it alone. The new version is copied.", null);
                return;
            }
            s.Current = full; s.Active = name; s.Untouched = false;
            if (mine == job) await ShowTones(true);
        }

        // ---------- suggested replies ----------

        async void Suggest()        // the button in the bar while listening
        {
            if (state != State.Pending && state != State.Talking) return;
            hold.Stop(); rec.Stop();
            state = State.Working;
            int mine = job;
            await DropLive(true);
            var at = await starting;
            if (mine == job) RunSuggest(at, null);
        }

        async void RunSuggest(Start at, string avoid)
        {
            if (at.Picture == null) { Say("I can't see this window.", null); return; }
            await Try(async () =>
            {
                Working("Reading the conversation");
                int mine = job; var tone = Settings.DefaultTone;
                string text = await Gemini.Reply(tone, at.Picture, avoid, cancel.Token);
                if (mine != job) return;
                if (text.Length == 0) { Say("I don't see a message to answer. Select it, then press your button.", null); return; }
                await PutNew(at, text, tone, at.Picture, true);
            });
        }

        // Works out a reply to the text you selected. It never goes over that text:
        // it waits in the bar until you click the box where it should go.
        string waitingReply, waitingFor;
        Tone waitingTone;

        async void AnswerSelected(string message, string avoid)
        {
            NewJob();
            await Try(async () =>
            {
                Working("Thinking of a reply");
                int mine = job;
                string text = await Gemini.ReplyTo(message, Settings.DefaultTone, avoid, cancel.Token);
                if (mine != job) return;
                if (text.Length == 0) { Say("I could not think of a reply to that. Try selecting more of it.", null); return; }
                waitingFor = message; waitingTone = Settings.DefaultTone;
                HoldUp(text, new Chip { Text = "Another idea", Do = () => AnswerSelected(message, text) });
            });
        }

        // Shows finished text in the bar until you click where it should go.
        void HoldUp(string text, Chip extra)
        {
            waitingReply = lastText = text;
            Input.SetText(text, false);
            state = State.Placing;
            string shown = text.Replace("\r\n", "\n");
            if (shown.Length > 420) shown = shown.Substring(0, 400).TrimEnd() + "...";
            var c = new List<Chip>();
            if (extra != null) c.Add(extra);
            c.Add(new Chip { Close = true, Do = Close });
            bar.Display(shown + "\n\nClick the box where you want it, or paste it with Ctrl + V.", false, c);
        }

        bool placing;
        async void PlaceReply()
        {
            if (placing) return;
            placing = true;
            try
            {
                int mine = job;
                await Task.Delay(180);      // let the click land
                if (mine != job || state != State.Placing || !await Focus.CanTypeHere(false)) return;     // not a text box: keep waiting
                var at = new Start { Mouse = Cursor.Position, Window = Focus.GetForegroundWindow(), Where = await Focus.Find() };
                if (mine != job || state != State.Placing) return;
                state = State.Working;
                await Try(async () =>
                {
                    await PutNew(at, waitingReply, waitingTone, null, waitingFor != null);
                    if (session != null) session.ReplyTo = waitingFor;
                });
            }
            finally { placing = false; }
        }

        async void SuggestAgain()
        {
            if (state != State.Tones) return;
            NewJob();
            await Try(async () =>
            {
                Working("Thinking of a reply");
                int mine = job; var s = session; var tone = Settings.DefaultTone;
                string text = s.ReplyTo != null ? await Gemini.ReplyTo(s.ReplyTo, tone, s.Current, cancel.Token)
                    : await Gemini.Reply(tone, s.Picture, s.Current, cancel.Token);
                if (mine != job) return;
                if (text.Length == 0) { Say("I don't see a message to answer. Select it, then press your button.", null); return; }
                if (!s.Suggested) { await Swap(s, text, SuggestName, mine); return; }   // your own words stay under As I said it
                await Swap(s, text, tone.Name, mine);
                if (s.Current == text) { s.Original = text; s.BaseTone = tone.Name; s.Versions.Clear(); }
            });
        }

        // ---------- messages ----------

        void Say(string text, string button)
        {
            state = State.Message;
            var c = new List<Chip>();
            if (button == "Settings") c.Add(new Chip { Text = "Open settings", Strong = true, Do = () => { Close(); OpenSettings(); } });
            if (button == "Try again") c.Add(new Chip { Text = "Try again", Strong = true, Do = async () => { var w = again; if (w == null) return; NewJob(); state = State.Working; await Try(w); } });
            c.Add(new Chip { Close = true, Do = Close });
            bar.Display(text, false, c);
            hide.Stop();
            if (button == null) hide.Start();   // messages with a button stay until used
        }

        // ---------- soft start and stop sounds ----------

        static SoundPlayer up, down;
        static void Beep(bool start)
        {
            if (!Settings.Data.Sounds) return;
            try
            {
                if (up == null) { up = Tune(620, 880); down = Tune(880, 620); }
                (start ? up : down).Play();
            }
            catch { }
        }

        static SoundPlayer Tune(double a, double b)
        {
            const int rate = 22050; int n = rate * 11 / 100;
            var ms = new MemoryStream(); var w = new BinaryWriter(ms);
            w.Write(new[] { 'R', 'I', 'F', 'F' }); w.Write(36 + n * 2); w.Write(new[] { 'W', 'A', 'V', 'E', 'f', 'm', 't', ' ' });
            w.Write(16); w.Write((short)1); w.Write((short)1); w.Write(rate); w.Write(rate * 2); w.Write((short)2); w.Write((short)16);
            w.Write(new[] { 'd', 'a', 't', 'a' }); w.Write(n * 2);
            double ph = 0;
            for (int i = 0; i < n; i++)
            {
                double t = (double)i / n; ph += 2 * Math.PI * (t < 0.45 ? a : b) / rate;
                w.Write((short)(Math.Sin(ph) * Math.Sin(Math.PI * t) * 2600));
            }
            ms.Position = 0;
            var p = new SoundPlayer(ms); p.Load(); return p;
        }
    }
}
