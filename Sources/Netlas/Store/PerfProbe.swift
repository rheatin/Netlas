import AppKit
import QuartzCore

/// 仅在启动参数包含 `-perfProbe YES` 时激活的真实帧率探针（基于 macOS CADisplayLink）。
/// 用于量化点击节点弹出/切换/收起右侧 Inspector 过程中的单帧耗时与掉帧数，常态零开销。
@MainActor
final class PerfProbe: NSObject {
    private var displayLink: CADisplayLink?
    private var phase: String = "idle"
    private var lastTimestamp: CFTimeInterval?
    private var phaseFrameDurationsMs: [String: [Double]] = [:]
    private var nominalRefreshHz: Double = 60
    private var outPath: String?
    private weak var hostWindow: NSWindow?
    private weak var scrollTarget: NSScrollView?
    private var ledgerRequested = false
    private var scrollRequested = false
    private var scrollPhaseActive = false
    private var scrollPhaseStart: CFTimeInterval = 0
    private var scrollPhaseOrigin: CGPoint = .zero
    private var scrollPhaseTarget: CGPoint = .zero

    static func runIfRequested(store: AppStore) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-perfProbe") else { return }
        let outIndex = args.firstIndex(of: "-perfOut")
        let outPath = (outIndex != nil && outIndex! + 1 < args.count) ? args[outIndex! + 1] : "/tmp/netlas-perf.txt"

        let probe = PerfProbe()
        probe.outPath = outPath
        probe.ledgerRequested = args.contains("-perfLedger")
        probe.scrollRequested = args.contains("-perfScroll")
        // Keep strong ref until finished
        activeProbe = probe
        probe.start(store: store)
    }

    private static var activeProbe: PerfProbe?

    private func start(store: AppStore) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
                ?? NSApp.mainWindow
                ?? NSApp.windows.first
            else {
                self.finish(error: "no visible window")
                return
            }

            if let screen = window.screen ?? NSScreen.main {
                let hz = Double(screen.maximumFramesPerSecond)
                if hz > 0 { self.nominalRefreshHz = hz }
            }
            self.hostWindow = window

            if self.ledgerRequested {
                if let error = self.loadLedger(into: store) {
                    self.finish(error: error)
                    return
                }
            }

            let link = window.displayLink(target: self, selector: #selector(self.onFrame(_:)))
            link.add(to: .main, forMode: .common)
            self.displayLink = link

            let nodes = store.visibleNodes
            guard nodes.count >= 2 else {
                self.finish(error: "need at least 2 nodes")
                return
            }
            let firstID = nodes[0].id
            let secondID = nodes[1].id

            self.setPhase("idle")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self.setPhase("open_inspector")
                store.selectedNodeID = firstID
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) {
                self.setPhase("switch_node")
                store.selectedNodeID = secondID
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
                self.setPhase("close_inspector")
                store.selectedNodeID = nil
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) {
                self.setPhase("reopen_inspector")
                store.selectedNodeID = firstID
            }
            if self.scrollRequested {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.3) {
                    self.beginScrollPhase(name: "scroll_y", vertical: true)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.95) {
                    self.beginScrollPhase(name: "scroll_x", vertical: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.6) {
                    self.finish(error: nil)
                }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) {
                    self.finish(error: nil)
                }
            }
        }
    }

    /// `-perfLedger`：只在内存中导入真实 109 案台账；启动时已强制 `useSeedOnly`，永不写用户 data.json。
    private func loadLedger(into store: AppStore) -> String? {
        let path = "/Users/char/Desktop/案件台账 (2)(1).xlsx"
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path) else {
            return "ledger not found: \(path)"
        }
        do {
            let data = try Data(contentsOf: url)
            let workbook = try XlsxReader.read(data: data)
            var options = CaseLedgerImportOptions()
            options.mode = .mergeByKey
            options.referenceDate = Date()
            let plan = CaseLedgerCodec.planImport(
                workbook: workbook,
                fileName: url.lastPathComponent,
                existingData: store.data,
                options: options
            )
            _ = store.applyCaseLedgerImport(plan)
            return nil
        } catch {
            return "ledger load failed: \(error)"
        }
    }

    private func setPhase(_ name: String) {
        phase = name
        lastTimestamp = CACurrentMediaTime()
        if phaseFrameDurationsMs[name] == nil {
            phaseFrameDurationsMs[name] = []
        }
    }

    @objc private func onFrame(_ link: CADisplayLink) {
        applyScrollStepIfNeeded()
        let now = link.timestamp
        if let prev = lastTimestamp {
            let dtMs = (now - prev) * 1000.0
            if dtMs > 0 && dtMs < 5000 {
                phaseFrameDurationsMs[phase, default: []].append(dtMs)
            }
        }
        lastTimestamp = now
    }

    private func beginScrollPhase(name: String, vertical: Bool) {
        guard let scrollView = scrollTarget ?? findActiveScrollView() else {
            finish(error: "no scroll view for \(name)")
            return
        }
        scrollTarget = scrollView
        let clip = scrollView.contentView
        let viewport = clip.bounds.size
        let document = scrollView.documentView?.bounds.size ?? viewport
        let maxX = max(0, document.width - viewport.width)
        let maxY = max(0, document.height - viewport.height)
        let origin = clip.bounds.origin
        scrollPhaseOrigin = origin
        if vertical {
            scrollPhaseTarget = CGPoint(
                x: origin.x,
                y: origin.y < maxY - 40 ? maxY : 0
            )
        } else {
            scrollPhaseTarget = CGPoint(
                x: origin.x < maxX - 40 ? maxX : 0,
                y: origin.y
            )
        }
        scrollPhaseStart = CACurrentMediaTime()
        scrollPhaseActive = true
        setPhase(name)
    }

    private func applyScrollStepIfNeeded() {
        guard scrollPhaseActive, let scrollView = scrollTarget, let document = scrollView.documentView else {
            return
        }
        let elapsed = CACurrentMediaTime() - scrollPhaseStart
        let progress = min(1.0, max(0.0, elapsed / 0.6))
        let eased = progress * progress * (3 - 2 * progress)
        let clip = scrollView.contentView
        let point = CGPoint(
            x: scrollPhaseOrigin.x + (scrollPhaseTarget.x - scrollPhaseOrigin.x) * CGFloat(eased),
            y: scrollPhaseOrigin.y + (scrollPhaseTarget.y - scrollPhaseOrigin.y) * CGFloat(eased)
        )
        let clamped = CGPoint(
            x: min(max(0, point.x), max(0, document.bounds.width - clip.bounds.width)),
            y: min(max(0, point.y), max(0, document.bounds.height - clip.bounds.height))
        )
        clip.scroll(to: clamped)
        scrollView.reflectScrolledClipView(clip)
        if progress >= 1 {
            scrollPhaseActive = false
        }
    }

    private func findActiveScrollView() -> NSScrollView? {
        guard let content = hostWindow?.contentView else { return nil }
        var best: (view: NSScrollView, area: CGFloat)?
        func walk(_ view: NSView) {
            if let scrollView = view as? NSScrollView,
               let document = scrollView.documentView,
               scrollView.window != nil {
                let clip = scrollView.contentView.bounds.size
                let documentSize = document.bounds.size
                let canScroll = documentSize.height > clip.height + 20
                    || documentSize.width > clip.width + 20
                let converted = scrollView.convert(scrollView.bounds, to: nil)
                let area = max(0, converted.width) * max(0, converted.height)
                if canScroll, area > 20_000, best == nil || area > best!.area {
                    best = (scrollView, area)
                }
            }
            for subview in view.subviews {
                walk(subview)
            }
        }
        walk(content)
        return best?.view
    }

    private func finish(error: String?) {
        displayLink?.invalidate()
        displayLink = nil

        var lines: [String] = []
        lines.append("DisplayMaxHz: \(Int(nominalRefreshHz))")
        if let error {
            lines.append("ERROR: \(error)")
        } else {
            var order = ["idle", "open_inspector", "switch_node", "close_inspector", "reopen_inspector"]
            if scrollRequested {
                order.append(contentsOf: ["scroll_y", "scroll_x"])
            }
            for name in order {
                let samples = (phaseFrameDurationsMs[name] ?? []).sorted()
                guard !samples.isEmpty else {
                    lines.append("\(name): 0 frames")
                    continue
                }
                let maxMs = samples.last ?? 0
                let p95Index = min(samples.count - 1, Int(Double(samples.count) * 0.95))
                let p95Ms = samples[p95Index]
                let medMs = samples[samples.count / 2]
                let avgMs = samples.reduce(0, +) / Double(samples.count)
                let avgFPS = avgMs > 0 ? 1000.0 / avgMs : 0
                let over8 = samples.filter { $0 > 8.5 }.count
                let over16 = samples.filter { $0 > 17.0 }.count
                let over33 = samples.filter { $0 > 33.5 }.count
                lines.append(String(
                    format: "%@: frames=%d avgFPS=%.1f med=%.2fms p95=%.2fms max=%.2fms (>8.5ms:%d >17ms:%d >33ms:%d)",
                    name, samples.count, avgFPS, medMs, p95Ms, maxMs, over8, over16, over33
                ))
            }
        }

        let report = lines.joined(separator: "\n") + "\n"
        if let outPath {
            try? report.write(toFile: outPath, atomically: true, encoding: .utf8)
        }
        Self.activeProbe = nil
        NSApp.terminate(nil)
    }
}
