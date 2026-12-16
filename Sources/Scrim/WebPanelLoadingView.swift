import AppKit
import QuartzCore
import WebKit

final class WebPanelLoadingView: NSView {
    private static let revealDelay: TimeInterval = 0.32
    private static let contentWait: TimeInterval = 2.5
    private static let committedLimit: TimeInterval = 10
    private static let pollInterval: TimeInterval = 0.12
    private let pill = NSView()
    private let message = NSTextField(labelWithString: "読み込み中…")
    private let dots = (0..<3).map { _ in CALayer() }
    private let reduceMotion: () -> Bool
    private weak var web: WKWebView?
    private var timer: Timer?
    private var started: TimeInterval = 0
    private var committed: TimeInterval?
    private var finished: TimeInterval?
    private var generation = 0
    private var active = false
    private var checking = false
    private var checkedContent = false

    var isAnimating: Bool { dots.first?.animation(forKey: "pulse") != nil }

    init(reduceMotion: @escaping () -> Bool = { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }) {
        self.reduceMotion = reduceMotion
        super.init(frame: .zero)
        isHidden = true
        wantsLayer = true
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 14
        pill.layer?.borderWidth = 0.5
        addSubview(pill)
        message.font = .systemFont(ofSize: 11, weight: .medium)
        message.textColor = .secondaryLabelColor
        pill.addSubview(message)
        for dot in dots {
            dot.cornerRadius = 2
            pill.layer?.addSublayer(dot)
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateAnimation),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit {
        timer?.invalidate()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        let size = message.intrinsicContentSize
        let width = 51 + size.width
        let height: CGFloat = 28
        pill.frame = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2, width: width, height: height)
        message.frame = NSRect(x: 40, y: (height - size.height) / 2, width: size.width, height: size.height)
        for (index, dot) in dots.enumerated() {
            dot.frame = CGRect(x: 12 + 8 * index, y: 12, width: 4, height: 4)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    func begin(in web: WKWebView) {
        guard self.web !== web else { return }
        end()
        self.web = web
        started = ProcessInfo.processInfo.systemUptime
        updateTimer()
    }

    func didCommit() {
        guard web != nil, committed == nil else { return }
        committed = ProcessInfo.processInfo.systemUptime
        updateColors()
        tick()
    }

    func didFinish() {
        guard web != nil else { return }
        finished = ProcessInfo.processInfo.systemUptime
    }

    func end() {
        generation += 1
        web = nil
        committed = nil
        finished = nil
        checkedContent = false
        checking = false
        updateTimer()
    }

    func setActive(_ active: Bool) {
        guard self.active != active else { return }
        self.active = active
        updateTimer()
        if active { tick() }
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        guard active, web != nil else { setShown(false); return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tick() {
        guard active, let web else { updateTimer(); return }
        let now = ProcessInfo.processInfo.systemUptime
        if let committed {
            let deadline = min(committed + Self.committedLimit, (finished ?? .infinity) + Self.contentWait)
            if now >= deadline { end(); return }
            if !checking { checkContent(in: web) }
        }
        // Once a page commits, expose it immediately. The small, passive pill
        // can remain during startup even if the main navigation has finished.
        setShown(now - started >= Self.revealDelay && (committed == nil || checkedContent || !isHidden))
    }

    private func checkContent(in web: WKWebView) {
        checking = true
        let generation = generation
        web.evaluateJavaScript(Self.hasContent, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.generation == generation else { return }
            self.checking = false
            if (try? result.get()) as? Bool == true {
                self.end()
            } else {
                self.checkedContent = true
            }
        }
    }

    private func setShown(_ shown: Bool) {
        let hidden = !shown
        guard isHidden != hidden else { return }
        isHidden = hidden
        updateColors()
        updateAnimation()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.backgroundColor = committed == nil && !isHidden ? NSColor.windowBackgroundColor.cgColor : nil
            pill.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.94).cgColor
            pill.layer?.borderColor = NSColor.separatorColor.cgColor
            for dot in dots { dot.backgroundColor = NSColor.secondaryLabelColor.cgColor }
            CATransaction.commit()
        }
    }

    @objc private func updateAnimation() {
        let animate = !isHidden && !reduceMotion()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, dot) in dots.enumerated() {
            dot.removeAnimation(forKey: "pulse")
            dot.opacity = animate ? 0.35 : 0.7
            guard animate else { continue }
            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [0.35, 0.9, 0.35, 0.35]
            pulse.keyTimes = [0, 0.25, 0.55, 1]
            pulse.duration = 1.65
            pulse.repeatCount = .infinity
            pulse.beginTime = dot.convertTime(CACurrentMediaTime(), from: nil) + Double(index) * 0.17
            dot.add(pulse, forKey: "pulse")
        }
        CATransaction.commit()
    }

    // Only a boolean leaves the isolated content world. Use positive evidence,
    // then fall back to the native deadline for pages with no detectable content.
    private static let hasContent = """
        (() => {
            if (performance.getEntriesByName('first-contentful-paint').length) return true;
            if (!document.body) return false;
            const visible = (element, rect) =>
                element && element.checkVisibility?.({ opacityProperty: true, visibilityProperty: true }) !== false
                && rect.width > 0 && rect.height > 0 && rect.right > 0 && rect.bottom > 0
                && rect.left < innerWidth && rect.top < innerHeight;
            const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT);
            const range = document.createRange();
            for (let i = 0, node; i < 250 && (node = walker.nextNode()); i++) {
                if (node.nodeType === Node.TEXT_NODE && node.nodeValue.trim()) {
                    range.selectNodeContents(node);
                    if (visible(node.parentElement, range.getBoundingClientRect())) return true;
                }
                if (node instanceof Element && node.matches('svg, canvas, video, input, select, textarea, button, img')
                    && (!(node instanceof HTMLImageElement) || node.naturalWidth > 0)
                    && visible(node, node.getBoundingClientRect())) return true;
            }
            return false;
        })()
        """
}
