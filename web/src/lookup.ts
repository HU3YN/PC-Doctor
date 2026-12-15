/** Whether what was typed into Look up reads as a stop code rather than a
 *  description in words: a number (0x124, 124) or a name typed in capitals
 *  (VIDEO_TDR_FAILURE, WHEA). It only picks the wording of the "no match"
 *  text: a mistyped code gets "check the code", words get the pages that help
 *  with a problem described in words. */
export function looksLikeStopCode(text: string): boolean {
  const q = text.trim();
  if (q === "") return false;
  if (/^(0x)?[0-9a-f]{1,8}$/i.test(q)) return true;
  return /^[A-Z][A-Z0-9_]{2,}$/.test(q);
}
