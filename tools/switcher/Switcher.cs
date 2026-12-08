// "E33 Coop Switcher.exe": switches a PC from Online Expedition to this e33-coop fork, in one click.
//  1. finds the game (Steam libraries; or --game <Win64>, or a folder picker);
//  2. waits for the game to be closed;
//  3. deletes the old dwmapi.dll, ue4ss\ (Online Expedition included) and Online Expedition's README.txt. They sit in
//     Win64\e33coop-old-<date> only during the install, so a failed install can be put back, then are deleted;
//  4. copies the fork's player package (game\ of e33coop-player.zip) into Win64, with settings.ini updates = off so
//     the upstream auto-updater never replaces the fork with kipavy's release;
//  5. installs the embedded extra mods exactly (pak mods, UE4SS mods, ASI mods; see Bundle): every PC that runs the
//     same exe ends up with the same mod setup, so the coop handshake accepts all of them.
// Payload: embedded resources "player.zip" / "mods.zip" (see build.ps1), or e33coop-player.zip next to the exe.
// Written for C# 5 (the csc.exe that ships with Windows' .NET Framework 4).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;
using Microsoft.Win32;

static class Switcher
{
    const string Title = "E33 Coop Switcher";
    const string GameExe = "SandFall-Win64-Shipping.exe";
    const string Rel = @"steamapps\common\Expedition 33\Sandfall\Binaries\Win64";
    static readonly StringBuilder Log = new StringBuilder();
    static bool Yes;      // --yes: no dialogs (tests); errors only go to the log
    static bool NoWait;   // --no-wait: skip the game-running check (tests on a fake game folder)

    [STAThread]
    static int Main(string[] args)
    {
        Application.EnableVisualStyles();
        string win64 = null;
        for (int i = 0; i < args.Length - 1; i++) if (args[i] == "--game") win64 = args[i + 1];
        Yes = Array.IndexOf(args, "--yes") >= 0;
        NoWait = Array.IndexOf(args, "--no-wait") >= 0;
        try { return Run(win64, args); }
        catch (Exception e)
        {
            Fail("Something went wrong:\n\n" + e.Message);
            return 1;
        }
        finally { WriteLog(); }
    }

    static int Run(string win64, string[] args)
    {
        using (Stream player = OpenPayload("player.zip", "e33coop-player.zip"))
        {
            if (player == null)
            {
                Fail("The coop mod package is missing.\n\nThis exe was built without one: put e33coop-player.zip next to it.");
                return 1;
            }
            using (ZipArchive pkg = new ZipArchive(player, ZipArchiveMode.Read))
            {
                foreach (string need in new[] { "game/dwmapi.dll", "game/ue4ss/UE4SS.dll", "game/ue4ss/Mods/E33Coop/dlls/main.dll" })
                    if (Find(pkg, need) == null) { Fail("The coop mod package is incomplete (" + need + " is missing)."); return 1; }
                string version = ReadEntry(pkg, "game/ue4ss/Mods/E33Coop/version.txt").Trim();

                if (win64 == null || !IsWin64(win64)) win64 = FindGame();
                if (win64 == null) win64 = PickGame();
                if (win64 == null) return 1;
                Note("game: " + win64);

                // Program Files may need admin rights: relaunch elevated once if Win64 is not writable.
                if (!CanWrite(win64))
                {
                    if (Array.IndexOf(args, "--elevated") >= 0) { Fail("Cannot write to the game folder, even as administrator:\n" + win64); return 1; }
                    pkg.Dispose();
                    return Relaunch(win64) ? 0 : 1;
                }

                string gameRoot = Path.GetFullPath(Path.Combine(win64, @"..\..\.."));
                string paksRoot = Path.Combine(gameRoot, @"Sandfall\Content\Paks");
                bool oe = Directory.Exists(Path.Combine(win64, @"ue4ss\Mods\OnlineExpedition"));
                using (Stream modStream = OpenPayload("mods.zip", null))
                {
                    Bundle mods = new Bundle(modStream == null ? null : new ZipArchive(modStream, ZipArchiveMode.Read));
                    List<string> extra = ExtraPaks(paksRoot, mods.PakKeep);
                    List<string> loaders = OtherLoaders(win64, mods);
                    string plan = "Game folder:\n" + win64 + "\n\nThis will:\n" +
                        (oe ? "• remove Online Expedition\n" : "• (Online Expedition is not installed here)\n") +
                        "• install the coop mod (fork) " + (version.Length > 0 ? version : "") + "\n" +
                        (mods.Names.Count > 0 ? "• install these mods: " + string.Join(", ", mods.Names) + "\n" : "• install no other mods\n") +
                        (extra.Count > 0 ? "• remove other pak mods: " + string.Join(", ", extra) + "\n" : "") +
                        "\nThe old mod files are deleted. Your saves are not touched.\n\nContinue?";
                    if (!Yes && MessageBox.Show(plan, Title, MessageBoxButtons.OKCancel, MessageBoxIcon.Question) != DialogResult.OK) return 1;

                    if (!WaitGameClosed()) return 1;

                    // Old files parked here during the install only (same folder: instant move, and put back on failure).
                    string backup = Path.Combine(win64, "e33coop-old-" + DateTime.Now.ToString("yyyyMMdd-HHmmss"));
                    List<string> moved = new List<string>();
                    try
                    {
                        MoveAside(win64, backup, moved);
                        Install(pkg, win64, backup);
                        mods.InstallFiles(gameRoot, win64);
                        mods.EnableUe4ssMods(win64);
                    }
                    catch (Exception e)
                    {
                        Note("install failed: " + e);
                        Restore(win64, backup, moved);
                        Fail("Install failed, the game folder was put back as it was:\n\n" + e.Message +
                             "\n\nClose the game (and its crash reporter) and any Explorer window open in the game folder, then try again.");
                        return 1;
                    }
                    RemoveOld(win64);
                    try { SyncPaks(paksRoot, mods); }
                    catch (Exception e)
                    {
                        Note("paks failed: " + e);
                        Fail("The coop mod is installed, but the pak mods could not be set up:\n\n" + e.Message +
                             "\n\nClose the game and any Explorer window open in the game folder, then run this again.");
                        return 1;
                    }
                    finally { mods.Dispose(); }
                    Note("done");
                    if (!Yes) MessageBox.Show("Done!" + (oe ? " Online Expedition was removed and the" : " The") + " coop mod " + version + " is installed" +
                        (mods.Names.Count > 0 ? ", with: " + string.Join(", ", mods.Names) : "") + ".\n\n" +
                        "Start the game normally from Steam.\n• To invite: load your game, then F7.\n• To join: at the main menu, F7, or accept the Steam invite.\n• In-game options: F9.\n\n" +
                        (loaders.Count > 0 ? "Heads-up: other mod loaders were found and left alone (" + string.Join(", ", loaders) +
                            "). The coop mod doesn't check these, so make sure all of you have the same ones.\n\n" : "") +
                        "Have fun!",
                        Title, MessageBoxButtons.OK, MessageBoxIcon.Information);
                    return 0;
                }
            }
        }
    }
    // --- Payload ---------------------------------------------------------------------------------------------------
    static Stream OpenPayload(string resource, string besideExe)
    {
        Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(resource);
        if (s != null) { Note("payload " + resource + ": embedded"); return s; }
        if (besideExe == null) return null;
        string p = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, besideExe);
        if (!File.Exists(p)) return null;
        Note("payload " + resource + ": " + p);
        return File.OpenRead(p);
    }

    static string Norm(string n) { return n.Replace('\\', '/').TrimStart('/'); }

    static ZipArchiveEntry Find(ZipArchive z, string name)
    {
        foreach (ZipArchiveEntry e in z.Entries) if (string.Equals(Norm(e.FullName), name, StringComparison.OrdinalIgnoreCase)) return e;
        return null;
    }

    static string ReadEntry(ZipArchive z, string name)
    {
        ZipArchiveEntry e = Find(z, name);
        if (e == null) return "";
        using (StreamReader r = new StreamReader(e.Open())) return r.ReadToEnd();
    }

    static bool IsPak(string n)
    {
        string x = Path.GetExtension(n).ToLowerInvariant();
        return n.Length > 0 && (x == ".pak" || x == ".ucas" || x == ".utoc");
    }

    // --- Game folder -----------------------------------------------------------------------------------------------
    static bool IsWin64(string p) { return !string.IsNullOrEmpty(p) && File.Exists(Path.Combine(p, GameExe)); }

    static string FindGame()
    {
        List<string> roots = new List<string>();
        foreach (string v in new[] {
            Reg(Registry.CurrentUser, @"Software\Valve\Steam", "SteamPath"),
            Reg(Registry.LocalMachine, @"SOFTWARE\WOW6432Node\Valve\Steam", "InstallPath") })
            if (!string.IsNullOrEmpty(v)) roots.Add(v.Replace('/', '\\'));
        roots.Add(@"C:\Program Files (x86)\Steam");
        List<string> libs = new List<string>(roots);
        foreach (string r in roots)
        {
            string vdf = Path.Combine(r, @"steamapps\libraryfolders.vdf");
            if (!File.Exists(vdf)) continue;
            foreach (Match m in Regex.Matches(File.ReadAllText(vdf), "\"path\"\\s+\"([^\"]+)\""))
                libs.Add(m.Groups[1].Value.Replace(@"\\", @"\"));
        }
        foreach (string l in libs)
        {
            string w = Path.Combine(l, Rel);
            if (IsWin64(w)) return w;
        }
        return null;
    }

    static string Reg(RegistryKey hive, string key, string name)
    {
        try { using (RegistryKey k = hive.OpenSubKey(key)) return k == null ? null : k.GetValue(name) as string; }
        catch { return null; }
    }

    static string PickGame()
    {
        MessageBox.Show("Expedition 33 was not found automatically. Pick the \"Expedition 33\" folder (in steamapps\\common).", Title,
            MessageBoxButtons.OK, MessageBoxIcon.Information);
        using (FolderBrowserDialog d = new FolderBrowserDialog())
        {
            d.Description = "Pick the \"Expedition 33\" game folder (steamapps\\common\\Expedition 33)";
            if (d.ShowDialog() != DialogResult.OK) return null;
            foreach (string c in new[] { Path.Combine(d.SelectedPath, @"Sandfall\Binaries\Win64"), Path.Combine(d.SelectedPath, @"Binaries\Win64"), d.SelectedPath })
                if (IsWin64(c)) return c;
        }
        Fail("That is not the game folder (it should contain the Sandfall folder).");
        return null;
    }

    static bool CanWrite(string dir)
    {
        try
        {
            string t = Path.Combine(dir, "e33coop-write-test.tmp");
            File.WriteAllText(t, "x");
            File.Delete(t);
            return true;
        }
        catch (UnauthorizedAccessException) { return false; }
    }

    static bool Relaunch(string win64)
    {
        try
        {
            ProcessStartInfo si = new ProcessStartInfo(Assembly.GetExecutingAssembly().Location, "--elevated --game \"" + win64 + "\"");
            si.Verb = "runas";
            si.UseShellExecute = true;
            Process.Start(si);
            return true;
        }
        catch (Exception e)
        {
            Fail("The game folder needs administrator rights:\n" + win64 + "\n\n" + e.Message);
            return false;
        }
    }

    static bool WaitGameClosed()
    {
        if (NoWait) return true;
        while (Process.GetProcessesByName(Path.GetFileNameWithoutExtension(GameExe)).Length > 0)
        {
            Note("game is running");
            if (Yes || MessageBox.Show("Expedition 33 is running. Close the game, then click Retry.", Title,
                    MessageBoxButtons.RetryCancel, MessageBoxIcon.Warning) != DialogResult.Retry) return false;
            System.Threading.Thread.Sleep(2000);   // time for the game to release its files
        }
        return true;
    }

    // --- Install ---------------------------------------------------------------------------------------------------
    static void MoveAside(string win64, string backup, List<string> moved)
    {
        List<string> names = new List<string> { "dwmapi.dll", "ue4ss" };
        string readme = Path.Combine(win64, "README.txt");
        if (File.Exists(readme) && File.ReadAllText(readme).IndexOf("Online Expedition", StringComparison.OrdinalIgnoreCase) >= 0) names.Add("README.txt");
        foreach (string n in names)
        {
            string src = Path.Combine(win64, n);
            if (!File.Exists(src) && !Directory.Exists(src)) continue;
            Directory.CreateDirectory(backup);
            if (Directory.Exists(src)) Directory.Move(src, Path.Combine(backup, n)); else File.Move(src, Path.Combine(backup, n));
            moved.Add(n);
            Note("moved aside: " + n);
        }
    }

    static void Restore(string win64, string backup, List<string> moved)
    {
        TryDo(delegate { File.Delete(Path.Combine(win64, "dwmapi.dll")); });
        TryDo(delegate { if (Directory.Exists(Path.Combine(win64, "ue4ss"))) Directory.Delete(Path.Combine(win64, "ue4ss"), true); });
        foreach (string n in moved)
        {
            string b = Path.Combine(backup, n), dst = Path.Combine(win64, n);
            TryDo(delegate { if (Directory.Exists(b)) Directory.Move(b, dst); else File.Move(b, dst); });
        }
        TryDo(delegate { Directory.Delete(backup, false); });
    }

    // --- Extra mods bundle ("mods.zip", built by build.ps1 from preExistingMods\) -----------------------------------
    // Laid out like the game folder (Sandfall/...), plus switcher-mods.txt (display names, one per line).
    //  - Sandfall/Content/Paks/... : pak mods, made exact by SyncPaks;
    //  - Sandfall/Binaries/Win64/ue4ss/Mods/<Name>/... : UE4SS mods, enabled in mods.txt (ue4ss\ is replaced on every run,
    //    so nothing stale stays there);
    //  - anything else (e.g. Win64\dsound.dll + ClairObscurFix.asi): copied, and listed in Win64\e33coop-switcher-files.txt
    //    so the next run deletes the ones a newer exe no longer carries.
    const string Manifest = "e33coop-switcher-files.txt";

    sealed class Bundle : IDisposable
    {
        readonly ZipArchive zip;
        public readonly List<string> Names = new List<string>();
        public readonly List<string> PakKeep = new List<string>();      // relative to Paks\, backslashes
        public readonly List<string> Loose = new List<string>();        // relative to the game root, backslashes
        public readonly List<string> Ue4ssMods = new List<string>();
        public bool LogicMods;

        public Bundle(ZipArchive z)
        {
            zip = z;
            if (z == null) return;
            foreach (string l in ReadEntry(z, "switcher-mods.txt").Split('\n')) if (l.Trim().Length > 0) Names.Add(l.Trim());
            foreach (ZipArchiveEntry e in z.Entries)
            {
                string n = Norm(e.FullName);
                if (n.EndsWith("/") || !n.StartsWith("Sandfall/", StringComparison.OrdinalIgnoreCase)) continue;
                string w = n.Replace('/', '\\');
                const string paks = @"Sandfall\Content\Paks\", ue4ss = @"Sandfall\Binaries\Win64\ue4ss\Mods\";
                if (w.StartsWith(paks, StringComparison.OrdinalIgnoreCase))
                {
                    string rel = w.Substring(paks.Length);
                    PakKeep.Add(rel);
                    if (rel.StartsWith(@"LogicMods\", StringComparison.OrdinalIgnoreCase)) LogicMods = true;
                }
                else if (w.StartsWith(ue4ss, StringComparison.OrdinalIgnoreCase))
                {
                    string mod = w.Substring(ue4ss.Length).Split('\\')[0];
                    if (!Ue4ssMods.Contains(mod)) Ue4ssMods.Add(mod);
                }
                else if (!w.StartsWith(@"Sandfall\Binaries\Win64\ue4ss\", StringComparison.OrdinalIgnoreCase)) Loose.Add(w);
            }
        }

        public bool Keeps(string rel) { return PakKeep.Exists(k => string.Equals(k, rel, StringComparison.OrdinalIgnoreCase)); }

        // Everything but the paks (SyncPaks does those after the old ones are gone).
        public void InstallFiles(string gameRoot, string win64)
        {
            // Loose files the previous run installed and this bundle no longer carries.
            string man = Path.Combine(win64, Manifest);
            if (File.Exists(man))
                foreach (string l in File.ReadAllLines(man))
                {
                    string rel = l.Trim();
                    if (rel.Length == 0 || Loose.Exists(x => string.Equals(x, rel, StringComparison.OrdinalIgnoreCase))) continue;
                    string p = Path.GetFullPath(Path.Combine(gameRoot, rel));
                    if (p.StartsWith(gameRoot, StringComparison.OrdinalIgnoreCase) && File.Exists(p)) { File.Delete(p); Note("mod file deleted: " + rel); }
                }
            Extract(gameRoot, false);
            File.WriteAllLines(man, Loose.ToArray());
        }

        public void ExtractPaks(string gameRoot) { Extract(gameRoot, true); }

        void Extract(string gameRoot, bool paks)
        {
            if (zip == null) return;
            string root = gameRoot.TrimEnd('\\') + "\\";
            foreach (ZipArchiveEntry e in zip.Entries)
            {
                string n = Norm(e.FullName);
                if (n.EndsWith("/") || !n.StartsWith("Sandfall/", StringComparison.OrdinalIgnoreCase)) continue;
                if (n.StartsWith("Sandfall/Content/Paks/", StringComparison.OrdinalIgnoreCase) != paks) continue;
                string dst = Path.GetFullPath(Path.Combine(root, n.Replace('/', '\\')));
                if (!dst.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new Exception("bad path in the mods bundle: " + n);
                Directory.CreateDirectory(Path.GetDirectoryName(dst));
                if (File.Exists(dst)) File.SetAttributes(dst, FileAttributes.Normal);
                e.ExtractToFile(dst, true);
                Note("mod file: " + n);
            }
        }

        // mods.txt comes from the coop package: add the bundle's UE4SS mods, and BPModLoaderMod for LogicMods paks
        // (it spawns their ModActor). The coop handshake compares the enabled entries, the same on every PC.
        public void EnableUe4ssMods(string win64)
        {
            List<string> on = new List<string>(Ue4ssMods);
            if (LogicMods) on.Add("BPModLoaderMod");
            if (on.Count == 0) return;
            string path = Path.Combine(win64, @"ue4ss\Mods\mods.txt");
            List<string> lines = new List<string>(File.Exists(path) ? File.ReadAllLines(path) : new string[0]);
            foreach (string m in on)
            {
                int i = lines.FindIndex(l => Regex.IsMatch(l, "^\\s*" + Regex.Escape(m) + "\\s*:", RegexOptions.IgnoreCase));
                if (i >= 0) lines[i] = m + " : 1"; else lines.Add(m + " : 1");
                Note("mods.txt: " + m + " : 1");
            }
            File.WriteAllLines(path, lines.ToArray());
        }

        public void Dispose() { if (zip != null) zip.Dispose(); }
    }

    // --- Pak mods: the same set on every PC -------------------------------------------------------------------------
    // The coop handshake compares the .pak files in Paks\~mods and Paks\LogicMods (native/sync/coop.cpp,
    // read_gameplay_mods). The game also mounts any other pak under Paks\, so loose mod paks next to the game's own
    // files count too. After a run: ~mods and LogicMods hold exactly the bundle's paks, and Paks\ holds only the game's
    // own files (global.*, pakchunk*-Windows.*) besides those two folders. Everything else is deleted.
    static readonly Regex GameFile = new Regex(@"^(global\.(ucas|utoc)|pakchunk\d+(optional)?-Windows\.(pak|ucas|utoc|sig))$", RegexOptions.IgnoreCase);

    // Paths (relative to Paks\) that SyncPaks deletes.
    static List<string> StrayPaks(string paksRoot, List<string> keep)
    {
        List<string> o = new List<string>();
        if (!Directory.Exists(paksRoot)) return o;
        foreach (string f in Directory.GetFiles(paksRoot))
            if (!GameFile.IsMatch(Path.GetFileName(f))) o.Add(Path.GetFileName(f));
        foreach (string d in Directory.GetDirectories(paksRoot))
        {
            string n = Path.GetFileName(d);
            if (!string.Equals(n, "~mods", StringComparison.OrdinalIgnoreCase) && !string.Equals(n, "LogicMods", StringComparison.OrdinalIgnoreCase)) { o.Add(n); continue; }
            foreach (string f in Directory.GetFiles(d))
            {
                string rel = n + "\\" + Path.GetFileName(f);
                if (!keep.Exists(k => string.Equals(k, rel, StringComparison.OrdinalIgnoreCase))) o.Add(rel);
            }
            foreach (string sub in Directory.GetDirectories(d)) o.Add(n + "\\" + Path.GetFileName(sub));
        }
        return o;
    }

    // Readable names of the stray mods for the confirmation (one per pak, folders as is).
    static List<string> ExtraPaks(string paksRoot, List<string> keep)
    {
        List<string> o = new List<string>();
        foreach (string p in StrayPaks(paksRoot, keep))
        {
            string full = Path.Combine(paksRoot, p);
            string label = Directory.Exists(full) ? p + "\\ (folder)" : Path.GetFileNameWithoutExtension(p);
            if (!o.Contains(label)) o.Add(label);
        }
        return o;
    }

    static void SyncPaks(string paksRoot, Bundle mods)
    {
        foreach (string p in StrayPaks(paksRoot, mods.PakKeep))
        {
            string src = Path.Combine(paksRoot, p);
            if (Directory.Exists(src)) Directory.Delete(src, true); else { File.SetAttributes(src, FileAttributes.Normal); File.Delete(src); }
            Note("pak deleted: " + p);
        }
        mods.ExtractPaks(Path.GetFullPath(Path.Combine(paksRoot, @"..\..\..")));
    }

    // Other DLL loaders next to the game exe (ASI loader, ReShade, OptiScaler…) that the bundle doesn't install:
    // only reported, never touched.
    static List<string> OtherLoaders(string win64, Bundle mods)
    {
        List<string> o = new List<string>();
        foreach (string n in new[] { "dinput8.dll", "winmm.dll", "version.dll", "dsound.dll", "xinput1_3.dll", "xinput1_4.dll",
                                     "d3d11.dll", "d3d12.dll", "dxgi.dll", "winhttp.dll", "scripts", "plugins" })
        {
            bool ours = mods.Loose.Exists(x => string.Equals(x, @"Sandfall\Binaries\Win64\" + n, StringComparison.OrdinalIgnoreCase));
            if (!ours && (File.Exists(Path.Combine(win64, n)) || Directory.Exists(Path.Combine(win64, n)))) o.Add(n);
        }
        return o;
    }
    // Deletes the old files parked during this install, plus leftovers: an earlier run that could not delete them, or
    // the official installer's e33coop-backup-<date> folders. A locked file only delays it to the next run.
    static void RemoveOld(string win64)
    {
        List<string> old = new List<string>(Directory.GetDirectories(win64, "e33coop-old-*"));
        old.AddRange(Directory.GetDirectories(win64, "e33coop-backup-*"));
        foreach (string d in old)
        {
            string dir = d;
            TryDo(delegate { Directory.Delete(dir, true); Note("old files deleted: " + dir); });
        }
    }

    static void TryDo(Action a) { try { a(); } catch (Exception e) { Note("restore: " + e.Message); } }

    static void Install(ZipArchive pkg, string win64, string backup)
    {
        string root = Path.GetFullPath(win64).TrimEnd('\\') + "\\";
        int n = 0;
        foreach (ZipArchiveEntry e in pkg.Entries)
        {
            string name = Norm(e.FullName);
            if (!name.StartsWith("game/", StringComparison.OrdinalIgnoreCase) || name.EndsWith("/")) continue;
            string dst = Path.GetFullPath(Path.Combine(root, name.Substring(5).Replace('/', '\\')));
            if (!dst.StartsWith(root, StringComparison.OrdinalIgnoreCase)) throw new Exception("bad path in the package: " + name);
            Directory.CreateDirectory(Path.GetDirectoryName(dst));
            e.ExtractToFile(dst, true);
            n++;
        }
        Note("installed " + n + " files");
        // Player settings: keep the old ones if this PC already had the coop mod, but always updates = off.
        string mod = Path.Combine(win64, @"ue4ss\Mods\E33Coop");
        string old = Path.Combine(backup, @"ue4ss\Mods\E33Coop\settings.ini");
        string text = File.Exists(old) ? File.ReadAllText(old) : DefaultSettings;
        text = Regex.IsMatch(text, @"(?m)^\s*updates\s*=")
            ? Regex.Replace(text, @"(?m)^(\s*updates\s*=).*$", "$1 off")
            : text.TrimEnd() + "\r\nupdates = off\r\n";
        File.WriteAllText(Path.Combine(mod, "settings.ini"), text);
    }

    // Same as release::default_settings_text() (native/common/release.hpp), with updates = off.
    const string DefaultSettings =
        "# Options du mod coop (aussi modifiables en jeu : F9 puis Maj+F9, ou avec l'installateur)\r\n" +
        "# updates : auto | ask | off     off : this fork is shared by hand, never auto-updated from GitHub\r\n" +
        "lang = auto\r\nupdates = off\r\naim_cam = 1\r\nturndep = 1\r\nduo_parry = 1\r\nturn_timer_s = 0\r\n";

    // --- Messages / log --------------------------------------------------------------------------------------------
    static void Note(string s) { Log.AppendLine(DateTime.Now.ToString("HH:mm:ss ") + s); }

    static void Fail(string msg)
    {
        Note("error: " + msg);
        if (!Yes) MessageBox.Show(msg + "\n\nLog: " + LogPath, Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
    }

    static string LogPath { get { return Path.Combine(Path.GetTempPath(), "E33CoopSwitcher.log"); } }

    static void WriteLog() { try { File.AppendAllText(LogPath, Log.ToString()); } catch { } }
}
