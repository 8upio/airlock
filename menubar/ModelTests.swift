// Tests for Model.swift. Run: tests/menubar.zsh (compiles with swiftc).

import Foundation

var passed = 0, failed = 0
func check(_ ok: Bool, _ what: String) {
    if ok { passed += 1; print("  ok    \(what)") } else { failed += 1; print("  FAIL  \(what)"); print("::error title=airlock menubar test::\(what)") }
}

let c = parseClients("acme\topen\t80\nglobex\tclosed\t\n")
check(c == [Client(name: "acme", isOpen: true, minutesToday: 80), Client(name: "globex", isOpen: false, minutesToday: 0)], "parses open and closed clients")
check(statusTitle([]) == "", "nothing open: no text, only the lock")
check(statusTitle(c) == "acme 1h 20m", "one open: its name and today's hours")
check(statusTitle(parseClients("acme\topen\t80\nbeta\topen\t5\n")) == "2 open 1h 25m", "several open: count and summed hours")
check(parseClients("Bad|name\topen\t1\n../x\tclosed\t\n-x\tclosed\t\n\(String(repeating: "a", count: 42))\tclosed\t\n").isEmpty, "names airlock would not accept are dropped")
check(parseClients("ok-1\topen\tx\nok-2\topen\t-5\nok-3\topen\t٣\nok-4\topen\t99999999999\n").allSatisfy { $0.minutesToday == 0 }, "minutes that are not a plain small number count as 0")
check(parseClients("acme\n\n\t\t\n").isEmpty, "broken lines are dropped")
check(hoursText(0) == "0m" && hoursText(59) == "59m" && hoursText(60) == "1h 0m", "hours text")

print("\n\(passed) passed, \(failed) failed")
exit(failed == 0 ? 0 : 1)
