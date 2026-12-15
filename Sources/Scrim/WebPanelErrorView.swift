import AppKit

final class WebPanelErrorView: NSView {
    let retryButton = NSButton(title: "再読み込み", target: nil, action: nil)
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    var retry: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        messageLabel.alignment = .center
        messageLabel.font = .systemFont(ofSize: 14)
        messageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        retryButton.bezelStyle = .rounded
        retryButton.target = self
        retryButton.action = #selector(retryPage)
        let stack = NSStackView(views: [messageLabel, retryButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -16)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(processTerminated: Bool, canRetry: Bool) {
        messageLabel.stringValue = processTerminated ? "Web ページの表示が停止しました" : "Web ページを読み込めませんでした"
        retryButton.isEnabled = canRetry
        isHidden = false
    }

    @objc private func retryPage() { retry?() }
}
