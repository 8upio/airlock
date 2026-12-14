// airlock menu bar: what the menu shows, from `airlock list --porcelain`.
// No AppKit here, so tests/menubar (swiftc Model.swift ModelTests.swift)
// runs on any Mac with the Command Line Tools.

import Foundation

struct Client: Equatable {
    let name: String
    let isOpen: Bool
    let minutesToday: Int
}

/// airlock's own rule for client names (valid_name in bin/airlock). The list
/// comes from files a workspace can influence, so anything else is dropped
/// before it can reach a menu title or a command line.
func isValidClientName(_ s: String) -> Bool {
    guard (1...41).contains(s.count), let first = s.unicodeScalars.first else { return false }
    let lower = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789")
    guard lower.contains(first) else { return false }
    return s.unicodeScalars.allSatisfy { lower.contains($0) || $0 == "-" }
}

/// Lines `name TAB open|closed TAB minutes`. Odd names are dropped, minutes
/// that are not a plain number count as 0.
func parseClients(_ output: String) -> [Client] {
    output.split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
        let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard f.count >= 2, isValidClientName(f[0]) else { return nil }
        let open = f[1] == "open"
        var minutes = 0
        if open, f.count >= 3, !f[2].isEmpty, f[2].allSatisfy(\.isASCII), f[2].allSatisfy(\.isNumber), let m = Int(f[2]), m < 100_000 {
            minutes = m
        }
        return Client(name: f[0], isOpen: open, minutesToday: minutes)
    }
}

/// 80 -> "1h 20m", 5 -> "5m"
func hoursText(_ minutes: Int) -> String {
    minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
}

/// Text next to the lock in the menu bar: nothing when all is locked, the one
/// open client with its hours, or how many are open with the hours summed.
func statusTitle(_ clients: [Client]) -> String {
    let open = clients.filter(\.isOpen)
    switch open.count {
    case 0: return ""
    case 1: return "\(open[0].name) \(hoursText(open[0].minutesToday))"
    default: return "\(open.count) open \(hoursText(open.reduce(0) { $0 + $1.minutesToday }))"
    }
}
