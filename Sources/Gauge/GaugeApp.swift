import SmallCurrentsDesign
import AppKit
import SwiftUI
import GaugeCore
import CoreText
import ServiceManagement

@main
enum GaugeApp {
    @MainActor
    static func main() {
        let appResources = Bundle.main.resourceURL.flatMap { Bundle(url: $0.appendingPathComponent("Gauge_Gauge.bundle")) }
        if let resources = (appResources ?? Bundle.module).resourceURL,
           let files = FileManager.default.enumerator(at: resources, includingPropertiesForKeys: nil) {
            for case let url as URL in files where url.pathExtension == "ttf" {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        let app = NSApplication.shared
        let delegate = GaugeAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class UsageStore: ObservableObject {
    @Published var snapshots: [Provider: UsageSnapshot] = [:]
    @Published var failures: [Provider: String] = [:]
    @Published var workingProviders: Set<Provider> = []
    @Published var refreshing = false
    @Published private(set) var launchAtLogin = false
    let canConfigureLaunchAtLogin = Bundle.main.bundlePath.hasSuffix(".app")
    private var timer: Timer?
    private var activityTimer: Timer?
    private var directoryWatchers: [DispatchSourceFileSystemObject] = []
    private var activityScanTask: Task<Void, Never>?
    private(set) var fixtureDate: Date?

    var verdict: GaugeVerdict? { GaugeVerdict.lowest(in: Array(snapshots.values)) }

    init() {
        if let index = CommandLine.arguments.firstIndex(of: "--fixture"),
           CommandLine.arguments.indices.contains(index + 1), let remaining = Double(CommandLine.arguments[index + 1]),
           (0...100).contains(remaining) {
            let now = Date(timeIntervalSince1970: 1792828800)
            fixtureDate = now
            for provider in Provider.allCases {
                let (session, weekly) = Self.fixtureRemaining(base: remaining, for: provider)
                let (sessionReset, weeklyReset) = Self.fixtureResets(now: now, for: provider)
                snapshots[provider] = UsageSnapshot(provider: provider, windows: [
                    UsageWindow(id: "session", label: "Session", usedPercent: 100 - session, resetsAt: sessionReset),
                    UsageWindow(id: "weekly", label: "Weekly", usedPercent: 100 - weekly, resetsAt: weeklyReset)
                ], checkedAt: now)
            }
            if CommandLine.arguments.contains("--render-preview") {
                Task { renderPreviews(); NSApplication.shared.terminate(nil) }
            }
            return
        }
        if CommandLine.arguments.contains("--diagnose") || CommandLine.arguments.contains("--render-preview") {
            Task {
                let active = ProviderActivity.activeProviders()
                for provider in Provider.allCases {
                    let snapshot = await ProviderClient.read(provider)
                    snapshots[provider] = snapshot
                    let workingSuffix = active.contains(provider) ? " [working]" : ""
                    print("\(provider.rawValue)\(workingSuffix): \(snapshot.message ?? snapshot.windows.map { "\($0.label) \($0.remainingPercent)% left" }.joined(separator: ", "))")
                }
                if CommandLine.arguments.contains("--render-preview") {
                    renderPreviews()
                }
                NSApplication.shared.terminate(nil)
            }
        } else {
            Task { await refresh() }
            syncLaunchAtLogin()
            startActivityMonitoring()
            timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
                Task { await self?.refresh() }
            }
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.syncLaunchAtLogin()
                    self?.scheduleActivityScan()
                    await self?.refresh()
                }
            }
        }
    }

    private func renderPreviews() {
        let fixture = CommandLine.arguments.contains("--fixture")
        let reduceMotion = CommandLine.arguments.contains("--reduce-motion")
        let suffix = fixture ? "-\(String(describing: verdict!))\(reduceMotion ? "-reduce-motion" : "")" : ""
        let directory = FileManager.default.currentDirectoryPath + (fixture ? "/docs/screenshots" : "/.build")
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let renderer = ImageRenderer(content: GaugePanel(store: self)
                .environment(\.colorScheme, scheme)
                .environment(\.gaugeReduceMotionOverride, reduceMotion))
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff), let png = bitmap.representation(using: .png, properties: [:]) {
                let path = directory + "/gauge-\(scheme == .dark ? "night" : "paper")\(suffix).png"
                try? png.write(to: URL(fileURLWithPath: path))
                print("Rendered \(path)")
            }
        }
    }

    func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        await withTaskGroup(of: UsageSnapshot.self) { group in
            for provider in Provider.allCases { group.addTask { await ProviderClient.read(provider) } }
            for await snapshot in group {
                if let error = snapshot.message, let previous = snapshots[snapshot.provider], !previous.windows.isEmpty {
                    failures[snapshot.provider] = error
                } else {
                    snapshots[snapshot.provider] = snapshot
                    failures[snapshot.provider] = nil
                }
            }
        }
        refreshing = false
    }

    func syncLaunchAtLogin() {
        guard canConfigureLaunchAtLogin else {
            launchAtLogin = false
            return
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func toggleLaunchAtLogin() {
        guard canConfigureLaunchAtLogin else { return }
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            if SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        }
        syncLaunchAtLogin()
    }

    private func startActivityMonitoring() {
        scheduleActivityScan()
        installDirectoryWatchers()
        activityTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.scheduleActivityScan()
            }
        }
    }

    private func installDirectoryWatchers() {
        for source in directoryWatchers { source.cancel() }
        directoryWatchers.removeAll()

        for url in ProviderActivity.watchedDirectories() {
            let fd = Darwin.open(url.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd,
                eventMask: [.write, .extend, .rename, .delete],
                queue: .main
            )
            source.setEventHandler { [weak self] in
                self?.scheduleActivityScan()
            }
            source.setCancelHandler {
                Darwin.close(fd)
            }
            source.resume()
            directoryWatchers.append(source)
        }
    }

    private func scheduleActivityScan() {
        guard activityScanTask == nil else { return }
        activityScanTask = Task { [weak self] in
            let active = await Task.detached(priority: .utility) {
                ProviderActivity.activeProviders()
            }.value
            guard let self else { return }
            let finished = self.workingProviders.subtracting(active)
            if self.workingProviders != active {
                self.workingProviders = active
            }
            self.activityScanTask = nil
            if !finished.isEmpty {
                await self.refresh(providers: finished)
            }
        }
    }

    private func refresh(providers: Set<Provider>) async {
        guard !refreshing, !providers.isEmpty else { return }
        await withTaskGroup(of: UsageSnapshot.self) { group in
            for provider in providers { group.addTask { await ProviderClient.read(provider) } }
            for await snapshot in group {
                if let error = snapshot.message, let previous = snapshots[snapshot.provider], !previous.windows.isEmpty {
                    failures[snapshot.provider] = error
                } else {
                    snapshots[snapshot.provider] = snapshot
                    failures[snapshot.provider] = nil
                }
            }
        }
    }

    private static func fixtureRemaining(base: Double, for provider: Provider) -> (session: Double, weekly: Double) {
        let verdict = GaugeVerdict(remainingPercent: base)
        let bounds: ClosedRange<Double> = switch verdict {
        case .good: 51...100
        case .fair: 20...50
        case .poor: 0...19
        }
        let offsets: (Double, Double) = switch (verdict, provider) {
        case (.good, .codex): (5, 0)
        case (.good, .claude): (-13, -19)
        case (.good, .antigravity): (-4, -29)
        case (.fair, .codex): (7, 0)
        case (.fair, .claude): (-5, -12)
        case (.fair, .antigravity): (4, -18)
        case (.poor, .codex): (8, 4)
        case (.poor, .claude): (2, -3)
        case (.poor, .antigravity): (5, -6)
        }
        func clamp(_ value: Double) -> Double { min(bounds.upperBound, max(bounds.lowerBound, value)) }
        return (clamp(base + offsets.0), clamp(base + offsets.1))
    }

    private static func fixtureResets(now: Date, for provider: Provider) -> (session: Date, weekly: Date) {
        switch provider {
        case .codex: (now.addingTimeInterval(4 * 3600 + 12 * 60), now.addingTimeInterval(4 * 86400 + 6 * 3600))
        case .claude: (now.addingTimeInterval(2 * 3600 + 35 * 60), now.addingTimeInterval(5 * 86400 + 14 * 3600))
        case .antigravity: (now.addingTimeInterval(3 * 3600 + 48 * 60), now.addingTimeInterval(3 * 86400 + 8 * 3600))
        }
    }
}

struct GaugePanel: View {
    @ObservedObject var store: UsageStore
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.gaugeReduceMotionOverride) private var forcedReduceMotion
    private var reduceMotion: Bool { systemReduceMotion || forcedReduceMotion }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("GAUGE").font(ScratchType.mark.font).tracking(ScratchType.mark.tracking)
                    .overlay(alignment: .trailing) {
                        Circle().fill(ScratchTokens.gaugeAccent.color).frame(width: 4, height: 4)
                            .offset(x: 8).accessibilityHidden(true)
                    }
                Spacer()
                Text("SS–04").font(ScratchType.label.font).tracking(1.76).foregroundStyle(ScratchTokens.label.color)
            }
            .padding(.bottom, 8)
            Text("AI USAGE").font(ScratchType.label.font).tracking(1.76).foregroundStyle(ScratchTokens.label.color)
            rule.padding(.top, 24)

            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(spacing: 0) {
                    ForEach(Provider.allCases) { provider in
                        providerSection(provider, now: store.fixtureDate ?? context.date)
                        rule
                    }
                }
            }

            HStack {
                GaugeLiveDot()
                Text(store.refreshing ? "READING PROVIDERS" : "REFRESHES EVERY 5 MIN")
                    .font(.custom(ScratchFonts.mono[400]!, size: 10)).tracking(1.6).foregroundStyle(ScratchTokens.label.color)
                Spacer()
                Button {
                    Task { await store.refresh() }
                } label: { Image(systemName: "arrow.clockwise").font(.system(size: 12)) }
                    .disabled(store.refreshing)
                    .help("Refresh provider usage")
                    .accessibilityLabel("Refresh provider usage")
            }
            .padding(.top, 16)
            HStack(spacing: 12) {
                Text("by Small Currents").font(ScratchType.small.font).foregroundStyle(ScratchTokens.inkSoft.color)
                Spacer()
                if store.canConfigureLaunchAtLogin {
                    Button {
                        store.toggleLaunchAtLogin()
                    } label: {
                        HStack(spacing: 5) {
                            if store.launchAtLogin {
                                Circle().fill(ScratchTokens.gaugeAccent.color).frame(width: 4, height: 4)
                            }
                            Text("Launch at login")
                        }
                        .font(ScratchType.small.font)
                        .foregroundStyle(store.launchAtLogin ? ScratchTokens.ink.color : ScratchTokens.inkSoft.color)
                    }
                    .help(store.launchAtLogin ? "Disable launch at login" : "Launch Gauge automatically when you sign in")
                }
                Button("Quit") { NSApplication.shared.terminate(nil) }
                    .font(ScratchType.small.font).foregroundStyle(ScratchTokens.inkSoft.color)
                    .keyboardShortcut("q")
            }
            .padding(.top, 16)
        }
        .buttonStyle(.plain)
        .padding(GaugePanelLayout.inset)
        .frame(width: GaugePanelLayout.width)
        .foregroundStyle(ScratchTokens.ink.color)
        .background(ScratchTokens.ground.color)
    }

    private var rule: some View { Rectangle().fill(ScratchTokens.rule.color).frame(height: 1 / displayScale) }

    private func providerSection(_ provider: Provider, now: Date) -> some View {
        let isWorking = store.workingProviders.contains(provider)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text(provider.rawValue.uppercased()).font(ScratchType.label.font).tracking(1.76)
                if isWorking {
                    HStack(spacing: 6) {
                        GaugeLiveDot()
                        Text("WORKING")
                            .font(.custom(ScratchFonts.mono[400]!, size: 10)).tracking(1.6)
                            .foregroundStyle(ScratchTokens.inkSoft.color)
                    }
                }
                Spacer()
                if let snapshot = store.snapshots[provider], !snapshot.windows.isEmpty {
                    Text("READ \(snapshot.checkedAt, style: .time)")
                        .font(.custom(ScratchFonts.mono[400]!, size: 10)).tracking(1).foregroundStyle(ScratchTokens.label.color)
                }
            }
            if let snapshot = store.snapshots[provider] {
                HStack(alignment: .top, spacing: GaugePanelLayout.columnGap) {
                    ForEach(snapshot.windows) { window in
                        windowRow(window, now: now)
                            .frame(width: GaugePanelLayout.columnWidth(scale: displayScale), alignment: .leading)
                    }
                }
                if let message = store.failures[provider] ?? snapshot.message {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(store.failures[provider] == nil ? message : "LAST READING · \(message)")
                            .font(ScratchType.small.font).lineSpacing(3).foregroundStyle(ScratchTokens.inkSoft.color)
                        if snapshot.windows.isEmpty {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(provider.loginCommand, forType: .string)
                            } label: {
                                Label("Copy login command", systemImage: "doc.on.doc").font(ScratchType.small.font)
                            }
                        }
                    }
                }
            } else {
                Text("Taking the first reading.").font(ScratchType.small.font).foregroundStyle(ScratchTokens.inkSoft.color)
                    .padding(.vertical, 12)
            }
        }
        .padding(.vertical, 24)
    }

    private func windowRow(_ window: UsageWindow, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(window.label.uppercased()).font(ScratchType.label.font).tracking(1.76).foregroundStyle(ScratchTokens.label.color)
            HStack(alignment: .firstTextBaseline) {
                CountingReading(value: Double(window.remainingPercent))
                    .animation(.easeOut(duration: reduceMotion ? 0 : GaugeMotion.transitionDuration), value: window.remainingPercent)
                Text("% LEFT").font(ScratchType.label.font).tracking(1.76).foregroundStyle(ScratchTokens.inkSoft.color)
            }
            GaugeTickBar(remainingFraction: 1 - window.usedPercent / 100,
                         filledColor: readingColor(window),
                         width: GaugePanelLayout.columnWidth(scale: displayScale))
            .animation(.easeOut(duration: reduceMotion ? 0 : GaugeMotion.transitionDuration), value: window.remainingPercent)
            if let reset = window.resetsAt {
                Text(resetLabel(reset, now: now)).font(.custom(ScratchFonts.mono[400]!, size: 10)).tracking(1.6).foregroundStyle(ScratchTokens.label.color)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func readingColor(_ window: UsageWindow) -> Color {
        GaugeTokens.color(for: GaugeVerdict(remainingPercent: 100 - window.usedPercent)).color
    }

    private func resetLabel(_ date: Date, now: Date) -> String {
        let minutes = max(0, Int(ceil(date.timeIntervalSince(now) / 60)))
        if minutes == 0 { return "RESET DUE" }
        let days = minutes / 1440, hours = minutes % 1440 / 60
        return "RESET " + (days > 0 ? "\(days)D \(hours)H" : hours > 0 ? "\(hours)H \(minutes % 60)M" : "\(minutes)M")
    }
}
