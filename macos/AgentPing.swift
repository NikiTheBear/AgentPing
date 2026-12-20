import Cocoa
import AVFoundation
import WebKit
import Carbon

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

func openTargetApp(_ name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains("/"), !trimmed.contains("..") else { return }
    let candidates = [
        "/Applications/\(trimmed).app",
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/\(trimmed).app").path,
    ]
    for path in candidates where FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
        return
    }
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) {
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in }
    }
}

func relativeTime(_ ts: Double) -> String {
    let diff = max(0, Int(Date().timeIntervalSince1970 - ts))
    if diff < 60 { return "\(diff)s" }
    if diff < 3600 { return "\(diff / 60)m" }
    if diff < 86400 { return "\(diff / 3600)h" }
    return "\(diff / 86400)d"
}

// MARK: - Hover-Pausing Surface View

final class HoverSurfaceView: NSView {
    var onHoverChanged: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        self.tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverChanged?(false)
    }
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
    private var hovered = false
    private var timer: Timer?
    private let targetAppName: String
    private let onDone: () -> Void
    let slot: Int
    let height: CGFloat

    init(payload: [String: Any], slot: Int, yOffset: CGFloat, onDone: @escaping () -> Void) {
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
        self.targetOpacity = CGFloat(max(0.7, min(1.0, (payload["opacity"] as? Double) ?? 0.96)))
        self.targetAppName = (payload["macApp"] as? String) ?? ""

        let cardFill = dark
            ? NSColor(srgbRed: 0.09, green: 0.095, blue: 0.115, alpha: 0.95)
            : NSColor(srgbRed: 0.995, green: 0.995, blue: 1.0, alpha: 0.96)
        let cardBorder = dark
            ? NSColor(white: 1.0, alpha: 0.11)
            : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 0.10)
        let titleColor = dark
            ? NSColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1.0)
            : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1.0)
        let bodyColor = dark
            ? NSColor(srgbRed: 0.69, green: 0.71, blue: 0.75, alpha: 1.0)
            : NSColor(srgbRed: 0.32, green: 0.33, blue: 0.37, alpha: 1.0)
        let metaColor = NSColor(srgbRed: 0.49, green: 0.51, blue: 0.56, alpha: 1.0)
        let pillFill = accent.withAlphaComponent(dark ? 0.15 : 0.10)
        let closeTint = NSColor(white: dark ? 0.58 : 0.54, alpha: 1.0)

        let width: CGFloat = 360
        let msgFont = NSFont.systemFont(ofSize: 12.0, weight: .regular)
        let padTop: CGFloat = 12
        let headerH: CGFloat = 21
        let hasMsg = !message.isEmpty
        let hasMeta = !meta.isEmpty

        // Dynamic text measurement so Chinese/English mixed messages never clip or waste space
        var measuredMsgH: CGFloat = 0
        if hasMsg {
            let rect = (message as NSString).boundingRect(
                with: NSSize(width: width - 34, height: 120),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: msgFont]
            )
            measuredMsgH = min(92, max(17, ceil(rect.height) + 2))
        }
        let metaH: CGFloat = hasMeta ? 15 : 0
        let totalH = padTop + headerH + (hasMsg ? 6 + measuredMsgH : 0) + (hasMeta ? 6 + metaH : 0) + 12
        self.height = totalH
        self.barMaxWidth = width

        let margin: CGFloat = 16
        let vf = targetScreen().visibleFrame
        let x = position.contains("left") ? vf.minX + margin : vf.maxX - width - margin
        let y = position.contains("bottom")
            ? vf.minY + margin + yOffset
            : vf.maxY - totalH - margin - yOffset

        let p = NSPanel(
            contentRect: NSRect(x: x, y: y, width: width, height: totalH),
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

        let visual = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        visual.material = dark ? .hudWindow : .popover
        visual.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 14
        visual.layer?.masksToBounds = true
        p.contentView = visual

        let surface = HoverSurfaceView(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        surface.wantsLayer = true
        surface.layer?.cornerRadius = 14
        surface.layer?.masksToBounds = true
        surface.layer?.backgroundColor = cardFill.cgColor
        surface.layer?.borderWidth = 1.0
        surface.layer?.borderColor = cardBorder.cgColor
        visual.addSubview(surface)

        // Refined status dot
        let dotY = totalH - padTop - 13.5
        let dot = NSView(frame: NSRect(x: 16, y: dotY, width: 7.5, height: 7.5))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.75
        dot.layer?.backgroundColor = accent.cgColor
        surface.addSubview(dot)

        // Badge pill
        let rightReserve: CGFloat = badge.isEmpty ? 36 : 102
        if !badge.isEmpty {
            let pill = NSView(frame: NSRect(x: width - 94, y: totalH - padTop - 19, width: 60, height: 19))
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
        titleLabel.frame = NSRect(x: 30, y: totalH - padTop - headerH, width: width - 30 - rightReserve, height: headerH)
        titleLabel.font = .systemFont(ofSize: 13.0, weight: .semibold)
        titleLabel.textColor = titleColor
        titleLabel.lineBreakMode = .byTruncatingTail
        surface.addSubview(titleLabel)

        var cursorY = totalH - padTop - headerH
        if hasMsg {
            cursorY -= (6 + measuredMsgH)
            let msgLabel = NSTextField(wrappingLabelWithString: message)
            msgLabel.frame = NSRect(x: 16, y: cursorY, width: width - 34, height: measuredMsgH)
            msgLabel.font = msgFont
            msgLabel.textColor = bodyColor
            msgLabel.maximumNumberOfLines = 4
            surface.addSubview(msgLabel)
        }

        if hasMeta {
            cursorY -= (6 + metaH)
            let ml = NSTextField(labelWithString: meta)
            ml.frame = NSRect(x: 16, y: cursorY, width: width - 34, height: metaH)
            ml.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            ml.textColor = metaColor
            ml.lineBreakMode = .byTruncatingTail
            surface.addSubview(ml)
        }

        // Progress hairline
        let pb = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 2))
        pb.wantsLayer = true
        pb.layer?.backgroundColor = accent.withAlphaComponent(dark ? 0.65 : 0.55).cgColor
        surface.addSubview(pb)
        self.progressBar = pb

        super.init()

        surface.onHoverChanged = { [weak self] inside in
            guard let self = self else { return }
            self.hovered = inside
            if !self.closing {
                self.progressBar.layer?.opacity = inside ? 0.30 : 1.0
            }
        }

        let cardBtn = NSButton(frame: NSRect(x: 0, y: 0, width: width, height: totalH))
        cardBtn.title = ""
        cardBtn.isBordered = false
        cardBtn.isTransparent = true
        cardBtn.target = self
        cardBtn.action = #selector(cardClicked)
        surface.addSubview(cardBtn)

        let closeBtn = NSButton(frame: NSRect(x: width - 29, y: totalH - padTop - 19, width: 20, height: 20))
        closeBtn.title = "×"
        closeBtn.isBordered = false
        closeBtn.font = .systemFont(ofSize: 15, weight: .regular)
        closeBtn.contentTintColor = closeTint
        closeBtn.target = self
        closeBtn.action = #selector(dismissClicked)
        surface.addSubview(closeBtn)

        p.orderFrontRegardless()

        self.timer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(self.timer!, forMode: .common)
    }

    @objc private func cardClicked() {
        openTargetApp(targetAppName)
        fadeDismiss()
    }

    @objc private func dismissClicked() {
        fadeDismiss()
    }

    private func fadeDismiss() {
        if !closing {
            closing = true
            elapsed = max(elapsed, duration - 0.22)
        }
    }

    private func tick() {
        if hovered && !closing && elapsed >= 0.16 {
            return
        }
        elapsed += 0.03
        if elapsed >= duration {
            timer?.invalidate()
            timer = nil
            panel.orderOut(nil)
            onDone()
            return
        }
        let fadeIn = 0.16
        let fadeOut = 0.22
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

// MARK: - Gradient Soft Screen Edge Flash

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

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, WKNavigationDelegate {
    private var statusItem: NSStatusItem!
    private var statusMenu: NSMenu!
    private var recentSectionItems: [NSMenuItem] = []
    private var engineProc: Process?
    private var engineStdinPipe: Pipe?
    private var stdoutBuffer = Data()
    private var port: Int = kDefaultPort
    private var apiToken: String = ""
    private var settingsWindow: NSWindow?
    private var webView: WKWebView?
    private var activeToasts: [HUDToast] = []
    private var activeFlashes: [EdgeFlashOverlay] = []
    private var audioPlayers: [AVAudioPlayer] = []
    private var recentCache: [[String: Any]] = []
    private var muted = false
    private var focusMuteEnabled = true
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandler: EventHandlerRef?

    private var statusLineItem: NSMenuItem?
    private var focusMenuItem: NSMenuItem?
    private var autoStartItem: NSMenuItem?

    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(kLaunchAgentLabel).plist")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        observeFrontmostApp()
        registerGlobalHotKey()
        startEngine()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let hk = hotKeyRef { UnregisterEventHotKey(hk) }
        if let eh = hotKeyHandler { RemoveEventHandler(eh) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let proc = engineProc, proc.isRunning {
            proc.terminate()
        }
    }

    // MARK: - Frontmost App Observer (zero subprocess overhead)

    private func observeFrontmostApp() {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(frontmostDidChange(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )
    }

    @objc private func frontmostDidChange(_ note: Notification) {
        guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
        pushFrontmostToEngine(name: app.localizedName ?? "", bundleId: app.bundleIdentifier ?? "")
    }

    private func pushFrontmostToEngine(name: String, bundleId: String) {
        guard let pipe = engineStdinPipe else { return }
        let msg: [String: String] = ["type": "frontmost", "name": name, "bundleId": bundleId]
        guard let data = try? JSONSerialization.data(withJSONObject: msg) else { return }
        var line = data
        line.append(0x0A)
        try? pipe.fileHandleForWriting.write(contentsOf: line)
    }

    // MARK: - Global Hotkey (⌘⌥⇧M toggles mute without Accessibility permission)

    private func registerGlobalHotKey() {
        let hotKeyID = EventHotKeyID(signature: OSType(0x4150494E), id: 1) // 'APIN'
        let modifiers = UInt32(cmdKey | optionKey | shiftKey)
        let keyCode = UInt32(kVK_ANSI_M)
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(
            GetApplicationEventTarget(),
            { (_, _, userData) -> OSStatus in
                guard let ptr = userData else { return noErr }
                let me = Unmanaged<AppDelegate>.fromOpaque(ptr).takeUnretainedValue()
                DispatchQueue.main.async { me.toggleMuteHotkey() }
                return noErr
            },
            1,
            &eventSpec,
            Unmanaged.passUnretained(self).toOpaque(),
            &hotKeyHandler
        )
        RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }

    private func toggleMuteHotkey() {
        let nextMins = muted ? 0 : -1
        postAPI("/api/mute", body: ["minutes": nextMins]) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.muted = (nextMins != 0)
                self.updateTrayState()
                let title = self.muted ? "AgentPing 已静音" : "AgentPing 已恢复提醒"
                let msg = self.muted ? "按 ⌘⌥⇧M 可随时恢复" : "正在继续监听 7 个 AI 工具"
                self.presentAlert([
                    "title": title,
                    "message": msg,
                    "badge": self.muted ? "已静音" : "已恢复",
                    "status": self.muted ? "request" : "done",
                    "accent": self.muted ? "#C98A2E" : "#2EA07B",
                    "channels": ["hud"],
                    "durationSeconds": 2.4,
                    "position": "top-right",
                    "opacity": 0.96,
                ])
            }
        }
    }

    // MARK: - Menu Bar

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = statusItem.button {
            if let img = NSImage(systemSymbolName: "bell.badge.fill", accessibilityDescription: "AgentPing") {
                img.isTemplate = true
                btn.image = img
            } else {
                btn.title = "●"
            }
            btn.toolTip = "AgentPing · AI 任务与请求提醒（⌘⌥⇧M 切换静音）"
        }

        let menu = NSMenu()
        menu.delegate = self
        self.statusMenu = menu

        let statusLine = NSMenuItem(title: "AgentPing · 正在监听", action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        self.statusLineItem = statusLine

        menu.addItem(.separator())

        let openItem = NSMenuItem(title: "打开设置面板…", action: #selector(openSettings), keyEquivalent: ",")
        openItem.target = self
        menu.addItem(openItem)

        let testItem = NSMenuItem(title: "发送测试提醒", action: #selector(sendTestAlert), keyEquivalent: "t")
        testItem.target = self
        menu.addItem(testItem)

        let focusItem = NSMenuItem(title: "前台应用自动静默", action: #selector(toggleFocusMute), keyEquivalent: "")
        focusItem.target = self
        focusItem.state = focusMuteEnabled ? .on : .off
        menu.addItem(focusItem)
        self.focusMenuItem = focusItem

        let muteRoot = NSMenuItem(title: "静音（⌘⌥⇧M）", action: nil, keyEquivalent: "")
        let muteSub = NSMenu()
        for (title, mins) in [("恢复提醒", 0), ("静音 30 分钟", 30), ("静音 1 小时", 60), ("长期静音", -1)] {
            let mi = NSMenuItem(title: title, action: #selector(muteAction(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = mins
            muteSub.addItem(mi)
        }
        muteRoot.submenu = muteSub
        menu.addItem(muteRoot)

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

    func menuWillOpen(_ menu: NSMenu) {
        updateTrayState()
        getAPI("/api/recent") { [weak self] data in
            guard let self = self,
                  let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let hist = obj["history"] as? [[String: Any]] else { return }
            DispatchQueue.main.async {
                self.recentCache = Array(hist.prefix(5))
                self.rebuildRecentMenuItems()
            }
        }
    }

    private func rebuildRecentMenuItems() {
        for item in recentSectionItems {
            statusMenu.removeItem(item)
        }
        recentSectionItems.removeAll()

        guard !recentCache.isEmpty else { return }
        let insertIdx = 1
        let sep = NSMenuItem.separator()
        statusMenu.insertItem(sep, at: insertIdx)
        recentSectionItems.append(sep)

        let hdr = NSMenuItem(title: "最近提醒", action: nil, keyEquivalent: "")
        hdr.isEnabled = false
        statusMenu.insertItem(hdr, at: insertIdx + 1)
        recentSectionItems.append(hdr)

        for (i, h) in recentCache.enumerated() {
            let t = String(((h["title"] as? String) ?? "提醒").prefix(28))
            let ts = (h["timestamp"] as? Double) ?? Date().timeIntervalSince1970
            let status = (h["status"] as? String) ?? "done"
            let dot = status == "error" ? "●" : (status == "request" ? "◐" : "○")
            let mi = NSMenuItem(title: "\(dot) \(t)  · \(relativeTime(ts))", action: #selector(recentItemClicked(_:)), keyEquivalent: "")
            mi.target = self
            mi.tag = i
            statusMenu.insertItem(mi, at: insertIdx + 2 + i)
            recentSectionItems.append(mi)
        }
    }

    @objc private func recentItemClicked(_ sender: NSMenuItem) {
        let idx = sender.tag
        guard idx >= 0, idx < recentCache.count else { return }
        let appName = (recentCache[idx]["macApp"] as? String) ?? ""
        openTargetApp(appName)
    }

    private func isAutoStartEnabled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    @objc private func toggleFocusMute() {
        focusMuteEnabled.toggle()
        focusMenuItem?.state = focusMuteEnabled ? .on : .off
        postAPI("/api/config", body: ["patch": ["focusBehavior": focusMuteEnabled ? "mute" : "off"]]) { _ in }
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
        focusMenuItem?.state = focusMuteEnabled ? .on : .off
    }

    @objc private func sendTestAlert() {
        postAPI("/api/test", body: ["source": "antigravity", "status": "test"]) { _ in }
    }

    @objc func openSettings() {
        if settingsWindow == nil {
            let rect = NSRect(x: 0, y: 0, width: 830, height: 700)
            let win = NSWindow(
                contentRect: rect,
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            win.title = "AgentPing · AI 任务与请求提醒"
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
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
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
            if let front = NSWorkspace.shared.frontmostApplication {
                pushFrontmostToEngine(name: front.localizedName ?? "", bundleId: front.bundleIdentifier ?? "")
            }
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
                if type == "ready" {
                    if let p = obj["port"] as? Int { self.port = p }
                    if let t = obj["token"] as? String { self.apiToken = t }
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
            let yOffset = activeToasts
                .filter { $0.slot < slot }
                .reduce(CGFloat(0)) { $0 + $1.height + 10 }
            var toast: HUDToast?
            toast = HUDToast(payload: payload, slot: slot, yOffset: yOffset) { [weak self] in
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

    private func getAPI(_ path: String, completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        if !apiToken.isEmpty {
            req.setValue(apiToken, forHTTPHeaderField: "X-AgentPing-Token")
        }
        URLSession.shared.dataTask(with: req) { data, _, _ in
            completion(data)
        }.resume()
    }

    private func postAPI(_ path: String, body: [String: Any], completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: "http://127.0.0.1:\(port)\(path)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !apiToken.isEmpty {
            req.setValue(apiToken, forHTTPHeaderField: "X-AgentPing-Token")
        }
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
