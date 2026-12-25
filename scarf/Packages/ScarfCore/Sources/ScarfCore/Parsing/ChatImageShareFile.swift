import Foundation

/// Temp copy of an image's ORIGINAL bytes for share sheets (gh#153). Each
/// file sits in its own private folder so removing it never touches other
/// files. All file work runs off the caller's actor.
public enum ChatImageShareFile {
    public static func write(_ data: Data, name: String,
                             in base: URL = FileManager.default.temporaryDirectory) async -> URL? {
        await Task.detached(priority: .userInitiated) { () -> URL? in
            let dir = base.appendingPathComponent("scarf-chat-image-\(UUID().uuidString)", isDirectory: true)
            let safeName = (name as NSString).lastPathComponent
            guard !safeName.isEmpty, safeName != ".", safeName != ".." else { return nil }
            do {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let file = dir.appendingPathComponent(safeName)
                try data.write(to: file, options: .atomic)
                return file
            } catch {
                return nil
            }
        }.value
    }

    /// Removes the private folder `write` made for `file`. Refuses anything
    /// that isn't one of those folders directly inside `base` (symlinks
    /// resolved, so `/var` and `/private/var` compare equal).
    public static func remove(_ file: URL,
                              in base: URL = FileManager.default.temporaryDirectory) async {
        let dir = file.deletingLastPathComponent()
        guard dir.lastPathComponent.hasPrefix("scarf-chat-image-"),
              dir.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
                == base.resolvingSymlinksInPath().standardizedFileURL.path
        else { return }
        await Task.detached { try? FileManager.default.removeItem(at: dir) }.value
    }
}
