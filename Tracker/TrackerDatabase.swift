import Foundation
import WhoopProtocol
import WhoopStore

/// Opens the on-device database that holds everything the strap sends.
public enum TrackerDatabase {
    /// One strap at a time, as in NOOP's default install.
    public static let deviceID = "my-whoop"

    public static func directory() throws -> URL {
        let files = FileManager.default
        let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        var folder = support.appendingPathComponent("Tracker", isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        protect(folder)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
        return folder
    }

    public static func open(in folder: URL? = nil) async throws -> WhoopStore {
        let folder = try folder ?? directory()
        let file = folder.appendingPathComponent("whoop.sqlite")
        protectDatabase(file)
        let store = try await WhoopStore(path: file.path)
        // The files exist only after the first open, and inherit the wrong class on some systems.
        protectDatabase(file)
        try await store.upsertDevice(id: deviceID, mac: nil, name: "WHOOP")
        return store
    }

    /// Readings arrive while the phone is locked. The default protection class would refuse those writes.
    private static func protectDatabase(_ file: URL) {
        for suffix in ["", "-wal", "-shm"] { protect(URL(fileURLWithPath: file.path + suffix)) }
    }

    private static func protect(_ url: URL) {
        #if os(iOS)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: url.path)
        #endif
    }
}
