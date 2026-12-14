import AppKit
import CoreAudio
import Foundation

/// The single app whose sound a Live Session captures as its system track, with every Core Audio process that plays
/// for it: a browser's or Electron app's helpers belong to the app, so it is captured as a whole.
public struct SourceApp: Sendable, Hashable, Identifiable {
    /// The app's process ID.
    public let id: pid_t
    public let name: String
    public let bundleID: String?
    /// The Core Audio process objects tapped together.
    public let processObjects: [AudioObjectID]
    /// Some process of the app is playing sound right now.
    public let isPlaying: Bool

    public init(id: pid_t, name: String, bundleID: String?, processObjects: [AudioObjectID], isPlaying: Bool) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.processObjects = processObjects
        self.isPlaying = isPlaying
    }

    /// Names the app across launches by its bundle ID, or by its process ID when it has none.
    public var reference: String { bundleID ?? String(id) }
}

/// A process Core Audio knows about, and the app it plays for.
public struct AudioProcess: Sendable, Equatable {
    public struct Owner: Sendable, Hashable {
        public let pid: pid_t
        public let name: String
        public let bundleID: String?
        /// A regular app with a Dock icon, rather than a daemon or command-line tool.
        public let isApp: Bool

        public init(pid: pid_t, name: String, bundleID: String?, isApp: Bool) {
            self.pid = pid
            self.name = name
            self.bundleID = bundleID
            self.isApp = isApp
        }
    }

    public let objectID: AudioObjectID
    public let isPlaying: Bool
    public let owner: Owner

    public init(objectID: AudioObjectID, isPlaying: Bool, owner: Owner) {
        self.objectID = objectID
        self.isPlaying = isPlaying
        self.owner = owner
    }
}

public enum SourceAppCatalog {
    /// The apps a Live Session can capture right now, those playing sound first, then by name.
    public static func running() -> [SourceApp] {
        sourceApps(from: AudioProcessList.read(), excluding: ProcessInfo.processInfo.processIdentifier)
    }

    /// The app a bundle ID or process ID names, as `SourceApp.reference` gives them.
    public static func app(_ reference: String, in apps: [SourceApp]) -> SourceApp? {
        apps.first { $0.bundleID == reference || String($0.id) == reference }
    }

    /// The Source App to capture when none is named: the one app playing sound, if only one is.
    public static func onlyPlaying(in apps: [SourceApp]) -> SourceApp? {
        let playing = apps.filter(\.isPlaying)
        return playing.count == 1 ? playing[0] : nil
    }

    /// Groups processes by the app they play for. Apps are listed whether or not they play; anything else, such as a
    /// command-line player, only while it plays. `excluding` is Escriba's own process, which is never a Source App.
    static func sourceApps(from processes: [AudioProcess], excluding ownPID: pid_t) -> [SourceApp] {
        Dictionary(grouping: processes, by: \.owner)
            .filter { owner, processes in owner.pid != ownPID && (owner.isApp || processes.contains(where: \.isPlaying)) }
            .map { owner, processes in
                SourceApp(
                    id: owner.pid,
                    name: owner.name,
                    bundleID: owner.bundleID,
                    processObjects: processes.map(\.objectID).sorted(),
                    isPlaying: processes.contains(where: \.isPlaying)
                )
            }
            .sorted { lhs, rhs in
                if lhs.isPlaying != rhs.isPlaying { return lhs.isPlaying }
                let order = lhs.name.localizedStandardCompare(rhs.name)
                return order == .orderedSame ? lhs.id < rhs.id : order == .orderedAscending
            }
    }
}

/// Reads Core Audio's process objects (`kAudioHardwarePropertyProcessObjectList`) and finds the app each plays for.
enum AudioProcessList {
    static func read() -> [AudioProcess] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        let objects: [AudioObjectID] = CoreAudioProperty.array(system, kAudioHardwarePropertyProcessObjectList)
        return objects.compactMap { object in
            guard let pid: pid_t = CoreAudioProperty.value(object, kAudioProcessPropertyPID), pid > 0 else { return nil }
            let bundleID = CoreAudioProperty.string(object, kAudioProcessPropertyBundleID).flatMap { $0.isEmpty ? nil : $0 }
            let isPlaying = (CoreAudioProperty.value(object, kAudioProcessPropertyIsRunningOutput) as UInt32?) == 1
            return AudioProcess(objectID: object, isPlaying: isPlaying, owner: owner(of: pid, bundleID: bundleID))
        }
    }

    /// A helper with a bundle ID (a browser's renderer, WebKit's GPU process) plays for the app responsible for it.
    /// A bare executable doesn't: `afplay` run from Terminal is its own Source App, not Terminal's.
    private static func owner(of pid: pid_t, bundleID: String?) -> AudioProcess.Owner {
        if bundleID != nil, let responsible = responsiblePID(for: pid),
           let app = NSRunningApplication(processIdentifier: responsible), app.activationPolicy == .regular {
            return AudioProcess.Owner(pid: responsible, name: app.localizedName ?? processName(responsible), bundleID: app.bundleIdentifier, isApp: true)
        }
        if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular {
            return AudioProcess.Owner(pid: pid, name: app.localizedName ?? processName(pid), bundleID: app.bundleIdentifier, isApp: true)
        }
        return AudioProcess.Owner(pid: pid, name: processName(pid), bundleID: bundleID, isApp: false)
    }

    private static func processName(_ pid: pid_t) -> String {
        var buffer = [UInt8](repeating: 0, count: Int(MAXCOMLEN) * 2 + 1)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : "Process \(pid)"
    }

    /// macOS tracks which app is responsible for each process; there is no public API for it.
    private static func responsiblePID(for pid: pid_t) -> pid_t? {
        typealias Function = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            return nil
        }
        let responsible = unsafeBitCast(symbol, to: Function.self)(pid)
        return responsible > 0 ? responsible : nil
    }
}

/// Reads of Core Audio object properties, in the global scope unless given another.
enum CoreAudioProperty {
    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(
        _ object: AudioObjectID,
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> T? {
        var address = address(selector, scope: scope)
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr else { return nil }
        return pointer.move()
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        (value(object, selector) as Unmanaged<CFString>?)?.takeRetainedValue() as String?
    }

    static func array<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [T] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        return [T](unsafeUninitializedCapacity: Int(size) / MemoryLayout<T>.stride) { buffer, initialized in
            let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, buffer.baseAddress!)
            initialized = status == noErr ? Int(size) / MemoryLayout<T>.stride : 0
        }
    }
}
