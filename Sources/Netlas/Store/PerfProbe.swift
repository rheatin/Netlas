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

    static func runIfRequested(store: AppStore) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-perfProbe") else { return }
        let outIndex = args.firstIndex(of: "-perfOut")
        let outPath = (outIndex != nil && outIndex! + 1 < args.count) ? args[outIndex! + 1] : "/tmp/netlas-perf.txt"

        let probe = PerfProbe()
        probe.outPath = outPath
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
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.1) {
                self.finish(error: nil)
            }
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
        let now = link.timestamp
        if let prev = lastTimestamp {
            let dtMs = (now - prev) * 1000.0
            if dtMs > 0 && dtMs < 5000 {
                phaseFrameDurationsMs[phase, default: []].append(dtMs)
            }
        }
        lastTimestamp = now
    }

    private func finish(error: String?) {
        displayLink?.invalidate()
        displayLink = nil

        var lines: [String] = []
        lines.append("DisplayMaxHz: \(Int(nominalRefreshHz))")
        if let error {
            lines.append("ERROR: \(error)")
        } else {
            let order = ["idle", "open_inspector", "switch_node", "close_inspector", "reopen_inspector"]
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
