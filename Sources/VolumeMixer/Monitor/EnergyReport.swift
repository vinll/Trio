import Foundation

/// CPU / GPU / Neural Engine power from the system's own energy counters (IOReport).
final class EnergyReport {
    struct Watts { var cpu: Double?, gpu: Double?, ane: Double? }

    private typealias CopyChannels = @convention(c) (CFString?, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias Subscribe = @convention(c) (UnsafeRawPointer?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias CreateSamples = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias CreateDelta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias IntegerValue = @convention(c) (CFDictionary, Int32) -> Int64
    private typealias ChannelString = @convention(c) (CFDictionary) -> Unmanaged<CFString>?

    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private let createSamples: CreateSamples
    private let createDelta: CreateDelta
    private let integerValue: IntegerValue
    private let channelName: ChannelString
    private let unitLabel: ChannelString
    /// Channels that ever moved. Some chip / macOS combinations list a counter but never update it;
    /// such a counter is reported as missing rather than as 0 W.
    private var alive = Set<String>()
    private var last: (sample: CFDictionary, time: TimeInterval)?

    init?() {
        guard let lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
        func symbol<T>(_ name: String, as _: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: T.self) } }
        guard let copy = symbol("IOReportCopyChannelsInGroup", as: CopyChannels.self),
              let subscribe = symbol("IOReportCreateSubscription", as: Subscribe.self),
              let samples = symbol("IOReportCreateSamples", as: CreateSamples.self),
              let delta = symbol("IOReportCreateSamplesDelta", as: CreateDelta.self),
              let integer = symbol("IOReportSimpleGetIntegerValue", as: IntegerValue.self),
              let name = symbol("IOReportChannelGetChannelName", as: ChannelString.self),
              let unit = symbol("IOReportChannelGetUnitLabel", as: ChannelString.self),
              let wanted = copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue() else { return nil }
        var subscribed: Unmanaged<CFMutableDictionary>?
        guard let sub = subscribe(nil, wanted, &subscribed, 0, nil)?.takeRetainedValue(),
              let active = subscribed?.takeRetainedValue() else { return nil }
        subscription = sub
        channels = active
        createSamples = samples
        createDelta = delta
        integerValue = integer
        channelName = name
        unitLabel = unit
    }

    func sample() -> Watts {
        guard let current = createSamples(subscription, channels, nil)?.takeRetainedValue() else { return Watts() }
        let now = ProcessInfo.processInfo.systemUptime
        defer { last = (current, now) }
        guard let last, now - last.time > 0.2,
              let delta = createDelta(last.sample, current, nil)?.takeRetainedValue(),
              let list = (delta as NSDictionary)["IOReportChannels"] as? [NSDictionary] else { return Watts() }

        let seconds = now - last.time
        var watts = Watts()
        for item in list {
            let channel = item as CFDictionary
            guard let name = channelName(channel)?.takeUnretainedValue() as String? else { continue }
            // Totals only: per-core channels would count the same energy twice.
            let path: WritableKeyPath<Watts, Double?>
            if name.hasSuffix("CPU Energy") { path = \.cpu }
            else if name.hasSuffix("GPU Energy") { path = \.gpu }
            else if name.hasPrefix("ANE") { path = \.ane }
            else { continue }
            let scale: Double
            switch (unitLabel(channel)?.takeUnretainedValue() as String?)?.trimmingCharacters(in: .whitespaces) {
            case "mJ": scale = 1e-3
            case "uJ": scale = 1e-6
            case "nJ": scale = 1e-9
            default: continue
            }
            let value = integerValue(channel, 0)
            if value > 0 { alive.insert(name) }
            guard alive.contains(name) else { continue }
            watts[keyPath: path] = (watts[keyPath: path] ?? 0) + Double(value) * scale / seconds
        }
        return watts
    }
}
