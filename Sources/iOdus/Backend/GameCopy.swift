import Foundation

/// Copies a game folder to another drive, with progress and a stop.
enum GameCopy {
    /// The hidden folder of a copy that is not complete, or of old files that iOdus deletes.
    static let prefix = ".iodus-move-"

    struct Stopped: Error {}

    final class Control: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isStopped: Bool { lock.withLock { stopped } }
        func stop() { lock.withLock { stopped = true } }
    }

    /// True when both folders are on one drive. Then a move is only a new name.
    static func sameDrive(_ a: URL, _ b: URL) -> Bool {
        func device(_ url: URL) -> dev_t? {
            var info = stat()
            return stat(url.path, &info) == 0 ? info.st_dev : nil
        }
        guard let first = device(a), let second = device(b) else { return false }
        return first == second
    }

    /// The bytes of all files, as the copy writes them.
    static func size(_ folder: URL) throws -> Int64 {
        try items(folder).reduce(0) { $0 + $1.bytes }
    }

    private enum Kind { case folder, link, file }
    private struct Item { let path: String; let kind: Kind; let bytes: Int64; let mode: mode_t; let modified: timespec }

    /// Each item with its path in the folder. A folder comes before its content.
    private static func items(_ root: URL) throws -> [Item] {
        guard let names = FileManager.default.enumerator(atPath: root.path) else { throw failure("read", root.path, errno) }
        var result: [Item] = []
        while let name = names.nextObject() as? String {
            var info = stat()
            let path = root.path + "/" + name
            guard lstat(path, &info) == 0 else { throw failure("read", path, errno) }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: result.append(Item(path: name, kind: .folder, bytes: 0, mode: info.st_mode, modified: info.st_mtimespec))
            case S_IFLNK: result.append(Item(path: name, kind: .link, bytes: 0, mode: info.st_mode, modified: info.st_mtimespec))
            case S_IFREG: result.append(Item(path: name, kind: .file, bytes: info.st_size, mode: info.st_mode, modified: info.st_mtimespec))
            default: throw BackendError.failed("iOdus cannot move \(path).")
            }
        }
        return result
    }

    /// Copies `source` to the new folder `target`. The source does not change.
    /// After an error or a stop, `target` can be incomplete: the caller deletes it.
    static func copy(_ source: URL, to target: URL, control: Control, progress: (Int64, Int64) -> Void) throws {
        let list = try items(source)
        let total = list.reduce(0) { $0 + $1.bytes }
        if let free = Bytes.freeSpace(at: target.deletingLastPathComponent()), free < total {
            throw BackendError.failed("The move needs \(Bytes.text(total)), but the drive has only \(Bytes.text(free)) free.")
        }
        let fm = FileManager.default
        try fm.createDirectory(at: target, withIntermediateDirectories: false)
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 << 20, alignment: 16384)
        defer { buffer.deallocate() }
        var done: Int64 = 0
        progress(0, total)
        for item in list {
            if control.isStopped { throw Stopped() }
            let from = source.path + "/" + item.path, to = target.path + "/" + item.path
            switch item.kind {
            case .folder: try fm.createDirectory(atPath: to, withIntermediateDirectories: false)
            case .link: try fm.createSymbolicLink(atPath: to, withDestinationPath: fm.destinationOfSymbolicLink(atPath: from))
            case .file:
                try copyFile(item, from: from, to: to, buffer: buffer, control: control) {
                    done += $0
                    progress(done, total)
                }
            }
        }
        // The source gets deleted next: make sure that the drive really has the data.
        let folder = open(target.path, O_RDONLY)
        if folder >= 0 {
            if fcntl(folder, F_FULLFSYNC) != 0 { _ = fsync(folder) }
            close(folder)
        }
    }

    private static func copyFile(_ item: Item, from: String, to: String, buffer: UnsafeMutableRawBufferPointer,
                                 control: Control, wrote: (Int64) -> Void) throws {
        let input = open(from, O_RDONLY | O_NOFOLLOW)
        guard input >= 0 else { throw failure("read", from, errno) }
        defer { close(input) }
        // O_EXCL: two names that differ only in upper and lower case must not replace each other.
        let output = open(to, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard output >= 0 else { throw failure("write", to, errno) }
        var isOpen = true
        defer { if isOpen { close(output) } }
        // Large games must not push everything else out of the memory cache.
        _ = fcntl(input, F_NOCACHE, 1)
        _ = fcntl(output, F_NOCACHE, 1)
        var size: Int64 = 0
        while true {
            if control.isStopped { throw Stopped() }
            let count = read(input, buffer.baseAddress, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw failure("read", from, errno)
            }
            if count == 0 { break }
            var offset = 0
            while offset < count {
                let written = write(output, buffer.baseAddress! + offset, count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw failure("write", to, errno)
                }
                offset += written
            }
            size += Int64(count)
            wrote(Int64(count))
        }
        guard size == item.bytes else { throw BackendError.failed("\(from) changed during the move.") }
        // Some drives have no file modes: that is not an error.
        _ = fchmod(output, item.mode & 0o777)
        var times = [item.modified, item.modified]
        _ = futimens(output, &times)
        guard fsync(output) == 0 else { throw failure("write", to, errno) }
        isOpen = false
        guard close(output) == 0 else { throw failure("write", to, errno) }
    }

    private static func failure(_ action: String, _ path: String, _ code: Int32) -> BackendError {
        switch code {
        case ENOSPC: return .failed("The drive is full.")
        case EFBIG: return .failed("The drive cannot store a file of this size. A FAT32 drive has a limit of 4 GB for one file.")
        default: return .failed("iOdus could not \(action) \((path as NSString).lastPathComponent): \(String(cString: strerror(code))).")
        }
    }
}
