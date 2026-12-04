//
//  SkinScreenFilters.swift
//  3ds2apple
//
//  DeltaSkin screens[].filters support. The GPU presenter draws the console
//  picture straight into its Metal viewports, so it cannot post-process the live
//  frames; these CoreImage filters are therefore applied on the readback
//  fallback path only (the importer reports ignoredFilters for GPU skins). 3DS
//  skins in the wild do not use filters today, so this mostly completes the
//  format and keeps future overlay skins working in the fallback mode.
//
//  The filter list comes from an untrusted info.json: only CoreImage built-ins
//  (CI...) are instantiated, the count is capped, and every parameter is mapped
//  explicitly (numbers, strings, booleans, points/rectangles, arrays).
//

import CoreImage
import CoreGraphics
import Foundation

enum SkinScreenFilters {
    /// A hostile skin cannot ask the fallback path to run an unbounded chain.
    static let maximumFilterCount = 12

    /// Applies the filter chain to one decoded screen image. Returns the input
    /// image unchanged when nothing can be applied (the caller keeps drawing).
    static func applied(_ image: CGImage, filters: [SkinScreenFilter]?) -> CGImage {
        guard let filters, !filters.isEmpty else { return image }
        var ciImage = CIImage(cgImage: image)
        let context = CIContext(options: [.useSoftwareRenderer: false])
        for filter in filters.prefix(maximumFilterCount) {
            guard filter.name.hasPrefix("CI"),
                  let ciFilter = CIFilter(name: filter.name) else { continue }
            ciFilter.setValue(ciImage, forKey: kCIInputImageKey)
            for (key, value) in filter.parameters ?? [:] {
                if let mapped = mappedValue(value) {
                    ciFilter.setValue(mapped, forKey: key)
                }
            }
            guard let output = ciFilter.outputImage else { continue }
            ciImage = output
        }
        return context.createCGImage(ciImage, from: ciImage.extent) ?? image
    }

    static func mappedValue(_ value: SkinFilterValue) -> Any? {
        switch value {
        case .number(let number): return NSNumber(value: number)
        case .bool(let flag): return NSNumber(value: flag)
        case .string(let string): return string
        case .array(let values): return values.compactMap { mappedValue($0) }
        case .object(let object):
            let x = object["x"]?.doubleValue
            let y = object["y"]?.doubleValue
            if let x, let y, let width = object["width"]?.doubleValue,
               let height = object["height"]?.doubleValue {
                // CICrop.inputRectangle and similar rectangle parameters.
                return CIVector(x: CGFloat(x), y: CGFloat(y),
                                width: CGFloat(width), height: CGFloat(height))
            }
            if let x, let y {
                return CIVector(x: CGFloat(x), y: CGFloat(y))
            }
            return nil
        }
    }
}
