using System;
class Tests
{
    static int bad;
    static void Same(string a, string b, string want)
    {
        string got = Dictator.Live.Merge(a, b);
        if (got != want) { bad++; Console.WriteLine("FAILED  " + got + "\n  wanted " + want); }
    }
    static int Main()
    {
        Same("", "Hello.", "Hello.");
        Same("Hello there.", "Hello there. How are you?", "Hello there. How are you?");
        Same("Hello there.", "How are you?", "Hello there. How are you?");
        Same("Come on Tuesday at 3.", "Come on Wednesday at 3. Bring Mark.", "Come on Wednesday at 3. Bring Mark.");
        Same("I need two sheets of ply.", "I need three hinges.", "I need two sheets of ply. I need three hinges.");
        Same("Where", " are the", "Where are the");
        if (Dictator.Settings.ParseTones("A = b\nA = c\nPlain").Count != 2) { bad++; Console.WriteLine("FAILED tones"); }
        if (Dictator.Hotkey.Parse("C+A+K112").Display != "Ctrl + Alt + F1") { bad++; Console.WriteLine("FAILED hotkey"); }
        Console.WriteLine(bad == 0 ? "All tests passed" : bad + " failed");
        return bad;
    }
}
