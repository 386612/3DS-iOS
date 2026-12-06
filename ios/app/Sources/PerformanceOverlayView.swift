import Foundation
import SwiftUI

/// Azahar-style performance overlay drawn over the game picture.
struct PerformanceOverlayView: View {
    @ObservedObject var model: ROMSession
    @ObservedObject var settings: AppSettings
    var isPreview: Bool = false
    @ObservedObject private var temperatureMonitor = DeviceTemperatureMonitor.shared

    private struct Metric: Identifiable {
        let id: String
        let symbol: String
        let value: String
        let accessibilityText: String
    }

    var body: some View {
        Group {
            if settings.performanceOverlayEnabled {
                let lines = performanceLines
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(lines.indices, id: \.self) { lineIndex in
                            HStack(spacing: 5) {
                                ForEach(lines[lineIndex].indices, id: \.self) { metricIndex in
                                    if metricIndex > 0 {
                                        Text("·")
                                    }
                                    let metric = lines[lineIndex][metricIndex]
                                    if !metric.symbol.isEmpty {
                                        Image(systemName: metric.symbol)
                                            .imageScale(.small)
                                    }
                                    Text(metric.value)
                                }
                            }
                        }
                    }
                    .font(.caption2.monospaced())
                    .foregroundStyle(.white.opacity(0.94))
                    .padding(settings.performanceOverlayBackground ? 7 : 0)
                    .background {
                        if settings.performanceOverlayBackground {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.black.opacity(0.62))
                        }
                    }
                    .shadow(color: .black.opacity(0.55), radius: 2, y: 1)
                    .allowsHitTesting(false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("performance-overlay")
                    .accessibilityLabel(
                        lines.flatMap { $0.map(\.accessibilityText) }.joined(separator: ", ")
                    )
                }
            }
        }
        .onAppear(perform: syncTemperatureMonitoring)
        .onDisappear { temperatureMonitor.stop() }
        .onChange(of: settings.performanceOverlayEnabled) { _ in syncTemperatureMonitoring() }
        .onChange(of: settings.performanceOverlayShowTemperature) { _ in syncTemperatureMonitoring() }
    }

    private func syncTemperatureMonitoring() {
        if !isPreview && settings.performanceOverlayEnabled && settings.performanceOverlayShowTemperature {
            temperatureMonitor.start()
        } else {
            temperatureMonitor.stop()
        }
    }

    /// One line per group, with an SF Symbol for every available metric.
    private var performanceLines: [[Metric]] {
        var primary: [Metric] = []
        if settings.performanceOverlayShowFPS {
            let fps = isPreview ? 60 : Int(model.frameStats.fps.rounded())
            primary.append(Metric(id: "fps", symbol: "speedometer", value: "\(fps)", accessibilityText: "FPS: \(fps)"))
        }
        if settings.performanceOverlayShowFrameTime {
            let milliseconds = isPreview ? 4.2 : model.frameStats.timing.renderTotal.last
            let value = String(format: "%.1fms", milliseconds)
            primary.append(Metric(id: "frame-time", symbol: "timer", value: value, accessibilityText: "Frame time: \(value)"))
        }
        if settings.performanceOverlayShowSpeed {
            let value = isPreview ? "100%" : model.performanceSpeedText
            primary.append(Metric(id: "speed", symbol: "hare", value: value, accessibilityText: "Speed: \(value)"))
        }
        if settings.performanceOverlayShowCPU,
           let percent = PerformanceMetrics.processCPUPercent() {
            primary.append(Metric(id: "cpu", symbol: "cpu", value: "\(percent)%", accessibilityText: "CPU: \(percent)%"))
        }
        if settings.performanceOverlayShowGPU,
           model.frameStats.timing.runGPU.isAvailable,
           let percent = PerformanceMetrics.emulatedGPUWorkloadPercent(
                commandMilliseconds: model.frameStats.timing.runGPU.average
           ) {
            primary.append(Metric(id: "gpu", symbol: "display", value: "\(percent)%*", accessibilityText: "GPU workload: \(percent)%"))
        }
        if settings.performanceOverlayShowTemperature,
           let soc = temperatureMonitor.socAverageCelsius,
           let battery = temperatureMonitor.batteryAverageCelsius {
            let socValue = String(format: "%.1f", soc)
            let batteryValue = String(format: "%.1f", battery)
            primary.append(Metric(id: "soc-temperature", symbol: "thermometer", value: "\(socValue)°C", accessibilityText: "SoC temperature: \(socValue) degrees"))
            primary.append(Metric(id: "battery-temperature", symbol: "battery", value: "\(batteryValue)°C", accessibilityText: "Battery temperature: \(batteryValue) degrees"))
        }

        var memory: [Metric] = []
        if settings.performanceOverlayShowProcessMemory,
           let bytes = PerformanceMetrics.residentMemoryBytes() {
            let value = "\(PerformanceMetrics.megabytes(bytes)) MB"
            memory.append(Metric(id: "process-memory", symbol: "memorychip", value: value, accessibilityText: "Process RAM: \(value)"))
        }
        if settings.performanceOverlayShowAvailableMemory,
           let bytes = PerformanceMetrics.availableMemoryBytes() {
            let value = "\(PerformanceMetrics.megabytes(bytes)) MB"
            memory.append(Metric(id: "available-memory", symbol: "memorychip", value: value, accessibilityText: "Available RAM: \(value)"))
        }
        return [primary, memory].filter { !$0.isEmpty }
    }
}

extension PerformanceOverlayPosition {
    /// SwiftUI alignment for the configured overlay corner.
    var alignment: Alignment {
        switch self {
        case .topLeft: return .topLeading
        case .topCenter: return .top
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomCenter: return .bottom
        case .bottomRight: return .bottomTrailing
        }
    }

    /// True when the overlay sits in the lower half of the stage (the HUD uses
    /// a different bottom inset there).
    var isBottomRow: Bool {
        self == .bottomLeft || self == .bottomCenter || self == .bottomRight
    }
}
