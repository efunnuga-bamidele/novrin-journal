import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A picture as dots of colour, four bytes each, the fourth unused.
public struct Dots: Sendable, Equatable {
    public let width: Int, height: Int, isWide: Bool, bytes: Data
    static let most = Limits.dots + 100_000
    init?(_ w: Int, _ h: Int, isWide: Bool, _ d: Data) { guard w > 0, h > 0, w <= 60_000, h <= 60_000, w * h <= Self.most, d.count == w * h * 4 else { return nil }; (width, height, self.isWide, bytes) = (w, h, isWide, d) }
    init?(wire d: Data) {
        guard d.count > 9 else { return nil }
        var r = Reader(d)
        guard let w = try? r.u32(), let h = try? r.u32(), let k = try? r.u8(), k <= 1 else { return nil }
        self.init(Int(w), Int(h), isWide: k == 1, d.dropFirst(9))
    }
    var head: Data { var d = Data(); d.add(UInt32(width)); d.add(UInt32(height)); d.append(isWide ? 1 : 0); return d }
    static func space(_ isWide: Bool) -> CGColorSpace { CGColorSpace(name: isWide ? CGColorSpace.displayP3 : CGColorSpace.sRGB)! }
    public var image: CGImage? {
        CGDataProvider(data: bytes as CFData).flatMap { CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: Self.space(isWide), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
    static func draw(_ i: CGImage, _ w: Int, _ h: Int, isWide: Bool) -> Dots? {
        var d = Data(count: w * h * 4)
        let ok = d.withUnsafeMutableBytes { p -> Bool in
            guard let c = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space(isWide), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            let r = CGRect(x: 0, y: 0, width: w, height: h)
            // A photo has no clear parts; without this they turn black
            c.setFillColor(CGColor(gray: 1, alpha: 1))
            c.fill(r)
            c.interpolationQuality = .high
            c.draw(i, in: r)
            return true
        }
        return ok ? Dots(w, h, isWide: isWide, d) : nil
    }
    public func scaled(side: Int) -> Dots? {
        let k = Double(side) / Double(max(width, height))
        guard k < 1, let i = image else { return self }
        return Self.draw(i, max(1, Int((Double(width) * k).rounded())), max(1, Int((Double(height) * k).rounded())), isWide: isWide)
    }
    /// A new file made from the dots alone, so nothing that was hidden in the old one can be in it.
    public func jpeg(_ quality: Double) -> Data? {
        let out = NSMutableData()
        guard let i = image, let w = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(w, i, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(w) ? out as Data : nil
    }
}

/// The program that opens pictures: the app started with `--reader`, locked in by macOS. It gets bytes through a pipe and gives back dots.
public enum PictureHelper {
    public static let word = "--reader"
    static let name = "NovrinJournalReader"

    static func read(_ d: Data, side: Int) throws -> Dots {
        guard let s = CGImageSourceCreateWithData(d as CFData, [kCGImageSourceShouldCache: false] as CFDictionary), CGImageSourceGetCount(s) > 0, let type = CGImageSourceGetType(s) as String?, UTType(type)?.conforms(to: .image) == true, UTType(type)?.conforms(to: .pdf) != true else { throw Trouble.unreadable("This is not a picture that macOS can read.") }
        let n = CGImageSourceGetPrimaryImageIndex(s)
        guard let p = CGImageSourceCopyPropertiesAtIndex(s, n, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { throw Trouble.unreadable("The picture is damaged.") }
        guard w <= Limits.pixels / h else { throw Trouble.tooLarge("The picture has more than \(Limits.pixels / 1_000_000) million dots.") }
        let k = min(1, (Double(Limits.dots) / (Double(w) * Double(h))).squareRoot()), long = min(side, Int(Double(max(w, h)) * k))
        guard let i = CGImageSourceCreateThumbnailAtIndex(s, n, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: max(1, long)] as CFDictionary), let out = Dots.draw(i, i.width, i.height, isWide: i.colorSpace?.isWideGamutRGB == true) else { throw Trouble.unreadable("The picture is damaged.") }
        return out
    }

    public static func serve() -> Never {
        var none = rlimit(rlim_cur: 0, rlim_max: 0)
        setrlimit(RLIMIT_CORE, &none)
        let parent = getppid()
        // Ends with the app, also in the middle of a picture
        let watch = Thread { while true { sleep(2); if getppid() != parent { _exit(0) } } }
        watch.stackSize = 1 << 19
        watch.start()
        // What frameworks print must not get into the answers
        let out = dup(STDOUT_FILENO)
        dup2(open("/dev/null", O_WRONLY), STDOUT_FILENO)
        dup2(open("/dev/null", O_WRONLY), STDERR_FILENO)
        func put(_ d: Data) { d.withUnsafeBytes { p in var at = 0; while at < p.count { let n = write(out, p.baseAddress! + at, p.count - at); if n <= 0 { if n < 0, errno == EINTR { continue }; _exit(0) }; at += n } } }
        func get(_ n: Int) -> Data { var d = Data(count: n), at = 0; while at < n { let k = d.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress! + at, n - at) }; if k < 0, errno == EINTR { continue }; if k <= 0 { _exit(0) }; at += k }; return d }
        while true {
            autoreleasepool {
                var r = Reader(get(12))
                guard let side = try? r.u32(), let n = try? r.u64(), n <= UInt64(Limits.photoFile) else { _exit(2) }
                let d = get(Int(n))
                do {
                    let p = try read(d, side: Int(side))
                    var h = Data([1])
                    h.add(UInt64(9 + p.bytes.count))
                    put(h + p.head); put(p.bytes)
                } catch {
                    let t = Data(error.localizedDescription.utf8)
                    var h = Data([0])
                    h.add(UInt64(t.count))
                    put(h + t)
                }
            }
        }
    }
    /// The packaged app has the helper as a second program in `Contents/Helpers`.
    public static func program(of app: Bundle = .main) -> URL {
        let own = app.bundleURL.appendingPathComponent("Contents/Helpers/\(name)")
        return FileManager.default.isExecutableFile(atPath: own.path) ? own : app.executableURL!
    }
}

/// Starts the helper, hands it one picture at a time, and ends it when it hangs or grows.
public final class Pictures: @unchecked Sendable {
    private let program: URL, patience: Double, memoryMost: UInt64
    private let turn = NSLock()
    private var process: Process?, input: Int32 = -1, output: Int32 = -1, jobs = 0
    private let stopTurn = NSLock()
    private var isStopping = false
    private enum Fall: Error { case crashed, slow, memory }

    public init(program: URL, patience: Double = 60, memory: UInt64 = 4 << 30) { (self.program, self.patience, memoryMost) = (program, patience, memory) }
    deinit { end() }

    private static let sandbox = "/usr/bin/sandbox-exec"
    /// Everything is allowed that macOS needs for its own frameworks; what could carry a picture away or change a file is not.
    static func rules(_ program: String) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        return """
        (version 1)(allow default)
        (deny network*)
        (deny file-write*)(allow file-write* (literal "/dev/null"))
        (deny file-read-data (subpath "/Users") (subpath "/Volumes") (subpath "/private/var/folders") (subpath "/private/tmp") (subpath "/private/var/tmp") (subpath "/Network") (subpath "/Library/Application Support") (subpath "/Library/Preferences") (subpath "/Applications") (subpath "/opt") (subpath "/usr/local") (subpath "/private/etc"))
        (allow file-read-data (literal \(q(program))) (literal \(q((program as NSString).deletingLastPathComponent))))
        (deny process-fork)(deny process-exec)(allow process-exec (literal \(q(program))))
        (deny user-preference-write)(deny user-preference-read)(deny distributed-notification-post)(deny authorization-right-obtain)(deny job-creation)
        (deny appleevent-send)(deny signal (target others))
        (deny mach-lookup (global-name-regex #"^com\\.apple\\.pasteboard") (global-name-regex #"^com\\.apple\\.coreservices\\.(launchservicesd|appleevents|quarantine)") (global-name "com.apple.nsurlsessiond") (global-name "com.apple.dnssd.service") (global-name-regex #"^com\\.apple\\.(SecurityServer|securityd|secd|security\\.|accountsd|cloudd|bird|CoreLocation|identityservicesd)") (global-name-regex #"^com\\.apple\\.(metadata|spotlight)"))
        """
    }
    private func start() throws {
        end()
        let broken = Trouble.unreadable("The part of the app that opens pictures does not start. Quit the app and open it again. Your diary is not affected.")
        // As the lock compares it: Foundation would leave out /private
        guard let p = realpath(program.path, nil) else { throw broken }
        let real = String(cString: p)
        free(p)
        guard FileManager.default.isExecutableFile(atPath: Self.sandbox) else { throw Trouble.unreadable("This macOS has no way to lock the picture reader in, so no picture is opened.") }
        let run = Process(), i = Pipe(), o = Pipe()
        run.executableURL = URL(fileURLWithPath: Self.sandbox)
        run.arguments = ["-p", Self.rules(real), real, PictureHelper.word]
        run.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
        run.currentDirectoryURL = URL(fileURLWithPath: "/")
        (run.standardInput, run.standardOutput, run.standardError) = (i, o, FileHandle.nullDevice)
        do { try run.run() } catch { throw broken }
        (input, output) = (dup(i.fileHandleForWriting.fileDescriptor), dup(o.fileHandleForReading.fileDescriptor))
        for f in [input, output] { _ = fcntl(f, F_SETFL, fcntl(f, F_GETFL) | O_NONBLOCK); _ = fcntl(f, F_SETFD, FD_CLOEXEC) }
        _ = fcntl(input, F_SETNOSIGPIPE, 1)
        try? i.fileHandleForWriting.close()
        try? o.fileHandleForReading.close()
        (process, jobs) = (run, 0)
    }
    private func end() {
        if input >= 0 { close(input) }
        if output >= 0 { close(output) }
        (input, output) = (-1, -1)
        if let p = process, p.isRunning { kill(p.processIdentifier, SIGKILL) }
        process = nil
    }
    /// Ends the helper with whatever picture it holds. The next picture starts a new one.
    public func stop() {
        stopTurn.withLock { isStopping = true }
        turn.withLock { end() }
        stopTurn.withLock { isStopping = false }
    }
    private func memory() -> UInt64 {
        guard let p = process else { return 0 }
        var r = rusage_info_v2()
        let ok = withUnsafeMutablePointer(to: &r) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(p.processIdentifier, RUSAGE_INFO_V2, $0) } }
        return ok == 0 ? r.ri_phys_footprint : 0
    }
    /// Slow. The picture upright, its longer side at most `side`.
    public func open(_ d: Data, side: Int = 60_000) throws -> Dots {
        guard d.count <= Limits.photoFile else { throw Trouble.tooLarge("A photo can have up to \(Limits.photoFile / 1_000_000) MB.") }
        return try turn.withLock {
            // A fresh helper now and then gives back what frameworks do not
            if process?.isRunning != true || jobs >= 500 || memory() > 1 << 30 { try start() }
            jobs += 1
            var isDone = false
            // Whatever goes wrong, the next picture gets a new helper
            defer { if !isDone { end() } }
            do {
                let (kind, answer) = try ask(d, side)
                isDone = true
                if kind == 0 { throw Trouble.unreadable(String(String(decoding: answer, as: UTF8.self).prefix(300))) }
                guard let p = Dots(wire: answer) else { isDone = false; throw Fall.crashed }
                return p
            } catch Fall.crashed { throw Trouble.unreadable("The picture is damaged, or of a kind that macOS cannot read.") } catch Fall.slow { throw Trouble.unreadable("The picture took too long to open.") } catch Fall.memory { throw Trouble.unreadable("The picture needs too much memory.") }
        }
    }
    private func ask(_ d: Data, _ side: Int) throws -> (UInt8, Data) {
        let begin = ProcessInfo.processInfo.systemUptime
        // Looked at in every round: also one that answers byte by byte has to end
        func hurry() throws { if ProcessInfo.processInfo.systemUptime - begin > patience { throw Fall.slow } }
        func wait(_ f: Int32, _ e: Int32) throws {
            while true {
                if stopTurn.withLock({ isStopping }) { throw Trouble.stopped }
                var p = pollfd(fd: f, events: Int16(e), revents: 0)
                if poll(&p, 1, 50) > 0 { return }
                try hurry()
                if memory() > memoryMost { throw Fall.memory }
            }
        }
        func send(_ d: Data) throws {
            try d.withUnsafeBytes { p in
                var at = 0
                while at < p.count {
                    try hurry()
                    let n = write(input, p.baseAddress! + at, min(p.count - at, 1 << 20))
                    if n > 0 { at += n } else if errno == EAGAIN { try wait(input, POLLOUT) } else if errno != EINTR { throw Fall.crashed }
                }
            }
        }
        func get(_ count: Int) throws -> Data {
            var d = Data(count: count), at = 0
            while at < count {
                try hurry()
                let n = d.withUnsafeMutableBytes { read(output, $0.baseAddress! + at, count - at) }
                if n > 0 { at += n } else if n < 0, errno == EAGAIN { try wait(output, POLLIN) } else if n == 0 || errno != EINTR { throw Fall.crashed }
            }
            return d
        }
        var h = Data()
        h.add(UInt32(min(60_000, max(1, side))))
        h.add(UInt64(d.count))
        try send(h)
        try send(d)
        var r = Reader(try get(9))
        let kind = try r.u8(), n = try r.u64()
        guard kind <= 1, n <= UInt64(Dots.most * 4 + 9) else { throw Fall.crashed }
        return (kind, try get(Int(n)))
    }

    public struct Ready: Sendable { public let preview: Data, photo: Data, width: Int, height: Int }
    static let previewSide = 640
    /// Slow. A clean photo and its preview, made from a file of any kind.
    public func clean(_ d: Data) throws -> Ready {
        let p = try open(d)
        guard let small = p.scaled(side: Self.previewSide)?.jpeg(0.8), let whole = p.jpeg(0.92) else { throw Trouble.unreadable("There is not enough memory for this picture.") }
        return Ready(preview: small, photo: whole, width: p.width, height: p.height)
    }
}
