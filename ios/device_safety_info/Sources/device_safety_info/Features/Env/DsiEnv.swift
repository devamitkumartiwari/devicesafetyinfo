import Foundation

/// Secure env values for Swift code, such as an SDK you configure in `AppDelegate`. The value
/// is decrypted by the same native code and guard as the Dart side, and never passes through
/// Dart.
///
/// ```swift
/// var key = try DsiEnv.secret("MAPS_KEY")
/// defer { key.resetBytes(in: 0..<key.count) }
/// MapsSdk.configure(apiKey: String(decoding: key, as: UTF8.self))
/// ```
///
/// Builds whose key is released by a server (`remote: kek_file`) must be opened from Dart first
/// (`AppEnv.init(remote: ...)`); `biometric: true` keys can only be read from Dart, which shows
/// the prompt. Values can't be put in `Info.plist`: that file is plain text by design.
public enum DsiEnv {
    /// No guard checks. Local debugging only.
    public static let guardNone: UInt32 = 0
    /// Refuses on hooking and debugger signals (the default).
    public static let guardStandard: UInt32 = 0x1E7
    /// Also refuses on jailbreak evidence.
    public static let guardStrict: UInt32 = 0x1E7 | 0x8 | 0x200 | 0x400

    /// A secure env read failed; `code` is one of the `DSI_ENV_*` results (src/dsi_env.h).
    public struct Failure: Error, CustomStringConvertible {
        public let code: Int32
        public let description: String
    }

    /// Whether this app was built with secure env.
    public static var isAvailable: Bool {
        guard let info = Symbols.shared?.info else { return false }
        return info() & 1 != 0
    }

    /// The secret `name`. Zero the data after use.
    public static func secret(_ name: String, guard mask: UInt32 = guardStandard) throws -> Data {
        try read(name, guard: mask, wantSecret: true)
    }

    /// The non-secret `name` as text.
    public static func string(_ name: String, guard mask: UInt32 = guardStandard) throws -> String {
        String(decoding: try read(name, guard: mask, wantSecret: false), as: UTF8.self)
    }

    private static let lock = NSLock()

    private static func read(_ name: String, guard mask: UInt32, wantSecret: Bool) throws -> Data {
        guard let s = Symbols.shared else {
            throw Failure(code: -1, description: "Secure env isn't available (native library not loaded).")
        }
        lock.lock()
        defer { lock.unlock() }
        let info = s.info()
        if info & 1 == 0 {
            throw Failure(
                code: -1,
                description: "Secure env isn't set up: add hooks.user_defines.device_safety_info.secure_env "
                    + "to the app's pubspec.yaml and rebuild.")
        }
        if info & 4 == 0 {
            if info & 8 != 0 {
                throw Failure(
                    code: -7,
                    description: "This build's key is released by your server: open it from Dart first.")
            }
            var binding = Array((info & 2 != 0 ? Bundle.main.bundleIdentifier ?? "" : "").utf8)
            var fired: UInt32 = 0
            let code = binding.withUnsafeMutableBufferPointer {
                s.open(mask, $0.baseAddress, UInt32($0.count), &fired)
            }
            try check(code, fired, name)
        }
        var nameBytes = Array(name.utf8)
        var flags: UInt32 = 0
        var fired: UInt32 = 0
        let size = nameBytes.withUnsafeMutableBufferPointer {
            s.get($0.baseAddress, UInt32($0.count), nil, 0, &flags, &fired)
        }
        try check(size, fired, name)
        if !wantSecret && flags & 1 != 0 {
            throw Failure(
                code: -100,
                description: "\(name) is secret: read it with DsiEnv.secret and zero the data after use.")
        }
        guard let buffer = s.bufNew(UInt32(size)) else {
            throw Failure(code: -6, description: "Out of memory.")
        }
        defer { s.bufFree(buffer, UInt32(size)) }
        let got = nameBytes.withUnsafeMutableBufferPointer {
            s.get($0.baseAddress, UInt32($0.count), buffer, UInt32(size), &flags, &fired)
        }
        try check(got, fired, name)
        return Data(bytes: buffer, count: Int(got))
    }

    private static func check(_ code: Int32, _ fired: UInt32, _ name: String) throws {
        guard code < 0 else { return }
        let message: String
        switch code {
        case -2: message = "Secure config was not decrypted: the app environment looks compromised (signals 0x\(String(fired, radix: 16)))."
        case -3: message = "Secure config failed its integrity check (modified app or data, or a bind_app_id mismatch)."
        case -4: message = "No secure env key \(name)."
        case -5: message = "Secure config is closed (a guard check fired, or it was closed)."
        case -11: message = "\(name) needs biometric confirmation: read it from Dart (AppEnv.secret shows the prompt)."
        default: message = "Secure env read failed (code \(code))."
        }
        throw Failure(code: code, description: message)
    }

    /// The C functions, looked up in the already-loaded `dsi` library (it ships as a native code
    /// asset next to the plugin), so the plugin has no link-time dependency on it.
    private struct Symbols {
        typealias Info = @convention(c) () -> UInt32
        typealias Open = @convention(c) (UInt32, UnsafePointer<UInt8>?, UInt32, UnsafeMutablePointer<UInt32>?) -> Int32
        typealias Get = @convention(c) (
            UnsafePointer<UInt8>?, UInt32, UnsafeMutablePointer<UInt8>?, UInt32,
            UnsafeMutablePointer<UInt32>?, UnsafeMutablePointer<UInt32>?
        ) -> Int32
        typealias BufNew = @convention(c) (UInt32) -> UnsafeMutablePointer<UInt8>?
        typealias BufFree = @convention(c) (UnsafeMutablePointer<UInt8>?, UInt32) -> Void

        let info: Info
        let open: Open
        let get: Get
        let bufNew: BufNew
        let bufFree: BufFree

        static let shared: Symbols? = {
            // RTLD_DEFAULT finds it once Dart has loaded the library; otherwise load the
            // framework the native assets build embeds.
            let handle = UnsafeMutableRawPointer(bitPattern: -2)
            func find(_ name: String) -> UnsafeMutableRawPointer? {
                if let p = dlsym(handle, name) { return p }
                if let fw = Bundle.main.privateFrameworksPath,
                    let lib = dlopen("\(fw)/dsi.framework/dsi", RTLD_NOW)
                {
                    return dlsym(lib, name)
                }
                return nil
            }
            guard let i = find("dsi_env_info"), let o = find("dsi_env_open"), let g = find("dsi_env_get"),
                let n = find("dsi_env_buf_new"), let f = find("dsi_env_buf_free")
            else { return nil }
            return Symbols(
                info: unsafeBitCast(i, to: Info.self), open: unsafeBitCast(o, to: Open.self),
                get: unsafeBitCast(g, to: Get.self), bufNew: unsafeBitCast(n, to: BufNew.self),
                bufFree: unsafeBitCast(f, to: BufFree.self))
        }()
    }
}
