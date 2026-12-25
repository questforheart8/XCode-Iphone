import Foundation
import PhotosUI
import Security
import SwiftUI
import UIKit
import XphoneCore

/// Keeps the GitHub token in the iPhone's keychain, never in a file.
enum Keychain {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Xphone", kSecAttrAccount as String: "GitHub",
    ]

    static func read() -> String? {
        var result: CFTypeRef?
        let search = query.merging([kSecReturnData as String: true]) { $1 }
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ token: String?) throws {
        guard let token, !token.isEmpty else {
            // A token that is still there must not look removed.
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw problem(status) }
            return
        }
        let values: [String: Any] = [kSecValueData as String: Data(token.utf8), kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw problem(status) }
    }

    private static func problem(_ status: OSStatus) -> Error {
        let text = SecCopyErrorMessageString(status, nil) as String? ?? "error \(status)"
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "The keychain didn't do that: \(text)"])
    }
}

enum Live {
    private static let session = URLSession(configuration: .ephemeral)

    static let http: HTTP = { request in
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, response)
    }

    /// Lets VoiceOver say something that a person would otherwise only see. `isWaiting` lets it finish its sentence first.
    static func say(_ text: String, isWaiting: Bool = false) {
        let words = NSAttributedString(string: text, attributes: [.accessibilitySpeechQueueAnnouncement: isWaiting])
        UIAccessibility.post(notification: .announcement, argument: words)
    }

    @MainActor static var versions: Report.Versions {
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return .init(device: "iOS \(UIDevice.current.systemVersion), \(model), Xphone \(version)")
    }

    /// Such as "1.0 (2612252310)". The number is the time of the code's last change.
    static let version = ["CFBundleShortVersionString", "CFBundleVersion"].enumerated().map { index, key in
        let text = Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "?"
        return index == 0 ? text : "(\(text))"
    }.joined(separator: " ")

    /// A PDF's first page as a PNG at some scale, or another picture as a PNG in its own size.
    static func draw(_ file: URL, _ scale: Int?) -> Data? {
        guard let scale else { return UIImage(contentsOfFile: file.path)?.pngData() }
        guard let page = CGPDFDocument(file as CFURL)?.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox), format = UIGraphicsImageRendererFormat()
        guard box.width > 0, box.height > 0 else { return nil }
        format.scale = CGFloat(scale)
        format.opaque = false
        return UIGraphicsImageRenderer(size: box.size, format: format).pngData { context in
            // PDFs count from the bottom, and pictures from the top.
            context.cgContext.translateBy(x: 0, y: box.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            context.cgContext.translateBy(x: -box.minX, y: -box.minY)
            context.cgContext.drawPDFPage(page)
        }
    }

    /// Any picture that a project can have, also those that UIKit can't read.
    static func picture(_ file: URL) -> UIImage? {
        switch file.pathExtension.lowercased() {
        case "svg", "icon", "pdf": return (try? Builder.asPDF(file) { draw($0, file.pathExtension == "icon" ? 1 : 3) }).flatMap { $0 }.flatMap(UIImage.init(data:))
        default: return UIImage(contentsOfFile: file.path)
        }
    }

    /// A picture from Photos as a PNG file with some name.
    @MainActor static func pngFile(from item: PhotosPickerItem?, named name: String) async -> URL? {
        guard let data = try? await item?.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return nil }
        let format = UIGraphicsImageRendererFormat(), folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        format.scale = image.scale
        // Drawing it turns it the right way up, which a PNG can't do by itself.
        let png = UIGraphicsImageRenderer(size: image.size, format: format).pngData { _ in image.draw(in: CGRect(origin: .zero, size: image.size)) }
        let file = folder.appendingPathComponent(name + ".png")
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil, (try? png.write(to: file)) != nil else { return nil }
        return file
    }

    /// Uses a file that another app or the Files app gave.
    @discardableResult static func reading<T>(_ file: URL, _ work: (URL) throws -> T) rethrows -> T {
        let isScoped = file.startAccessingSecurityScopedResource()
        defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
        return try work(file)
    }

    /// A square picture without transparency, as app icons must be.
    static func squarePNG(_ image: UIImage, _ side: Int) -> Data? {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: side, height: side)
        return UIGraphicsImageRenderer(size: size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}

/// Lets a button stop work that is running on another thread.
final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// The compiler and the SDK. The compiler can do only one thing at a time, so all its work waits in one line.
final class CompilerService: @unchecked Sendable {
    static let shared = CompilerService()

    /// Kept by iOS between app updates, unlike the caches folder.
    private static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    private static let stageFile = support.appendingPathComponent("stage.txt")
    let store = SDKStore(root: support.appendingPathComponent("SDK"),
                         swiftResources: Bundle.main.bundleURL.appendingPathComponent("swift"))
    private let queue = DispatchQueue(label: "compiler", qos: .userInitiated)
    private var loaded: EmbeddedCompiler?

    private func compiler() throws -> EmbeddedCompiler {
        if let loaded { return loaded }
        guard let frameworks = Bundle.main.privateFrameworksURL else { throw BuildError.engineMissing("Frameworks") }
        let new = try EmbeddedCompiler(engine: frameworks.appendingPathComponent("libXToolCompilerEngine.dylib"))
        loaded = new
        return new
    }

    private func run<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let result = Result { try work() }
                Self.note(nil)
                continuation.resume(with: result)
            }
        }
    }

    // MARK: Crashes

    /// A serious compiler error closes the whole app, because the compiler runs inside it. This note says what was going on.
    private static func note(_ stage: String?) {
        guard let stage else { try? FileManager.default.removeItem(at: stageFile); return }
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? Data(stage.utf8).write(to: stageFile)
    }

    /// What Xphone was doing if it closed in the middle of something. Can be asked once.
    static func takeUnfinishedStage() -> String? {
        defer { note(nil) }
        return try? String(contentsOf: stageFile, encoding: .utf8)
    }

    // MARK: Work

    func importXcode(_ file: URL, stop: StopFlag, progress: @escaping (Double) -> Void) async throws {
        try await run {
            let isScoped = file.startAccessingSecurityScopedResource()
            defer { if isScoped { file.stopAccessingSecurityScopedResource() } }
            Self.note("Copying the iOS SDK out of Xcode")
            try FileManager.default.createDirectory(at: Self.support, withIntermediateDirectories: true)
            try self.store.importXcode(file, isCancelled: { stop.isSet }, progress: progress)
            // It can be downloaded again, so it doesn't belong in backups.
            var folder = Self.support.appendingPathComponent("SDK"), values = URLResourceValues()
            values.isExcludedFromBackup = true
            try folder.setResourceValues(values)
        }
    }

    func prepare(progress: @escaping (String) -> Void) async throws {
        try await run {
            try self.store.prepare(with: self.compiler()) { step in
                Self.note(step)
                progress(step)
            }
        }
    }

    /// How much room the SDK takes, in bytes.
    func sdkSize() async -> Int64 {
        await Task.detached(priority: .utility) {
            let files = FileManager.default.enumerator(at: Self.support.appendingPathComponent("SDK"), includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
            var size: Int64 = 0
            while let file = files?.nextObject() as? URL { size += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0) }
            return size
        }.value
    }

    func removeSDK() async throws { try await run { try self.store.remove() } }

    func build(_ folder: URL, name: String, debug: Bool, keepsLog: Bool, stop: StopFlag,
               progress: @escaping (String) -> Void) async throws -> (Builder.Output, [String]) {
        try await run {
            var project = try Project.read(folder, debug: debug)
            project.keepsLog = keepsLog
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("Build/" + name)
            let builder = Builder(compiler: try self.compiler(), layout: try self.store.layout(), resizeIcon: { file, side in
                UIImage(contentsOfFile: file.path).flatMap { Live.squarePNG($0, side) }
            }, draw: Live.draw)
            let output = try builder.build(project, in: work, isCancelled: { stop.isSet }) { step in
                Self.note("\(step) (\(name))")
                progress(step)
            }
            return (output, project.warnings)
        }
    }

    func clean() async throws {
        try await run {
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("Build")
            if FileManager.default.fileExists(atPath: work.path) { try FileManager.default.removeItem(at: work) }
        }
    }
}
