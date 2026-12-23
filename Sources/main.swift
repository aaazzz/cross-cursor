import Cocoa
import ServiceManagement

// MARK: - Settings

enum Config {
    /// 2回目のタップまでの最大間隔（秒）
    static let doubleTapInterval: TimeInterval = 0.4
    /// 1回のタップとみなす最大押下時間（秒）
    static let maxTapDuration: TimeInterval = 0.3
    static let lineWidth: CGFloat = 1
}

// MARK: - Line color (persisted in UserDefaults)

enum LineColor {
    private static let key = "lineColor" // [r, g, b, a] in sRGB

    static let presets: [(name: String, color: NSColor)] = [
        ("Red", NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 0.85)),
        ("Orange", NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 0.85)),
        ("Yellow", NSColor(srgbRed: 1.00, green: 0.80, blue: 0.00, alpha: 0.85)),
        ("Green", NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 0.85)),
        ("Cyan", NSColor(srgbRed: 0.20, green: 0.75, blue: 1.00, alpha: 0.85)),
        ("Blue", NSColor(srgbRed: 0.00, green: 0.48, blue: 1.00, alpha: 0.85)),
        ("Magenta", NSColor(srgbRed: 1.00, green: 0.18, blue: 0.85, alpha: 0.85)),
        ("White", NSColor(srgbRed: 1.00, green: 1.00, blue: 1.00, alpha: 0.85)),
        ("Black", NSColor(srgbRed: 0.00, green: 0.00, blue: 0.00, alpha: 0.85)),
    ]

    static var current: NSColor {
        get {
            if let c = UserDefaults.standard.array(forKey: key) as? [Double], c.count == 4 {
                return NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c[3])
            }
            return presets[0].color
        }
        set {
            guard let c = newValue.usingColorSpace(.sRGB) else { return }
            UserDefaults.standard.set(
                [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map(Double.init),
                forKey: key)
        }
    }

    static func isSame(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01
            && abs(a.greenComponent - b.greenComponent) < 0.01
            && abs(a.blueComponent - b.blueComponent) < 0.01
            && abs(a.alphaComponent - b.alphaComponent) < 0.01
    }

    /// メニュー用の色見本アイコン
    static func swatch(_ color: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            color.withAlphaComponent(1).setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }
}

// MARK: - Invert mode (persisted in UserDefaults)

/// 線の色を、その下にある画面の色の反対色にするモード
enum InvertMode {
    private static let key = "invertColor"
    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: - Overlay (1 window per screen)

final class OverlayWindow: NSWindow {
    private let hLine = CAShapeLayer()
    private let vLine = CAShapeLayer()
    let screenFrame: NSRect

    init(screen: NSScreen) {
        screenFrame = screen.frame
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        view.wantsLayer = true
        for line in [hLine, vLine] {
            line.actions = ["path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(), "compositingFilter": NSNull()]
            line.fillColor = nil
            line.lineWidth = Config.lineWidth
            line.contentsScale = screen.backingScaleFactor
            view.layer?.addSublayer(line)
        }
        contentView = view
        applyAppearance()
    }

    /// 現在の色設定（通常色 / 反対色モード）を線に反映する
    func applyAppearance() {
        let invert = InvertMode.isEnabled
        // 反対色モード: 白を「差の絶対値」で合成すると、下の色 c が 1 - c（反転色）になる
        let color = invert ? NSColor.white : LineColor.current
        let filter: Any? = invert ? CIFilter(name: "CIDifferenceBlendMode") : nil
        for line in [hLine, vLine] {
            line.strokeColor = color.cgColor
            line.compositingFilter = filter
        }
    }

    /// `p` はポインタ位置（グローバルな Cocoa 座標）
    func update(pointer p: NSPoint) {
        let x = p.x - screenFrame.minX
        let y = p.y - screenFrame.minY
        let size = screenFrame.size

        let h = CGMutablePath()
        h.move(to: CGPoint(x: 0, y: y))
        h.addLine(to: CGPoint(x: size.width, y: y))
        let v = CGMutablePath()
        v.move(to: CGPoint(x: x, y: 0))
        v.addLine(to: CGPoint(x: x, y: size.height))

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        hLine.path = h
        vLine.path = v
        CATransaction.commit()
    }
}

final class Overlay: NSObject {
    private var windows: [OverlayWindow] = []
    private(set) var isVisible = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    private func rebuild() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { OverlayWindow(screen: $0) }
        if isVisible { show() }
    }

    func show() {
        isVisible = true
        render()
        windows.forEach { $0.orderFrontRegardless() }
    }

    func hide() {
        isVisible = false
        windows.forEach { $0.orderOut(nil) }
    }

    func toggle() { isVisible ? hide() : show() }

    func applyAppearance() {
        windows.forEach { $0.applyAppearance() }
    }

    /// マウスが動いたときに呼ばれる。線はポインタにそのまま追従する
    func updatePosition() {
        guard isVisible else { return }
        render()
    }

    private func render() {
        let p = NSEvent.mouseLocation
        windows.forEach { $0.update(pointer: p) }
    }
}

// MARK: - Double-Shift detection (CGEventTap, listen only)

final class ShiftDoubleTapDetector {
    var onDoubleTap: () -> Void = {}
    var onMouseMove: () -> Void = {}

    private var tap: CFMachPort?
    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }
    private var shiftDownAt: TimeInterval?
    private var tapIsClean = false
    private var lastTapAt: TimeInterval?

    private static let shiftKeyCodes: Set<Int64> = [56, 60] // left / right shift
    private static let otherModifiers: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskSecondaryFn]

    /// 成功したら true。Input Monitoring 権限がないと失敗する。
    func start() -> Bool {
        let types: [CGEventType] = [
            .flagsChanged, .keyDown,
            .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
        ]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            let me = Unmanaged<ShiftDoubleTapDetector>.fromOpaque(userInfo!).takeUnretainedValue()
            me.handle(type: type, event: event)
            return Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return false }

        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func handle(type: CGEventType, event: CGEvent) {
        let now = ProcessInfo.processInfo.systemUptime

        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }

        case .flagsChanged:
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            guard Self.shiftKeyCodes.contains(keyCode) else {
                // Shift 以外の修飾キーが絡んだらリセット
                reset()
                return
            }
            let flags = event.flags
            if flags.contains(.maskShift) {
                // Shift 押下
                shiftDownAt = now
                tapIsClean = flags.intersection(Self.otherModifiers).isEmpty
            } else {
                // Shift 解放
                defer { shiftDownAt = nil }
                guard tapIsClean, let down = shiftDownAt, now - down <= Config.maxTapDuration else {
                    lastTapAt = nil
                    return
                }
                if let last = lastTapAt, now - last <= Config.doubleTapInterval {
                    lastTapAt = nil
                    onDoubleTap()
                } else {
                    lastTapAt = now
                }
            }

        case .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Shift+文字 の大文字入力などは対象外にする
            reset()

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            onMouseMove()

        default:
            break
        }
    }

    private func reset() {
        tapIsClean = false
        lastTapAt = nil
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var overlay: Overlay!
    private let detector = ShiftDoubleTapDetector()
    private var retryTimer: Timer?
    private var statusLineItem: NSMenuItem!
    private var loginItem: NSMenuItem!
    private var colorItems: [NSMenuItem] = []
    private var customColorItem: NSMenuItem!
    private var invertItem: NSMenuItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        overlay = Overlay()
        setupStatusItem()

        detector.onDoubleTap = { [weak self] in self?.overlay.toggle() }
        detector.onMouseMove = { [weak self] in self?.overlay.updatePosition() }
        startDetector()
    }

    private func startDetector() {
        if detector.start() { return }

        // Input Monitoring 権限を要求し、許可されるまで再試行
        CGRequestListenEventAccess()
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { return }
            if self.detector.start() { timer.invalidate() }
        }
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            let image = NSImage(systemSymbolName: "plus.viewfinder", accessibilityDescription: "CrossCursor")
            image?.isTemplate = true
            button.image = image
        }

        let menu = NSMenu()
        menu.addItem(withTitle: "Toggle Crosshair (Shift ×2)", action: #selector(toggleOverlay), keyEquivalent: "")
        menu.addItem(.separator())

        let colorItem = menu.addItem(withTitle: "Color", action: nil, keyEquivalent: "")
        let colorMenu = NSMenu()
        invertItem = colorMenu.addItem(withTitle: "Invert (Opposite of Screen)", action: #selector(selectInvertMode), keyEquivalent: "")
        invertItem.image = NSImage(systemSymbolName: "circle.lefthalf.filled", accessibilityDescription: nil)
        invertItem.target = self
        colorMenu.addItem(.separator())
        for (index, preset) in LineColor.presets.enumerated() {
            let item = colorMenu.addItem(withTitle: preset.name, action: #selector(selectPresetColor(_:)), keyEquivalent: "")
            item.tag = index
            item.image = LineColor.swatch(preset.color)
            item.target = self
            colorItems.append(item)
        }
        colorMenu.addItem(.separator())
        customColorItem = colorMenu.addItem(withTitle: "Custom…", action: #selector(openColorPanel), keyEquivalent: "")
        customColorItem.target = self
        colorItem.submenu = colorMenu

        menu.addItem(.separator())
        loginItem = menu.addItem(withTitle: "Launch at Login", action: #selector(toggleLoginItem), keyEquivalent: "")
        statusLineItem = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        statusLineItem.isEnabled = false
        menu.addItem(withTitle: "Open Input Monitoring Settings…", action: #selector(openPrivacySettings), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit CrossCursor", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.items.forEach { if $0.action != #selector(NSApplication.terminate(_:)) { $0.target = self } }
        menu.delegate = self
        statusItem.menu = menu
    }

    @objc private func toggleOverlay() { overlay.toggle() }

    private func applyColor(_ color: NSColor) {
        LineColor.current = color
        InvertMode.isEnabled = false
        overlay.applyAppearance()
    }

    @objc private func selectInvertMode() {
        InvertMode.isEnabled = true
        overlay.applyAppearance()
    }

    @objc private func selectPresetColor(_ sender: NSMenuItem) {
        applyColor(LineColor.presets[sender.tag].color)
    }

    @objc private func openColorPanel() {
        let panel = NSColorPanel.shared
        panel.showsAlpha = true
        panel.isContinuous = true
        panel.color = LineColor.current
        panel.setTarget(self)
        panel.setAction(#selector(colorPanelChanged(_:)))
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        // 色を選びながら確認できるよう十字線を表示
        if !overlay.isVisible { overlay.show() }
    }

    @objc private func colorPanelChanged(_ sender: NSColorPanel) {
        applyColor(sender.color)
    }

    @objc private func toggleLoginItem() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
            } else {
                try service.register()
            }
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        statusLineItem.title = detector.isRunning
            ? "Shift ×2: Active"
            : "⚠️ Shift ×2: Needs Input Monitoring permission"
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off

        let invert = InvertMode.isEnabled
        invertItem.state = invert ? .on : .off
        let current = LineColor.current
        var matched = false
        for item in colorItems {
            let isSelected = !invert && LineColor.isSame(LineColor.presets[item.tag].color, current)
            item.state = isSelected ? .on : .off
            matched = matched || isSelected
        }
        let isCustom = !invert && !matched
        customColorItem.state = isCustom ? .on : .off
        customColorItem.image = isCustom ? LineColor.swatch(current) : nil
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
