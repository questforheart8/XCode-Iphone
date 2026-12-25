import Foundation

extension Project {
    /// Unpacks a zip or copies a folder into a new temporary folder. Gives that folder and the project in it.
    public static func bringIn(_ source: URL) throws -> (staging: URL, project: URL) {
        let fm = FileManager.default, staging = fm.temporaryDirectory.appendingPathComponent("import-\(UUID().uuidString)")
        do {
            let project: URL
            if source.pathExtension.lowercased() == "zip" {
                let all = staging.appendingPathComponent("zip"), unpacked = try Unzip.unpack(source, to: all)
                project = staging.appendingPathComponent(unpacked == all ? source.deletingPathExtension().lastPathComponent : unpacked.lastPathComponent)
                if project != all { try fm.moveItem(at: unpacked, to: project) }
            } else {
                try fm.createDirectory(at: staging, withIntermediateDirectories: true)
                project = staging.appendingPathComponent(source.lastPathComponent)
                try fm.copyItem(at: source, to: project)
            }
            try forgetNotes(in: project)
            return (staging, project)
        } catch {
            try? fm.removeItem(at: staging)
            throw error
        }
    }

    /// Xphone's own notes about a project, such as its place on GitHub, count only on the iPhone that made them.
    static func forgetNotes(in project: URL) throws {
        let notes = project.appendingPathComponent(".xphone")
        if (try? FileManager.default.attributesOfItem(atPath: notes.path)) != nil { try FileManager.default.removeItem(at: notes) }
    }
}
