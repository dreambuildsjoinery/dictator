using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;
using Microsoft.Win32;

namespace Dictator
{
    public class Tone
    {
        public string Name;
        public string How;
    }

    public class SettingsData
    {
        public string KeyProtected = "";     // your own Gemini key
        public string CodeProtected = "";    // the access code for the shared key
        public string Mode = "";             // shared | own
        public string Model = "";            // with your own key: a model you chose, or empty for automatic
        public bool AutoUpdate = true;
        public string SkipVersion = "";      // an update that would not start here
        public string Button1 = "K112";      // F1
        public string Button2 = "";
        public string DefaultTone = "Friendly";
        public string Speed = "best";        // best | fast
        public string Microphone = "";
        public bool LookAtConversation = false;
        public bool TypeLive = true;
        public bool ClickIntoBox = true;
        public bool Sounds = true;
        public string Words = "";
        public string Tones = "";
    }

    public static class Settings
    {
        public static SettingsData Data = new SettingsData();
        public static bool FirstRun;

        public static string Folder
        {
            get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Dictator"); }
        }
        static string FilePath { get { return Path.Combine(Folder, "settings.json"); } }

        public const string DefaultTones =
            "Friendly = warm, kind and easy-going, like a person they like dealing with\r\n" +
            "Professional = clear, polite and businesslike, no slang\r\n" +
            "Assertive = direct, firm and confident, says exactly what is needed, still respectful\r\n" +
            "Angry = clearly angry and fed up, strong blunt wording, but no threats and no slurs\r\n" +
            "Casual = relaxed, like texting a friend\r\n" +
            "Shorter = same tone as now but much shorter, keep only what matters";

        public static void Load()
        {
            try
            {
                if (File.Exists(FilePath))
                    Data = new JavaScriptSerializer().Deserialize<SettingsData>(File.ReadAllText(FilePath)) ?? new SettingsData();
                else FirstRun = true;
            }
            catch { Data = new SettingsData(); FirstRun = true; }
            if (string.IsNullOrWhiteSpace(Data.Tones)) Data.Tones = DefaultTones;
        }

        public static void Save()
        {
            Directory.CreateDirectory(Folder);
            string tmp = FilePath + ".new";
            File.WriteAllText(tmp, new JavaScriptSerializer().Serialize(Data));
            if (File.Exists(FilePath)) File.Delete(FilePath);
            File.Move(tmp, FilePath);
        }

        // Keys and codes are encrypted by Windows for this user account only.
        static string Open(string s)
        {
            if (string.IsNullOrEmpty(s)) return "";
            try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(s), null, DataProtectionScope.CurrentUser)); }
            catch { return ""; }
        }
        static string Lock(string s)
        {
            return string.IsNullOrEmpty(s) ? "" :
                Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(s), null, DataProtectionScope.CurrentUser));
        }
        public static string ApiKey { get { return Open(Data.KeyProtected); } set { Data.KeyProtected = Lock(value); } }
        public static string Code { get { return Open(Data.CodeProtected); } set { Data.CodeProtected = Lock(value); } }

        // The shared key is the default. People who already had their own key keep using it.
        public static bool Shared { get { return Data.Mode == "shared" || Data.Mode != "own" && Data.KeyProtected == ""; } }
        public static string Secret { get { return Shared ? Code : ApiKey; } }

        public static List<Tone> ParseTones(string text)
        {
            var list = new List<Tone>();
            foreach (string raw in (text ?? "").Replace("\r", "").Split('\n'))
            {
                string line = raw.Trim();
                if (line.Length == 0) continue;
                int eq = line.IndexOf('=');
                string name = (eq < 0 ? line : line.Substring(0, eq)).Trim();
                string how = (eq < 0 ? line : line.Substring(eq + 1)).Trim();
                if (name.Length == 0) continue;
                if (name.Length > 24) name = name.Substring(0, 24);
                if (list.Exists(t => string.Equals(t.Name, name, StringComparison.OrdinalIgnoreCase))) continue;
                list.Add(new Tone { Name = name, How = how.Length == 0 ? name : how });
            }
            return list;
        }

        public static List<Tone> Tones { get { return ParseTones(Data.Tones); } }

        public static Tone DefaultTone
        {
            get
            {
                var all = Tones;
                return all.Find(t => t.Name == Data.DefaultTone) ??
                    (all.Count > 0 ? all[0] : new Tone { Name = "Friendly", How = "warm and kind" });
            }
        }

        const string RunKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        public static bool StartWithWindows
        {
            get
            {
                using (var k = Registry.CurrentUser.OpenSubKey(RunKey))
                    return k != null && k.GetValue("Dictator") != null;
            }
            set
            {
                using (var k = Registry.CurrentUser.CreateSubKey(RunKey))
                {
                    if (value) k.SetValue("Dictator", "\"" + System.Reflection.Assembly.GetExecutingAssembly().Location + "\"");
                    else k.DeleteValue("Dictator", false);
                }
            }
        }
    }
}
