import Cocoa
import AVFoundation
import WebKit

private let kBundleId = "com.local.agentping"
private let kLaunchAgentLabel = "com.local.agentping"
private let kDefaultPort = 47831

func isDarkAppearance() -> Bool {
    let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
    return match == .darkAqua
}

func hexToColor(_ hex: String, alpha: CGFloat = 1.0) -> NSColor {
    var clean = hex.trimmingCharacters(in: .whitespacesAndNewlines)
    if clean.hasPrefix("#") { clean.removeFirst() }
    guard clean.count == 6, let val = UInt32(clean, radix: 16) else {
        return NSColor(srgbRed: 0.18, green: 0.63, blue: 0.48, alpha: alpha)
    }
    let r = CGFloat((val >> 16) & 0xFF) / 255.0
    let g = CGFloat((val >> 8) & 0xFF) / 255.0
    let b = CGFloat(val & 0xFF) / 255.0
    return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func refinedTone(_ status: String, fallbackHex: String, isDark: Bool) -> NSColor {
    switch status {
    case "error":
        return isDark ? hexToColor("#D96F77") : hexToColor("#B23E48")
    case "request":
        return isDark ? hexToColor("#DCA24A") : hexToColor("#A86A14")
    case "pending":
        return isDark ? hexToColor("#6C9BC9") : hexToColor("#3B6B9C")
    default:
        return hexToColor(fallbackHex)
    }
}

func targetScreen() -> NSScreen {
    let mouse = NSEvent.mouseLocation
    for s in NSScreen.screens where NSMouseInRect(mouse, s.frame, false) {
        return s
    }
    return NSScreen.main ?? NSScreen.screens[0]
}

// MARK: - Floating Non-Activating HUD Card

final class HUDToast: NSObject {
    private let panel: NSPanel
    private let progressBar: NSView
    private let barMaxWidth: CGFloat
    private let duration: TimeInterval
    private let targetOpacity: CGFloat
    private var elapsed: TimeInterval = 0
    private var closing = false
    private var timer: Timer?
    private let macAppName: String
    private let onDone: () -> Void
    let slot: Int

    init(payload: [String: Any], slot: Int, onDone: @escaping () -> Void) {
        self.slot = slot
        self.onDone = onDone
        let title = (payload["title"] as? String) ?? "任务已完成"
        let message = (payload["message"] as? String) ?? ""
        let meta = (payload["meta"] as? String) ?? ""
        let badge = (payload["badge"] as? String) ?? ""
        let status = (payload["status"] as? String) ?? "done"
        let dark = isDarkAppearance()
        let accent = refinedTone(status, fallbackHex: (payload["accent"] as? String) ?? "#2EA07B", isDark: dark)
        let position = (payload["position"] as? String) ?? "top-right"
        self.duration = max(2.0, (payload["durationSeconds"] as? Double) ?? 6.0)
        self.targetOpacity = CGFloat(max(0.7, min(1.0, (payload["opacity"] as? Double) ?? 0.98)))
        self.macAppName = (payload["macApp"] as? String) ?? ""

        // Semantic high-contrast card colors matching macOS Light / Dark mode
        let cardFill = dark
            ? NSColor(srgbRed: 0.09, green: 0.095, blue: 0.115, alpha: 0.94)
            : NSColor(srgbRed: 0.995, green: 0.995, blue: 1.0, alpha: 0.95)
        let cardBorder = dark
            ? NSColor(white: 1.0, alpha: 0.11)
            : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 0.10)
        let titleColor = dark
            ? NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1.0)
            : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1.0)
        let bodyColor = dark
            ? NSColor(srgbRed: 0.69, green: 0.71, blue: 0.75, alpha: 1.0)
            : NSColor(srgbRed: 0.32, green: 0.33, blue: 0.37, alpha: 1.0)
        let metaColor = dark
            ? NSColor(srgbRed: 0.49, green: 0.51, blue: 0.56, alpha: 1.0)
            : NSColor(srgbRed: 0.49, green: 0.51, blue: 0.56, alpha: 1.0)
        let pillFill = dark
            ? accent.withAlphaComponent(0.14)
            : accent.withAlphaComponent(0.10)
        let closeTint = dark
            ? NSColor(white: 0.56, alpha: 1.0)
            : NSColor(white: 0.54, alpha: 1.0)

        let width: CGFloat = 356
        let hasMeta = !meta.isEmpty
        let height: CGFloat = message.count > 40 ? (hasMeta ? 110 : 92) : (hasMeta ? 92 : 76)
        let margin: CGFloat = 16
        let gap: CGFloat = 10
        self.barMaxWidth = width

        let vf = targetScreen().visibleFrame
        var x = vf.maxX - width - margin
        if position.contains("left") { x = vf.minX + margin }
        var y = vf.maxY - height - margin - CGFloat(slot) * (height + gap)
        if position.contains("bottom") { y = vf.minY + margin + CGFloat(slot) * (height + gap) }

        let p = NSPanel(
            contentRect: NSRect(x: x, y: y, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.alphaValue = 0.0
        self.panel = p

        let visual = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        visual.material = dark ? .hudWindow : .popover
        visual.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14
        visual.layer?.masksToBounds = true
        p.contentView = visual

        // Real opaque-enough tinted backdrop ABOVE NSVisualEffectView so contrast is always razor sharp
        let surface = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 14
        surface.layer?.masksToBounds = true
        surface.layer?.backgroundColor = cardFill.cgColor
        surface.layer?.borderWidth = 1.0
        surface.layer?.borderColor = cardBorder.cgColor
        visual.addSubview(surface)

        // Small refined status dot next to title (no loud slab!)
        let dot = NSView(frame: NSRect(x: 16, y: height - 25, width: 7.5, height: 7.5))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.75
        dot.layer?.backgroundColor = accent.cgColor
        surface.addSubview(dot)

        // Badge pill (subtle tint, no hard border!)
        let rightReserve: CGFloat = badge.isEmpty ? 38 : 104
        if !badge.isEmpty {
            let pill = NSView(frame: NSRect(x: width - 94, y: height - 30, width: 60, height: 19))
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 9.5
            pill.layer?.backgroundColor = pillFill.cgColor
            surface.addSubview(pill)

            let bl = NSTextField(labelWithString: badge)
            bl.frame = NSRect(x: 0, y: 1.5, width: 60, height: 16)
            bl.alignment = .center
            bl.font = .systemFont(ofSize: 10.5, weight: .semibold)
            bl.textColor = accent
            pill.addSubview(bl)
        }

        // Title
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.frame = NSRect(x: 30, y: height - 31, width: width - 30 - rightReserve, height: 21)
        titleLabel.font = .systemFont(ofSize: 13.0, weight: .semibold)
        titleLabel.textColor = titleColor
        titleLabel.lineBreakMode = .byTruncatingTail
        surface.addSubview(titleLabel)

        // Message
        let msgBottom: CGFloat = hasMeta ? 25 : 12
        let msgLabel = NSTextField(wrappingLabelWithString: message)
        msgLabel.frame = NSRect(x: 16, y: msgBottom, width: width - 34, height: height - 36 - msgBottom)
        msgLabel.font = .systemFont(ofSize: 12.0, weight: .regular)
        msgLabel.textColor = bodyColor
        surface.addSubview(msgLabel)

        // Meta
        if hasMeta {
            let ml = NSTextField(labelWithString: meta)
            ml.frame = NSRect(x: 16, y: 9, width: width - 34, height: 15)
            ml.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            ml.textColor = metaColor
            ml.lineBreakMode = .byTruncatingTail
            surface.addSubview(ml)
        }

        // Subtle 2px progress hairline
        let pb = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 2))
        pb.wantsLayer = true
        pb.layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.65 : 0.55).cgColor
        surface.addSubview(pb)
        self.progressBar = pb

        super.init()

        // Main card click: open source app + dismiss
        let cardBtn = NSButton(frame: NSRect(x: 0, y: 0, width: width, height: height))
        cardBtn.title = ""
        cardBtn.isBordered = false
        cardBtn.isTransparent = true
        cardBtn.target = self
        cardBtn.action = #selector(cardClicked)
        surface.addSubview(cardBtn)

        // Top-right close button (dismiss only)
        let closeBtn = NSButton(frame: NSRect(x: width - 29, y: height - 30, width: 20, height: 20))
        closeBtn.title = "×"
        closeBtn.isBordered = false
        closeBtn.font = .systemFont(ofSize: 15, weight: .regular)
        closeBtn.contentTintColor = closeTint
        closeBtn.target = self
        closeBtn.action = #selector(dismissClicked)
        surface.addSubview(closeBtn)

        // Show WITHOUT stealing focus — works natively on macOS!
        p.orderFrontRegardless()

        self.timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(self.timer!, forMode: .common)
    }

    @objc private func cardClicked() {
        if !macAppName.isEmpty {
            let appURL = URL(fileURLWithPath: "/Applications/\(macAppName).app")
            if FileManager.default.fileExists(atPath: appURL.path) {
                NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
            }
        }
        fadeDismiss()
    }

    @objc private func dismissClicked() {
        fadeDismiss()
    }

    private func fadeDismiss() {
        if !closing {
            closing = true
            elapsed = max(elapsed, duration - 0.24)
        }
    }

    private func tick() {
        elapsed += 0.03
        if elapsed >= duration {
            timer?.invalidate()
            timer = nil
            panel.orderOut(nil)
            onDone()
            return
        }
        let fadeIn = 0.16
        let fadeOut = 0.24
        var alpha = targetOpacity
        if elapsed < fadeIn {
            alpha = targetOpacity * CGFloat(elapsed / fadeIn)
        } else if elapsed > duration - fadeOut {
            alpha = targetOpacity * CGFloat(max(0.0, (duration - elapsed) / fadeOut))
        }
        panel.alphaValue = alpha
        let remain = CGFloat(max(0.0, 1.0 - elapsed / duration))
        progressBar.frame = NSRect(x: 0, y: 0, width: barMaxWidth * remain, height: 2)
    }
}

// MARK: - Click-Through Screen Edge Flash

final class EdgeFlashOverlay {
    private var panels: [NSPanel] = []
    private var timer: Timer?
    private var elapsed: TimeInterval = 0
    private let duration: TimeInterval
    private let maxIntensity: CGFloat
    private let pulses: Double
    private let onDone: () -> Void

    init(payload: [String: Any], onDone: @escaping () -> Void) {
        self.onDone = onDone
        let accent = hexToColor((payload["accent"] as? String) ?? "#2EA07B")
        let thickness = CGFloat(max(4, min(28, (payload["thicknessPx"] as? Int) ?? 10)))
        self.duration = max(0.35, min(3.0, Double((payload["durationMs"] as? Int) ?? 900) / 1000.0))
        self.maxIntensity = CGFloat(max(0.25, min(1.0, (payload["intensity"] as? Double) ?? 0.85)))
        self.pulses = Double(max(1, min(3, (payload["pulses"] as? Int) ?? 1)))

        let glowDepth = thickness * 4.5
        let edgeColor = accent.withAlphaComponent(0.62).cgColor
        let midColor = accent.withAlphaComponent(0.18).cgColor
        let clearColor = accent.withAlphaComponent(0.0).cgColor

        for scr in NSScreen.screens {
            let f = scr.frame
            let p = NSPanel(
                contentRect: f,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .screenSaver
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.alphaValue = 0.0

            let v = NSView(frame: NSRect(x: 0, y: 0, width: f.width, height: f.height))
            v.wantsLayer = true
            let w = f.width, h = f.height

            func addGradientEdge(_ rect: CGRect, start: CGPoint, end: CGPoint) {
                let g = CAGradientLayer()
                g.frame = rect
                g.colors = [edgeColor, midColor, clearColor]
                g.locations = [0.0, 0.35, 1.0]
                g.startPoint = start
                g.endPoint = end
                v.layer?.addSublayer(g)
            }
            // Soft inward vignette glow from all 4 screen edges (macOS / Apple Intelligence feel)
            addGradientEdge(CGRect(x: 0, y: h - glowDepth, width: w, height: glowDepth), start: CGPoint(x: 0.5, y: 1), end: CGPoint(x: 0.5, y: 0))
            addGradientEdge(CGRect(x: 0, y: 0, width: w, height: glowDepth), start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1))
            addGradientEdge(CGRect(x: 0, y: 0, width: glowDepth, height: h), start: CGPoint(x: 0, y: 0.5), end: CGPoint(x: 1, y: 0.5))
            addGradientEdge(CGRect(x: w - glowDepth, y: 0, width: glowDepth, height: h), start: CGPoint(x: 1, y: 0.5), end: CGPoint(x: 0, y: 0.5))

            p.contentView = v
            p.orderFrontRegardless()
            panels.append(p)
        }

        self.timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(self.timer!, forMode: .common)
    }

    private func tick() {
        elapsed += 0.025
        if elapsed >= duration {
            timer?.invalidate()
            timer = nil
            for p in panels { p.orderOut(nil) }
            panels.removeAll()
            onDone()
            return
        }
        let progress = elapsed / duration
        let wave = abs(sin(progress * pulses * .pi))
        let alpha = maxIntensity * CGFloat(pow(wave, 0.75))
        for p in panels { p.alphaValue = alpha }
    }
}

// MARK: - Main App Delegate

final class AppDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate {
    private var statusItem: NSStatusItem!
    private var engineProc: Process?
    private var engineStdinPipe: Pipe?
    private var stdoutBuffer = Data()
    private var port: Int = kDefaultPort
    private var settingsWindow: NSWindow?
    private var webView: WKWebView?
    private var activeToasts: [HUDToast] = []
    private var activeFlashes: [EdgeFlashOverlay] = []
    private var audioPlayers: [AVAudioPlayer] = []
    private var muted = false
    private var muteMenuItem: NSMenuItem?
    private var statusLineItem: NSMenuItem?
    private var autoStartItem: NSMenuItem?

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(kLaunchAgentLabel).plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        startEngine()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let proc = engineProc, proc.isRunning {
            proc.terminate()
        }
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "AgentPing") {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "●"
            }
            btn.toolTip = "AgentPing · AI 任务完成提醒"
        }

        let menu = NSMenu()
        let statusLine = NSMenuItem(title: "AgentPing · 正在监听 7 个工具", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        self.statusLineItem = statusLine

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开设置与监听面板…", action: #selector(openSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let testItem = NSMenuItem(title: "发送测试提醒", action: #selector(sendTestAlert), keyEquivalent: "t")
        testItem.target = self
        menu.addItem(testItem)

        let muteRoot = NSMenuItem(title: "静音", action: nil, keyEquivalent: "")
        let muteSub = NSMenu()
        for (title, mins) in [("恢复提醒", 0), ("静音 30 分钟", 30), ("静音 1 小时", 60), ("长期静音", -1)] {
            let mi = NSMenuItem(title: title, action: #selector(muteAction(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = mins
            muteSub.addItem(mi)
        }
        muteRoot.submenu = muteSub
        menu.addItem(muteRoot)
        self.muteMenuItem = muteRoot

        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: "开机自动启动", action: #selector(toggleAutoStart), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = isAutoStartEnabled() ? .on : .off
        menu.addItem(autoItem)
        self.autoStartItem = autoItem

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "退出 AgentPing", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func isAutoStartEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @objc private func toggleAutoStart() {
        let enable = !isAutoStartEnabled()
        postAPI("/api/autostart", body: ["enabled": enable]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.autoStartItem?.state = self?.isAutoStartEnabled() == true ? .on : .off
            }
        }
    }

    @objc private func muteAction(_ sender: NSMenuItem) {
        let mins = sender.tag
        postAPI("/api/mute", body: ["minutes": mins]) { [weak self] _ in
            DispatchQueue.main.async {
                self?.muted = (mins != 0)
                self?.updateTrayState()
            }
        }
    }

    private func updateTrayState() {
        if let btn = statusItem.button {
            let sym = muted ? "bell.slash" : "bell.badge.fill"
            if let img = NSImage(systemSymbolName: sym, accessibilityDescription: "AgentPing") {
                img.isTemplate = true
                btn.image = img
            }
        }
        statusLineItem?.title = muted ? "AgentPing · 已静音" : "AgentPing · 正在监听 7 个工具"
        autoStartItem?.state = isAutoStartEnabled() ? .on : .off
    }

    @objc private func sendTestAlert() {
        postAPI("/api/test", body: ["source": "antigravity", "status": "test"]) { _ in }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let rect = NSRect(x: 0, y: 0, width: 840, height: 680)
            let win = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = "AgentPing · AI 任务完成提醒"
            win.center()
            win.isReleasedWhenClosed = false
            win.minSize = NSSize(width: 600, height: 480)

            let cfg = WKWebViewConfiguration()
            let wv = WKWebView(frame: rect, configuration: cfg)
            wv.autoresizingMask = [.width, .height]
            wv.navigationDelegate = self
            win.contentView = wv

            self.settingsWindow = win
            self.webView = wv
        }

        if let url = URL(string: "http://127.0.0.1:\(port)/") {
            webView?.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
        updateTrayState()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    // MARK: - Supervised Python Engine

    private func startEngine() {
        guard let resURL = Bundle.main.resourceURL else { return }
        let pyExe = FileManager.default.fileExists(atPath: "/usr/bin/python3") ? "/usr/bin/python3" : "/opt/homebrew/bin/python3"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: pyExe)
        proc.arguments = ["-u", "-m", "engine.server", "--stdio-bridge"]
        proc.currentDirectoryURL = resURL

        var env = ProcessInfo.processInfo.environment
        env["PYTHONPATH"] = resURL.path
        env["PYTHONIOENCODING"] = "utf-8"
        proc.environment = env

        let pipe = Pipe()
        let stdinPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        self.engineStdinPipe = stdinPipe

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { return }
            self?.handleEngineOutput(data)
        }

        proc.terminationHandler = { [weak self] _ in
            pipe.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                self?.statusLineItem?.title = "AgentPing · 引擎已停止"
            }
        }

        do {
            try proc.run()
            self.engineProc = proc
        } catch {
            statusLineItem?.title = "AgentPing · 启动失败"
        }
    }

    private func handleEngineOutput(_ chunk: Data) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.stdoutBuffer.append(chunk)
            while let nl = self.stdoutBuffer.firstIndex(of: 0x0A) {
                let lineData = self.stdoutBuffer.subdata(in: 0..<nl)
                self.stdoutBuffer.removeSubrange(0...nl)
                guard !lineData.isEmpty,
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any],
                      let type = obj["type"] as? String else { continue }
                if type == "ready", let p = obj["port"] as? Int {
                    self.port = p
                } else if type == "alert", let payload = obj["payload"] as? [String: Any] {
                    self.presentAlert(payload)
                }
            }
        }
    }

    private func presentAlert(_ payload: [String: Any]) {
        let channels = (payload["channels"] as? [String]) ?? []

        if channels.contains("flash"), let flash = payload["flash"] as? [String: Any] {
            var overlay: EdgeFlashOverlay?
            overlay = EdgeFlashOverlay(payload: flash) { [weak self] in
                if let o = overlay {
                    self?.activeFlashes.removeAll { $0 === o }
                }
            }
            if let o = overlay { activeFlashes.append(o) }
        }

        if channels.contains("hud") {
            let used = Set(activeToasts.map { $0.slot })
            var slot = 0
            for idx in 0..<4 {
                if !used.contains(idx) { slot = idx; break }
            }
            var toast: HUDToast?
            toast = HUDToast(payload: payload, slot: slot) { [weak self] in
                if let t = toast {
                    self?.activeToasts.removeAll { $0 === t }
                }
            }
            if let t = toast { activeToasts.append(t) }
        }

        if channels.contains("sound"),
           let snd = payload["sound"] as? [String: Any],
           let path = snd["path"] as? String,
           !path.isEmpty {
            let vol = Float(max(0.05, min(1.0, (snd["volume"] as? Double) ?? 0.72)))
            playAudio(path: path, volume: vol)
        }
    }

    private func playAudio(path: String, volume: Float) {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.volume = volume
            player.prepareToPlay()
            player.play()
            audioPlayers.append(player)
            let delay = max(1.0, player.duration + 0.5)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.audioPlayers.removeAll { $0 === player }
            }
        } catch {
            if let s = NSSound(contentsOf: url, byReference: true) {
                s.volume = volume
                s.play()
            }
        }
    }

    private func postAPI(_ path: String, body: [String: Any], completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            completion(data)
        }.resume()
    }
}

// Single-instance guard
let existing = NSRunningApplication.runningApplications(withBundleIdentifier: kBundleId)
if existing.count > 1 {
    if #available(macOS 14.0, *) {
        existing.first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?.activate()
    } else {
        existing.first { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?.activate(options: .activateIgnoringOtherApps)
    }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
