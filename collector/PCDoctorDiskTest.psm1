# PC Doctor disk test - functions.
#
# Used by Test-PCDoctorDisk.ps1. The test itself is the C# class below,
# compiled at run time with Add-Type (no download, no other program). It
# creates one new test file in a new folder on the chosen drive and measures
# reads and writes on it, past Windows' file cache (FILE_FLAG_NO_BUFFERING
# and FILE_FLAG_WRITE_THROUGH, page-aligned buffers). It never opens a file
# it did not create: the file is created new (CREATE_NEW, so an existing file
# is never opened), is deleted by Windows when its last handle closes
# (FILE_FLAG_DELETE_ON_CLOSE, so even a closed window or a killed process
# leaves no test file behind), and every worker thread reaches it through
# its handle (ReOpenFile), never through its path again.
#
# Works on Windows PowerShell 5.1 and PowerShell 7. The C# must stay C# 5:
# Windows PowerShell 5.1 compiles it with the .NET Framework compiler (no
# string interpolation, no tuples, no pattern matching, no "?.", no "=>"
# members). Keep this file plain ASCII.

$ErrorActionPreference = 'Continue'

$script:DiskInvariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:DiskMiB = [int64]1048576
# The test file must leave this much free on the drive: three times its size
# plus 5 GB, so Windows, updates and the page file never run short.
$script:DiskReserveBytes = [int64]5368709120
$script:DiskFolderPrefix = 'PCDoctor-disktest-'
$script:DiskFileName = 'pcdoctor-disktest.dat'
# The tests, in the order they run. Name, block size, threads (one I/O in
# flight per thread, so threads = queue depth), write, random.
$script:DiskTests = @(
    [ordered]@{ name = 'seq_read'; label = 'Sequential read (1 MiB)'; block = 1048576; threads = 1; write = $false; random = $false }
    [ordered]@{ name = 'seq_write'; label = 'Sequential write (1 MiB)'; block = 1048576; threads = 1; write = $true; random = $false }
    [ordered]@{ name = 'rand_read_qd1'; label = 'Random read 4 KiB, QD1'; block = 4096; threads = 1; write = $false; random = $true }
    [ordered]@{ name = 'rand_write_qd1'; label = 'Random write 4 KiB, QD1'; block = 4096; threads = 1; write = $true; random = $true }
    [ordered]@{ name = 'rand_read_qd32'; label = 'Random read 4 KiB, QD32'; block = 4096; threads = 32; write = $false; random = $true }
    [ordered]@{ name = 'rand_write_qd32'; label = 'Random write 4 KiB, QD32'; block = 4096; threads = 32; write = $true; random = $true }
)

$script:DiskTestSource = @'
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using Microsoft.Win32.SafeHandles;

namespace PCDoctorDisk
{
    // The result of one timed test.
    public sealed class TestResult
    {
        public string Name;
        public int BlockBytes;
        public int Threads;
        public bool Write;
        public bool Random;
        public double Seconds;
        public long Ios;
        public long Bytes;
        public double MegabytesPerSecond;   // decimal MB (1,000,000 bytes) per second
        public double Iops;
        public double LatencyMedianMs;
        public double LatencyP99Ms;
        public double LatencyMaxMs;
        public bool Completed;              // ran for its whole time
    }

    // Latency counts in bins about 2.5% wide, so millions of I/Os need no
    // list. Bin i holds latencies whose exp(i/40)-1 microseconds lower bound.
    internal sealed class Histogram
    {
        public const int Bins = 800;
        public readonly long[] Counts = new long[Bins];
        public long Max;

        public void Add(double microseconds)
        {
            if (microseconds < 0) microseconds = 0;
            int bin = (int)(Math.Log(1.0 + microseconds) * 40.0);
            if (bin >= Bins) bin = Bins - 1;
            Counts[bin]++;
            long whole = (long)microseconds;
            if (whole > Max) Max = whole;
        }

        public void Merge(Histogram other)
        {
            for (int i = 0; i < Bins; i++) Counts[i] += other.Counts[i];
            if (other.Max > Max) Max = other.Max;
        }

        // The latency below which this fraction of the I/Os finished, in
        // microseconds (the middle of its bin). 0 with no I/Os.
        public double Percentile(double fraction)
        {
            long total = 0;
            for (int i = 0; i < Bins; i++) total += Counts[i];
            if (total == 0) return 0;
            long wanted = (long)Math.Ceiling(fraction * total);
            if (wanted < 1) wanted = 1;
            long seen = 0;
            for (int i = 0; i < Bins; i++)
            {
                seen += Counts[i];
                if (seen >= wanted)
                {
                    double value = Math.Exp((i + 0.5) / 40.0) - 1.0;
                    return Math.Min(value, (double)Max + 1.0);
                }
            }
            return Max;
        }
    }

    public static class Native
    {
        public const uint GENERIC_READ = 0x80000000;
        public const uint GENERIC_WRITE = 0x40000000;
        public const uint DELETE = 0x00010000;
        public const uint FILE_SHARE_READ = 1;
        public const uint FILE_SHARE_WRITE = 2;
        public const uint FILE_SHARE_DELETE = 4;
        public const uint CREATE_NEW = 1;
        public const uint FILE_ATTRIBUTE_NORMAL = 0x80;
        public const uint FILE_FLAG_WRITE_THROUGH = 0x80000000;
        public const uint FILE_FLAG_NO_BUFFERING = 0x20000000;
        public const uint FILE_FLAG_DELETE_ON_CLOSE = 0x04000000;
        public const uint MEM_COMMIT = 0x1000;
        public const uint MEM_RESERVE = 0x2000;
        public const uint MEM_RELEASE = 0x8000;
        public const uint PAGE_READWRITE = 0x04;

        [StructLayout(LayoutKind.Sequential)]
        public struct Overlapped
        {
            public IntPtr Internal;
            public IntPtr InternalHigh;
            public uint Offset;
            public uint OffsetHigh;
            public IntPtr Event;
        }

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr security,
            uint disposition, uint flags, IntPtr template);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern SafeFileHandle ReOpenFile(SafeFileHandle original, uint access, uint share, uint flags);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool ReadFile(SafeFileHandle file, IntPtr buffer, uint count, out uint done, ref Overlapped overlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool WriteFile(SafeFileHandle file, IntPtr buffer, uint count, out uint done, ref Overlapped overlapped);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool CreateDirectoryW(string path, IntPtr security);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern bool RemoveDirectoryW(string path);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern uint GetFinalPathNameByHandleW(SafeFileHandle file, StringBuilder path, uint size, uint flags);

        [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        public static extern uint GetLongPathNameW(string shortPath, StringBuilder longPath, uint size);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint type, uint protect);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool VirtualFree(IntPtr address, UIntPtr size, uint type);
    }

    // Thrown for a read or write Windows refused; carries the Windows error code.
    public sealed class DiskIoException : Exception
    {
        public readonly int Code;
        public DiskIoException(int code, string message) : base(message) { Code = code; }
    }

    public sealed class Tester
    {
        public const int PageBytes = 4096;

        // Set before Start().
        public string Folder;               // full path of the new folder, e.g. C:\PCDoctor-disktest-<hex>
        public long FileBytes = 1073741824;
        public double SecondsPerTest = 10;
        public bool QueueDepth32 = true;
        public ulong Seed = 0x9E3779B97F4A7C15UL;
        public string[] TestNames = new string[] { "seq_read", "seq_write", "rand_read_qd1", "rand_write_qd1", "rand_read_qd32", "rand_write_qd32" };
        public int[] TestBlocks = new int[] { 1048576, 1048576, 4096, 4096, 4096, 4096 };
        public int[] TestThreads = new int[] { 1, 1, 1, 1, 32, 32 };
        public bool[] TestWrites = new bool[] { false, true, false, true, false, true };
        public bool[] TestRandom = new bool[] { false, false, true, true, true, true };
        // For the tests: turn the verify tag of one page to a wrong value
        // after the file is prepared, so the read tests must find it.
        public long CorruptPage = -1;

        private volatile string phase = "starting";
        private volatile string currentTest = "";
        private volatile bool stopRequested;
        private volatile bool finished;
        private readonly ManualResetEvent done = new ManualResetEvent(false);
        private readonly object sync = new object();
        private readonly List<TestResult> results = new List<TestResult>();
        private SafeFileHandle keeper;
        private long phaseStartTicks;
        private long[] liveBytes = new long[0];
        private long prepareWritten;
        private int testIndex;
        private int testCount;

        public string StopReason;           // null, "stopped", "error"
        public string ErrorText;
        public int ErrorCode;               // Windows error code of a failed read or write, else 0
        public string ErrorTest;            // the test it happened in ("prepare" for the first write)
        public long VerifyErrors;           // pages that read back with another page's tag
        public long FirstVerifyErrorOffset = -1;
        public string FirstVerifyErrorTest;
        public bool FolderCreated;
        public bool FileCreated;
        public bool FolderRemoved;
        public double PrepareSeconds;
        public double PrepareMegabytesPerSecond;
        public bool PrepareCompleted;
        public string FinalPath;

        public string Phase { get { return phase; } }
        public string CurrentTest { get { return currentTest; } }
        public bool IsFinished { get { return finished; } }
        public string FilePath { get { return System.IO.Path.Combine(Folder, "pcdoctor-disktest.dat"); } }

        public TestResult[] Results { get { lock (sync) { return results.ToArray(); } } }

        // 0-100 over the whole run: preparing the file counts as one test.
        public double Percent
        {
            get
            {
                int count = testCount + 1;
                if (finished) return 100;
                if (phase == "preparing")
                {
                    return FileBytes > 0 ? 100.0 * Interlocked.Read(ref prepareWritten) / FileBytes / count : 0;
                }
                if (phase == "testing")
                {
                    double part = Math.Min(1.0, ElapsedInPhase() / Math.Max(0.1, SecondsPerTest));
                    return 100.0 * (1 + testIndex + part) / count;
                }
                return 0;
            }
        }

        // Speed of the step running now, in decimal MB/s.
        public double CurrentMegabytesPerSecond
        {
            get
            {
                double seconds = ElapsedInPhase();
                if (seconds <= 0) return 0;
                long bytes = 0;
                if (phase == "preparing") bytes = Interlocked.Read(ref prepareWritten);
                else
                {
                    long[] live = liveBytes;
                    for (int i = 0; i < live.Length; i++) bytes += Interlocked.Read(ref live[i]);
                }
                return bytes / seconds / 1000000.0;
            }
        }

        private double ElapsedInPhase()
        {
            long start = Interlocked.Read(ref phaseStartTicks);
            if (start == 0) return 0;
            return (double)(Stopwatch.GetTimestamp() - start) / Stopwatch.Frequency;
        }

        public void Start()
        {
            if (string.IsNullOrEmpty(Folder)) throw new InvalidOperationException("Folder is not set");
            if (FileBytes < 16L * 1048576 || FileBytes % 1048576 != 0) throw new InvalidOperationException("FileBytes must be a whole number of MiB, at least 16");
            Thread thread = new Thread(Run);
            thread.IsBackground = true;
            thread.Name = "PC Doctor disk test";
            thread.Start();
        }

        public bool Wait(int milliseconds) { return done.WaitOne(milliseconds); }

        public void RequestStop(string reason)
        {
            lock (sync) { if (StopReason == null) StopReason = reason; }
            stopRequested = true;
        }

        private void Fail(string test, int code, string text)
        {
            lock (sync)
            {
                if (ErrorText == null)
                {
                    ErrorTest = test;
                    ErrorCode = code;
                    ErrorText = text;
                }
                StopReason = "error";
            }
            stopRequested = true;
        }

        private static string Win32Text(int code)
        {
            try { return new Win32Exception(code).Message + " (Windows error " + code + ")"; }
            catch { return "Windows error " + code; }
        }

        private void Run()
        {
            try
            {
                testCount = 0;
                for (int i = 0; i < TestNames.Length; i++) if (QueueDepth32 || TestThreads[i] == 1) testCount++;
                phase = "creating";
                CreateFile();
                if (!stopRequested)
                {
                    phase = "preparing";
                    Prepare();
                }
                if (!stopRequested && CorruptPage >= 0) Corrupt(CorruptPage);
                int index = 0;
                for (int i = 0; i < TestNames.Length && !stopRequested; i++)
                {
                    if (!QueueDepth32 && TestThreads[i] > 1) continue;
                    testIndex = index++;
                    currentTest = TestNames[i];
                    phase = "testing";
                    TestResult r = RunTest(TestNames[i], TestBlocks[i], TestThreads[i], TestWrites[i], TestRandom[i]);
                    lock (sync) { results.Add(r); }
                }
            }
            catch (DiskIoException e) { Fail(currentTest == "" ? "prepare" : currentTest, e.Code, e.Message); }
            catch (Exception e) { Fail(currentTest == "" ? "prepare" : currentTest, 0, e.Message); }
            finally
            {
                phase = "cleaning up";
                Cleanup();
                phase = "finished";
                finished = true;
                done.Set();
            }
        }

        private void CreateFile()
        {
            if (!Native.CreateDirectoryW(Folder, IntPtr.Zero))
            {
                int code = Marshal.GetLastWin32Error();
                throw new DiskIoException(code, "Could not create the test folder: " + Win32Text(code));
            }
            FolderCreated = true;
            // Shared for reading and writing (the worker handles), never for
            // delete: nobody can rename or delete it while the test runs.
            keeper = Native.CreateFileW(FilePath, Native.GENERIC_READ | Native.GENERIC_WRITE | Native.DELETE,
                Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE, IntPtr.Zero, Native.CREATE_NEW,
                Native.FILE_ATTRIBUTE_NORMAL | Native.FILE_FLAG_NO_BUFFERING | Native.FILE_FLAG_WRITE_THROUGH | Native.FILE_FLAG_DELETE_ON_CLOSE,
                IntPtr.Zero);
            if (keeper.IsInvalid)
            {
                int code = Marshal.GetLastWin32Error();
                throw new DiskIoException(code, "Could not create the test file: " + Win32Text(code));
            }
            FileCreated = true;
            // The file must be where it was asked for: a folder swapped for a
            // link to somewhere else between the two steps is refused.
            StringBuilder path = new StringBuilder(1024);
            uint length = Native.GetFinalPathNameByHandleW(keeper, path, (uint)path.Capacity, 0);
            if (length == 0 || length >= path.Capacity)
            {
                throw new InvalidOperationException("Could not check where the test file was created.");
            }
            string final = path.ToString();
            if (final.StartsWith(@"\\?\", StringComparison.Ordinal)) final = final.Substring(4);
            FinalPath = final;
            // The folder's long name: a folder given with an 8.3 short name
            // (a temp folder in the tests) is the same folder.
            string expected = FilePath;
            StringBuilder longFolder = new StringBuilder(1024);
            uint longLength = Native.GetLongPathNameW(Folder, longFolder, (uint)longFolder.Capacity);
            if (longLength > 0 && longLength < longFolder.Capacity)
            {
                expected = System.IO.Path.Combine(longFolder.ToString(), "pcdoctor-disktest.dat");
            }
            if (!string.Equals(final, FilePath, StringComparison.OrdinalIgnoreCase) &&
                !string.Equals(final, expected, StringComparison.OrdinalIgnoreCase))
            {
                throw new InvalidOperationException("The test file was not created where it should be (the drive letter may be a SUBST or the folder was changed); nothing was tested.");
            }
        }

        private SafeFileHandle Open()
        {
            SafeFileHandle handle = Native.ReOpenFile(keeper, Native.GENERIC_READ | Native.GENERIC_WRITE,
                Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE | Native.FILE_SHARE_DELETE,
                Native.FILE_FLAG_NO_BUFFERING | Native.FILE_FLAG_WRITE_THROUGH);
            if (handle.IsInvalid)
            {
                int code = Marshal.GetLastWin32Error();
                throw new DiskIoException(code, "Could not open the test file again: " + Win32Text(code));
            }
            return handle;
        }

        private static IntPtr Allocate(int bytes)
        {
            IntPtr buffer = Native.VirtualAlloc(IntPtr.Zero, new UIntPtr((uint)bytes), Native.MEM_COMMIT | Native.MEM_RESERVE, Native.PAGE_READWRITE);
            if (buffer == IntPtr.Zero) throw new OutOfMemoryException("Could not allocate an aligned buffer");
            return buffer;
        }

        private static void Free(IntPtr buffer)
        {
            if (buffer != IntPtr.Zero) Native.VirtualFree(buffer, UIntPtr.Zero, Native.MEM_RELEASE);
        }

        private static ulong Next(ref ulong state)
        {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            return state;
        }

        // Random bytes (so a drive that compresses data cannot cheat), the
        // same for every page of a run.
        private void Fill(IntPtr buffer, int bytes)
        {
            byte[] page = new byte[PageBytes];
            ulong state = Seed | 1UL;
            for (int i = 0; i < PageBytes; i += 8)
            {
                ulong value = Next(ref state);
                for (int b = 0; b < 8; b++) page[i + b] = (byte)(value >> (8 * b));
            }
            for (int offset = 0; offset < bytes; offset += PageBytes) Marshal.Copy(page, 0, buffer + offset, PageBytes);
        }

        // Every 4 KiB page of the file starts with its own tag (its page
        // number mixed with the run's seed), written by every write. A read
        // that brings back another tag got the wrong data from the drive.
        private long Tag(long page) { return (long)((ulong)page * 0x9E3779B97F4A7C15UL ^ Seed); }

        private void TagPages(IntPtr buffer, int bytes, long fileOffset)
        {
            long first = fileOffset / PageBytes;
            for (int offset = 0; offset < bytes; offset += PageBytes) Marshal.WriteInt64(buffer, offset, Tag(first + offset / PageBytes));
        }

        private void CheckPages(IntPtr buffer, int bytes, long fileOffset, string test)
        {
            long first = fileOffset / PageBytes;
            for (int offset = 0; offset < bytes; offset += PageBytes)
            {
                if (Marshal.ReadInt64(buffer, offset) != Tag(first + offset / PageBytes))
                {
                    lock (sync)
                    {
                        VerifyErrors++;
                        if (FirstVerifyErrorOffset < 0) { FirstVerifyErrorOffset = fileOffset + offset; FirstVerifyErrorTest = test; }
                    }
                }
            }
        }

        private static void Io(SafeFileHandle file, IntPtr buffer, int bytes, long offset, bool write)
        {
            Native.Overlapped position = new Native.Overlapped();
            position.Offset = (uint)(offset & 0xFFFFFFFFL);
            position.OffsetHigh = (uint)(offset >> 32);
            uint transferred;
            bool ok = write
                ? Native.WriteFile(file, buffer, (uint)bytes, out transferred, ref position)
                : Native.ReadFile(file, buffer, (uint)bytes, out transferred, ref position);
            if (!ok)
            {
                int code = Marshal.GetLastWin32Error();
                throw new DiskIoException(code, (write ? "A write failed: " : "A read failed: ") + Win32Text(code));
            }
            if (transferred != (uint)bytes)
            {
                throw new DiskIoException(0, (write ? "A write" : "A read") + " moved " + transferred + " of " + bytes + " bytes.");
            }
        }

        // Writes the whole file once, front to back, so every test reads
        // real data that was written to the drive.
        private void Prepare()
        {
            const int block = 1048576;
            IntPtr buffer = Allocate(block);
            try
            {
                Fill(buffer, block);
                Interlocked.Exchange(ref phaseStartTicks, Stopwatch.GetTimestamp());
                long start = Stopwatch.GetTimestamp();
                long offset = 0;
                while (offset < FileBytes && !stopRequested)
                {
                    TagPages(buffer, block, offset);
                    Io(keeper, buffer, block, offset, true);
                    offset += block;
                    Interlocked.Exchange(ref prepareWritten, offset);
                }
                PrepareSeconds = (double)(Stopwatch.GetTimestamp() - start) / Stopwatch.Frequency;
                PrepareCompleted = offset >= FileBytes;
                if (PrepareSeconds > 0) PrepareMegabytesPerSecond = offset / PrepareSeconds / 1000000.0;
                if (!PrepareCompleted && !stopRequested) throw new InvalidOperationException("The test file could not be written in full.");
            }
            finally { Free(buffer); }
        }

        private void Corrupt(long page)
        {
            IntPtr buffer = Allocate(PageBytes);
            try
            {
                Fill(buffer, PageBytes);
                Marshal.WriteInt64(buffer, 0, Tag(page) ^ 0x10);
                Io(keeper, buffer, PageBytes, page * PageBytes, true);
            }
            finally { Free(buffer); }
        }

        private TestResult RunTest(string name, int block, int threads, bool write, bool random)
        {
            TestResult result = new TestResult();
            result.Name = name;
            result.BlockBytes = block;
            result.Threads = threads;
            result.Write = write;
            result.Random = random;
            Histogram[] histograms = new Histogram[threads];
            long[] ios = new long[threads];
            long[] live = new long[threads];
            long[] endTicks = new long[threads];
            Exception[] failures = new Exception[threads];
            Thread[] workers = new Thread[threads];
            long blocks = FileBytes / block;
            long startTicks = Stopwatch.GetTimestamp();
            long deadline = startTicks + (long)(SecondsPerTest * Stopwatch.Frequency);
            liveBytes = live;
            Interlocked.Exchange(ref phaseStartTicks, startTicks);
            for (int t = 0; t < threads; t++)
            {
                int me = t;
                histograms[me] = new Histogram();
                workers[me] = new Thread(delegate ()
                {
                    SafeFileHandle file = null;
                    IntPtr buffer = IntPtr.Zero;
                    try
                    {
                        file = Open();
                        buffer = Allocate(block);
                        Fill(buffer, block);
                        ulong state = (Seed ^ ((ulong)(me + 1) * 0xBF58476D1CE4E5B9UL)) | 1UL;
                        // Sequential threads each start in their own part of the file.
                        long position = (blocks * me / threads) * block;
                        double toMicro = 1000000.0 / Stopwatch.Frequency;
                        Histogram histogram = histograms[me];
                        while (!stopRequested)
                        {
                            long now = Stopwatch.GetTimestamp();
                            if (now >= deadline) break;
                            long offset;
                            if (random) offset = (long)(Next(ref state) % (ulong)blocks) * block;
                            else
                            {
                                offset = position;
                                position += block;
                                if (position + block > FileBytes) position = 0;
                            }
                            if (write) TagPages(buffer, block, offset);
                            long before = Stopwatch.GetTimestamp();
                            Io(file, buffer, block, offset, write);
                            long after = Stopwatch.GetTimestamp();
                            histogram.Add((after - before) * toMicro);
                            if (!write) CheckPages(buffer, block, offset, name);
                            ios[me]++;
                            Interlocked.Add(ref live[me], block);
                        }
                    }
                    catch (Exception e) { failures[me] = e; stopRequested = true; }
                    finally
                    {
                        endTicks[me] = Stopwatch.GetTimestamp();
                        Free(buffer);
                        if (file != null) file.Dispose();
                    }
                });
                workers[me].IsBackground = true;
                workers[me].Start();
            }
            for (int t = 0; t < threads; t++) workers[t].Join();
            long end = startTicks;
            for (int t = 0; t < threads; t++) if (endTicks[t] > end) end = endTicks[t];
            Histogram all = new Histogram();
            long totalIos = 0;
            for (int t = 0; t < threads; t++) { all.Merge(histograms[t]); totalIos += ios[t]; }
            result.Seconds = (double)(end - startTicks) / Stopwatch.Frequency;
            result.Ios = totalIos;
            result.Bytes = totalIos * block;
            if (result.Seconds > 0)
            {
                result.MegabytesPerSecond = result.Bytes / result.Seconds / 1000000.0;
                result.Iops = totalIos / result.Seconds;
            }
            result.LatencyMedianMs = all.Percentile(0.5) / 1000.0;
            result.LatencyP99Ms = all.Percentile(0.99) / 1000.0;
            result.LatencyMaxMs = all.Max / 1000.0;
            result.Completed = !stopRequested;
            for (int t = 0; t < threads; t++)
            {
                if (failures[t] == null) continue;
                DiskIoException io = failures[t] as DiskIoException;
                Fail(name, io != null ? io.Code : 0, failures[t].Message);
                break;
            }
            return result;
        }

        private void Cleanup()
        {
            // Closing the last handle deletes the file (FILE_FLAG_DELETE_ON_CLOSE).
            if (keeper != null) { try { keeper.Dispose(); } catch { } keeper = null; }
            if (!FolderCreated) return;
            // Removes the folder only when it is empty. A virus scanner that
            // still holds the file can delay the delete for a moment.
            for (int attempt = 0; attempt < 20; attempt++)
            {
                if (Native.RemoveDirectoryW(Folder)) { FolderRemoved = true; return; }
                Thread.Sleep(250);
            }
        }
    }
}
'@

function Initialize-PCDoctorDiskTester {
    # Compiles the test once per PowerShell process. Elevated on Windows
    # PowerShell 5.1 it compiles through Add-PCDoctorType (the collector
    # module), in a folder only administrators can write to.
    if ('PCDoctorDisk.Tester' -as [type]) { return }
    if (Get-Command -Name Add-PCDoctorType -ErrorAction SilentlyContinue) {
        Add-PCDoctorType -Source $script:DiskTestSource
    } else {
        Add-Type -TypeDefinition $script:DiskTestSource -ErrorAction Stop
    }
}

function Get-PCDoctorDiskTestSource { $script:DiskTestSource }

function Get-PCDoctorDiskTestList {
    # The tests in the order they run (without the two QD32 tests when
    # -NoQueueDepth32 is given). Returns an array of ordered dictionaries.
    param([switch]$NoQueueDepth32)
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($test in $script:DiskTests) {
        if ($NoQueueDepth32 -and [int]$test.threads -gt 1) { continue }
        $list.Add($test)
    }
    return , $list.ToArray()
}

function ConvertTo-PCDoctorDiskTestLetter {
    # "c", "C:", "C:\" -> "C". Anything else -> $null.
    param([string]$Drive)
    if ([string]::IsNullOrWhiteSpace($Drive)) { return $null }
    $text = $Drive.Trim()
    if ($text -cnotmatch '^[A-Za-z](:\\?)?\z') { return $null }
    return $text.Substring(0, 1).ToUpperInvariant()
}

function Get-PCDoctorDiskTestSpace {
    # Whether the drive has room for the test file: free space must be at
    # least three times the file plus 5 GB.
    param([int64]$FreeBytes, [int64]$FileBytes)
    $needed = [int64]3 * $FileBytes + $script:DiskReserveBytes
    return [ordered]@{
        free_bytes   = $FreeBytes
        file_bytes   = $FileBytes
        needed_bytes = $needed
        enough       = ($FreeBytes -ge $needed)
    }
}

function Test-PCDoctorDiskTestDriveType {
    # Only a drive in this PC or a USB drive: not a network share, a CD/DVD
    # or a RAM disk. Returns $null when it can be tested, else the reason.
    param([string]$DriveType, [string]$FileSystem)
    switch ($DriveType) {
        'Fixed' { }
        'Removable' { }
        'Network' { return 'It is a network drive. Test the disk on the PC it belongs to.' }
        'CDRom' { return 'It is a CD or DVD drive.' }
        'Ram' { return 'It is a RAM disk.' }
        default { return "Windows does not know what kind of drive it is ($DriveType)." }
    }
    if (-not $FileSystem) { return 'It has no file system Windows can write to (not formatted?).' }
    return $null
}

function Get-PCDoctorDiskTestFolder {
    # A new folder at the root of the drive, with a random name.
    param([string]$Letter)
    return ('{0}:\{1}{2}' -f $Letter, $script:DiskFolderPrefix, [guid]::NewGuid().ToString('N'))
}

function Test-PCDoctorDiskTestFolderName {
    # The only folder names the disk test makes (and may later remove when empty).
    param([string]$Name)
    return ([string]$Name -cmatch ('^' + [regex]::Escape($script:DiskFolderPrefix) + '[0-9a-f]{32}\z'))
}

function Remove-PCDoctorDiskTestLeftovers {
    # Empty folders an earlier disk test left at the root of the drive (the
    # window was closed during the test: Windows deleted the file, but not
    # the folder). Only empty folders with exactly the test's own name are
    # removed; nothing else is touched. Returns how many were removed.
    param([string]$Root)
    $removed = 0
    $items = @()
    try { $items = @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction Stop) } catch { return 0 }
    foreach ($item in $items) {
        if (-not (Test-PCDoctorDiskTestFolderName -Name $item.Name)) { continue }
        if ($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) { continue }
        try {
            # Not recursive: fails (and keeps it) if anything is inside.
            [System.IO.Directory]::Delete($item.FullName, $false)
            $removed++
        } catch { }
    }
    return $removed
}

function Select-PCDoctorDiskTestDisk {
    # From Get-PCDoctorDisks' result: the volume of this drive letter and
    # the physical disk that holds it (either may be $null).
    param($Disks, [string]$Letter)
    $volume = $null
    foreach ($candidate in @($Disks.volumes)) {
        if ($candidate -and [string]$candidate.drive_letter -eq $Letter) { $volume = $candidate; break }
    }
    $disk = $null
    if ($volume -and $null -ne $volume.disk_number) {
        foreach ($candidate in @($Disks.physical_disks)) {
            if ($candidate -and $null -ne $candidate.number -and [int]$candidate.number -eq [int]$volume.disk_number) { $disk = $candidate; break }
        }
    }
    return [ordered]@{ volume = $volume; disk = $disk }
}

function Select-PCDoctorDiskTestBitLocker {
    # The tested drive's encryption state from Get-PCDoctorBitLocker's
    # answer: protection, conversion and percent_encrypted only, never a key
    # or a volume ID. $null when it was not read or the drive is not listed.
    param($BitLocker, [string]$Letter)
    if ($null -eq $BitLocker -or -not $Letter) { return $null }
    $want = $Letter.Substring(0, 1).ToUpperInvariant() + ':'
    foreach ($entry in @($BitLocker.drives)) {
        if ($null -eq $entry) { continue }
        if ([string]$entry.drive -eq $want) {
            return [ordered]@{
                protection        = $entry.protection
                conversion        = $entry.conversion
                percent_encrypted = $entry.percent_encrypted
            }
        }
    }
    return $null
}

function Format-PCDoctorDiskTestBitLocker {
    # A console warning when BitLocker is encrypting or decrypting the drive:
    # it reads and rewrites the whole drive in the background, so the speeds
    # are not a fair measure. $null in any other state.
    param($State, [string]$Letter)
    if ($null -eq $State) { return $null }
    $conversion = [string]$State.conversion
    if ($conversion -ne 'encrypting' -and $conversion -ne 'decrypting') { return $null }
    $progress = ''
    if ($null -ne $State.percent_encrypted) {
        if ($conversion -eq 'decrypting') { $progress = ' (' + [string]$State.percent_encrypted + '% still encrypted)' }
        else { $progress = ' (' + [string]$State.percent_encrypted + '% done)' }
    }
    return ('BitLocker is {0} {1}:{2}. The drive is busy, so the speeds will be lower than normal. Test again when BitLocker has finished.' -f $conversion, $Letter, $progress)
}

function ConvertTo-PCDoctorDiskTestNumber {
    # A finite number rounded to $Digits places, or $null.
    param($Value, [int]$Digits = 2)
    if ($null -eq $Value) { return $null }
    $number = [double]$Value
    if ([double]::IsNaN($number) -or [double]::IsInfinity($number)) { return $null }
    return [math]::Round($number, $Digits)
}

function ConvertTo-PCDoctorDiskTestResult {
    # One timed test (the C# TestResult, or an object with the same
    # properties) -> one entry of disk_test.results.
    param($Result)
    if ($null -eq $Result) { return $null }
    return [ordered]@{
        block_bytes       = [int]$Result.BlockBytes
        queue_depth       = [int]$Result.Threads
        write             = [bool]$Result.Write
        random            = [bool]$Result.Random
        seconds           = ConvertTo-PCDoctorDiskTestNumber $Result.Seconds 2
        ios               = [int64]$Result.Ios
        bytes             = [int64]$Result.Bytes
        mb_per_s          = ConvertTo-PCDoctorDiskTestNumber $Result.MegabytesPerSecond 1
        iops              = ConvertTo-PCDoctorDiskTestNumber $Result.Iops 0
        latency_median_ms = ConvertTo-PCDoctorDiskTestNumber $Result.LatencyMedianMs 3
        latency_p99_ms    = ConvertTo-PCDoctorDiskTestNumber $Result.LatencyP99Ms 3
        latency_max_ms    = ConvertTo-PCDoctorDiskTestNumber $Result.LatencyMaxMs 3
        completed         = [bool]$Result.Completed
    }
}

function ConvertTo-PCDoctorDiskTestRecord {
    # The manifest's "disk_test" field (docs/run-format.md). -Tester is the
    # finished tester (or an object with the same properties, for the
    # tests); -Selected is Select-PCDoctorDiskTestDisk's answer;
    # -BitLockerStart and -BitLockerEnd are Select-PCDoctorDiskTestBitLocker's
    # answers before and after the test.
    param(
        [string]$Letter,
        [int64]$FileBytes,
        [double]$SecondsPerTest,
        [string[]]$Planned,
        $Tester,
        $Selected,
        [int64]$FreeBytesBefore,
        $BitLockerStart = $null,
        $BitLockerEnd = $null
    )
    $results = [ordered]@{}
    foreach ($name in $Planned) { $results[$name] = $null }
    foreach ($entry in @($Tester.Results)) {
        if ($null -eq $entry) { continue }
        $results[[string]$entry.Name] = ConvertTo-PCDoctorDiskTestResult -Result $entry
    }
    $disk = $null
    $volume = $null
    if ($Selected) { $disk = $Selected.disk; $volume = $Selected.volume }
    $health = $null
    if ($disk) {
        $reliability = $disk.reliability
        $health = [ordered]@{
            health_status            = $disk.health_status
            temperature_c            = $(if ($reliability) { $reliability.temperature_c } else { $null })
            wear_pct                 = $(if ($reliability) { $reliability.wear_pct } else { $null })
            read_errors_uncorrected  = $(if ($reliability) { $reliability.read_errors_uncorrected } else { $null })
            write_errors_uncorrected = $(if ($reliability) { $reliability.write_errors_uncorrected } else { $null })
            power_on_hours           = $(if ($reliability) { $reliability.power_on_hours } else { $null })
        }
    }
    $ioError = $null
    if ($Tester.ErrorText) {
        $ioError = [ordered]@{
            test    = $(if ($Tester.ErrorTest) { [string]$Tester.ErrorTest } else { $null })
            code    = [int]$Tester.ErrorCode
            message = Protect-PCDoctorText -Text ([string]$Tester.ErrorText) -MaxLength 300
        }
    }
    $reason = [string]$Tester.StopReason
    if (-not $reason) { $reason = $null }
    $firstBad = $null
    if ($null -ne $Tester.FirstVerifyErrorOffset -and [int64]$Tester.FirstVerifyErrorOffset -ge 0) { $firstBad = [int64]$Tester.FirstVerifyErrorOffset }
    return [ordered]@{
        drive_letter              = $Letter
        file_bytes                = $FileBytes
        seconds_per_test          = $SecondsPerTest
        unbuffered                = $true
        media_type                = $(if ($disk) { [string]$disk.media_type } else { $null })
        bus_type                  = $(if ($disk) { [string]$disk.bus_type } else { $null })
        disk_name                 = $(if ($disk) { $disk.name } else { $null })
        disk_number               = $(if ($disk) { $disk.number } else { $null })
        file_system               = $(if ($volume) { $volume.file_system } else { $null })
        free_bytes_before         = $FreeBytesBefore
        prepare_seconds           = ConvertTo-PCDoctorDiskTestNumber $Tester.PrepareSeconds 2
        prepare_mb_per_s          = ConvertTo-PCDoctorDiskTestNumber $Tester.PrepareMegabytesPerSecond 1
        prepare_completed         = [bool]$Tester.PrepareCompleted
        results                   = $results
        verify_errors             = [int64]$Tester.VerifyErrors
        first_verify_error_offset = $firstBad
        io_error                  = $ioError
        stop_reason               = $reason
        cleaned_up                = ([bool]$Tester.FolderRemoved -or -not [bool]$Tester.FolderCreated)
        health                    = $health
        bitlocker_start           = $BitLockerStart
        bitlocker_end             = $BitLockerEnd
    }
}

function Format-PCDoctorDiskTestSize {
    # 1073741824 -> "1.0 GB" (1024^3, as Windows shows drive sizes).
    param([int64]$Bytes)
    return ([double]$Bytes / 1073741824).ToString('0.0', $script:DiskInvariant) + ' GB'
}

function Format-PCDoctorDiskTestProgress {
    # The progress line in the console and the PC Doctor window.
    param([double]$Percent, [string]$Phase, [string]$Label, [double]$MegabytesPerSecond)
    $what = $(if ($Phase -eq 'preparing') { 'Writing the test file' } elseif ($Label) { $Label } else { $Phase })
    return ('{0,5}%  {1}  {2} MB/s' -f [math]::Floor($Percent).ToString('0', $script:DiskInvariant), $what,
        $MegabytesPerSecond.ToString('0', $script:DiskInvariant))
}

function Format-PCDoctorDiskTestTable {
    # The result as console lines: one row per test.
    param($Record)
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add(('{0,-26} {1,10} {2,10} {3,12} {4,12}' -f 'Test', 'MB/s', 'IOPS', 'Median ms', '99th % ms'))
    foreach ($test in $script:DiskTests) {
        if (-not $Record.results.Contains($test.name)) { continue }
        $row = $Record.results[$test.name]
        if ($null -eq $row) {
            $lines.Add(('{0,-26} {1,10}' -f $test.label, 'not run'))
            continue
        }
        $lines.Add(('{0,-26} {1,10} {2,10} {3,12} {4,12}' -f $test.label,
                ([double]$row.mb_per_s).ToString('0.0', $script:DiskInvariant),
                ([double]$row.iops).ToString('0', $script:DiskInvariant),
                ([double]$row.latency_median_ms).ToString('0.000', $script:DiskInvariant),
                ([double]$row.latency_p99_ms).ToString('0.000', $script:DiskInvariant)))
    }
    return , $lines.ToArray()
}

function Format-PCDoctorDiskTestVerdict {
    # What the console says at the end, in plain words. Returns lines.
    param($Record)
    $lines = New-Object System.Collections.Generic.List[string]
    if ([int64]$Record.verify_errors -gt 0) {
        $lines.Add("DATA ERRORS: $($Record.verify_errors) block(s) read back with the wrong data. Back up this drive now.")
    }
    if ($Record.io_error) {
        $lines.Add('The test stopped on an error: ' + [string]$Record.io_error.message)
    }
    switch ([string]$Record.stop_reason) {
        'stopped' { $lines.Add('Stopped before the end, as asked; the result covers what ran.') }
        'error' { if (-not $Record.io_error) { $lines.Add('The test stopped on an error (see collector.log).') } }
    }
    if (-not $Record.cleaned_up) {
        $lines.Add('The test folder could not be removed. It holds nothing of yours; delete it by hand if it is still there.')
    }
    if ($lines.Count -eq 0) { $lines.Add('No read or write errors. The diagnosis compares the speeds with what this kind of drive should do.') }
    return , $lines.ToArray()
}

function Test-PCDoctorDiskStopKey {
    # True when Q, Esc or Ctrl+C was pressed in this console. False when
    # there is no console to read (the key is then never seen).
    try {
        while ([Console]::KeyAvailable) {
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::Q -or $key.Key -eq [ConsoleKey]::Escape) { return $true }
            if ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control)) { return $true }
        }
    } catch { }
    return $false
}

Export-ModuleMember -Function *-PCDoctorDisk*
