using System;
using System.Diagnostics;
using System.Drawing;
using System.Threading;
using System.Windows.Forms;

namespace Dictator
{
    public class SettingsForm : Form
    {
        public event Action Saved;
        readonly Hooks hooks;
        readonly float k;
        readonly Panel page;
        const string Auto = "Automatic";
        RadioButton shared, own; Label about, modelName; LinkLabel link; ComboBox model; string codeText = "", keyText = ""; bool filling; CheckBox auto;
        TextBox key, words, tones;
        Label keyState;
        Button b1, b2, check;
        string v1, v2;
        ComboBox tone, mic, speed;
        CheckBox look, live, click, sounds, startup;
        int y;
        const int L = 24, Wide = 512;
        static readonly Color Ink = Color.FromArgb(27, 28, 32), Soft = Color.FromArgb(98, 100, 110), Accent = Color.FromArgb(200, 58, 38);

        int S(double v) { return (int)Math.Round(v * k); }

        public SettingsForm(Hooks h)
        {
            hooks = h;
            using (var g = Graphics.FromHwnd(IntPtr.Zero)) k = g.DpiX / 96f;
            AutoScaleMode = AutoScaleMode.None;
            Text = "Dictator";
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            BackColor = Color.White; ForeColor = Ink;
            Font = new Font("Segoe UI", 14 * k, GraphicsUnit.Pixel);
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedSingle; MaximizeBox = false;
            int height = Math.Min(S(720), Screen.PrimaryScreen.WorkingArea.Height - S(80));
            ClientSize = new Size(S(L + Wide + L + 18), height);

            page = new Panel { Left = 0, Top = 0, Width = ClientSize.Width, Height = height - S(60), AutoScroll = true };
            Controls.Add(page);
            Build();

            var foot = new Panel { Left = 0, Top = height - S(60), Width = ClientSize.Width, Height = S(60), BackColor = Color.FromArgb(246, 245, 242) };
            Controls.Add(foot);
            var save = MakeButton("Save", 110); save.Left = ClientSize.Width - S(110 + L); save.Top = S(12);
            save.BackColor = Ink; save.ForeColor = Color.White; save.FlatAppearance.BorderColor = Ink;
            save.Click += (s, e) => { if (SaveAll()) Close(); };
            foot.Controls.Add(save);
            foot.Controls.Add(new Label { Text = "Dictator keeps running by the clock, bottom right.", ForeColor = Soft, AutoSize = true, Left = S(L), Top = S(21) });
            FormClosed += (s, e) => hooks.Capture(null);
            Reload();
        }

        Label Head(string t)
        {
            y += 18;
            var l = new Label { Text = t, Left = S(L), Top = S(y), AutoSize = true, Font = new Font("Segoe UI", 16 * k, FontStyle.Bold, GraphicsUnit.Pixel) };
            page.Controls.Add(l); y += 30; return l;
        }
        int Tall(string t, int w)
        {
            return (int)Math.Ceiling(TextRenderer.MeasureText(t, Font, new Size(S(w - 6), 9999), TextFormatFlags.WordBreak).Height / k) + 4;
        }
        Label Note(string t)
        {
            int h = Tall(t, Wide);
            var l = new Label { Text = t, Left = S(L), Top = S(y), Width = S(Wide), Height = S(h), ForeColor = Soft };
            page.Controls.Add(l); y += h + 6; return l;
        }
        Button MakeButton(string t, int w)
        {
            var b = new Button { Text = t, Width = S(w), Height = S(36), FlatStyle = FlatStyle.Flat, BackColor = Color.White, ForeColor = Ink, UseVisualStyleBackColor = false };
            b.FlatAppearance.BorderColor = Color.FromArgb(190, 190, 196);
            return b;
        }
        TextBox Box(int lines)
        {
            var t = new TextBox { Left = S(L), Top = S(y), Width = S(Wide), BorderStyle = BorderStyle.FixedSingle };
            if (lines > 1) { t.Multiline = true; t.AcceptsReturn = true; t.ScrollBars = ScrollBars.Vertical; t.Height = S(20 * lines + 8); y += 20 * lines + 16; } else y += 36;
            page.Controls.Add(t); return t;
        }
        ComboBox Pick(string label)
        {
            page.Controls.Add(new Label { Text = label, Left = S(L), Top = S(y + 4), Width = S(190), Height = S(24) });
            var c = new ComboBox { Left = S(L + 200), Top = S(y), Width = S(Wide - 200), DropDownStyle = ComboBoxStyle.DropDownList };
            page.Controls.Add(c); y += 38; return c;
        }
        CheckBox Tick(string t, string note)
        {
            var c = new CheckBox { Text = t, Left = S(L), Top = S(y), Width = S(Wide), Height = S(26) };
            page.Controls.Add(c); y += 27;
            if (note != null)
            {
                var l = new Label { Text = note, Left = S(L + 19), Top = S(y), Width = S(Wide - 19), Height = S(Tall(note, Wide - 19)), ForeColor = Soft };
                page.Controls.Add(l); y += Tall(note, Wide - 19) + 6;
            }
            else y += 5;
            return c;
        }

        void Build()
        {
            y = 0;
            Head("1. Connection");
            shared = Radio("Use the Dream Builds key", 0); own = Radio("Use my own Gemini key", 256); y += 32;
            shared.CheckedChanged += (s, e) => ShowMode();
            about = Note("Type the access code you were given. You only do this once on each computer.\r\n ");
            key = Box(1); key.UseSystemPasswordChar = true; key.Width = S(Wide - 100);
            key.TextChanged += (s, e) => { if (filling) return; if (shared.Checked) codeText = key.Text; else keyText = key.Text; };
            check = MakeButton("Check", 90); check.Left = S(L + Wide - 90); check.Top = key.Top - S(4); check.Height = key.Height + S(8);
            check.Click += async (s, e) =>
            {
                check.Enabled = false; Tell("Checking...", Soft);
                string old = Settings.Data.Model; bool sh = shared.Checked;
                if (!sh) Settings.Data.Model = ModelPicked();
                try { await Gemini.Check(key.Text.Trim(), sh, CancellationToken.None); if (!IsDisposed) Tell("It works.", Color.FromArgb(28, 120, 66)); }
                catch (Exception x) { if (!IsDisposed) Tell(x.Message, Accent); }
                Settings.Data.Model = old;
                if (!IsDisposed) check.Enabled = true;
            };
            page.Controls.Add(check);
            link = new LinkLabel { Text = "Get a key from Google", Left = S(L), Top = S(y), AutoSize = true, LinkColor = Color.FromArgb(20, 90, 180) };
            link.LinkClicked += (s, e) => { try { Process.Start("https://aistudio.google.com/apikey"); } catch { } };
            page.Controls.Add(link);
            keyState = new Label { Left = S(L + 170), Top = S(y), Width = S(Wide - 170), Height = S(40) };
            page.Controls.Add(keyState);
            y += 42;
            modelName = new Label { Text = "Model for rewriting", Left = S(L), Top = S(y + 4), Width = S(190), Height = S(24) };
            model = new ComboBox { Left = S(L + 200), Top = S(y), Width = S(Wide - 200), DropDownStyle = ComboBoxStyle.DropDown };
            model.Items.AddRange(new object[] { Auto, "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite" });
            page.Controls.Add(modelName); page.Controls.Add(model); y += 38;

            Head("2. Your dictate button");
            Note("Click a box, then press the key, key combination or mouse button you want.");
            b1 = MakeButton("", 250); b1.Left = S(L); b1.Top = S(y);
            b2 = MakeButton("", 250); b2.Left = S(L + Wide - 250); b2.Top = S(y);
            b1.Click += (s, e) => Grab(b1, true); b2.Click += (s, e) => Grab(b2, false);
            page.Controls.Add(b1); page.Controls.Add(b2); y += 46;
            Note("Logitech G502: the side buttons work straight away. For any other button, open G HUB, give it a key such as F9, then press that button here.");
            Note("Press once to talk, press again to stop.\r\nHold it, explain what you want to say, and let go: it writes the message for you.\r\nSelect any text first, then press once: change its tone, or get a reply to it.\r\nPress twice quickly: it suggests a reply (needs the option below).");

            Head("3. How it writes");
            tone = Pick("Tone when it writes for me");
            speed = Pick("Speed"); speed.Items.AddRange(new object[] { "Best writing", "Fastest" });
            mic = Pick("Microphone");
            page.Controls.Add(new Label { Text = "Names and words to spell right", Left = S(L), Top = S(y), AutoSize = true }); y += 24;
            words = Box(2);

            Head("4. Options");
            look = Tick("Look at my conversation, so it can suggest replies",
                "Sends Google a picture of the window you are typing in, only when you ask for a reply or hold the button to explain.");
            live = Tick("Type the words into my box while I talk",
                "Turn this off if an app gets the letters wrong. You still see the words in the bar, and the text goes in when you stop.");
            click = Tick("Click into the box my mouse is over when I start", null);
            sounds = Tick("Play a soft sound when it starts and stops", null);
            startup = Tick("Start with Windows", null);
            auto = Tick("Update by itself", "A new version is installed while you are not dictating. You have version " + Updater.Current.ToString(3) + ".");

            Head("5. Tones");
            Note("One on each line: the name, then = and how it should sound. Add your own.");
            tones = Box(7); tones.WordWrap = false; tones.ScrollBars = ScrollBars.Both;
            tones.Leave += (s, e) => FillTones(tone.Text);
            y += 10;
            page.Controls.Add(new Label { Left = 0, Top = S(y), Width = 1, Height = 1 });
        }

        RadioButton Radio(string t, int x)
        {
            var r = new RadioButton { Text = t, Left = S(L + x), Top = S(y), Width = S(250), Height = S(26) };
            page.Controls.Add(r); return r;
        }

        string ModelPicked() { string m = model.Text.Trim(); return m == Auto ? "" : m; }

        void ShowMode()
        {
            bool sh = shared.Checked;
            about.Text = sh ? "Type the access code you were given. You only do this once on each computer."
                : "Your key is stored locked to your Windows account. On Google's free plan, Google may use what you send to improve its products.";
            filling = true; key.Text = sh ? codeText : keyText; filling = false;
            link.Visible = modelName.Visible = model.Visible = !sh;
            Tell("", Soft);
        }

        void Tell(string t, Color c) { keyState.ForeColor = c; keyState.Text = t; }

        void Grab(Button b, bool first)
        {
            Show(b1, v1, true); Show(b2, v2, false);
            b.Text = "Press it now...  (Esc to clear)";
            hooks.Capture(h =>
            {
                try
                {
                    BeginInvoke((Action)(() =>
                    {
                        if (h != null && h.TooEasyToHit)
                        {
                            MessageBox.Show(this, "You type with that key. Add Ctrl or Alt to it, or pick a key like F9.", "Dictator");
                            h = null;
                            if (first) { Show(b1, v1, true); return; }
                        }
                        if (first) { if (h != null) v1 = h.ToString(); } else v2 = h == null ? "" : h.ToString();
                        Show(b1, v1, true); Show(b2, v2, false);
                    }));
                }
                catch { }
            });
        }

        static void Show(Button b, string v, bool first)
        {
            var h = Hotkey.Parse(v);
            b.Text = h != null ? h.Display : first ? "Click to choose" : "Second button (optional)";
        }

        void FillTones(string pick)
        {
            tone.Items.Clear();
            foreach (var t in Settings.ParseTones(tones.Text)) tone.Items.Add(t.Name);
            int i = tone.Items.IndexOf(pick);
            if (tone.Items.Count > 0) tone.SelectedIndex = Math.Max(0, i);
        }

        public void Reload()
        {
            var d = Settings.Data;
            codeText = Settings.Code; keyText = Settings.ApiKey;
            model.Text = string.IsNullOrEmpty(d.Model) ? Auto : d.Model;
            if (Settings.Shared) shared.Checked = true; else own.Checked = true;
            ShowMode(); auto.Checked = d.AutoUpdate;
            v1 = d.Button1; v2 = d.Button2; Show(b1, v1, true); Show(b2, v2, false);
            tones.Text = d.Tones; FillTones(d.DefaultTone);
            speed.SelectedIndex = d.Speed == "fast" ? 1 : 0;
            mic.Items.Clear(); mic.Items.Add("Windows default");
            foreach (string m in Recorder.Microphones()) mic.Items.Add(m);
            mic.SelectedIndex = Math.Max(0, mic.Items.IndexOf(d.Microphone));
            words.Text = d.Words;
            look.Checked = d.LookAtConversation; live.Checked = d.TypeLive; click.Checked = d.ClickIntoBox; sounds.Checked = d.Sounds;
            startup.Checked = Settings.StartWithWindows;
        }

        bool SaveAll()
        {
            var d = Settings.Data;
            Settings.Code = codeText.Trim(); Settings.ApiKey = keyText.Trim();
            d.Mode = shared.Checked ? "shared" : "own"; d.Model = ModelPicked(); d.AutoUpdate = auto.Checked;
            d.Button1 = v1; d.Button2 = v2 == v1 ? "" : v2;
            d.Tones = Settings.ParseTones(tones.Text).Count == 0 ? Settings.DefaultTones : tones.Text;
            FillTones(tone.Text);
            if (tone.SelectedItem != null) d.DefaultTone = (string)tone.SelectedItem;
            d.Speed = speed.SelectedIndex == 1 ? "fast" : "best";
            d.Microphone = mic.SelectedIndex <= 0 ? "" : (string)mic.SelectedItem;
            d.Words = words.Text; d.LookAtConversation = look.Checked; d.TypeLive = live.Checked; d.ClickIntoBox = click.Checked; d.Sounds = sounds.Checked;
            try { Settings.Save(); Settings.StartWithWindows = startup.Checked; }
            catch (Exception e) { MessageBox.Show(this, "Could not save: " + e.Message, "Dictator"); return false; }
            if (Saved != null) Saved();
            return true;
        }
    }
}
