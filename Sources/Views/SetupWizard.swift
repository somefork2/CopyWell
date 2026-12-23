import AppKit
import SwiftUI

/// First-run setup: learnt by doing it once.
///
/// It used to be four pages to read. Now the person copies something, watches it
/// land in the history, opens the palette and pastes it back — which is the whole
/// app — and only then chooses how it looks. Every step can be left with
/// Continue: nobody is held here.
struct SetupWizard: View {
    let onFinish: () -> Void

    @Environment(AppSettings.self) private var settings
    @Environment(ClipboardStore.self) private var store
    @State private var step: Step
    @State private var goingForward = true
    @State private var theme = ThemeManager.shared
    @State private var openedAt = Date()

    // Practice.
    @State private var copyStepOpenedAt = Date()
    @State private var copiedSample: String?
    @State private var pickedClip = false
    @State private var pasted = ""
    @FocusState private var fieldFocused: Bool

    enum Step: Int, CaseIterable {
        case welcome, copy, paste, personalise

        /// Stable names for the events; the titles are translated.
        var name: String {
            switch self {
            case .welcome: return "welcome"
            case .copy: return "copy"
            case .paste: return "paste"
            case .personalise: return "personalise"
            }
        }
    }

    init(startingAt step: Step = .welcome, onFinish: @escaping () -> Void) {
        self.onFinish = onFinish
        _step = State(initialValue: step)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            ZStack {
                switch step {
                case .welcome: welcome
                case .copy: copyPractice
                case .paste: pastePractice
                case .personalise: personalise
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 30)
            .padding(.vertical, 22)
            // Each step slides in from the direction of travel, so moving back
            // feels like going back rather than like a different screen.
            .transition(.asymmetric(
                insertion: .slide(from: goingForward ? .trailing : .leading),
                removal: .slide(from: goingForward ? .leading : .trailing)
            ))
            .id(step)

            Divider()
            footer
        }
        .frame(width: 660, height: 600)
        .background(Theme.background)
        .clipped()
        .onAppear { entered(step) }
        .onDisappear { QuickPastePanel.shared.onPracticePick = nil }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack(spacing: 12) {
            Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                .resizable()
                .interpolation(.high)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.title3.weight(.semibold))
                Text(L("Step \(step.rawValue + 1) of \(Step.allCases.count)"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            progressDots
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var progressDots: some View {
        HStack(spacing: 5) {
            ForEach(Step.allCases, id: \.self) { item in
                Capsule()
                    .fill(item == step ? Theme.accent : Color.secondary.opacity(0.28))
                    .frame(width: item == step ? 18 : 6, height: 6)
            }
        }
        .animation(Motion.spring, value: step)
        .accessibilityHidden(true)
    }

    private var title: String {
        switch step {
        case .welcome: return L("Welcome to CopyWell")
        case .copy: return L("Copy something")
        case .paste: return L("Get it back")
        case .personalise: return L("Make it yours")
        }
    }

    private var footer: some View {
        HStack {
            if step != .personalise {
                Button(L("Skip setup")) {
                    Track.event("onboarding_skip", ["step": step.name, "n": step.rawValue])
                    finish(completed: false)
                }
                .buttonStyle(.hoverLink)
            }
            Spacer()
            if let previous = Step(rawValue: step.rawValue - 1) {
                Button(L("Back")) {
                    Track.event("onboarding_back", ["step": step.name])
                    move(to: previous)
                }
            }
            if let next = Step(rawValue: step.rawValue + 1) {
                Button(L("Continue")) { move(to: next) }
                    .keyboardShortcut(.defaultAction)
            } else {
                Button(L("Start using CopyWell")) { finish(completed: true) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
    }

    private func move(to newStep: Step) {
        goingForward = newStep.rawValue > step.rawValue
        withAnimation(Motion.spring) { step = newStep }
        entered(newStep)
    }

    private func entered(_ step: Step) {
        Track.event("onboarding_step", ["step": step.name, "n": step.rawValue])
        QuickPastePanel.shared.onPracticePick = nil
        switch step {
        case .copy:
            copyStepOpenedAt = Date()
        case .paste:
            QuickPastePanel.shared.onPracticePick = {
                Track.event("onboarding_pick")
                withAnimation(Motion.spring) { pickedClip = true }
                fieldFocused = true
            }
        default:
            break
        }
    }

    private func finish(completed: Bool) {
        if completed {
            Track.event("onboarding_done", ["seconds": Int(Date().timeIntervalSince(openedAt))])
        }
        settings.hasCompletedOnboarding = true
        onFinish()
    }

    // MARK: - Welcome

    /// The picture says what the app is; one sentence says what it is for. The
    /// language is here too, so everything after it reads in the right one.
    private var welcome: some View {
        VStack(spacing: 20) {
            ClipFan()
                .padding(.top, 14)

            Text(L("CopyWell keeps what you copy, so you can get it back later."))
                .font(.title2.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6) {
                Label(L("Everything stays on this Mac."), systemImage: "lock")
                    .foregroundStyle(.primary)
                Text(L("Copies marked secret by 1Password, Bitwarden or Keychain are never recorded."))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.callout)

            Spacer(minLength: 0)

            LanguagePicker()
                .fixedSize()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Copy

    private struct Sample: Identifiable {
        let id: String
        let symbol: String
        let text: String
        var tint: Color?
    }

    private var samples: [Sample] {
        [
            Sample(id: "text", symbol: "text.quote", text: L("Welcome to CopyWell")),
            Sample(id: "link", symbol: "link", text: "https://www.apple.com"),
            Sample(id: "color", symbol: "paintpalette", text: "#2F9E8F", tint: Color(hex: "2F9E8F")),
        ]
    }

    /// The clip just copied, by a click here or by ⌘C anywhere else.
    private var fresh: ClipboardItem? {
        store.items.first { $0.createdAt >= copyStepOpenedAt }
    }

    private var copyPractice: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(L("Click a card to copy it, or press ⌘C on anything."))
                .font(.title3)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 12) {
                ForEach(samples) { sample in
                    Button { copy(sample) } label: { sampleCard(sample) }
                        .buttonStyle(.hoverLift(scale: 1.04))
                        .accessibilityLabel(L("Copy") + ", " + sample.text)
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text(L("History"))
                    .font(.headline)
                VStack(spacing: 0) {
                    if fresh == nil {
                        Text(L("Copy something and it will appear here."))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 150)
                            .transition(.opacity)
                    } else {
                        ForEach(store.items.filter { $0.createdAt >= copyStepOpenedAt }.prefix(3)) { item in
                            historyRow(item)
                                .transition(.slide(from: .top))
                        }
                        Spacer(minLength: 0)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, minHeight: 176, maxHeight: 176, alignment: .top)
                .background(Theme.secondaryBackground.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .clipped()
            }
            .animation(Motion.spring, value: store.items.first?.createdAt)

            if fresh != nil {
                done(L("There it is. Everything you copy lands here by itself."))
            }
            Spacer(minLength: 0)
        }
        .animation(Motion.spring, value: fresh?.id)
    }

    private func sampleCard(_ sample: Sample) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let isCopied = copiedSample == sample.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: isCopied ? "checkmark.circle.fill" : sample.symbol)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(sample.tint ?? Theme.accent)
                    .font(.title3)
                Spacer()
                Image(systemName: "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            Text(sample.text)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.elevated, in: shape)
        .overlay(shape.strokeBorder(isCopied ? Theme.accent : Theme.separator, lineWidth: isCopied ? 1.5 : 0.5))
        .contentShape(shape)
    }

    private func historyRow(_ item: ClipboardItem) -> some View {
        HStack(spacing: 10) {
            ClipBadge(item: item, size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.previewText).lineLimit(1).truncationMode(.middle)
                Text(item.type.displayName).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8)
        .frame(height: 52)
    }

    private func copy(_ sample: Sample) {
        Track.event("onboarding_copy", ["sample": sample.id])
        withAnimation(Motion.quick) { copiedSample = sample.id }
        PasteService.write(.text(sample.text))
        // Straight into the history as well: the monitor skips what CopyWell
        // itself writes, and the answer to a click should not wait for a timer.
        Task {
            guard let clip = await ClipboardMonitor.makeClip(
                text: sample.text, sourceApp: "CopyWell", sourceBundleID: Bundle.main.bundleIdentifier
            ) else { return }
            store.insert(clip)
        }
    }

    // MARK: - Paste

    private var shortcut: String { GlobalShortcutsManager.shared.shortcut(for: .quickPaste).displayString }
    private var hasPasted: Bool { !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private var pastePractice: some View {
        VStack(spacing: 22) {
            Text(L("Press \(shortcut) and pick a clip."))
                .font(.title3)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Button { QuickPastePanel.shared.toggle() } label: { KeyRow(keys: shortcut.map(String.init), isDone: pickedClip) }
                .buttonStyle(.hoverLift(scale: 1.04))
                .help(L("Open Palette"))
                .accessibilityLabel(L("Open Palette"))

            Image(systemName: "arrow.down")
                .font(.title3)
                .foregroundStyle(pickedClip ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))

            TextField(L("Paste it here with ⌘V"), text: $pasted, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.title3)
                .lineLimit(1...3)
                .focused($fieldFocused)
                .padding(14)
                .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(hasPasted || pickedClip ? Theme.accent : Theme.separator, lineWidth: pickedClip ? 1.5 : 1)
                )
                .frame(maxWidth: 440)
                .onChange(of: hasPasted) { _, now in
                    if now { Track.event("onboarding_paste") }
                }

            if hasPasted {
                done(L("That is all there is to it."))
            }

            Spacer(minLength: 0)

            Label(L("The menu bar icon shows recent clips."), systemImage: "menubar.arrow.up.rectangle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .animation(Motion.spring, value: hasPasted)
    }

    /// The shortcut as keys to press, pressing themselves until it is done.
    private struct KeyRow: View {
        let keys: [String]
        let isDone: Bool

        @State private var down = false

        var body: some View {
            HStack(spacing: 10) {
                ForEach(Array(keys.enumerated()), id: \.offset) { index, key in
                    let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
                    Text(verbatim: key)
                        .font(.system(size: 28, weight: .medium, design: .rounded))
                        .frame(minWidth: 40)
                        .padding(.horizontal, 10)
                        .frame(height: 60)
                        .background(Theme.elevated, in: shape)
                        .overlay(shape.strokeBorder(down ? Theme.accent.opacity(0.8) : Theme.separator, lineWidth: 1))
                        .shadow(color: .black.opacity(down ? 0.05 : 0.2), radius: down ? 1 : 5, y: down ? 0 : 3)
                        .offset(y: down ? 3 : 0)
                        .animation(.spring(response: 0.25, dampingFraction: 0.7).delay(Double(index) * 0.07), value: down)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
            .task(id: isDone) {
                down = false
                guard !isDone, !Motion.isReduced else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    down = true
                    try? await Task.sleep(for: .seconds(0.45))
                    down = false
                }
            }
        }
    }

    // MARK: - Personalise

    private var personalise: some View {
        @Bindable var settings = settings

        return VStack(alignment: .leading, spacing: 18) {
            // Chosen by looking: the whole app changes with each click.
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                ForEach(AppTheme.allCases) { option in
                    ThemeSwatch(theme: option, isSelected: theme.currentTheme == option) {
                        Track.event("theme_change", ["source": "onboarding", "theme": option.rawValue])
                        withAnimation(Motion.quick) { theme.currentTheme = option }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Toggle(L("Start CopyWell at login"), isOn: $settings.launchAtLogin)
                Text(L("CopyWell only records while it is running. More themes, accent colours and text size are in Settings."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Toggle(L("Play a sound when something is copied"), isOn: $settings.soundsEnabled)

            Spacer(minLength: 0)
        }
    }

    private func done(_ text: String) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
                .symbolEffect(.bounce, options: .nonRepeating, value: text)
        }
        .font(.callout.weight(.medium))
        .transition(.pop)
    }
}
