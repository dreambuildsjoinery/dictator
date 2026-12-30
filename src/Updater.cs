using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Reflection;
using System.Security.Cryptography;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace Dictator
{
    // Keeps the app up to date from its GitHub releases. The old version stays until the new one
    // has really started, and comes back by itself if it does not.
    public static class Updater
    {
        const string Repo = "https://github.com/dreambuildsjoinery/dictator/releases";
        static readonly HttpClient http = new HttpClient { Timeout = TimeSpan.FromMinutes(5) };
        static string ready;            // path of a downloaded and checked new version
        static string readyVersion;

        public static Version Current { get { return Assembly.GetExecutingAssembly().GetName().Version; } }
        public static bool Waiting { get { return ready != null; } }
        public static void Forget() { ready = null; }
        static string Me { get { return Assembly.GetExecutingAssembly().Location; } }
        static string Folder { get { return Path.Combine(Settings.Folder, "update"); } }

        static string Url(string path)
        {
            string t = Environment.GetEnvironmentVariable("DICTATOR_TEST_UPDATE") ?? "";   // only for testing on this computer
            return (t.StartsWith("http://127.0.0.1:") ? t : Repo) + path;
        }

        // Returns a short sentence for the person.
        public static async Task<string> Check(bool asked)
        {
            if (Waiting) return "Version " + readyVersion + " is ready. It goes in as soon as you are not dictating.";
            try
            {
                var res = await http.GetAsync(Url("/latest/download/version.json"));
                if (res.StatusCode == System.Net.HttpStatusCode.NotFound) return "No updates have been published yet.";
                res.EnsureSuccessStatusCode();
                var m = new JavaScriptSerializer().Deserialize<Dictionary<string, object>>(await res.Content.ReadAsStringAsync());
                string v = (string)m["version"], hash = ((string)m["sha256"]).ToLowerInvariant();
                var next = new Version(v);
                if (next <= Current) return "You have the newest version, " + Current.ToString(3) + ".";
                if (!asked && v == Settings.Data.SkipVersion) return "Version " + v + " would not start on this computer.";
                if (!CanWrite()) return "Version " + v + " is out, but Dictator cannot change files in its own folder.";

                byte[] exe = await http.GetByteArrayAsync(Url("/download/v" + v + "/Dictator.exe"));
                string got; using (var sha = SHA256.Create()) got = BitConverter.ToString(sha.ComputeHash(exe)).Replace("-", "").ToLowerInvariant();
                if (got != hash || exe.Length < 2 || exe[0] != 'M' || exe[1] != 'Z') throw new Exception("The download of " + v + " was damaged.");
                Directory.CreateDirectory(Folder);
                string file = Path.Combine(Folder, "Dictator-" + v + ".exe");
                File.WriteAllBytes(file, exe);
                if (AssemblyName.GetAssemblyName(file).Version != next) throw new Exception("The download is not version " + v + ".");
                readyVersion = v; ready = file;
                return "Version " + v + " is ready. It goes in as soon as you are not dictating.";
            }
            catch (Exception e) { Program.Log(e); return "Could not check for updates. Try again later."; }
        }

        static bool CanWrite()
        {
            try { string f = Me + ".try"; File.WriteAllText(f, ""); File.Delete(f); return true; } catch { return false; }
        }

        // Runs after the app has closed its window and let go of everything.
        public static void Swap()
        {
            if (ready == null) return;
            string me = Me, next = me + ".new", old = me + ".old";
            bool moved = false;
            try
            {
                File.Copy(ready, next, true);
                if (File.Exists(old)) File.Delete(old);
                File.Move(me, old); moved = true;       // Windows allows renaming a program that is running
                File.Move(next, me);
                using (var signal = new EventWaitHandle(false, EventResetMode.ManualReset, "Dictator.Ready"))
                {
                    signal.Reset();
                    var p = Process.Start(new ProcessStartInfo(me, "--updated") { UseShellExecute = false });
                    for (int i = 0; i < 120; i++)
                    {
                        if (signal.WaitOne(250)) return;        // it works
                        if (p.HasExited) break;
                    }
                    if (!p.HasExited) { p.Kill(); p.WaitForExit(3000); }
                }
                throw new Exception("Version " + readyVersion + " did not start.");
            }
            catch (Exception e)
            {
                Program.Log(e);
                try
                {
                    if (moved) { if (File.Exists(me)) File.Delete(me); File.Move(old, me); }
                    if (File.Exists(next)) File.Delete(next);
                    Settings.Data.SkipVersion = readyVersion; Settings.Save();
                }
                catch (Exception x) { Program.Log(x); }
                try { Process.Start(new ProcessStartInfo(File.Exists(me) ? me : old, "--back") { UseShellExecute = false }); } catch { }
            }
        }

        public static void SayReady()
        {
            try { using (var s = EventWaitHandle.OpenExisting("Dictator.Ready")) s.Set(); } catch { }
        }

        public static async void CleanUp()
        {
            for (int i = 0; i < 6; i++)
            {
                await Task.Delay(4000);
                try
                {
                    if (File.Exists(Me + ".old")) File.Delete(Me + ".old");
                    if (!Waiting && Directory.Exists(Folder)) Directory.Delete(Folder, true);
                    return;
                }
                catch { }
            }
        }
    }
}
