import AppKit
import CIWatcherCore
import SwiftUI

extension RunGroup {
    var markColor: NSColor {
        isWorking ? NSColor(srgbRed: 245 / 255, green: 201 / 255, blue: 122 / 255, alpha: 1)
                  : NSColor(srgbRed: 95 / 255, green: 224 / 255, blue: 184 / 255, alpha: 1)
    }

    var outcomeSymbol: String {
        switch state {
        case .working: "clock"
        case .success: "checkmark"
        case .failed: "xmark"
        case .cancelled: "minus.circle"
        }
    }

    var triggerSymbol: String {
        if !pullNumbers.isEmpty { return "arrow.triangle.pull" }
        switch event {
        case "push": return "arrow.up"
        case "schedule": return "calendar"
        case "workflow_dispatch": return "play.circle"
        default: return "gearshape"
        }
    }
}

private struct CardContent: View {
    let group: RunGroup
    let now: Date

    private let text = Color(red: 225 / 255, green: 233 / 255, blue: 247 / 255)
    private let owner = Color(red: 86 / 255, green: 104 / 255, blue: 143 / 255)
    private let accent = Color(red: 125 / 255, green: 152 / 255, blue: 1)
    private let secondary = Color(red: 157 / 255, green: 176 / 255, blue: 211 / 255)
    private var state: Color { Color(nsColor: group.markColor) }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(group.owner).font(.system(size: 10, weight: .semibold)).foregroundStyle(owner)
                    Text(group.repo).font(.system(size: 15, weight: .bold)).foregroundStyle(text)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Image(systemName: group.outcomeSymbol)
                    Text(group.elapsed(at: now)).monospacedDigit()
                }
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(state)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(state.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .fixedSize()
            }
            LinearGradient(colors: [state.opacity(0.55), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: 1)
            row(symbol: "arrow.triangle.branch", title: group.branch)
            HStack(spacing: 7) {
                row(symbol: group.triggerSymbol, title: group.trigger)
                    .frame(maxWidth: 104, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                Spacer(minLength: 3)
                Text(group.workflowNames)
                    .font(.system(size: 11))
                    .foregroundStyle(secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        .lineLimit(1)
        .padding(EdgeInsets(top: 13, leading: 14, bottom: 14, trailing: 14))
        .frame(width: 232, alignment: .leading)
        .background(Color(red: 23 / 255, green: 34 / 255, blue: 63 / 255).opacity(0.7))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(accent.opacity(0.16), lineWidth: 1)
        }
    }

    private func row(symbol: String, title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 14)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(text)
        }
    }
}

@MainActor
final class HoverCard {
    private let panel: NSPanel
    private let blur: NSVisualEffectView
    private let container = NSView()
    private var content: NSHostingView<CardContent>?
    private let clock: any WatcherClock
    private var timer: Timer?
    private var animationID = 0
    private var targetFrame: CGRect?
    private var group: RunGroup?
    var shownID: RunGroup.Identity? { group?.identity }

    init(clock: any WatcherClock) {
        self.clock = clock
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.setAccessibilityElement(false)

        blur = NSVisualEffectView()
        blur.material = .hudWindow
        blur.appearance = NSAppearance(named: .darkAqua)
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.wantsLayer = true
        blur.layer?.cornerRadius = 16
        blur.layer?.masksToBounds = true
        blur.autoresizingMask = [.width, .height]
        container.addSubview(blur)
        panel.contentView = container
    }

    func show(_ group: RunGroup, under mark: NSView) {
        guard let window = mark.window else { return }
        let anchor = window.convertToScreen(mark.convert(mark.bounds, to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) })
                ?? window.screen ?? NSScreen.main else { return }
        let switched = shownID != group.identity
        self.group = group
        updateContent()
        guard let content else { return }
        let size = content.fittingSize
        content.frame = CGRect(origin: .zero, size: size)
        let target = CardPlacement.frame(size: size, anchor: anchor, display: screen.frame)
        if switched {
            targetFrame = target
            animationID += 1
            panel.alphaValue = 0
            panel.setFrame(target.offsetBy(dx: 0, dy: 4), display: false)
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { animation in
                animation.duration = 0.09
                panel.animator().alphaValue = 1
                panel.animator().setFrame(target, display: true)
            }
        } else if targetFrame != target {
            targetFrame = target
            panel.setFrame(target, display: true)
        }
        if group.isWorking, timer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateContent() }
            }
            self.timer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else if !group.isWorking {
            stopTimer()
        }
    }

    func hide(ifShowing id: RunGroup.Identity? = nil) {
        guard let group, id == nil || group.identity == id else { return }
        self.group = nil
        stopTimer()
        animationID += 1
        let current = animationID
        NSAnimationContext.runAnimationGroup { animation in
            animation.duration = 0.07
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.animationID == current else { return }
                self.panel.orderOut(nil)
            }
        }
    }

    private func updateContent() {
        guard let group else { return }
        let view = CardContent(group: group, now: clock.now)
        if let content {
            content.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            blur.addSubview(host)
            content = host
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
