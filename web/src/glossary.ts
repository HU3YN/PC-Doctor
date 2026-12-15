/** Plain meanings for the technical words the diagnosis uses, so a result
 *  page can explain the ones that appear on it. */

export interface Term {
  term: string;
  pattern: RegExp;
  meaning: string;
}

export const TERMS: Term[] = [
  {
    term: "1% low",
    pattern: /\b1\s?% low/i,
    meaning:
      "The average frame rate over the slowest 1% of frames. It shows the worst moments, which you feel as stutter; the average FPS hides them.",
  },
  {
    term: "Frame time",
    pattern: /\bframe[- ]times?\b/i,
    meaning:
      "How long one frame took to draw, in milliseconds. Steady frame times feel smooth; a sudden long one feels like a jolt.",
  },
  {
    term: "Hitch",
    pattern: /\bhitch(es)?\b/i,
    meaning: "One frame that takes far longer than the ones around it: a jolt, or a freeze for a moment.",
  },
  {
    term: "Stutter",
    pattern: /\bstutter/i,
    meaning: "Uneven frame times: the game keeps catching on itself, even when the FPS counter looks fine.",
  },
  {
    term: "BIOS",
    pattern: /\bBIOS\b/,
    meaning:
      "The settings built into the motherboard. You open them by pressing a key (often Del or F2) right after turning the PC on.",
  },
  {
    term: "Clear CMOS",
    pattern: /\bCMOS\b/i,
    meaning:
      "Resetting the BIOS settings to factory defaults: with a jumper or button on the motherboard, or by taking out its coin battery for a minute with the PC unplugged.",
  },
  {
    term: "XMP / EXPO",
    pattern: /\b(XMP|EXPO|DOCP)\b/,
    meaning:
      "A profile stored on the RAM that runs it at the speed on its box. Without it the RAM runs at a slower default speed. It is switched on in the BIOS.",
  },
  {
    term: "VRAM (video memory)",
    pattern: /\b(VRAM|video memory)\b/i,
    meaning: "The graphics card's own memory, for textures and the picture it draws.",
  },
  {
    term: "WHEA",
    pattern: /\bWHEA/,
    meaning: "Windows' record of errors the hardware itself reports: the processor, the memory or PCI Express.",
  },
  {
    term: "PCI Express (PCIe)",
    pattern: /\b(PCIe|PCI Express)\b/i,
    meaning: "The slots and connections for the graphics card and NVMe drives.",
  },
  {
    term: "Stop code",
    pattern: /\bstop codes?\b/i,
    meaning: "The code on a blue screen that says what kind of crash it was.",
  },
  {
    term: "Minidump",
    pattern: /\bminidumps?\b/i,
    meaning: "A small file Windows saves after a blue screen, describing the crash.",
  },
  {
    term: "DDU",
    pattern: /\bDDU\b/,
    meaning:
      "Display Driver Uninstaller: a free tool that removes every part of a graphics driver. It is run in Safe Mode, before installing the driver again.",
  },
  {
    term: "Safe Mode",
    pattern: /\bSafe Mode\b/i,
    meaning: "Windows started with only basic drivers, for fixing problems.",
  },
  {
    term: "Single-channel",
    pattern: /\bsingle-channel\b/i,
    meaning:
      "The memory works on one channel instead of two, which halves how fast data moves to and from the RAM. Two matching sticks in the right slots fix it.",
  },
  {
    term: "Thermal throttling",
    pattern: /\bthrottl/i,
    meaning: "A part slowing itself down to stop its temperature rising.",
  },
  {
    term: "Hot spot",
    pattern: /\bhot spot\b/i,
    meaning: "The hottest point on the graphics chip. It runs hotter than the main GPU temperature.",
  },
  {
    term: "SMART",
    pattern: /\bSMART\b/,
    meaning: "A drive's own health records.",
  },
  {
    term: "Firmware",
    pattern: /\bfirmware\b/i,
    meaning: "Software built into a part, such as the BIOS or a drive's own software.",
  },
  {
    term: "Microcode",
    pattern: /\bmicrocode\b/i,
    meaning: "Fixes for the processor that arrive through a BIOS update.",
  },
  {
    term: "PSU",
    pattern: /\bPSU\b/,
    meaning: "The power supply unit.",
  },
  {
    term: "SSD and HDD",
    pattern: /\b(SSDs?|HDDs?)\b/,
    meaning:
      "An SSD stores data on chips and is fast. An HDD (hard disk) stores it on spinning disks and is much slower.",
  },
  {
    term: "NVMe and M.2",
    pattern: /\b(NVMe|M\.2)\b/,
    meaning: "A fast kind of SSD (NVMe), and the small motherboard slot it usually plugs into (M.2).",
  },
  {
    term: "Page file",
    pattern: /\bpag(e|ing) file\b/i,
    meaning: "A file on the drive that Windows uses as extra memory when the RAM is full.",
  },
  {
    term: "Overclock and undervolt",
    pattern: /\b(overclock|undervolt)/i,
    meaning:
      "Running a part faster than standard (overclock), or on less voltage than standard (undervolt). Either can make a PC unstable.",
  },
  {
    term: "Driver",
    pattern: /\bdrivers?\b/i,
    meaning: "The software that lets Windows use a part, such as the graphics card.",
  },
  {
    term: "CPU, GPU and RAM",
    pattern: /\b(CPU|GPU|RAM)s?\b/,
    meaning:
      "The processor (CPU), the graphics card or chip (GPU), and the memory that running programs use (RAM).",
  },
  {
    term: "FPS",
    pattern: /\bFPS\b/,
    meaning: "Frames per second: how many pictures the game draws each second. Higher and steadier feels smoother.",
  },
  {
    term: "Shader compilation",
    pattern: /\bshader/i,
    meaning:
      "A game preparing its graphics for your card, often the first time a place is seen. It causes short freezes that usually go away on a second run.",
  },
  {
    term: "PresentMon",
    pattern: /\bPresentMon\b/,
    meaning: "Intel's free tool that records how long each frame took. The collector uses it during a capture.",
  },
  {
    term: "Debug LED",
    pattern: /\bdebug LEDs?\b/i,
    meaning:
      "Small lights on many motherboards, labelled CPU, DRAM, VGA and BOOT. The one that stays lit shows where starting up stopped.",
  },
  {
    term: "Reseat",
    pattern: /\breseat/i,
    meaning: "Take a part or plug out and push it back in firmly until it clicks or sits flat.",
  },
  {
    term: "Memory training",
    pattern: /\bmemory training\b|\bstill training\b/i,
    meaning:
      "The motherboard testing the RAM's settings on first start or after a reset. The screen stays black for up to a few minutes; this is normal.",
  },
  {
    term: "Integrated graphics",
    pattern: /\bintegrated graphics\b|\bCPU has graphics\b/i,
    meaning:
      "Graphics built into the processor. The monitor then plugs into the motherboard's own video port instead of the graphics card.",
  },
  {
    term: "Boot drive and boot order",
    pattern: /\bboot (drive|order|device)\b|\bbootable device\b/i,
    meaning:
      "The drive Windows starts from, and the list in the BIOS that says which drive to try first.",
  },
  {
    term: "Windows install media",
    pattern: /\binstall(ation)? media\b|\brecovery media\b/i,
    meaning:
      "A USB stick with the Windows installer on it, made on another PC with Microsoft's Media Creation Tool. Its repair options work without starting Windows.",
  },
  {
    term: "sfc, DISM and chkdsk",
    pattern: /\b(sfc|DISM|chkdsk)\b/i,
    meaning:
      "Windows' own repair commands: sfc and DISM fix Windows' system files, chkdsk checks a drive. They are typed into a Command Prompt run as administrator.",
  },
  {
    term: "Memory test",
    pattern: /\bMemTest86\b|\bMemory Diagnostic\b/i,
    meaning:
      "A program that checks the RAM for faults. Windows Memory Diagnostic is built in: type its name into the Start menu. MemTest86 is a free, more thorough one that runs from a USB stick.",
  },
  {
    term: "Kernel",
    pattern: /\bkernel\b/i,
    meaning: "The core of Windows, which runs the drivers and talks to the hardware.",
  },
  {
    term: "Event code",
    pattern: /\bevent codes?\b/i,
    meaning:
      "The number Windows gives each kind of entry in its event log. A technician uses it to look up exactly what was logged.",
  },
];

/** The terms that appear in any of these texts, in the order of TERMS. */
export function termsIn(texts: string[]): Term[] {
  const all = texts.join("\n");
  return TERMS.filter((entry) => entry.pattern.test(all));
}
