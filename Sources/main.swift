import Cocoa
import ServiceManagement
import ScreenCaptureKit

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

/// 線の色を、その下にある画面の色の反対色にするモード（Screen Recording 権限が必要）
enum InvertMode {
    private static let key = "invertColor"
    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}

// MARK: - Screen sampling for invert mode (ScreenCaptureKit)

/// 1 つのディスプレイを ScreenCaptureKit で取り込み続け、線の下にある画素を反転した画像を作る。
/// 自分のアプリのウィンドウ（十字線）は取り込みから除外する。Screen Recording 権限が必要。
final class ScreenSampler: NSObject, SCStreamOutput, SCStreamDelegate {
    var onFrame: () -> Void = {}
    var onError: (Error?) -> Void = { _ in }

    private let displayID: CGDirectDisplayID
    private let pixelSize: CGSize
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "CrossCursor.ScreenSampler")
    private let lock = NSLock()
    private var latest: CVPixelBuffer?
    private var isStopped = false
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

    init(displayID: CGDirectDisplayID, pixelSize: CGSize) {
        self.displayID = displayID
        self.pixelSize = pixelSize
        super.init()
    }

    func start() {
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            DispatchQueue.main.async { self?.startStream(content: content, error: error) }
        }
    }

    private func startStream(content: SCShareableContent?, error: Error?) {
        guard !isStopped else { return }
        guard let content, let display = content.displays.first(where: { $0.displayID == displayID }) else {
            onError(error)
            return
        }
        let pid = ProcessInfo.processInfo.processIdentifier
        // 自分の十字線を取り込むと反転が打ち消し合うので除外する
        let me = content.applications.filter { $0.processID == pid }
        let filter = me.isEmpty
            ? SCContentFilter(display: display,
                              excludingWindows: content.windows.filter { $0.owningApplication?.processID == pid })
            : SCContentFilter(display: display, excludingApplications: me, exceptingWindows: [])

        let config = SCStreamConfiguration()
        config.width = Int(pixelSize.width)
        config.height = Int(pixelSize.height)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = false
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 4

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        } catch {
            onError(error)
            return
        }
        self.stream = stream
        stream.startCapture { [weak self] error in
            guard let error else { return }
            DispatchQueue.main.async { self?.onError(error) }
        }
    }

    func stop() {
        isStopped = true
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        lock.lock(); latest = nil; lock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete,
              let buffer = sampleBuffer.imageBuffer
        else { return }
        lock.lock(); latest = buffer; lock.unlock()
        DispatchQueue.main.async { [weak self] in self?.onFrame() }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in self?.onError(error) }
    }

    var hasFrame: Bool {
        lock.lock(); defer { lock.unlock() }
        return latest != nil
    }

    /// 画素の矩形 (左上原点) を切り出し、色を反転した画像を返す
    func invertedImage(x: Int, y: Int, width: Int, height: Int) -> CGImage? {
        lock.lock()
        let buffer = latest
        lock.unlock()
        guard let buffer else { return nil }

        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let bw = CVPixelBufferGetWidth(buffer), bh = CVPixelBufferGetHeight(buffer)
        let bpr = CVPixelBufferGetBytesPerRow(buffer)

        let x0 = min(max(x, 0), bw - 1), y0 = min(max(y, 0), bh - 1)
        let w = min(width, bw - x0), h = min(height, bh - y0)
        guard w > 0, h > 0 else { return nil }

        var out = [UInt32](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { dst in
            for row in 0..<h {
                let src = (base + (y0 + row) * bpr).assumingMemoryBound(to: UInt32.self) + x0
                for col in 0..<w {
                    // BGRA (little endian で 0xAARRGGBB)。RGB を反転し、不透明にする
                    dst[row * w + col] = (src[col] ^ 0x00FF_FFFF) | 0xFF00_0000
                }
            }
        }
        let data = out.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: Self.colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue
                | CGImageAlphaInfo.premultipliedFirst.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

// MARK: - Overlay (1 window per screen)

final class OverlayWindow: NSWindow {
    private let hLine = CAShapeLayer()
    private let vLine = CAShapeLayer()
    /// 反転モード用: 線の下の画素を反転した画像を表示する
    private let hImage = CALayer()
    private let vImage = CALayer()
    let screenFrame: NSRect
    private let displayID: CGDirectDisplayID?
    private let scale: CGFloat
    private var sampler: ScreenSampler?
    private var lastPointer = NSPoint.zero
    var onCaptureError: (Error?) -> Void = { _ in }

    init(screen: NSScreen) {
        screenFrame = screen.frame
        displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        scale = screen.backingScaleFactor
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
        let noAnimation: [String: CAAction] = [
            "path": NSNull(), "strokeColor": NSNull(), "hidden": NSNull(),
            "contents": NSNull(), "bounds": NSNull(), "position": NSNull(),
        ]
        for line in [hLine, vLine] {
            line.actions = noAnimation
            line.fillColor = nil
            line.lineWidth = Config.lineWidth
            line.contentsScale = screen.backingScaleFactor
            view.layer?.addSublayer(line)
        }
        for image in [hImage, vImage] {
            image.actions = noAnimation
            image.magnificationFilter = .nearest
            image.minificationFilter = .nearest
            image.isHidden = true
            view.layer?.addSublayer(image)
        }
        contentView = view
        applyAppearance()
    }

    /// 現在の色設定を線に反映する。反転モードで画面の取り込みがまだ無いときは白で描く
    func applyAppearance() {
        let color = InvertMode.isEnabled ? NSColor.white : LineColor.current
        hLine.strokeColor = color.cgColor
        vLine.strokeColor = color.cgColor
        update(pointer: lastPointer)
    }

    func startSampling(onFrame: @escaping () -> Void) {
        guard sampler == nil, let displayID else { return }
        let s = ScreenSampler(
            displayID: displayID,
            pixelSize: CGSize(width: screenFrame.width * scale, height: screenFrame.height * scale))
        s.onFrame = onFrame
        s.onError = { [weak self] error in self?.onCaptureError(error) }
        sampler = s
        s.start()
    }

    func stopSampling() {
        sampler?.stop()
        sampler = nil
        update(pointer: lastPointer)
    }

    /// `p` はポインタ位置（グローバルな Cocoa 座標）
    func update(pointer p: NSPoint) {
        lastPointer = p
        let x = p.x - screenFrame.minX
        let y = p.y - screenFrame.minY
        let size = screenFrame.size

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if InvertMode.isEnabled, let sampler, sampler.hasFrame,
           updateInvertedLines(sampler: sampler, x: x, y: y, size: size) {
            hLine.isHidden = true
            vLine.isHidden = true
            hImage.isHidden = false
            vImage.isHidden = false
            return
        }

        hImage.isHidden = true
        vImage.isHidden = true
        hLine.isHidden = false
        vLine.isHidden = false
        let h = CGMutablePath()
        h.move(to: CGPoint(x: 0, y: y))
        h.addLine(to: CGPoint(x: size.width, y: y))
        let v = CGMutablePath()
        v.move(to: CGPoint(x: x, y: 0))
        v.addLine(to: CGPoint(x: x, y: size.height))
        hLine.path = h
        vLine.path = v
    }

    /// 線が重なる画素を取り込み画像から切り出し、反転して表示する。座標は画素単位にそろえる
    private func updateInvertedLines(sampler: ScreenSampler, x: CGFloat, y: CGFloat, size: CGSize) -> Bool {
        let lw = Config.lineWidth
        let thickness = max(1, Int((lw * scale).rounded()))
        let wPx = Int((size.width * scale).rounded())
        let hPx = Int((size.height * scale).rounded())
        // 取り込み画像は左上原点
        let rowTop = Int(((size.height - y - lw / 2) * scale).rounded())
        let colLeft = Int(((x - lw / 2) * scale).rounded())

        guard let hImg = sampler.invertedImage(x: 0, y: rowTop, width: wPx, height: thickness),
              let vImg = sampler.invertedImage(x: colLeft, y: 0, width: thickness, height: hPx)
        else { return false }

        let rowTopClamped = CGFloat(min(max(rowTop, 0), hPx - 1))
        let colLeftClamped = CGFloat(min(max(colLeft, 0), wPx - 1))
        hImage.contents = hImg
        hImage.frame = CGRect(x: 0, y: size.height - (rowTopClamped + CGFloat(hImg.height)) / scale,
                              width: CGFloat(hImg.width) / scale, height: CGFloat(hImg.height) / scale)
        vImage.contents = vImg
        vImage.frame = CGRect(x: colLeftClamped / scale, y: size.height - CGFloat(vImg.height) / scale,
                              width: CGFloat(vImg.width) / scale, height: CGFloat(vImg.height) / scale)
        return true
    }
}

final class Overlay: NSObject {
    private var windows: [OverlayWindow] = []
    private(set) var isVisible = false
    /// 反転モードで画面の取り込みに失敗したとき true（Screen Recording 権限が無いなど）
    private(set) var captureFailed = false

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.rebuild() }
        rebuild()
    }

    private func rebuild() {
        windows.forEach { $0.stopSampling(); $0.orderOut(nil) }
        windows = NSScreen.screens.map { OverlayWindow(screen: $0) }
        for window in windows {
            window.onCaptureError = { [weak self] error in
                if let error { NSLog("CrossCursor: screen capture failed: \(error)") }
                self?.captureFailed = true
            }
        }
        if isVisible { show() }
    }

    func show() {
        isVisible = true
        render()
        windows.forEach { $0.orderFrontRegardless() }
        updateSampling()
    }

    func hide() {
        isVisible = false
        windows.forEach { $0.orderOut(nil) }
        updateSampling()
    }

    func toggle() { isVisible ? hide() : show() }

    func applyAppearance() {
        windows.forEach { $0.applyAppearance() }
        updateSampling()
    }

    /// 反転モードで表示中のときだけ画面を取り込む（それ以外は CPU を使わない）
    private func updateSampling() {
        if isVisible && InvertMode.isEnabled {
            captureFailed = false
            windows.forEach { $0.startSampling { [weak self] in self?.render() } }
        } else {
            windows.forEach { $0.stopSampling() }
        }
    }

    /// マウスが動いたときに呼ばれる。線はポインタにそのまま追従する
    func updatePosition() {
        guard isVisible else { return }
        render()
    }

    private func render() {
        guard isVisible else { return }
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
    private var screenRecordingItem: NSMenuItem!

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
        screenRecordingItem = colorMenu.addItem(
            withTitle: "⚠️ Needs Screen Recording permission (restart app after allowing)…",
            action: #selector(openScreenRecordingSettings), keyEquivalent: "")
        screenRecordingItem.target = self
        screenRecordingItem.isHidden = true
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
        // 画面の色を読むため Screen Recording 権限が必要（初回はシステムのダイアログが出る）
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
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

    @objc private func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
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
        screenRecordingItem.isHidden = !(invert && (overlay.captureFailed || !CGPreflightScreenCaptureAccess()))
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
