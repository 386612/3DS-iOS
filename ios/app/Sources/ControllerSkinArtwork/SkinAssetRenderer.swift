//
//  SkinAssetRenderer.swift
//  3ds2apple
//
//  M4: decodes skin PDF/PNG artwork into UIImage bitmaps for the SwiftUI artwork
//  layer, off the main thread, with the design 6.5/6.13 limits:
//  - a PDF page must exist, its mediaBox must be finite and <= 4096 points,
//  - a PNG source over 4096 px per side or over 16 million pixels is rejected
//    before ImageIO decodes it (a thumbnail is decoded straight to the target
//    size),
//  - the target bitmap is the display size x UIScreen scale, clamped to
//    4096 px / 16 MP for backgrounds and 2048 px / 4 MP for item artwork,
//  - results are cached in an NSCache with a 64 MB cost limit (keyed by file and
//    target pixel size) and the cache is purged on a memory warning.
//
//  Rendering happens on a utility queue; the SwiftUI layer fades the background
//  in when it arrives, so the Metal frame loop is never blocked.
//

import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UIKit

/// Renders and caches one skin package's artwork. Shared by the in-game artwork
/// layer and the settings preview; safe to call from any task.
final class SkinAssetRenderer {
    static let shared = SkinAssetRenderer()

    /// How a bitmap is used: backgrounds may use the full pixel budget, item
    /// artwork a smaller one. The role also namespaces the cache key.
    enum Role: String {
        case background
        case item

        var budget: SkinPixelBudget {
            self == .background ? .background : .item
        }
    }

    /// Design 6.13: skin artwork resident in memory <= 64 MB.
    static let defaultCacheCostLimit = 64 * 1024 * 1024
    static let defaultCacheCountLimit = 128

    private let cache = NSCache<NSString, UIImage>()
    private let renderQueue = DispatchQueue(
        label: "com.kratos.3ds2apple.skin-artwork",
        qos: .utility,
        attributes: .concurrent
    )
    private var memoryWarningObserver: NSObjectProtocol?

    init(cacheCostLimitBytes: Int = SkinAssetRenderer.defaultCacheCostLimit,
         cacheCountLimit: Int = SkinAssetRenderer.defaultCacheCountLimit) {
        cache.totalCostLimit = cacheCostLimitBytes
        cache.countLimit = cacheCountLimit
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clearCache()
        }
    }

    deinit {
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
    }

    // MARK: Configuration

    var cacheCostLimitBytes: Int {
        get { cache.totalCostLimit }
        set { cache.totalCostLimit = newValue }
    }

    var cacheCountLimit: Int {
        get { cache.countLimit }
        set { cache.countLimit = newValue }
    }

    /// Drops every decoded bitmap (delete/disable a skin, memory warning).
    func clearCache() {
        cache.removeAllObjects()
    }

    // MARK: Loading

    /// A cached bitmap for exactly this file and target pixel size, if any.
    func cachedImage(named name: String,
                     in packageDirectory: URL,
                     pointSize: CGSize,
                     displayScale: CGFloat,
                     role: Role) -> UIImage? {
        guard let request = Self.request(named: name,
                                         in: packageDirectory,
                                         pointSize: pointSize,
                                         displayScale: displayScale,
                                         role: role) else {
            return nil
        }
        return cache.object(forKey: request.key)
    }

    /// Renders (or returns the cached) bitmap for one skin asset.
    /// - Parameters:
    ///   - name: the info.json asset name (a flat .pdf/.png file name).
    ///   - packageDirectory: the installed skin's package directory (the folder
    ///     that holds info.json and the assets; M2 SkinStore supplies
    ///     SkinInstalledSkin.skinDirectoryURL).
    ///   - pointSize: how large the artwork is drawn, in game-view points.
    ///   - displayScale: UIScreen scale (SwiftUI displayScale).
    func image(named name: String,
               in packageDirectory: URL,
               pointSize: CGSize,
               displayScale: CGFloat,
               role: Role) async -> UIImage? {
        guard let request = Self.request(named: name,
                                         in: packageDirectory,
                                         pointSize: pointSize,
                                         displayScale: displayScale,
                                         role: role) else {
            return nil
        }
        if let cached = cache.object(forKey: request.key) {
            return cached
        }
        let rendered = await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            renderQueue.async {
                continuation.resume(returning: SkinAssetRenderer.render(request))
            }
        }
        guard let rendered else { return nil }
        let pixelWidth = rendered.cgImage?.width ?? Int(rendered.size.width * rendered.scale)
        let pixelHeight = rendered.cgImage?.height ?? Int(rendered.size.height * rendered.scale)
        let cost = max(pixelWidth * pixelHeight * 4, 1)
        cache.setObject(rendered, forKey: request.key, cost: cost)
        return rendered
    }

    /// The orientation background asset at the skin frame size.
    func backgroundImage(for layout: SkinLayout,
                         packageDirectory: URL,
                         displayScale: CGFloat) async -> UIImage? {
        guard let name = layout.backgroundAssetName else { return nil }
        return await image(named: name,
                           in: packageDirectory,
                           pointSize: layout.frame.size,
                           displayScale: displayScale,
                           role: .background)
    }

    // MARK: Request

    private struct RenderRequest {
        let url: URL
        let pixelSize: CGSize
        let role: Role

        var key: NSString {
            let width = Int(pixelSize.width.rounded())
            let height = Int(pixelSize.height.rounded())
            return "\(role.rawValue)|\(url.path)|\(width)x\(height)" as NSString
        }
    }

    private static func request(named name: String,
                                in packageDirectory: URL,
                                pointSize: CGSize,
                                displayScale: CGFloat,
                                role: Role) -> RenderRequest? {
        guard let url = SkinArtworkGeometry.assetURL(named: name, in: packageDirectory) else {
            AppLog.log("[3ds2apple] skin artwork: rejected asset name %@", name)
            return nil
        }
        guard let pixelSize = SkinArtworkGeometry.pixelSize(forPointSize: pointSize,
                                                           displayScale: displayScale,
                                                           budget: role.budget) else {
            return nil
        }
        return RenderRequest(url: url, pixelSize: pixelSize, role: role)
    }

    // MARK: Rendering (renderQueue only)

    private static func render(_ request: RenderRequest) -> UIImage? {
        switch request.url.pathExtension.lowercased() {
        case "pdf":
            return renderPDF(at: request.url, pixelSize: request.pixelSize, budget: request.role.budget)
        case "png":
            return renderPNG(at: request.url, pixelSize: request.pixelSize, budget: request.role.budget)
        default:
            return nil
        }
    }

    private static func renderPDF(at url: URL,
                                  pixelSize: CGSize,
                                  budget: SkinPixelBudget) -> UIImage? {
        guard let document = PDFDocument(url: url) else {
            AppLog.log("[3ds2apple] skin artwork: unreadable PDF %@", url.lastPathComponent)
            return nil
        }
        guard document.pageCount >= 1 else {
            AppLog.log("[3ds2apple] skin artwork: PDF without pages %@", url.lastPathComponent)
            return nil
        }
        if document.pageCount > 1 {
            AppLog.log("[3ds2apple] skin artwork: PDF has %ld pages, using the first (%@)",
                       document.pageCount, url.lastPathComponent)
        }
        guard let page = document.page(at: 0) else { return nil }
        let box = page.bounds(for: .mediaBox)
        guard SkinArtworkGeometry.isSourceSizeAllowed(box.size) else {
            AppLog.log("[3ds2apple] skin artwork: PDF page too large %@ (%.0fx%.0f pt)",
                       url.lastPathComponent, box.width, box.height)
            return nil
        }
        let width = max(1, Int(pixelSize.width.rounded()))
        let height = max(1, Int(pixelSize.height.rounded()))
        guard width * height <= budget.maximumPixels,
              max(width, height) <= budget.maximumDimension else {
            return nil
        }
        // Draw with CoreGraphics instead of PDFPage.draw: a CGPDF page transform
        // (getDrawingTransform) is the documented y-up convention, so the bitmap
        // is upright and the page's own rotation is applied. PDFKit stays the
        // document/page validation layer (page count, mediaBox, design 6.5).
        guard let pdf = CGPDFDocument(url as CFURL), let cgPage = pdf.page(at: 1) else {
            return nil
        }
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: width,
                                      height: height,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        let target = CGRect(x: 0, y: 0, width: width, height: height)
        let transform = cgPage.getDrawingTransform(.mediaBox,
                                                   rect: target,
                                                   rotate: 0,
                                                   preserveAspectRatio: false)
        context.saveGState()
        context.concatenate(transform)
        context.drawPDFPage(cgPage)
        context.restoreGState()
        guard let cgImage = context.makeImage() else { return nil }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }

    private static func renderPNG(at url: URL,
                                  pixelSize: CGSize,
                                  budget: SkinPixelBudget) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            AppLog.log("[3ds2apple] skin artwork: unreadable PNG %@", url.lastPathComponent)
            return nil
        }
        guard CGImageSourceGetCount(source) >= 1 else { return nil }
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)
                as? [CFString: Any],
              let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            return nil
        }
        // Reject an oversized source before ImageIO decodes it (design 6.5).
        guard SkinArtworkGeometry.isSourceSizeAllowed(
            CGSize(width: pixelWidth, height: pixelHeight)
        ) else {
            AppLog.log("[3ds2apple] skin artwork: PNG too large %@ (%ldx%ld)",
                       url.lastPathComponent, pixelWidth, pixelHeight)
            return nil
        }
        let targetWidth = max(1, Int(pixelSize.width.rounded()))
        let targetHeight = max(1, Int(pixelSize.height.rounded()))
        let maxPixelSize = max(targetWidth, targetHeight)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0,
                                                                options as CFDictionary) else {
            return nil
        }
        guard cgImage.width * cgImage.height <= budget.maximumPixels,
              max(cgImage.width, cgImage.height) <= budget.maximumDimension else {
            return nil
        }
        return UIImage(cgImage: cgImage, scale: 1, orientation: .up)
    }
}
