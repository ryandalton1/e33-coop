// Minimal UE5 IoStore reader (uncompressed, unencrypted, indexed containers; TOC versions 4-7).
// List files from the directory index and extract a file's chunk bytes.
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public class IoStoreEntry { public string Path; public int TocIndex; public long Offset; public long Length; public string ChunkId; }

public class IoStoreReader
{
    public List<IoStoreEntry> Files = new List<IoStoreEntry>();
    public uint BlockSize; public byte Flags; public int Version;
    long[] blockOff; uint[] blockComp; uint[] blockUncomp; byte[] blockMethod;
    string ucasPath; byte[] ucasBytes;

    static long BE5(byte[] b, int o) { long v = 0; for (int i = 0; i < 5; i++) v = (v << 8) | b[o + i]; return v; }

    public IoStoreReader(string utocPath) : this(File.ReadAllBytes(utocPath), null) { ucasPath = Path.ChangeExtension(utocPath, ".ucas"); }

    // From memory (the switcher build keeps mod files as byte arrays).
    public IoStoreReader(byte[] utoc, byte[] ucas)
    {
        ucasBytes = ucas;
        byte[] b = utoc;
        Version = b[16];
        uint headerSize = BitConverter.ToUInt32(b, 20);
        int entries = (int)BitConverter.ToUInt32(b, 24);
        int cbCount = (int)BitConverter.ToUInt32(b, 28);
        int cbSize = (int)BitConverter.ToUInt32(b, 32);
        int cmCount = (int)BitConverter.ToUInt32(b, 36);
        int cmLen = (int)BitConverter.ToUInt32(b, 40);
        BlockSize = BitConverter.ToUInt32(b, 44);
        int dirSize = (int)BitConverter.ToUInt32(b, 48);
        Flags = b[80];
        int seeds = (int)BitConverter.ToUInt32(b, 84);
        int noHash = (int)BitConverter.ToUInt32(b, 96);
        if ((Flags & 2) != 0) throw new Exception("encrypted container");
        int p = (int)headerSize;
        int idPos = p; p += entries * 12;        // chunk ids (package id 8 bytes + index 2 + pad + type): what the game loads by
        int olPos = p; p += entries * 10;        // offsets/lengths
        if (Version >= 4) p += seeds * 4;        // perfect hash seeds
        if (Version >= 5) p += noHash * 4;       // chunks without perfect hash
        blockOff = new long[cbCount]; blockComp = new uint[cbCount]; blockUncomp = new uint[cbCount]; blockMethod = new byte[cbCount];
        for (int i = 0; i < cbCount; i++)
        {
            int q = p + i * cbSize;
            long off = 0; for (int k = 4; k >= 0; k--) off = (off << 8) | b[q + k];
            blockOff[i] = off;
            blockComp[i] = (uint)(b[q + 5] | b[q + 6] << 8 | b[q + 7] << 16);
            blockUncomp[i] = (uint)(b[q + 8] | b[q + 9] << 8 | b[q + 10] << 16);
            blockMethod[i] = b[q + 11];
        }
        p += cbCount * cbSize;
        p += cmCount * cmLen;
        if ((Flags & 4) != 0) throw new Exception("signed container not supported");
        if ((Flags & 8) == 0) return;            // not indexed
        ParseDirectoryIndex(b, p, dirSize, olPos);
        foreach (var f in Files) f.ChunkId = BitConverter.ToString(b, idPos + f.TocIndex * 12, 12).Replace("-", "");
    }

    static string ReadFString(byte[] b, ref int p)
    {
        int len = BitConverter.ToInt32(b, p); p += 4;
        if (len == 0) return "";
        if (len > 0) { string s = Encoding.ASCII.GetString(b, p, len - 1); p += len; return s; }
        int n = -len; string u = Encoding.Unicode.GetString(b, p, (n - 1) * 2); p += n * 2; return u;
    }

    void ParseDirectoryIndex(byte[] b, int start, int size, int olPos)
    {
        int p = start;
        string mount = ReadFString(b, ref p);
        int nd = BitConverter.ToInt32(b, p); p += 4;
        var dirs = new uint[nd, 4];
        for (int i = 0; i < nd; i++) for (int k = 0; k < 4; k++) { dirs[i, k] = BitConverter.ToUInt32(b, p); p += 4; }
        int nf = BitConverter.ToInt32(b, p); p += 4;
        var files = new uint[nf, 3];
        for (int i = 0; i < nf; i++) for (int k = 0; k < 3; k++) { files[i, k] = BitConverter.ToUInt32(b, p); p += 4; }
        int ns = BitConverter.ToInt32(b, p); p += 4;
        var strings = new string[ns];
        for (int i = 0; i < ns; i++) strings[i] = ReadFString(b, ref p);
        const uint NONE = 0xFFFFFFFF;
        var stack = new Stack<KeyValuePair<uint, string>>();
        stack.Push(new KeyValuePair<uint, string>(0, mount.TrimEnd('/')));
        while (stack.Count > 0)
        {
            var cur = stack.Pop(); uint d = cur.Key; string path = cur.Value;
            for (uint f = dirs[d, 3]; f != NONE; f = files[f, 1])
            {
                int toc = (int)files[f, 2];
                Files.Add(new IoStoreEntry { Path = path + "/" + strings[files[f, 0]], TocIndex = toc,
                    Offset = BE5(b, olPos + toc * 10), Length = BE5(b, olPos + toc * 10 + 5) });
            }
            for (uint c = dirs[d, 1]; c != NONE; c = dirs[c, 2])
                stack.Push(new KeyValuePair<uint, string>(c, path + "/" + strings[dirs[c, 0]]));
        }
    }

    public byte[] Extract(IoStoreEntry e)
    {
        var outp = new byte[e.Length];
        if (ucasBytes != null)
        {
            for (long i = 0; i < e.Length; i++) outp[i] = ucasBytes[FileOffset(e, i)];
            return outp;
        }
        using (var fs = File.OpenRead(ucasPath))
        {
            long done = 0;
            while (done < e.Length)
            {
                long virt = e.Offset + done;
                int blk = (int)(virt / BlockSize);
                long inBlk = virt % BlockSize;
                long n = Math.Min(blockUncomp[blk] - inBlk, e.Length - done);
                if (blockMethod[blk] != 0)
                {
                    if (Decompress == null) throw new Exception("compressed block: set IoStoreReader.Decompress");
                    var comp = new byte[blockComp[blk]];
                    fs.Position = blockOff[blk];
                    int c = 0; while (c < comp.Length) { int k = fs.Read(comp, c, comp.Length - c); if (k <= 0) throw new Exception("short read"); c += k; }
                    byte[] raw = Decompress(comp, (int)blockUncomp[blk]);
                    Array.Copy(raw, inBlk, outp, done, n);
                    done += n;
                    continue;
                }
                fs.Position = blockOff[blk] + inBlk;
                int r = 0; while (r < n) { int k = fs.Read(outp, (int)(done + r), (int)(n - r)); if (k <= 0) throw new Exception("short read"); r += k; }
                done += n;
            }
        }
        return outp;
    }

    // True if a[ai..ai+len) == b[bi..bi+len).
    public static bool RangeEqual(byte[] a, long ai, byte[] b, long bi, long len)
    {
        if (ai < 0 || bi < 0 || ai + len > a.Length || bi + len > b.Length) return false;
        for (long i = 0; i < len; i++) if (a[ai + i] != b[bi + i]) return false;
        return true;
    }

    // Optional block decompressor (compressed bytes, uncompressed size) -> bytes; analysis tools plug Oodle in here.
    public static Func<byte[], int, byte[]> Decompress;

    // Absolute ucas file offset of a byte inside an entry (for in-place patching; uncompressed only).
    public long FileOffset(IoStoreEntry e, long pos)
    {
        long virt = e.Offset + pos;
        int blk = (int)(virt / BlockSize);
        if (blockMethod[blk] != 0) throw new Exception("compressed block not supported");
        return blockOff[blk] + virt % BlockSize;
    }

    // Overwrites bytes of an entry in the in-memory ucas (same length: nothing else in the container moves).
    public void Patch(IoStoreEntry e, long pos, byte[] data)
    {
        if (ucasBytes == null) throw new Exception("Patch needs the in-memory constructor");
        if (pos < 0 || pos + data.Length > e.Length) throw new Exception("patch outside the entry");
        for (int i = 0; i < data.Length; i++) ucasBytes[FileOffset(e, pos + i)] = data[i];
    }
}
