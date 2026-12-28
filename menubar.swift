// The icon in the menu bar while `bzzt listen` runs, with a strength slider.

import AppKit

/// While the slider moves, `listen` buzzes as if this much bass were playing, until this time, so the new strength can
/// be felt in silence too. Full bass would reach the motor's limit too soon to tell the higher strengths apart.
nonisolated(unsafe) var previewUntil = 0.0
let previewBass: Float = 0.6

/// Set when Quit is chosen, so the copy started at login knows not to come straight back.
nonisolated(unsafe) var quitChosen = false

@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let label = NSTextField(labelWithString: "")
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let followItem = NSMenuItem(title: "Follow Speaker Volume", action: #selector(toggleFollow), keyEquivalent: "")
    private let pauseItem = NSMenuItem(title: "", action: #selector(togglePause), keyEquivalent: "")
    /// What --strength or --loud asked for. The slider can't change that.
    private let fixedStrength: Double?

    init(fixedStrength: Double?) {
        self.fixedStrength = fixedStrength
        super.init()

        slider.target = self
        slider.action = #selector(slide)
        slider.isEnabled = fixedStrength == nil
        slider.setAccessibilityLabel("Vibration strength")
        label.font = .menuFont(ofSize: 0)
        let stack = NSStackView(views: [label, slider])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 14, bottom: 6, right: 14)
        slider.widthAnchor.constraint(equalToConstant: 230).isActive = true
        stack.frame.size = NSSize(width: 258, height: stack.fittingSize.height)
        let strengthItem = NSMenuItem()
        strengthItem.view = stack

        followItem.target = fixedStrength == nil ? self : nil  // without a target it is greyed out
        pauseItem.target = self
        let quitItem = NSMenuItem(title: "Quit bzzt", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        let menu = NSMenu()
        menu.delegate = self
        menu.items = [strengthItem, followItem, .separator(), pauseItem, quitItem]
        item.menu = menu

        // `bzzt pause` and `bzzt strength` can change things from a Terminal window, and a timed pause ends by itself.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

    func menuNeedsUpdate(_ menu: NSMenu) { refresh() }

    private func refresh() {
        let strength = fixedStrength ?? Settings.strength ?? Style.quiet.strength
        if slider.doubleValue != strength { slider.doubleValue = strength }
        let note = fixedStrength != nil ? " (set when it started)" : Settings.strength == nil ? " (default)" : ""
        let now = fixedStrength == nil ? strength * Speakers.share() : strength
        label.stringValue = String(format: "Strength %.2f", strength) + note
            + (now == strength ? "" : String(format: ", now %.2f", now))
        followItem.state = Settings.followsVolume && fixedStrength == nil ? .on : .off

        let pause = Settings.pauseNotice
        pauseItem.title = pause == nil ? "Pause" : "Resume"
        let about = pause.map { "bzzt, \($0)" } ?? "bzzt"
        if item.button?.toolTip != about {
            let icon = NSImage(systemSymbolName: pause == nil ? "waveform" : "waveform.slash", accessibilityDescription: about)
            icon?.isTemplate = true
            item.button?.image = icon
            item.button?.toolTip = about
        }
    }

    @objc private func slide() {
        let strength = (slider.doubleValue * 100).rounded() / 100
        // The default is easy to land on again.
        Settings.strength = abs(strength - Style.quiet.strength) < 0.015 ? nil : strength
        previewUntil = nowMS() + 250
        refresh()
    }

    @objc private func toggleFollow() {
        Settings.followsVolume.toggle()
        previewUntil = nowMS() + 400
        refresh()
    }

    @objc private func togglePause() {
        Settings.pausedUntil = Settings.isPaused ? nil : .distantFuture
        refresh()
    }

    @objc private func quit() {
        quitChosen = true
        stopRequested = 1
    }
}

/// Shows the icon and runs `work` on a thread of its own, because the menu bar needs the main one. `work` has to end
/// the program.
@MainActor
func withMenuBar(fixedStrength: Double?, _ work: @escaping @Sendable () -> Never) -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)  // no Dock icon
    let menuBar = MenuBar(fixedStrength: fixedStrength)
    // macOS slows down apps with no window in sight, and the vibration would come late.
    let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                         reason: "Vibrating along with sound")
    let thread = Thread { work() }
    thread.qualityOfService = .userInteractive
    thread.start()
    withExtendedLifetime((menuBar, activity)) { app.run() }
    exit(0)
}
