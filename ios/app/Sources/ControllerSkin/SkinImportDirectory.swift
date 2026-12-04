//
//  SkinImportDirectory.swift
//  3ds2apple
//
//  The desktop-launcher skin inbox: the app creates Documents/Skin Imports and
//  imports every .manicskin/.deltaskin package left there (on launch and when
//  the Skin management page opens). This file only knows the directory layout
//  and which files are candidates, so it is pure Foundation and unit-testable;
//  the app-target SkinImportDirectoryInbox performs the actual import/delete.
//

import Foundation

public enum SkinImportDirectory {
    /// Folder name under Documents that desktop launchers write to.
    public static let folderName = "Skin Imports"
    /// The two package extensions the importer understands.
    public static let supportedExtensions: Set<String> = ["manicskin", "deltaskin"]

    /// Documents/Skin Imports for a Documents directory.
    public static func directory(documents: URL) -> URL {
        documents.appendingPathComponent(folderName, isDirectory: true)
    }

    /// Creates the inbox directory (idempotent) and returns it.
    @discardableResult
    public static func ensureDirectory(_ directory: URL,
                                       fileManager: FileManager = .default) throws -> URL {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Whether a file name has a supported skin-package extension (case-insensitive).
    public static func isSupportedArchive(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    /// The packages waiting in the inbox, sorted by file name. Sub-directories
    /// and hidden files are ignored; only regular files with a supported
    /// extension are returned. A missing directory is a normal empty inbox.
    public static func pendingArchives(in directory: URL,
                                       fileManager: FileManager = .default) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isHiddenKey]
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .filter { url in
                guard isSupportedArchive(url) else { return false }
                let values = try? url.resourceValues(forKeys: Set(keys))
                return values?.isRegularFile == true
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
