# PC Doctor memory test - functions.
#
# Used by Test-PCDoctorMemory.ps1. The test itself is the C# class below,
# compiled at run time with Add-Type (no download, no other program). It
# fills most of the free RAM with known patterns on all CPU threads and
# reads them back. It changes nothing on the PC: the memory it borrows is
# given back when it ends (and by Windows if the window is closed).
#
# Works on Windows PowerShell 5.1 and PowerShell 7. The C# must stay C# 5:
# Windows PowerShell 5.1 compiles it with the .NET Framework compiler (no
# string interpolation, no tuples, no pattern matching, no "?.", no "=>"
# members). Keep this file plain ASCII.

$ErrorActionPreference = 'Continue'

$script:MemInvariant = [System.Globalization.CultureInfo]::InvariantCulture
$script:GiB = [int64]1073741824
# One chunk of the test area. A whole number of 128 KiB blocks.
$script:MemChunkBytes = [int64]64MB
# Below this there is too little free memory for a test worth the name.
$script:MemMinimumTestBytes = [int64]256MB
# How many failed reads are kept in the manifest (all are counted).
$script:MemFirstErrorsKept = 20
# A clean result from a test shorter than this is weak evidence: one pass
# on a modern PC takes seconds (14 GB in under 10 s on a DDR5 desktop).
$script:MemShortTestSeconds = 180

$script:MemTestSource = @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.Threading;

namespace PCDoctorMemory
{
    // One word that did not read back as written. Offset is the byte offset
    // inside the test area (not a real address).
    public sealed class Fault
    {
        public int Pass;
        public string Pattern;
        public ulong Expected;
        public ulong Actual;
        public long Offset;

        public ulong Differing { get { return Expected ^ Actual; } }

        public int[] BitNumbers
        {
            get
            {
                List<int> bits = new List<int>();
                ulong diff = Expected ^ Actual;
                for (int b = 0; b < 64; b++)
                {
                    if (((diff >> b) & 1UL) != 0) { bits.Add(b); }
                }
                return bits.ToArray();
            }
        }
    }

    public sealed class Tester
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct MemoryStatusEx
        {
            public uint Length;
            public uint MemoryLoad;
            public ulong TotalPhys;
            public ulong AvailPhys;
            public ulong TotalPageFile;
            public ulong AvailPageFile;
            public ulong TotalVirtual;
            public ulong AvailVirtual;
            public ulong AvailExtendedVirtual;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GlobalMemoryStatusEx(ref MemoryStatusEx status);

        [DllImport("kernel32.dll", SetLastError = true)]
        private static extern IntPtr VirtualAlloc(IntPtr address, UIntPtr size, uint allocationType, uint protect);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool VirtualFree(IntPtr address, UIntPtr size, uint freeType);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool VirtualLock(IntPtr address, UIntPtr size);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool VirtualUnlock(IntPtr address, UIntPtr size);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool SetProcessWorkingSetSize(IntPtr process, IntPtr minimum, IntPtr maximum);

        [DllImport("kernel32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool GetProcessWorkingSetSize(IntPtr process, out IntPtr minimum, out IntPtr maximum);

        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();

        private const uint MemCommit = 0x1000;
        private const uint MemReserve = 0x2000;
        private const uint MemRelease = 0x8000;
        private const uint PageReadWrite = 0x04;

        public const int MaxStoredFaults = 200;
        // Words per block: 128 KiB, copied between the test area and a
        // buffer of this thread with Marshal.Copy (plain memcpy).
        public const int BlockWords = 16384;

        private static readonly string[] patternNames = new string[] {
            "solid zeros", "solid ones", "checkerboard", "checkerboard inverse",
            "walking ones", "walking zeros", "own address", "own address inverse",
            "moving inversions", "random"
        };
        private const int PatternMovingInversions = 8;
        private const int PatternRandom = 9;

        private const int StepWrite = 0;
        private const int StepVerify = 1;
        private const int StepMiFill = 2;
        private const int StepMiUp = 3;
        private const int StepMiDown = 4;
        private const int StepMiVerify = 5;

        private static readonly long fives = unchecked((long)0x5555555555555555UL);
        private static readonly long aces = unchecked((long)0xAAAAAAAAAAAAAAAAUL);

        private sealed class Chunk
        {
            public int Id;
            public IntPtr Address;
            public bool Locked;
        }

        private sealed class Step
        {
            public int Pattern;
            public int Kind;
            public Step(int pattern, int kind) { Pattern = pattern; Kind = kind; }
        }

        private readonly long chunkBytes;
        private readonly long chunkWords;
        private readonly List<Chunk> chunks = new List<Chunk>();
        private readonly List<Fault> faults = new List<Fault>();
        private readonly long[] faultsByPattern = new long[patternNames.Length];
        private readonly long[] faultBits = new long[64];
        private Thread controller;
        private bool lockingTried;
        // The working set limits before the test raised them, put back at the end.
        private bool workingSetSaved;
        private IntPtr savedMinimum;
        private IntPtr savedMaximum;
        // How many faults are in the list; read without the lock so a stick that
        // fails millions of reads does not make every thread queue on it.
        private volatile int faultsStored;

        private volatile bool stopRequested;
        private volatile bool finished;
        private volatile string phase = "not started";
        private volatile string stopReason;
        private volatile string errorText;
        private volatile string workerError;
        private volatile int currentPass;
        private volatile int stepIndex;
        private volatile int stepsPerPass;
        private volatile int chunksInStep;
        private volatile int passesCompleted;
        private long chunksDoneInStep;
        // Pass, step and the chunks done in it change together under this
        // lock, so Percent never sees a new pass or step with the old step's
        // count (a jump ahead by a whole pass).
        private readonly object progressLock = new object();
        private double percentShown;
        private int stepNext;
        private long bytesProcessed;
        private long faultsTotal;
        private long bytesAllocated;
        private long bytesAtStart;
        private long bytesGivenBack;
        private long lockedBytes;
        private long lockedBytesAtStart;
        private long startTimestamp;
        private long endTimestamp;

        public Tester(long chunkBytes)
        {
            if (chunkBytes <= 0 || chunkBytes % (BlockWords * 8L) != 0)
            {
                throw new ArgumentException("chunkBytes must be a positive multiple of 128 KiB");
            }
            this.chunkBytes = chunkBytes;
            this.chunkWords = chunkBytes / 8;
            Threads = Environment.ProcessorCount;
            Seed = 0x243F6A8885A308D3UL;
            TryLock = true;
            FaultPattern = -1;
        }

        // ---- settings, before Start
        public long TargetBytes { get; set; }
        public long ReserveBytes { get; set; }
        public long BackoffBelowBytes { get; set; }
        public long ReleaseUntilBytes { get; set; }
        public int Passes { get; set; }          // at least this many passes; 0 = until stopped
        public double MinSeconds { get; set; }   // and whole passes until this long has run
        public int Threads { get; set; }
        public ulong Seed { get; set; }
        public bool TryLock { get; set; }
        // For the tests only: after the write of this pattern in this pass,
        // flip FaultMask at FaultOffset, as a bad cell would.
        public int FaultPattern { get; set; }
        public int FaultPass { get; set; }
        public long FaultOffset { get; set; }
        public ulong FaultMask { get; set; }

        // ---- what it is doing and what it found
        public static string[] PatternNames { get { return (string[])patternNames.Clone(); } }
        public long ChunkBytes { get { return chunkBytes; } }
        public string Phase { get { return phase; } }
        public bool IsFinished { get { return finished; } }
        public string StopReason { get { return stopReason; } }
        public string ErrorText { get { return errorText; } }
        public int CurrentPass { get { return currentPass; } }
        public int PassesCompleted { get { return passesCompleted; } }
        public int StepsPerPass { get { return stepsPerPass; } }
        public string CurrentPattern
        {
            get
            {
                int s = stepIndex;
                List<Step> steps = BuildSteps();
                return (s >= 0 && s < steps.Count) ? patternNames[steps[s].Pattern] : "";
            }
        }
        public long BytesAllocated { get { return Interlocked.Read(ref bytesAllocated); } }
        public long BytesAtStart { get { return Interlocked.Read(ref bytesAtStart); } }
        public long BytesAtEnd { get { return BytesAtStart - BytesGivenBack; } }
        public long BytesGivenBack { get { return Interlocked.Read(ref bytesGivenBack); } }
        public long LockedBytes { get { return Interlocked.Read(ref lockedBytes); } }
        public long LockedBytesAtStart { get { return Interlocked.Read(ref lockedBytesAtStart); } }
        public long BytesProcessed { get { return Interlocked.Read(ref bytesProcessed); } }
        public long FaultsTotal { get { return Interlocked.Read(ref faultsTotal); } }
        public long[] FaultsByPattern
        {
            get
            {
                long[] copy = new long[faultsByPattern.Length];
                for (int i = 0; i < copy.Length; i++) { copy[i] = Interlocked.Read(ref faultsByPattern[i]); }
                return copy;
            }
        }
        public long[] FaultBits
        {
            get
            {
                long[] copy = new long[64];
                for (int i = 0; i < 64; i++) { copy[i] = Interlocked.Read(ref faultBits[i]); }
                return copy;
            }
        }
        public Fault[] Faults { get { lock (faults) { return faults.ToArray(); } } }

        public double ElapsedSeconds
        {
            get
            {
                long start = Interlocked.Read(ref startTimestamp);
                if (start == 0) { return 0.0; }
                long end = Interlocked.Read(ref endTimestamp);
                if (end == 0) { end = Stopwatch.GetTimestamp(); }
                return (double)(end - start) / Stopwatch.Frequency;
            }
        }

        // GiB of the test area covered per second, over all steps so far.
        public double GigabytesPerSecond
        {
            get
            {
                double seconds = ElapsedSeconds;
                if (seconds <= 0) { return 0.0; }
                return BytesProcessed / seconds / 1073741824.0;
            }
        }

        // Of the whole test (a set number of passes, or whole passes until a
        // least time has run) or of this pass (until stopped). Never goes
        // backwards while the test runs.
        public double Percent
        {
            get
            {
                lock (progressLock)
                {
                    int steps = stepsPerPass;
                    if (steps <= 0) { return 0.0; }
                    int inStepTotal = chunksInStep;
                    double inStep = inStepTotal > 0 ? (double)Interlocked.Read(ref chunksDoneInStep) / inStepTotal : 0.0;
                    if (inStep > 1.0) { inStep = 1.0; }
                    double inPass = (stepIndex + inStep) / steps;
                    if (Passes <= 0) { return Clamp(100.0 * inPass); }
                    double percent = OverallPercent(Passes, MinSeconds, ElapsedSeconds, currentPass, inPass);
                    // The estimate of how many passes fit in the time can grow
                    // as the speed changes; the bar holds still instead of
                    // going back.
                    if (percent < percentShown) { percent = percentShown; }
                    percentShown = percent;
                    return percent;
                }
            }
        }

        // Of a test of at least `passes` passes that also runs whole passes
        // until `minSeconds` have run: `pass` is the pass running (from 0)
        // and `inPass` how much of it is done (0 to 1). The test ends with
        // the pass that is running when the time is up, so before then the
        // number of passes is estimated from the speed so far. Estimating
        // only from the time would reach 100% when the time is up and then
        // drop back for the rest of the last pass (from 99% to 77% on a PC
        // that needs 290 s a pass for the 15-minute test).
        public static double OverallPercent(int passes, double minSeconds, double elapsed, int pass, double inPass)
        {
            if (passes <= 0) { return Clamp(100.0 * inPass); }
            if (pass < 0) { pass = 0; }
            if (inPass < 0) { inPass = 0; }
            if (inPass > 1) { inPass = 1; }
            double done = pass + inPass;
            double total = passes;
            if (minSeconds > 0)
            {
                double last = pass + 1;  // the running pass is the last once the time is up
                if (elapsed < minSeconds && done > 0 && elapsed > 0)
                {
                    double perPass = elapsed / done;
                    double atTimeUp = Math.Floor(minSeconds / perPass) + 1;
                    if (atTimeUp > last) { last = atTimeUp; }
                }
                if (last > total) { total = last; }
            }
            return Clamp(100.0 * done / total);
        }

        private static double Clamp(double percent)
        {
            if (double.IsNaN(percent) || percent < 0) { return 0.0; }
            if (percent > 100) { return 100.0; }
            return percent;
        }

        public static long AvailablePhysicalBytes()
        {
            MemoryStatusEx status = new MemoryStatusEx();
            status.Length = (uint)Marshal.SizeOf(typeof(MemoryStatusEx));
            if (!GlobalMemoryStatusEx(ref status)) { return -1; }
            return (long)status.AvailPhys;
        }

        // The process's working set limits now: [minimum, maximum] in bytes.
        public static long[] WorkingSetLimits()
        {
            IntPtr minimum, maximum;
            if (!GetProcessWorkingSetSize(GetCurrentProcess(), out minimum, out maximum)) { return null; }
            return new long[] { minimum.ToInt64(), maximum.ToInt64() };
        }

        public static long TotalPhysicalBytes()
        {
            MemoryStatusEx status = new MemoryStatusEx();
            status.Length = (uint)Marshal.SizeOf(typeof(MemoryStatusEx));
            if (!GlobalMemoryStatusEx(ref status)) { return -1; }
            return (long)status.TotalPhys;
        }

        public void Start()
        {
            if (controller != null) { throw new InvalidOperationException("already started"); }
            controller = new Thread(Run);
            controller.IsBackground = true;
            controller.Name = "PC Doctor memory test";
            controller.Start();
        }

        // True once the test has ended and its memory is given back.
        public bool Wait(int milliseconds)
        {
            if (controller == null) { return true; }
            return controller.Join(milliseconds);
        }

        public void RequestStop(string reason)
        {
            if (stopReason == null) { stopReason = reason; }
            stopRequested = true;
        }

        private void Run()
        {
            try
            {
                Allocate();
                if (chunks.Count == 0)
                {
                    if (stopReason == null) { stopReason = "low_memory"; }
                    return;
                }
                Interlocked.Exchange(ref bytesAtStart, chunks.Count * chunkBytes);
                Interlocked.Exchange(ref lockedBytesAtStart, Interlocked.Read(ref lockedBytes));
                List<Step> steps = BuildSteps();
                stepsPerPass = steps.Count;
                phase = "testing";
                Interlocked.Exchange(ref startTimestamp, Stopwatch.GetTimestamp());
                for (int pass = 0; Passes <= 0 || pass < Passes || ElapsedSeconds < MinSeconds; pass++)
                {
                    for (int s = 0; s < steps.Count && !stopRequested; s++)
                    {
                        RunStep(steps[s], pass, s);
                        if (stopRequested) { break; }
                        InjectTestFault(steps[s], pass);
                        Backoff();
                        if (chunks.Count == 0) { RequestStop("low_memory"); }
                    }
                    if (stopRequested) { break; }
                    passesCompleted = pass + 1;
                }
            }
            catch (Exception e)
            {
                errorText = e.GetType().Name + ": " + e.Message;
                if (stopReason == null) { stopReason = "error"; }
            }
            finally
            {
                if (Interlocked.Read(ref startTimestamp) != 0) { Interlocked.Exchange(ref endTimestamp, Stopwatch.GetTimestamp()); }
                phase = "giving the memory back";
                ReleaseAll();
                phase = "done";
                finished = true;
            }
        }

        private static List<Step> BuildSteps()
        {
            List<Step> steps = new List<Step>();
            for (int p = 0; p < patternNames.Length; p++)
            {
                if (p == PatternMovingInversions)
                {
                    steps.Add(new Step(p, StepMiFill));
                    steps.Add(new Step(p, StepMiUp));
                    steps.Add(new Step(p, StepMiDown));
                    steps.Add(new Step(p, StepMiVerify));
                }
                else
                {
                    steps.Add(new Step(p, StepWrite));
                    steps.Add(new Step(p, StepVerify));
                }
            }
            return steps;
        }

        private static IntPtr At(IntPtr baseAddress, long word)
        {
            return new IntPtr(baseAddress.ToInt64() + word * 8);
        }

        private void Allocate()
        {
            phase = "taking the memory";
            long wanted = TargetBytes / chunkBytes;
            bool locking = false;
            if (TryLock && wanted > 0)
            {
                // Pages locked in RAM cannot be moved to the page file, so the
                // test reads RAM, not the disk. Windows only allows it inside
                // the working set, which is raised first. If it refuses, the
                // test runs without locking.
                lockingTried = true;
                workingSetSaved = GetProcessWorkingSetSize(GetCurrentProcess(), out savedMinimum, out savedMaximum);
                long minimum = wanted * chunkBytes + 256L * 1024 * 1024;
                long maximum = wanted * chunkBytes + 512L * 1024 * 1024;
                try
                {
                    locking = SetProcessWorkingSetSize(GetCurrentProcess(), new IntPtr(minimum), new IntPtr(maximum));
                }
                catch (OverflowException) { locking = false; }
            }
            long[] zeros = new long[BlockWords];
            UIntPtr size = new UIntPtr((ulong)chunkBytes);
            for (int i = 0; i < wanted && !stopRequested; i++)
            {
                long available = AvailablePhysicalBytes();
                if (available >= 0 && available < ReserveBytes + chunkBytes) { break; }
                IntPtr address = VirtualAlloc(IntPtr.Zero, size, MemCommit | MemReserve, PageReadWrite);
                if (address == IntPtr.Zero) { break; }   // the commit limit: page file and RAM are full
                // In the list at once, so whatever happens next it is given back.
                Chunk chunk = new Chunk();
                chunk.Id = i;
                chunk.Address = address;
                chunks.Add(chunk);
                Interlocked.Add(ref bytesAllocated, chunkBytes);
                // Write every page now, so Windows really hands over RAM and
                // the free memory reading above stays true.
                for (long w = 0; w < chunkWords; w += BlockWords)
                {
                    Marshal.Copy(zeros, 0, At(address, w), BlockWords);
                }
                if (locking)
                {
                    chunk.Locked = VirtualLock(address, size);
                    if (chunk.Locked) { Interlocked.Add(ref lockedBytes, chunkBytes); }
                    else { locking = false; }
                }
            }
        }

        private void ReleaseChunk(Chunk chunk)
        {
            UIntPtr size = new UIntPtr((ulong)chunkBytes);
            if (chunk.Locked)
            {
                VirtualUnlock(chunk.Address, size);
                Interlocked.Add(ref lockedBytes, -chunkBytes);
                chunk.Locked = false;
            }
            VirtualFree(chunk.Address, UIntPtr.Zero, MemRelease);
            Interlocked.Add(ref bytesAllocated, -chunkBytes);
        }

        private void ReleaseAll()
        {
            for (int i = chunks.Count - 1; i >= 0; i--)
            {
                try { ReleaseChunk(chunks[i]); } catch (Exception) { }
            }
            chunks.Clear();
            if (lockingTried)
            {
                // Put the limits back as they were. (-1, -1) would only empty the
                // working set and leave the raised minimum, which keeps that much
                // RAM promised to this process until it ends.
                try
                {
                    bool restored = workingSetSaved && SetProcessWorkingSetSize(GetCurrentProcess(), savedMinimum, savedMaximum);
                    if (!restored) { SetProcessWorkingSetSize(GetCurrentProcess(), new IntPtr(-1), new IntPtr(-1)); }
                }
                catch (Exception) { }
                lockingTried = false;
            }
        }

        // Something else on the PC needs memory: give chunks back (from the
        // end) until there is room again. Checked after every step.
        private void Backoff()
        {
            long available = AvailablePhysicalBytes();
            if (available < 0 || available >= BackoffBelowBytes) { return; }
            while (chunks.Count > 0)
            {
                available = AvailablePhysicalBytes();
                if (available < 0 || available >= ReleaseUntilBytes) { break; }
                Chunk last = chunks[chunks.Count - 1];
                chunks.RemoveAt(chunks.Count - 1);
                ReleaseChunk(last);
                Interlocked.Add(ref bytesGivenBack, chunkBytes);
            }
        }

        private void RunStep(Step step, int pass, int index)
        {
            Chunk[] work = chunks.ToArray();
            lock (progressLock)
            {
                currentPass = pass;
                stepIndex = index;
                chunksInStep = work.Length;
                Interlocked.Exchange(ref chunksDoneInStep, 0);
            }
            stepNext = -1;
            workerError = null;
            int count = Threads;
            if (count < 1) { count = 1; }
            if (count > work.Length) { count = work.Length; }
            Thread[] threads = new Thread[count];
            for (int i = 0; i < count; i++)
            {
                threads[i] = new Thread(delegate () { Worker(work, step, pass); });
                threads[i].IsBackground = true;
                threads[i].Start();
            }
            for (int i = 0; i < count; i++) { threads[i].Join(); }
            if (workerError != null) { throw new InvalidOperationException(workerError); }
        }

        private void Worker(Chunk[] work, Step step, int pass)
        {
            long[] buffer = new long[BlockWords];
            long[] expected = new long[BlockWords];
            try
            {
                while (!stopRequested)
                {
                    int k = Interlocked.Increment(ref stepNext);
                    if (k >= work.Length) { break; }
                    // The downward sweep also takes the chunks from the top.
                    Chunk chunk = step.Kind == StepMiDown ? work[work.Length - 1 - k] : work[k];
                    ProcessChunk(chunk, step, pass, buffer, expected);
                    Interlocked.Increment(ref chunksDoneInStep);
                    Interlocked.Add(ref bytesProcessed, chunkBytes);
                }
            }
            catch (Exception e)
            {
                workerError = e.GetType().Name + ": " + e.Message;
                stopRequested = true;
            }
        }

        private static ulong Mix(ulong z)
        {
            unchecked
            {
                z += 0x9E3779B97F4A7C15UL;
                z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9UL;
                z = (z ^ (z >> 27)) * 0x94D049BB133111EBUL;
                return z ^ (z >> 31);
            }
        }

        private ulong ChunkSeed(int id, int pass)
        {
            unchecked
            {
                ulong seed = Mix(Seed ^ ((ulong)id * 0xD1B54A32D192ED03UL) ^ ((ulong)(pass + 1) * 0x8CB92BA72F3D8DD7UL));
                return seed == 0 ? 1UL : seed;
            }
        }

        // The value moving inversions starts from: all zeros, then 0101...,
        // then a random value, in turn by pass.
        private ulong MovingInversionValue(int pass)
        {
            switch (pass % 3)
            {
                case 0: return 0UL;
                case 1: return 0x5555555555555555UL;
                default: return Mix(Seed ^ (ulong)pass);
            }
        }

        private void ProcessChunk(Chunk chunk, Step step, int pass, long[] buffer, long[] expected)
        {
            long firstWord = (long)chunk.Id * chunkWords;
            int pattern = step.Pattern;
            ulong rng = ChunkSeed(chunk.Id, pass);
            long mi = unchecked((long)MovingInversionValue(pass));
            long miInverse = ~mi;

            if (step.Kind == StepMiDown)
            {
                // Top of the chunk to the bottom; each block also from its top word.
                for (long start = chunkWords - BlockWords; start >= 0; start -= BlockWords)
                {
                    IntPtr block = At(chunk.Address, start);
                    Marshal.Copy(block, buffer, 0, BlockWords);
                    for (int i = BlockWords - 1; i >= 0; i--)
                    {
                        if (buffer[i] != miInverse) { Report(pass, pattern, miInverse, buffer[i], firstWord + start + i); }
                        buffer[i] = mi;
                    }
                    Marshal.Copy(buffer, 0, block, BlockWords);
                }
                return;
            }

            for (long start = 0; start < chunkWords; start += BlockWords)
            {
                IntPtr block = At(chunk.Address, start);
                long word = firstWord + start;
                switch (step.Kind)
                {
                    case StepWrite:
                        Generate(pattern, pass, word, buffer, ref rng);
                        Marshal.Copy(buffer, 0, block, BlockWords);
                        break;
                    case StepVerify:
                        Generate(pattern, pass, word, expected, ref rng);
                        Marshal.Copy(block, buffer, 0, BlockWords);
                        for (int i = 0; i < BlockWords; i++)
                        {
                            if (buffer[i] != expected[i]) { Report(pass, pattern, expected[i], buffer[i], word + i); }
                        }
                        break;
                    case StepMiFill:
                        for (int i = 0; i < BlockWords; i++) { buffer[i] = mi; }
                        Marshal.Copy(buffer, 0, block, BlockWords);
                        break;
                    case StepMiUp:
                        Marshal.Copy(block, buffer, 0, BlockWords);
                        for (int i = 0; i < BlockWords; i++)
                        {
                            if (buffer[i] != mi) { Report(pass, pattern, mi, buffer[i], word + i); }
                            buffer[i] = miInverse;
                        }
                        Marshal.Copy(buffer, 0, block, BlockWords);
                        break;
                    case StepMiVerify:
                        Marshal.Copy(block, buffer, 0, BlockWords);
                        for (int i = 0; i < BlockWords; i++)
                        {
                            if (buffer[i] != mi) { Report(pass, pattern, mi, buffer[i], word + i); }
                        }
                        break;
                    default:
                        throw new InvalidOperationException("unknown step");
                }
            }
        }

        // The values a pattern puts in BlockWords words, starting at word
        // number "word" of the test area. The random pattern carries its
        // generator on from block to block of a chunk.
        private static void Generate(int pattern, int pass, long word, long[] destination, ref ulong rng)
        {
            int n = destination.Length;
            switch (pattern)
            {
                case 0:
                    for (int i = 0; i < n; i++) { destination[i] = 0L; }
                    break;
                case 1:
                    for (int i = 0; i < n; i++) { destination[i] = -1L; }
                    break;
                case 2:
                case 3:
                    {
                        // word is always even: blocks and chunks have an even number of words.
                        long even = pattern == 2 ? fives : aces;
                        long odd = pattern == 2 ? aces : fives;
                        for (int i = 0; i + 1 < n; i += 2) { destination[i] = even; destination[i + 1] = odd; }
                        break;
                    }
                case 4:
                case 5:
                    {
                        // One bit set (or clear) per word; it moves one place per
                        // word, and each pass starts it one place further on.
                        long invert = pattern == 5 ? -1L : 0L;
                        for (int i = 0; i < n; i++) { destination[i] = (1L << (int)((word + i + pass) & 63)) ^ invert; }
                        break;
                    }
                case 6:
                case 7:
                    {
                        long invert = pattern == 7 ? -1L : 0L;
                        for (int i = 0; i < n; i++) { destination[i] = ((word + i) * 8) ^ invert; }
                        break;
                    }
                case PatternRandom:
                    {
                        ulong x = rng;
                        unchecked
                        {
                            for (int i = 0; i < n; i++)
                            {
                                x ^= x >> 12;
                                x ^= x << 25;
                                x ^= x >> 27;
                                destination[i] = (long)(x * 2685821657736338717UL);
                            }
                        }
                        rng = x;
                        break;
                    }
                default:
                    throw new ArgumentOutOfRangeException("pattern");
            }
        }

        [MethodImpl(MethodImplOptions.NoInlining)]
        private void Report(int pass, int pattern, long expected, long actual, long word)
        {
            Interlocked.Increment(ref faultsTotal);
            Interlocked.Increment(ref faultsByPattern[pattern]);
            ulong diff = unchecked((ulong)(expected ^ actual));
            for (int b = 0; b < 64; b++)
            {
                if (((diff >> b) & 1UL) != 0) { Interlocked.Increment(ref faultBits[b]); }
            }
            if (faultsStored >= MaxStoredFaults) { return; }
            lock (faults)
            {
                if (faults.Count < MaxStoredFaults)
                {
                    Fault fault = new Fault();
                    fault.Pass = pass;
                    fault.Pattern = patternNames[pattern];
                    fault.Expected = unchecked((ulong)expected);
                    fault.Actual = unchecked((ulong)actual);
                    fault.Offset = word * 8;
                    faults.Add(fault);
                    faultsStored = faults.Count;
                }
            }
        }

        private void InjectTestFault(Step step, int pass)
        {
            if (FaultPattern != step.Pattern || FaultPass != pass) { return; }
            if (step.Kind != StepWrite && step.Kind != StepMiFill) { return; }
            if (FaultOffset < 0) { return; }
            long id = FaultOffset / chunkBytes;
            foreach (Chunk chunk in chunks)
            {
                if (chunk.Id != id) { continue; }
                IntPtr where = new IntPtr(chunk.Address.ToInt64() + ((FaultOffset % chunkBytes) & ~7L));
                long value = Marshal.ReadInt64(where);
                Marshal.WriteInt64(where, value ^ unchecked((long)FaultMask));
                return;
            }
        }
    }
}
'@

function Initialize-PCDoctorMemoryTester {
    # Compiles the test once per PowerShell process. Elevated on Windows
    # PowerShell 5.1 it compiles through Add-PCDoctorType (the collector
    # module), in a folder only administrators can write to.
    if ('PCDoctorMemory.Tester' -as [type]) { return }
    if (Get-Command -Name Add-PCDoctorType -ErrorAction SilentlyContinue) {
        Add-PCDoctorType -Source $script:MemTestSource
    } else {
        Add-Type -TypeDefinition $script:MemTestSource -ErrorAction Stop
    }
}

function Get-PCDoctorMemoryTestSource { $script:MemTestSource }

function Get-PCDoctorMemoryTestPasses {
    # The fewest whole passes. Quick: one. Standard: three. UntilStopped: 0
    # (no end). The test also goes on, in whole passes, until
    # Get-PCDoctorMemoryTestMinSeconds have run.
    param([string]$Duration)
    switch ($Duration) {
        'Quick' { return 1 }
        'Standard' { return 3 }
        'UntilStopped' { return 0 }
        default { throw "Unknown duration '$Duration'" }
    }
}

function Get-PCDoctorMemoryTestMinSeconds {
    # The shortest time the test runs, in whole passes: one pass takes only
    # seconds on a modern PC. Quick: 3 minutes. Standard: 15. UntilStopped:
    # 0 (it runs until stopped anyway).
    param([string]$Duration)
    switch ($Duration) {
        'Quick' { return 180 }
        'Standard' { return 900 }
        'UntilStopped' { return 0 }
        default { throw "Unknown duration '$Duration'" }
    }
}

function Format-PCDoctorMemoryTestTime {
    # 185 -> "3:05"
    param([double]$Seconds)
    $whole = [int64][math]::Floor([math]::Max(0.0, $Seconds))
    return ('{0}:{1:00}' -f [int64][math]::Floor($whole / 60), ($whole % 60))
}

function Get-PCDoctorMemoryTestPlan {
    # How much memory to test. Windows and the programs that are running
    # keep a reserve: 1 GB or 15% of the RAM, whichever is larger. The test
    # takes what is free beyond that, in whole chunks. While it runs, if the
    # free memory drops below half the reserve (another program needs it), it
    # gives chunks back until three quarters of the reserve are free again.
    # A 32-bit PowerShell can only address a few GB, so it is held to 1 GB.
    param(
        [int64]$TotalBytes,
        [int64]$AvailableBytes,
        [int64]$ChunkBytes = $script:MemChunkBytes,
        [int64]$MaxBytes = 0,
        [bool]$Is64BitProcess = $true
    )
    if ($ChunkBytes -le 0) { throw 'ChunkBytes must be positive' }
    $total = [math]::Max([int64]0, $TotalBytes)
    $available = [math]::Max([int64]0, $AvailableBytes)
    $reserve = [int64][math]::Max([double]$script:GiB, [math]::Ceiling($total * 0.15))
    $room = $available - $reserve
    if (-not $Is64BitProcess) { $room = [math]::Min($room, $script:GiB) }
    if ($MaxBytes -gt 0) { $room = [math]::Min($room, $MaxBytes) }
    # [int64]0, not 0: with a plain 0 PowerShell picks Max(int, int) and a
    # room over 2 GB overflows (the first Windows CI run, 2026-12-15).
    $chunks = [int64][math]::Floor([math]::Max([int64]0, $room) / $ChunkBytes)
    $test = $chunks * $ChunkBytes
    return [ordered]@{
        total_bytes         = $total
        available_bytes     = $available
        reserve_bytes       = $reserve
        test_bytes          = $test
        chunks              = $chunks
        chunk_bytes         = $ChunkBytes
        backoff_below_bytes = [int64][math]::Floor($reserve / 2)
        release_until_bytes = [int64][math]::Floor($reserve * 3 / 4)
        enough              = ($test -ge $script:MemMinimumTestBytes)
    }
}

function Format-PCDoctorMemorySize {
    # 25769803776 -> "24.0 GB" (GB of 1024^3 bytes, as Windows shows RAM).
    param([int64]$Bytes)
    return ([double]$Bytes / $script:GiB).ToString('0.0', $script:MemInvariant) + ' GB'
}

function Format-PCDoctorMemoryTestProgress {
    # The progress line in the console and the PC Doctor window.
    param(
        [double]$Percent,
        [int]$Pass,               # 0-based, as the tester counts
        [int]$Passes,             # 0 = until stopped
        [string]$Pattern,
        [double]$GigabytesPerSecond,
        [int64]$Errors,
        [double]$MinSeconds = 0,  # whole passes until this long has run; 0 = passes only
        [double]$ElapsedSeconds = 0
    )
    $pct = [math]::Floor([math]::Min(100.0, [math]::Max(0.0, $Percent)))  # doubles: Max(0, 42.7) would round to 43
    if ($Passes -gt 0 -and $MinSeconds -gt 0) {
        $passText = "pass $($Pass + 1), $(Format-PCDoctorMemoryTestTime $ElapsedSeconds) of at least $(Format-PCDoctorMemoryTestTime $MinSeconds)"
    } elseif ($Passes -gt 0) {
        $passText = "pass $($Pass + 1) of $Passes"
    } else {
        $passText = "pass $($Pass + 1) (until stopped; % of this pass)"
    }
    $speed = $GigabytesPerSecond.ToString('0.0', $script:MemInvariant)
    return ('{0,3}%  {1}  {2}  {3} GB/s  errors: {4}' -f $pct, $passText, $Pattern, $speed, $Errors)
}

function ConvertTo-PCDoctorMemoryErrorSample {
    # The first failed reads, for the manifest: pass (1-based), pattern, the
    # value written and the value read (hex), the bits that differ, and the
    # byte offset inside the test area. Never a real memory address.
    param([object[]]$Faults, [int]$Max = $script:MemFirstErrorsKept)
    $sample = New-Object System.Collections.Generic.List[object]
    foreach ($fault in @($Faults)) {
        if ($null -eq $fault) { continue }
        if ($sample.Count -ge $Max) { break }
        $sample.Add([ordered]@{
                pass           = [int]$fault.Pass + 1
                pattern        = [string]$fault.Pattern
                expected       = ('0x{0:X16}' -f [uint64]$fault.Expected)
                read           = ('0x{0:X16}' -f [uint64]$fault.Actual)
                differing_bits = ('0x{0:X16}' -f [uint64]$fault.Differing)
                bit_numbers    = @($fault.BitNumbers | ForEach-Object { [int]$_ })
                offset         = [int64]$fault.Offset
            })
    }
    return , $sample.ToArray()
}

function ConvertTo-PCDoctorMemoryErrorBits {
    # Which data bits failed and how often, most first (at most 16). The same
    # one or two bits over and over points at one chip or one data line;
    # many different bits points at timing or voltage (XMP/EXPO, overclock).
    param([object[]]$Counts)
    $bits = @()
    $index = 0
    foreach ($count in @($Counts)) {
        if ([int64]$count -gt 0) { $bits += [pscustomobject]@{ bit = $index; count = [int64]$count } }
        $index++
    }
    $sorted = @($bits | Sort-Object -Property @{ Expression = { $_.count }; Descending = $true }, @{ Expression = { $_.bit }; Descending = $false } | Select-Object -First 16)
    return , $sorted
}

function ConvertTo-PCDoctorMemoryTestRecord {
    # The manifest's "memory_test" field (docs/run-format.md) from the
    # tester's result. -Result is the tester (or any object with the same
    # properties, for the tests).
    param(
        [string]$Duration,
        [int]$PassesPlanned,
        [double]$MinSeconds = 0,
        $Plan,
        $Result,
        [string[]]$PatternNames
    )
    $byPattern = [ordered]@{}
    $counts = @($Result.FaultsByPattern)
    for ($i = 0; $i -lt $PatternNames.Count; $i++) {
        $byPattern[$PatternNames[$i]] = $(if ($i -lt $counts.Count) { [int64]$counts[$i] } else { [int64]0 })
    }
    $seconds = [double]$Result.ElapsedSeconds
    $speed = $null
    if ($seconds -gt 0) { $speed = [math]::Round([double]$Result.BytesProcessed / $seconds / $script:GiB, 2) }
    $durationName = switch ($Duration) { 'Quick' { 'quick' } 'Standard' { 'standard' } 'UntilStopped' { 'until_stopped' } default { [string]$Duration } }
    $completed = [int]$Result.PassesCompleted
    $reason = [string]$Result.StopReason
    if (-not $reason) { $reason = $null }
    return [ordered]@{
        duration                 = $durationName
        passes_planned           = $(if ($PassesPlanned -gt 0) { $PassesPlanned } else { $null })
        min_seconds              = $(if ($PassesPlanned -gt 0 -and $MinSeconds -gt 0) { [int64]$MinSeconds } else { $null })
        passes_completed         = $completed
        finished                 = ($PassesPlanned -gt 0 -and $completed -ge $PassesPlanned -and $seconds -ge $MinSeconds)
        stop_reason              = $reason
        patterns                 = @($PatternNames)
        bytes_tested             = [int64]$Result.BytesAtStart
        bytes_at_end             = [int64]$Result.BytesAtEnd
        bytes_given_back         = [int64]$Result.BytesGivenBack
        bytes_total_physical     = [int64]$Plan.total_bytes
        bytes_available_at_start = [int64]$Plan.available_bytes
        bytes_reserved           = [int64]$Plan.reserve_bytes
        pages_locked             = ([int64]$Result.BytesAtStart -gt 0 -and [int64]$Result.LockedBytesAtStart -ge [int64]$Result.BytesAtStart)
        threads                  = [int]$Result.Threads
        duration_seconds         = [math]::Round($seconds, 1)
        speed_gb_per_s           = $speed
        errors_total             = [int64]$Result.FaultsTotal
        errors_by_pattern        = $byPattern
        error_bits               = (ConvertTo-PCDoctorMemoryErrorBits -Counts @($Result.FaultBits))
        first_errors             = (ConvertTo-PCDoctorMemoryErrorSample -Faults @($Result.Faults))
    }
}

function Format-PCDoctorMemoryTestVerdict {
    # What the console says at the end, in plain words. Returns lines.
    param($Record)
    $lines = New-Object System.Collections.Generic.List[string]
    $tested = Format-PCDoctorMemorySize -Bytes ([int64]$Record.bytes_tested)
    $passes = [int]$Record.passes_completed
    $errors = [int64]$Record.errors_total
    if ($errors -gt 0) {
        $lines.Add("ERRORS: $errors read(s) did not match what was written ($tested tested, $passes full pass(es)).")
        $named = @($Record.errors_by_pattern.Keys | Where-Object { [int64]$Record.errors_by_pattern[$_] -gt 0 })
        if ($named) { $lines.Add('Patterns that failed: ' + ($named -join ', ') + '.') }
        $lines.Add('This is strong evidence of a memory fault, or of memory settings this PC cannot run (XMP/EXPO, an overclock).')
        $lines.Add('Next: XMP/EXPO off and test again; then one stick at a time in the first slot the board manual names; reseat; check the board''s QVL; replace the stick that fails.')
    } elseif ([int64]$Record.bytes_tested -lt $script:MemMinimumTestBytes) {
        # Free memory ran out between the plan and the test: no evidence either way.
        $lines.Add("Only $tested could be taken for the test, too little to tell anything. Close other programs and run it again.")
    } elseif ($passes -ge 1) {
        $seconds = [double]$Record.duration_seconds
        $lines.Add("No errors: $tested tested, $passes full pass(es) in $(Format-PCDoctorMemoryTestTime $seconds).")
        if ($seconds -lt $script:MemShortTestSeconds) {
            $lines.Add('Some evidence the RAM is sound, not strong: the test ran only a short time. Run Quick (3 minutes) or Standard (15 minutes) to the end.')
        } else {
            $lines.Add('Good evidence the RAM is sound, but not proof: a test inside Windows cannot reach the memory Windows itself is using.')
        }
        $lines.Add('For the rest, use "Windows memory test at next restart".')
    } else {
        $lines.Add("No errors so far, but not one full pass was finished ($tested tested). Run it again for longer.")
    }
    switch ([string]$Record.stop_reason) {
        'stopped' { $lines.Add('Stopped before the end, as asked.') }
        'low_memory' { $lines.Add('Stopped early: other programs needed the memory.') }
        'error' { $lines.Add('The test stopped on an error of its own (see collector.log); the result covers what ran before it.') }
    }
    if ([int64]$Record.bytes_given_back -gt 0) {
        $lines.Add("$(Format-PCDoctorMemorySize -Bytes ([int64]$Record.bytes_given_back)) was given back during the test because other programs needed it.")
    }
    return , $lines.ToArray()
}

function Test-PCDoctorMemoryStopKey {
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

function Get-PCDoctorMemoryDiagnosticPath {
    # Windows Memory Diagnostic, from System32 as Windows reports it.
    return (Join-Path ([Environment]::SystemDirectory) 'mdsched.exe')
}

function Get-PCDoctorMemoryDiagnosticText {
    # What to tell the person before Windows Memory Diagnostic opens. It has
    # no documented switch to schedule itself without its window, so it is
    # opened and its two buttons are explained.
    return @(
        'Windows Memory Diagnostic tests the RAM before Windows starts, so it also reaches the memory Windows uses.',
        'Its window has two choices:',
        '  "Restart now and check for problems (recommended)" restarts at once: save your work first.',
        '  "Check for problems the next time I start my computer" waits for your next restart.',
        'The test takes 10 to 30 minutes or more. While it runs, F1 opens its options: Extended is the most thorough.',
        'Windows shows the result after you sign in, and writes it to the event log. The next "Check this PC" reads it from there.'
    )
}

Export-ModuleMember -Function *-PCDoctorMemory*
