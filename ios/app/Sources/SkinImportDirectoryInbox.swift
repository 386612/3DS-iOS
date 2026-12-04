//
//  SkinImportDirectoryInbox.swift
//  3ds2apple
//
//  App-target side of the Documents/Skin Imports inbox: scans the folder on app
//  launch and when the Skin management page appears, imports each package with
//  ControllerSkins.importSkin, deletes the source file after a successful
//  import and keeps (and logs) the files that failed. Scans are serialised so
//  launch + page-open cannot import the same file twice.
//

import Foundation

struct SkinInboxScanResult {
    /// Names of the packages imported in this scan.
    var imported: [String] = []
    /// "file: reason" lines for packages that were kept in the inbox.
    var failures: [String] = []

    var importedCount: Int { imported.count }
    var isEmpty: Bool { imported.isEmpty && failures.isEmpty }
}

final class SkinImportDirectoryInbox {
    static let shared = SkinImportDirectoryInbox()

    private let queue = DispatchQueue(label: "com.kratos.3ds2apple.skin-inbox", qos: .utility)
    private let lock = NSLock()
    private var isScanning = false

    /// The inbox directory in Documents, created if needed (the launcher may
    /// write there even before the first import).
    func directory() -> URL? {
        let url = SkinImportDirectory.directory(documents: StorageInspector.documentsURL)
        do {
            try SkinImportDirectory.ensureDirectory(url)
            return url
        } catch {
            AppLog.log("[3ds2apple] skin inbox: cannot create %@: %@",
                       url.path, error.localizedDescription)
            return nil
        }
    }

    /// Scans and imports the inbox once; repeated calls while a scan is running
    /// are ignored (the running scan completes and reports). The completion is
    /// on the main thread.
    func scanAndImport(appVersion: String,
                       completion: ((SkinInboxScanResult) -> Void)? = nil) {
        guard beginScan() else { return }
        queue.async { [weak self] in
            guard let self else { return }
            defer { self.endScan() }
            var result = SkinInboxScanResult()
            let directory = SkinImportDirectory.directory(documents: StorageInspector.documentsURL)
            do {
                try SkinImportDirectory.ensureDirectory(directory)
            } catch {
                result.failures.append(L10n.format("The inbox folder could not be created: %@",
                                                   error.localizedDescription))
                AppLog.log("[3ds2apple] skin inbox: cannot create %@: %@",
                           directory.path, error.localizedDescription)
                DispatchQueue.main.async { completion?(result) }
                return
            }
            let archives = SkinImportDirectory.pendingArchives(in: directory)
            for url in archives {
                do {
                    let imported = try ControllerSkins.shared.importSkin(from: url,
                                                                         appVersion: appVersion)
                    // Only remove the source after a successful import; a failed
                    // file stays for the user/launcher to inspect or retry.
                    try? FileManager.default.removeItem(at: url)
                    result.imported.append(imported.installed.name)
                    AppLog.log("[3ds2apple] skin inbox: imported %@",
                               url.lastPathComponent)
                } catch {
                    result.failures.append(url.lastPathComponent + ": " + error.localizedDescription)
                    AppLog.log("[3ds2apple] skin inbox: kept %@ after a failed import: %@",
                               url.lastPathComponent, error.localizedDescription)
                }
            }
            DispatchQueue.main.async { completion?(result) }
        }
    }

    private func beginScan() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isScanning else { return false }
        isScanning = true
        return true
    }

    private func endScan() {
        lock.lock()
        isScanning = false
        lock.unlock()
    }
}
