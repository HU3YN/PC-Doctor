/** Whether this browser runs on Windows, where the collector runs. Every
 *  Windows browser, on x64 or ARM, says "Windows NT" in its user agent. */
export function onWindows(userAgent: string = navigator.userAgent): boolean {
  return /Windows NT/i.test(userAgent);
}
