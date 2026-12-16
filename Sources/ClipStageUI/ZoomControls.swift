import AppKit

// A logarithmic scale keeps the fit range usable for long screenshots.
@MainActor final class ZoomControls: NSStackView {
  weak var scroll: NSScrollView?
  let slider = NSSlider()
  lazy var percent = Button("100%") { [weak self] in self?.setScale(1) }
  private var observation: NSKeyValueObservation?

  init(_ scroll: NSScrollView) {
    self.scroll = scroll
    super.init(frame: .zero)
    orientation = .horizontal
    alignment = .centerY
    spacing = 4
    slider.minValue = log2(scroll.minMagnification)
    slider.maxValue = log2(scroll.maxMagnification)
    slider.isContinuous = true
    slider.target = self
    slider.action = #selector(slide)
    slider.widthAnchor.constraint(equalToConstant: 120).isActive = true
    slider.setAccessibilityLabel(L("图像缩放"))
    slider.toolTip = L("图像缩放")
    percent.languageKey = ""
    percent.widthAnchor.constraint(equalToConstant: 74).isActive = true
    percent.toolTip = L("恢复到 100%")
    percent.setAccessibilityLabel(L("恢复到 100%"))
    addArrangedSubview(tool("minus", "缩小") { [weak self] in self?.multiply(0.8) })
    addArrangedSubview(slider)
    addArrangedSubview(tool("plus", "放大") { [weak self] in self?.multiply(1.25) })
    addArrangedSubview(percent)
    NotificationCenter.default.addObserver(self, selector: #selector(sync), name: Language.changed, object: nil)
    observation = scroll.observe(\.magnification, options: [.initial, .new]) { [weak self] _, _ in
      MainActor.assumeIsolated { self?.sync() }
    }
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(sync),
      name: NSView.boundsDidChangeNotification, object: scroll.contentView)
  }
  required init?(coder: NSCoder) { nil }
  @objc func sync() {
    guard let scroll else { return }
    percent.toolTip = L("恢复到 100%")
    percent.setAccessibilityLabel(L("恢复到 100%"))
    slider.doubleValue = log2(scroll.magnification)
    percent.title = String(format: "%.0f%%", scroll.magnification * 100)
    slider.setAccessibilityValueDescription(percent.title)
  }
  @objc func slide() { setScale(exp2(slider.doubleValue)) }
  func multiply(_ factor: CGFloat) { if let scroll { setScale(scroll.magnification * factor) } }
  func setScale(_ scale: CGFloat) {
    guard let scroll else { return }
    scroll.magnification = min(scroll.maxMagnification, max(scroll.minMagnification, scale))
    sync()
  }
}
