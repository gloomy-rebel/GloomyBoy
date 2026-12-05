import Foundation

extension GameLibrary {
    /// Renames save, clock, state and cheat files named after a game's ROM file
    /// (`<file name>.sav`) to the game's SHA-1 (`<SHA-1>.sav`), the names used since files
    /// follow the game rather than its file name.
    ///
    /// Files are only renamed, never rewritten, and an existing SHA-1 file is never replaced.
    /// Games whose file names share a stem are skipped, since their old files can't be told
    /// apart. Running it again does nothing. Returns the moves made, as "old → new" lines.
    @discardableResult
    public func migrateSaveFiles(saves: URL, states: URL, cheats: URL) -> [String] {
        let stems = games.map { ($0.fileName as NSString).deletingPathExtension }
        var moved: [String] = []
        for (game, stem) in zip(games, stems) where stems.filter({ $0 == stem }).count == 1 {
            guard stem != game.id else { continue }
            var pairs: [(URL, String)] = [(saves, "sav"), (saves, "rtc"), (cheats, "json")]
            pairs += (1...9).map { (states, "ss\($0)") }
            for (folder, ext) in pairs {
                let old = folder.appendingPathComponent(stem).appendingPathExtension(ext)
                let new = folder.appendingPathComponent(game.id).appendingPathExtension(ext)
                let fm = FileManager.default
                guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { continue }
                do {
                    try fm.moveItem(at: old, to: new)
                    moved.append("\(old.lastPathComponent) → \(new.lastPathComponent)")
                } catch {
                    continue
                }
            }
        }
        return moved
    }
}
