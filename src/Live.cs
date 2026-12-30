using System;
using System.Collections.Generic;
using System.IO;
using System.Net.WebSockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace Dictator
{
    // Streams the microphone to Gemini while you talk, and collects the words as they arrive.
    // Settled = finished words. Draft = words Gemini may still change.
    public class Live
    {
        static readonly string[] Models = { "gemini-transcribe-live-1", "gemini-3.5-transcribe-live" };
        static int model;
        static DateTime pausedUntil;       // after a failure, leave live words off for a while
        public static bool Available { get { return DateTime.UtcNow > pausedUntil; } }

        readonly object gate = new object();
        readonly Queue<byte[]> queue = new Queue<byte[]>();
        readonly MemoryStream chunk = new MemoryStream();
        readonly SemaphoreSlim more = new SemaphoreSlim(0);
        readonly CancellationTokenSource stop = new CancellationTokenSource();
        ClientWebSocket ws;
        string settled = "", draft = "";
        bool ended, turnDone, voiceSinceFinal, sentEnd;
        DateTime endAt, lastWord = DateTime.UtcNow, lastVoice = DateTime.UtcNow;
        public volatile bool Failed;
        public int Version;                // goes up whenever the words change

        public void Read(out string s, out string d) { lock (gate) { s = settled; d = draft; } }

        static string Url(bool shared)
        {
            {
                if (shared) return "ws" + Gemini.Base(true).Substring(4) + "/live";
                string t = Environment.GetEnvironmentVariable("DICTATOR_TEST_LIVE") ?? "";
                return t.StartsWith("ws://127.0.0.1:") ? t
                    : "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent";
            }
        }

        public void Start(string key, bool shared, string words) { this.shared = shared; Task.Run(() => Run(key, words)); }
        bool shared;

        // called about 50 times a second by the recorder
        public void Push(byte[] pcm, int peak)
        {
            lock (gate)
            {
                if (ended || Failed) return;
                if (peak > 900) { voiceSinceFinal = true; lastVoice = DateTime.UtcNow; }
                chunk.Write(pcm, 0, pcm.Length);
                if (chunk.Length < 3200) return;     // 100 ms
                queue.Enqueue(chunk.ToArray()); chunk.SetLength(0);
            }
            more.Release();
        }

        async Task Run(string key, string words)
        {
            var js = new JavaScriptSerializer { MaxJsonLength = int.MaxValue };
            try
            {
                for (int tries = 0; ; tries++)
                {
                    try { await Connect(js, key, words); break; }
                    catch (Exception e)
                    {
                        if (ws != null) ws.Dispose();
                        if (stop.IsCancellationRequested) return;
                        if (tries + 1 >= Models.Length) throw;
                        Program.Log(e);
                        model = (model + 1) % Models.Length;
                    }
                }
                var listen = Listen(js);
                while (!stop.IsCancellationRequested)
                {
                    byte[] b = null; bool finish;
                    lock (gate)
                    {
                        if (queue.Count > 0) b = queue.Dequeue();
                        finish = b == null && ended;
                    }
                    if (b != null)
                        await Send("{\"realtimeInput\":{\"audio\":{\"mimeType\":\"audio/pcm;rate=16000\",\"data\":\"" + Convert.ToBase64String(b) + "\"}}}");
                    else if (finish)
                    {
                        await Send("{\"realtimeInput\":{\"audioStreamEnd\":true}}");
                        lock (gate) { sentEnd = true; endAt = DateTime.UtcNow; }
                        break;
                    }
                    else await more.WaitAsync(stop.Token);
                }
                await listen;
            }
            catch (Exception e)
            {
                if (stop.IsCancellationRequested) return;
                Failed = true;
                pausedUntil = DateTime.UtcNow.AddMinutes(e is WebSocketException ? 1 : 5);
                Program.Log(e);
            }
        }

        async Task Connect(JavaScriptSerializer js, string key, string words)
        {
            ws = new ClientWebSocket();
            ws.Options.SetRequestHeader(Gemini.Header(shared), key);
            using (var limit = CancellationTokenSource.CreateLinkedTokenSource(stop.Token))
            {
                limit.CancelAfter(6000);
                await ws.ConnectAsync(new Uri(Url(shared)), limit.Token);
                var vocab = new List<string>();
                foreach (string w in Regex.Split(words ?? "", "[,\r\n]+")) if (w.Trim().Length > 0 && vocab.Count < 100) vocab.Add(w.Trim());
                var hear = new Dictionary<string, object> { { "languageCodes", new string[0] }, { "mode", "SMART" } };
                if (vocab.Count > 0) hear["customVocabulary"] = vocab;
                await Send(js.Serialize(new Dictionary<string, object> { { "setup", new Dictionary<string, object> {
                    { "model", "models/" + Models[model] },
                    { "generationConfig", new Dictionary<string, object> { { "responseModalities", new[] { "TEXT" } } } },
                    { "inputAudioTranscription", hear } } } }));
                while (true)
                {
                    var m = js.DeserializeObject(await Receive(limit.Token)) as Dictionary<string, object>;
                    if (m != null && m.ContainsKey("setupComplete")) return;
                }
            }
        }

        Task Send(string s)
        {
            return ws.SendAsync(new ArraySegment<byte>(Encoding.UTF8.GetBytes(s)), WebSocketMessageType.Text, true, stop.Token);
        }

        async Task<string> Receive(CancellationToken ct)
        {
            var buf = new byte[16384]; var all = new MemoryStream();
            while (true)
            {
                var r = await ws.ReceiveAsync(new ArraySegment<byte>(buf), ct);
                if (r.MessageType == WebSocketMessageType.Close)
                    throw new Exception("Live session closed: " + ws.CloseStatus + " " + ws.CloseStatusDescription);
                all.Write(buf, 0, r.Count);
                if (r.EndOfMessage) return Encoding.UTF8.GetString(all.ToArray());
            }
        }

        static string TextOf(Dictionary<string, object> c, string name)
        {
            object o, t;
            var d = c.TryGetValue(name, out o) ? o as Dictionary<string, object> : null;
            return d != null && d.TryGetValue("text", out t) ? t as string : null;
        }

        async Task Listen(JavaScriptSerializer js)
        {
            while (!stop.IsCancellationRequested)
            {
                var m = js.DeserializeObject(await Receive(stop.Token)) as Dictionary<string, object>;
                object o;
                if (m == null || !m.TryGetValue("serverContent", out o)) continue;
                var c = o as Dictionary<string, object>;
                if (c == null) continue;
                string temp = TextOf(c, "interimInputTranscription"), done = TextOf(c, "inputTranscription");
                lock (gate)
                {
                    if (done != null)
                    {
                        settled = Merge(settled, done.Replace("\r", ""));
                        draft = ""; voiceSinceFinal = false; lastWord = DateTime.UtcNow; Version++;
                    }
                    else if (temp != null) { draft = Tidy(Unrepeat(temp, settled), settled); lastWord = DateTime.UtcNow; Version++; }
                    if (sentEnd && (c.ContainsKey("turnComplete") || c.ContainsKey("generationComplete"))) turnDone = true;
                }
            }
        }

        static readonly Regex notWord = new Regex(@"[^\p{L}\p{N}]+");
        static string[] Bare(string s)      // words without capitals or punctuation, for comparing
        {
            var l = new List<string>();
            foreach (string w in s.Split(new[] { ' ', '\n', '\t' }, StringSplitOptions.RemoveEmptyEntries))
            { string b = notWord.Replace(w, "").ToLowerInvariant(); if (b.Length > 0) l.Add(b); }
            return l.ToArray();
        }

        // Google may send only the newest sentence, or everything so far again with small
        // corrections. When it is everything again it replaces what we had, and never adds to it.
        public static string Merge(string have, string next)
        {
            if (have.Trim().Length == 0) return next.TrimStart();
            if (next.Trim().Length == 0) return have;
            string[] a = Bare(have), b = Bare(next);
            if (a.Length == 0) return next.TrimStart();
            // fewest word changes that turn all of a into the start of b
            var row = new int[b.Length + 1];
            for (int j = 0; j <= b.Length; j++) row[j] = j;
            for (int i = 1; i <= a.Length; i++)
            {
                int diag = row[0]; row[0] = i;
                for (int j = 1; j <= b.Length; j++)
                {
                    int up = row[j];
                    row[j] = Math.Min(Math.Min(up, row[j - 1]) + 1, diag + (a[i - 1] == b[j - 1] ? 0 : 1));
                    diag = up;
                }
            }
            int least = int.MaxValue;
            foreach (int v in row) least = Math.Min(least, v);
            return least <= a.Length * 0.4 ? next.TrimStart() : Join(have, next);
        }

        // A draft can start with words that are already settled. Leave those out.
        static string Unrepeat(string s, string before)
        {
            string[] a = Bare(before);
            var w = s.Split(new[] { ' ', '\n' }, StringSplitOptions.RemoveEmptyEntries);
            string[] b = new string[w.Length];
            for (int i = 0; i < w.Length; i++) b[i] = notWord.Replace(w[i], "").ToLowerInvariant();
            for (int n = Math.Min(a.Length, b.Length); n > 0; n--)
            {
                bool same = true;
                for (int i = 0; i < n && same; i++) same = a[a.Length - n + i] == b[i];
                if (same) return string.Join(" ", w, n, w.Length - n);
            }
            return s;
        }

        public static string Join(string a, string b)
        {
            if (a.Length == 0) return b.TrimStart();
            if (b.Trim().Length == 0) return a;
            bool tight = char.IsWhiteSpace(a[a.Length - 1]) || char.IsWhiteSpace(b[0]) || ".,!?;:)%".IndexOf(b[0]) >= 0;
            return tight ? a + b : a + " " + b;
        }

        static readonly Regex filler = new Regex(@"\b(u+m+|u+h+|e+r+m+|h+m+)\b[,.…]*\s*", RegexOptions.IgnoreCase);

        // Takes the ums out of the draft early, so there is less to fix later.
        static string Tidy(string s, string before)
        {
            s = Regex.Replace(filler.Replace(s, ""), @"\s+", " ").TrimStart();
            string b = before.TrimEnd();
            if (s.Length > 0 && (b.Length == 0 || ".!?".IndexOf(b[b.Length - 1]) >= 0)) s = char.ToUpper(s[0]) + s.Substring(1);
            return s;
        }

        // Call after the microphone stops. Returns all the words, or null if live did not work.
        public async Task<string> Finish()
        {
            lock (gate)
            {
                if (chunk.Length > 0) { queue.Enqueue(chunk.ToArray()); chunk.SetLength(0); }
                ended = true;
            }
            more.Release();
            var began = DateTime.UtcNow;
            while (!Failed)
            {
                await Task.Delay(15);
                lock (gate)
                {
                    var now = DateTime.UtcNow;
                    double total = (now - began).TotalMilliseconds;
                    if (total > 6000) break;
                    if (!sentEnd) continue;
                    double wait = (now - endAt).TotalMilliseconds, quiet = (now - lastWord).TotalMilliseconds;
                    bool pausedFirst = !voiceSinceFinal && (endAt - lastVoice).TotalMilliseconds > 1000;    // you were already silent
                    if (draft.Length == 0 && (turnDone && quiet > 100 || pausedFirst && wait > 200 && quiet > 200
                        || !voiceSinceFinal && wait > 700 && quiet > 700 || wait > 1500 && quiet > 900)) break;
                    if (wait > 3000 && quiet > 1200) break;     // words left over: see below
                }
            }
            string all;
            bool failed = Failed;
            // If the last words never settled, the recording is written out in full instead of guessing.
            lock (gate) { all = settled.Trim(); if (draft.Length > 0) failed = true; }
            Abort();
            return failed || all.Length == 0 ? null : all;
        }

        public void Abort()
        {
            lock (gate) ended = true;
            stop.Cancel();
            try { more.Release(); if (ws != null) ws.Dispose(); } catch { }
        }
    }

    // Types the live words into your box. It only ever adds letters. When words that are already
    // in the box change, Mend swaps them, and only after checking what is really there.
    public class Typist
    {
        public readonly IntPtr Window;
        readonly string lead;
        public string Typed = "";
        public volatile bool Touched;       // you typed or clicked somewhere yourself
        public bool Broken;                 // the box does not hold what we typed, so leave it alone
        public Task Mending;
        string target = "";
        DateTime last;

        public Typist(IntPtr window, string lead) { Window = window; this.lead = lead; }

        public static string Flat(string t) { return t.Replace("\r", "").Replace('\n', ' '); }
        public void Aim(string t) { target = Flat(t); }
        public string Target { get { return target; } }
        public bool Busy { get { return Mending != null && !Mending.IsCompleted; } }
        public bool Changed { get { return !target.StartsWith(Typed, StringComparison.Ordinal); } }
        bool Stopped { get { return Touched || Broken; } }

        // One small step. Runs many times a second, so the words flow in.
        public void Step(bool hurry)
        {
            var now = DateTime.UtcNow;
            if ((now - last).TotalMilliseconds < 24 || Stopped || Busy || Typed.Length >= target.Length || Changed) return;
            if (Focus.GetForegroundWindow() != Window || Input.ModifierHeld()) return;
            last = now;
            int at = Typed.Length, left = target.Length - at;
            int k = Math.Min(left, Math.Max(hurry ? 12 : 2, left / (hurry ? 3 : 7) + 1));
            if (at + k < target.Length && char.IsHighSurrogate(target[at + k - 1])) k++;
            string add = target.Substring(at, k);
            Input.TypeLetters((at == 0 ? lead : "") + add);
            Typed += add;
        }

        // Swap what is in the box for the corrected words.
        public Task Mend(string better)
        {
            if (Stopped || Busy) return Mending ?? Task.FromResult(0);
            return Mending = MendNow(Flat(better));
        }

        async Task MendNow(string better)
        {
            string was = Typed;
            if (was == better) return;
            await Task.Delay(40);           // let the last letters land
            bool ok = false;
            try { ok = await Input.Replace(Window, was, better); } catch (Exception e) { Program.Log(e); }
            if (ok) Typed = better;
            else { Broken = true; Program.Log(new Exception("Box check did not match (" + was.Length + " letters) in " + Input.ClassOf(Window))); }
        }

        public async Task Settle()          // finish typing everything
        {
            if (Mending != null) await Mending;
            if (Changed) await Mend(target);
            for (int i = 0; i < 200 && !Stopped && Typed != target; i++) { Step(true); await Task.Delay(25); }
        }
    }
}
