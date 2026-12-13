/** Whether the collector downloaded from this page carries this server's
 *  address (send-to.txt), so it offers to send its result back by itself.
 *  The server leaves it out when the page was opened as localhost, because
 *  that address only works on this PC (api/pcdoctor_api/routers/intake.py). */
export function sendsBack(hostname: string): boolean {
  const name = hostname.toLowerCase().replace(/^\[|\]$/g, "");
  if (name === "localhost" || name.endsWith(".localhost") || name === "::1") return false;
  return !/^127\./.test(name);
}
