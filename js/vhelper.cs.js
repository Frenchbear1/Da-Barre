// C# source of the Windows video helper (compiled once by PowerShell into PulseData/engine/dbvid2.dll).
// One long-lived process that:
//   t  <id> <file> <outBase>      -> Windows' own thumbnail (the Explorer cache, so usually instant) + duration/size
//   r  <job> <exe> <args> <low>   -> runs a program (ffmpeg, curl) and streams its output back line by line
//   k  <job>                      -> stops it
//   g  <job> <gz> <out> <sha256>  -> checks and unpacks a .gz download
// Replies: "t\t<id>\t<1|0>\t<ms>\t<w>\t<h>\t<bytes>", "o|e\t<job>\t<line>", "q\t<job>\t<exit code>".
// Everything is UTF-8 so non-English file names survive, and it all stops when the app closes.
export const HELPER_CS = String.raw`
using System; using System.IO; using System.Text; using System.Threading; using System.Collections.Concurrent;
using System.Runtime.InteropServices; using System.Drawing; using System.Drawing.Imaging; using System.Drawing.Drawing2D;
using System.Diagnostics;
public static class DaBarreVid {
  [StructLayout(LayoutKind.Sequential)] struct SZ { public int cx, cy; }
  [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IImgF { [PreserveSig] int GetImage(SZ s, int f, out IntPtr h); }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
  static extern void SHCreateItemFromParsingName(string p, IntPtr b, [In] ref Guid r, [MarshalAs(UnmanagedType.Interface)] out IImgF v);
  [StructLayout(LayoutKind.Sequential, Pack = 4)] struct PK { public Guid g; public uint p; }
  [StructLayout(LayoutKind.Explicit, Size = 24)] struct PV { [FieldOffset(0)] public ushort vt; [FieldOffset(8)] public long l; }
  [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  interface IPS { void GetCount(out uint c); void GetAt(uint i, out PK k); [PreserveSig] int GetValue(ref PK k, out PV v); void SetValue(ref PK k, ref PV v); void Commit(); }
  [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
  static extern void SHGetPropertyStoreFromParsingName(string p, IntPtr b, int f, [In] ref Guid r, [MarshalAs(UnmanagedType.Interface)] out IPS s);
  [DllImport("ole32.dll")] static extern int PropVariantClear(ref PV v);
  [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr h);

  static TextWriter O; static readonly object L = new object(); static ImageCodecInfo J;
  static readonly ConcurrentDictionary<string, Process> Jobs = new ConcurrentDictionary<string, Process>();
  static void Say(string s) { lock (L) { try { O.Write(s + "\n"); O.Flush(); } catch { Environment.Exit(0); } } }

  static long Num(IPS s, string g, uint p) {
    var k = new PK { g = new Guid(g), p = p }; PV v;
    if (s.GetValue(ref k, out v) != 0) return 0;
    long r = (v.vt == 21 || v.vt == 20) ? v.l : (v.vt == 19 || v.vt == 3) ? (v.l & 0xFFFFFFFF) : 0;
    PropVariantClear(ref v); return r;
  }
  static string Meta(string path) {
    IPS s = null;
    try {
      var iid = typeof(IPS).GUID; SHGetPropertyStoreFromParsingName(path, IntPtr.Zero, 0x40, ref iid, out s);
      long d = Num(s, "64440490-4C8B-11D1-8B70-080036B11A03", 3) / 10000;
      long w = Num(s, "64440491-4C8B-11D1-8B70-080036B11A03", 3), h = Num(s, "64440491-4C8B-11D1-8B70-080036B11A03", 4);
      return d + "\t" + w + "\t" + h;
    } catch { return "0\t0\t0"; } finally { if (s != null) Marshal.ReleaseComObject(s); }
  }
  static void Save(Image src, int W, string file, long q) {
    int w = Math.Min(W, src.Width), h = Math.Max(1, (int)Math.Round(src.Height * (double)w / src.Width));
    using (var bm = new Bitmap(w, h, PixelFormat.Format24bppRgb)) {
      using (var g = Graphics.FromImage(bm)) { g.InterpolationMode = InterpolationMode.HighQualityBicubic; g.DrawImage(src, 0, 0, w, h); }
      var ep = new EncoderParameters(1); ep.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, q);
      var tmp = file + ".tmp"; bm.Save(tmp, J, ep); if (File.Exists(file)) File.Delete(file); File.Move(tmp, file);
    }
  }
  static bool Thumb(string path, string outb) {
    IImgF f = null; IntPtr hb = IntPtr.Zero;
    try {
      var iid = typeof(IImgF).GUID; SHCreateItemFromParsingName(path, IntPtr.Zero, ref iid, out f);
      if (f.GetImage(new SZ { cx = 640, cy = 640 }, 0x9, out hb) != 0 || hb == IntPtr.Zero) return false; // THUMBNAILONLY | BIGGERSIZEOK: never a generic icon
      using (var b = Image.FromHbitmap(hb)) { if (b.Width < 16 || b.Height < 16) return false; Save(b, 640, outb + ".jpg", 82); Save(b, 320, outb + "_s.jpg", 78); }
      return true;
    } catch { return false; } finally { if (hb != IntPtr.Zero) DeleteObject(hb); if (f != null) Marshal.ReleaseComObject(f); }
  }
  static void Run(string job, string exe, string args, bool low) {
    try {
      var psi = new ProcessStartInfo(exe, args) { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true, StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8 };
      var p = new Process { StartInfo = psi };
      p.OutputDataReceived += (s, e) => { if (e.Data != null) Say("o\t" + job + "\t" + e.Data); };
      p.ErrorDataReceived += (s, e) => { if (e.Data != null) Say("e\t" + job + "\t" + e.Data); };
      p.Start(); Jobs[job] = p;
      if (low) { try { p.PriorityClass = ProcessPriorityClass.BelowNormal; } catch { } }
      p.BeginOutputReadLine(); p.BeginErrorReadLine();
      var t = new Thread(() => { p.WaitForExit(); int c = -1; try { c = p.ExitCode; } catch { } Process x; Jobs.TryRemove(job, out x); Say("q\t" + job + "\t" + c); });
      t.IsBackground = true; t.Start();
    } catch (Exception ex) { Say("e\t" + job + "\t" + ex.Message); Say("q\t" + job + "\t-1"); }
  }
  static void Gunzip(string job, string gz, string outp, string sha) {
    var t = new Thread(() => {
      try {
        string h; using (var f = File.OpenRead(gz)) using (var s = System.Security.Cryptography.SHA256.Create()) h = BitConverter.ToString(s.ComputeHash(f)).Replace("-", "");
        if (!string.Equals(h, sha, StringComparison.OrdinalIgnoreCase)) { Say("e\t" + job + "\tchecksum " + h); Say("q\t" + job + "\t3"); return; }
        var tmp = outp + ".part";
        using (var i = File.OpenRead(gz)) using (var g = new System.IO.Compression.GZipStream(i, System.IO.Compression.CompressionMode.Decompress)) using (var o = File.Create(tmp)) g.CopyTo(o);
        if (File.Exists(outp)) File.Delete(outp); File.Move(tmp, outp); File.Delete(gz); Say("q\t" + job + "\t0");
      } catch (Exception ex) { Say("e\t" + job + "\t" + ex.Message); Say("q\t" + job + "\t-1"); }
    });
    t.IsBackground = true; t.Start();
  }
  static void Quit() { foreach (var p in Jobs.Values) { try { p.Kill(); } catch { } } Environment.Exit(0); }

  public static void Serve(int pid) {
    O = new StreamWriter(Console.OpenStandardOutput(), new UTF8Encoding(false));
    foreach (var c in ImageCodecInfo.GetImageEncoders()) if (c.MimeType == "image/jpeg") J = c;
    var q = new BlockingCollection<string[]>();
    for (int i = 0; i < 3; i++) {
      var t = new Thread(() => {
        foreach (var a in q.GetConsumingEnumerable()) {
          string ok = "0"; try { if (a[3] != "" && Thumb(a[2], a[3])) ok = "1"; } catch { }
          long sz = 0; try { sz = new FileInfo(a[2]).Length; } catch { }
          Say("t\t" + a[1] + "\t" + ok + "\t" + Meta(a[2]) + "\t" + sz);
        }
      });
      t.IsBackground = true; t.SetApartmentState(ApartmentState.STA); t.Priority = ThreadPriority.BelowNormal; t.Start();
    }
    var w = new Thread(() => { while (true) { Thread.Sleep(2000); try { Process.GetProcessById(pid); } catch { Quit(); } } });
    w.IsBackground = true; w.Start();
    Say("ready");
    var r = new StreamReader(Console.OpenStandardInput(), new UTF8Encoding(false)); string l;
    while ((l = r.ReadLine()) != null) {
      var a = l.Split('\t');
      if (a[0] == "x") break;
      else if (a[0] == "t" && a.Length >= 4) q.Add(a);
      else if (a[0] == "r" && a.Length >= 5) Run(a[1], a[2], a[3], a[4] == "1");
      else if (a[0] == "k" && a.Length >= 2) { Process p; if (Jobs.TryGetValue(a[1], out p)) { try { p.Kill(); } catch { } } }
      else if (a[0] == "g" && a.Length >= 5) Gunzip(a[1], a[2], a[3], a[4]);
    }
    Quit();
  }
}`;
