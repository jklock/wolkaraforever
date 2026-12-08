"""Protect the bounded product shutdown and native-return classification wiring."""
import pathlib
import re

main = pathlib.Path("wolkaraforever/Shell/main.m").read_text()
failures = []


def check(ok, name):
    print(("PASS " if ok else "FAIL ") + name)
    if not ok:
        failures.append(name)


start = main.find("- (void)showClosingPage:")
end = main.find("\n}\n", start)
closing = main[start:end] if start >= 0 else ""
check(bool(closing), "showClosingPage: is found")
check(not re.search(r"(?<![\w_])exit\s*\(", closing), "the closing page never calls exit()")
check(len(re.findall(r"\bEndClosingProcess\s*\(\s*\)", closing)) == 3,
      "no scene, Close and the countdown each end with bounded host shutdown")
helper = re.search(r"static void EndClosingProcess\(void\) \{(.*?)\n\}", main, re.S)
check(bool(helper) and bool(re.fullmatch(r"\s*pe_deadline\(0, 3\);\s*WKEndProcess\(0\);\s*",
                                       helper.group(1))),
      "shutdown arms the upstream deadline before the product's no-destructor path")
check("fullStartup && ng_main_returned(&guestCode)" in main and
      "if (ok || guestClosed) AKTouchCrashGuardEndSession()" in main,
      "a nonzero guest-main return still closes rather than recording an abandoned session")
check('guestClosed?WKLocalized(@"shell.session.gameClosed")' in main and
      ': WKLocalized(@"shell.didNotStart")' in main,
      "the product distinguishes main returning from a failed entry on the closing path")
check("WKExternalJITDiagnosticsFinish(ok, guestClosed, guestCode)" in main and
      'guestClosed ? [app.name stringByAppendingString:WKLocalized(@"shell.hasClosed")]' in main,
      "diagnostics and closing UI use the same guest-return result")
check('#import "ProcessEnd.h"' in main, "main.m imports ProcessEnd.h")

raise SystemExit(bool(failures))
