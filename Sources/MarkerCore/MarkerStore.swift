import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// One open video. All calls are serialized by the caller.
public final class MarkerStore {
    public enum Update {
        case unchanged
        case loaded(MarkerDocument?, message: String?)
        case blocked(String)
        case message(String)
    }

    public enum Save {
        case saved(message: String?)
        case conflict(Update, recovery: URL)
    }

    private enum Revision: Equatable {
        case missing
        case bytes(Data)
        case unreadable(String)
    }

    public let adjacentURL: URL
    public let fallbackURL: URL
    public private(set) var url: URL
    private var revision: Revision = .missing
    private var otherRevision: Revision?
    private var canReplace = false

    public var usingFallback: Bool { url == fallbackURL }

    public init(video: URL, fallback: URL) {
        adjacentURL = video.appendingPathExtension("markers.json")
        fallbackURL = fallback
        url = adjacentURL
    }

    public func open() -> Update {
        let fallback = read(fallbackURL)
        let adjacent = read(adjacentURL)
        url = fallback == .missing ? adjacentURL : fallbackURL
        otherRevision = usingFallback ? adjacent : nil
        let message = usingFallback ? fallbackMessage(adjacentExists: adjacent != .missing) : nil
        return adopt(usingFallback ? fallback : adjacent, message: message)
    }

    public func poll() -> Update {
        let current = read(url)
        var message: String?
        if usingFallback {
            let adjacent = read(adjacentURL)
            if adjacent != otherRevision {
                otherRevision = adjacent
                message = "The sidecar beside the video changed. This review is using the copy in Application Support. Both files have been preserved.\n\(adjacentURL.path)"
            }
        }
        guard current != revision else {
            if let message { return .message(message) }
            return .unchanged
        }
        return adopt(current, message: message ?? "Marker changes from disk were reloaded.")
    }

    public func save(_ document: MarkerDocument) throws -> Save {
        let bytes = try document.encoded()
        let current = read(url)
        if current != revision {
            let recovery = try preserve(bytes)
            return .conflict(adopt(current, message: "Marker changes from disk were reloaded."), recovery: recovery)
        }
        guard canReplace else { throw StoreIssue.protected(url) }
        do {
            return try write(bytes)
        } catch where !usingFallback && isReadOnly(error) {
            return try saveToFallback(bytes)
        }
    }

    private func saveToFallback(_ bytes: Data) throws -> Save {
        // An independently created fallback must be treated as an external edit.
        let fallback = read(fallbackURL)
        if fallback != .missing {
            let recovery = try preserve(bytes)
            otherRevision = revision
            url = fallbackURL
            return .conflict(adopt(fallback, message: fallbackMessage(adjacentExists: otherRevision != .missing)), recovery: recovery)
        }
        try FileManager.default.createDirectory(at: fallbackURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        otherRevision = revision
        url = fallbackURL
        revision = .missing
        canReplace = true
        let outcome = try write(bytes)
        if case .saved(nil) = outcome {
            return .saved(message: fallbackMessage(adjacentExists: otherRevision != .missing))
        }
        return outcome
    }

    private func write(_ bytes: Data) throws -> Save {
        let stage = try stageBytes(bytes, directory: url.deletingLastPathComponent())
        var keepStage = false
        defer { if !keepStage { try? FileManager.default.removeItem(at: stage) } }

        let current = read(url)
        if current != revision {
            let recovery = try preserve(bytes)
            return .conflict(adopt(current, message: "Marker changes from disk were reloaded."), recovery: recovery)
        }
        if current == .missing {
            let result = stage.path.withCString { source in
                url.path.withCString { destination in link(source, destination) }
            }
            if result != 0 {
                let failure = errno
                if failure == EEXIST {
                    let recovery = try preserve(bytes)
                    return .conflict(adopt(read(url), message: "A sidecar created on disk was loaded."), recovery: recovery)
                }
                throw posixError(failure)
            }
        } else {
            #if canImport(Darwin)
            // Exchange both names atomically. If an uncoordinated writer raced
            // the last check, its complete file is still at the staging name.
            let result = stage.path.withCString { source in
                url.path.withCString { destination in renameatx_np(AT_FDCWD, source, AT_FDCWD, destination, UInt32(RENAME_SWAP)) }
            }
            #else
            let result = stage.path.withCString { source in
                url.path.withCString { destination in markerRenameExchange(AT_FDCWD, source, AT_FDCWD, destination, 2) }
            }
            #endif
            if result != 0 {
                let failure = errno
                if failure == ENOENT {
                    let current = read(url)
                    if current != revision {
                        let recovery = try preserve(bytes)
                        return .conflict(adopt(current, message: "The sidecar changed on disk."), recovery: recovery)
                    }
                }
                throw posixError(failure)
            }
            if read(stage) != current {
                keepStage = true
                revision = .bytes(bytes)
                return .saved(message: "Another program wrote the sidecar while MarkerPlayer was saving. Your edit was saved. The other version was preserved here:\n\(stage.path)")
            }
        }
        revision = .bytes(bytes)
        return .saved(message: nil)
    }

    private func stageBytes(_ bytes: Data, directory: URL) throws -> URL {
        let staging = directory.appendingPathComponent("MarkerPlayer-Recovery-\(UUID().uuidString).json")
        let descriptor = staging.path.withCString { path in
            #if canImport(Darwin)
            Darwin.open(path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
            #else
            Glibc.open(path, O_CREAT | O_EXCL | O_WRONLY, mode_t(0o600))
            #endif
        }
        guard descriptor >= 0 else { throw posixError(errno) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: bytes)
            try handle.synchronize()
            try handle.close()
            return staging
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    private func preserve(_ bytes: Data) throws -> URL {
        let directory = fallbackURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try stageBytes(bytes, directory: directory)
    }

    private func read(_ location: URL) -> Revision {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else {
                return .unreadable("The sidecar path is not a regular file.")
            }
            return .bytes(try Data(contentsOf: location))
        } catch let error as NSError {
            if error.domain == NSCocoaErrorDomain &&
                (error.code == CocoaError.Code.fileNoSuchFile.rawValue || error.code == CocoaError.Code.fileReadNoSuchFile.rawValue) {
                return .missing
            }
            return .unreadable(error.localizedDescription)
        }
    }

    private func adopt(_ new: Revision, message: String?) -> Update {
        revision = new
        canReplace = false
        switch new {
        case .missing:
            canReplace = true
            return .loaded(nil, message: message)
        case .bytes(let bytes):
            do {
                let document = try MarkerDocument.decode(bytes)
                canReplace = true
                return .loaded(document, message: message)
            } catch {
                return .blocked("The marker file was kept intact. Saving is paused until it can be read.\n\(url.path)\n\(error.localizedDescription)")
            }
        case .unreadable(let detail):
            return .blocked("The marker file could not be read. Saving is paused.\n\(url.path)\n\(detail)")
        }
    }

    private func fallbackMessage(adjacentExists: Bool) -> String {
        let location = "Markers for this video are saved in Application Support.\n\(fallbackURL.path)"
        return adjacentExists ? location + "\nThe sidecar beside the video is also present." : location
    }

    private func posixError(_ code: Int32) -> NSError {
        NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: url.path])
    }

    private func isReadOnly(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain &&
            (error.code == CocoaError.Code.fileWriteNoPermission.rawValue || error.code == CocoaError.Code.fileWriteVolumeReadOnly.rawValue) { return true }
        if error.domain == NSPOSIXErrorDomain {
            return [EACCES, EPERM, EROFS, ENOTSUP, EOPNOTSUPP, ENOSYS, EINVAL].contains(Int32(error.code))
        }
        if let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError { return isReadOnly(cause) }
        return false
    }
}

#if !canImport(Darwin)
@_silgen_name("renameat2")
private func markerRenameExchange(
    _ oldDirectory: Int32, _ oldPath: UnsafePointer<CChar>, _ newDirectory: Int32,
    _ newPath: UnsafePointer<CChar>, _ flags: UInt32
) -> Int32
#endif

public enum StoreIssue: LocalizedError {
    case protected(URL)

    public var errorDescription: String? {
        switch self {
        case .protected(let url):
            return "Saving is paused to protect the existing marker file.\n\(url.path)"
        }
    }
}
