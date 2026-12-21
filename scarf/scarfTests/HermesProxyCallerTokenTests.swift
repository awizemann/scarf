import AppKit
import Foundation
import Testing
@testable import scarf
import ScarfCore

/// v1.0.1+ `hermes proxy` caller key: read at click time from
/// `<HERMES_HOME>/proxy_token` and put on the clipboard only.
@MainActor
@Suite struct HermesProxyCallerTokenTests {

    private func withHome(_ body: (String, NSPasteboard) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // A private pasteboard, so the test never touches the user's clipboard.
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            try? FileManager.default.removeItem(at: dir)
        }
        try await body(dir.path, board)
    }

    @Test func copiesTheKeyWithoutItsLineEnding() async throws {
        try await withHome { home, board in
            try "test-key_123\n".write(toFile: home + "/proxy_token", atomically: true, encoding: .utf8)
            let vm = HermesProxyViewModel(context: .local)
            await vm.copyAPIKey(home: home, to: board)
            #expect(board.string(forType: .string) == "test-key_123")
            #expect(vm.copyKeyMessage?.contains("test-key_123") == false)
        }
    }

    @Test func aMissingOrEmptyFileLeavesTheClipboardAlone() async throws {
        try await withHome { home, board in
            board.clearContents()
            board.setString("before", forType: .string)
            let vm = HermesProxyViewModel(context: .local)
            await vm.copyAPIKey(home: home, to: board)
            #expect(board.string(forType: .string) == "before")
            #expect(vm.copyKeyMessage != nil)
            try "\n".write(toFile: home + "/proxy_token", atomically: true, encoding: .utf8)
            #expect(HermesProxyService.readCallerToken(home: home) == nil)
        }
    }

    @Test func aLinkOrAnOversizedFileIsNotAKey() async throws {
        try await withHome { home, _ in
            let path = home + "/proxy_token"
            try "secret".write(toFile: home + "/other", atomically: true, encoding: .utf8)
            try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: home + "/other")
            #expect(HermesProxyService.readCallerToken(home: home) == nil)
            try FileManager.default.removeItem(atPath: path)
            try String(repeating: "a", count: 5000).write(toFile: path, atomically: true, encoding: .utf8)
            #expect(HermesProxyService.readCallerToken(home: home) == nil)
        }
    }
}
