import SidelightCore
import SidelightMac
import SwiftUI

struct OnboardingView: View {
    @Bindable var model: AppModel
    @State var step = 0
    let finish: (_ runDemo: Bool) -> Void
    private let last = 3
    /// The phase whose colour the window shows.
    @State private var shown = Phase.idle
    @State private var touched = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                switch step {
                case 0: welcome
                case 1: brain
                case 2: permissions
                default: ready
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .transition(.opacity)
            .id(step)
            HStack {
                Button("Back") { go(-1) }.buttonStyle(PillButton()).opacity(step > 0 ? 1 : 0).disabled(step == 0)
                Spacer()
                HStack(spacing: 7) {
                    ForEach(0...last, id: \.self) { i in
                        Capsule().fill(.white.opacity(i == step ? 0.9 : 0.25)).frame(width: i == step ? 20 : 7, height: 7)
                    }
                }
                .accessibilityElement().accessibilityLabel("Step \(step + 1) of \(last + 1)")
                Spacer()
                if step < last {
                    Button("Continue") { go(1) }.buttonStyle(PillButton(prominent: true)).keyboardShortcut(.defaultAction)
                } else {
                    Button("Start using Sidelight") { finish(false) }.buttonStyle(PillButton(prominent: true)).keyboardShortcut(.defaultAction)
                }
            }.padding(.horizontal, 28).padding(.bottom, 24).padding(.top, 12)
        }
        .frame(width: 600, height: 560)
        .foregroundStyle(Theme.foam)
        .background {
            ZStack {
                Theme.night
                SideLight(color: Lamp.color(shown), mode: step == 0 && shown == .thinking ? .travelling : .full)
            }.ignoresSafeArea()
        }
        .environment(\.colorScheme, .dark)
        .tint(Lamp.green)
        .onAppear { model.refresh() }
        .task {
            // The light goes once through its three colours, then rests on green.
            guard step == 0, !reduceMotion else { return }
            for phase in [Phase.thinking, .acting(""), .idle] {
                try? await Task.sleep(for: .seconds(1.6))
                guard !Task.isCancelled, !touched else { return }
                shown = phase
            }
        }
    }

    private func go(_ by: Int) {
        touched = true
        withAnimation(reduceMotion ? nil : Theme.spring) { step += by; shown = .idle }
    }

    private func page(_ title: String, _ intro: String, @ViewBuilder _ body: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(Theme.font(30, .bold)).fixedSize(horizontal: false, vertical: true)
            Text(intro).font(Theme.font(16)).lineSpacing(3).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            body()
        }.padding(.horizontal, 40).padding(.top, 36)
    }

    private var welcome: some View {
        page("The light tells you who is in control", "Sidelight talks with you, points at things on your screen, and uses your mouse and keyboard when you agree.") {
            VStack(alignment: .leading, spacing: 6) {
                lamp(.idle, "Green: you have control", "It is waiting, speaking or paused.")
                lamp(.thinking, "Amber: it is thinking or asking", "It may be looking at a picture of your screen, which is listed in the record.")
                lamp(.acting(""), "Red: it is using your mouse or keyboard", "A red frame marks the display. Move the mouse or type, and it lets go. Esc stops it.")
            }.padding(.top, 18).padding(.horizontal, -14)
        }
    }

    /// Pointing at a row turns the window's light to that colour.
    private func lamp(_ phase: Phase, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Capsule().fill(Lamp.color(phase)).frame(width: 5, height: 38).shadow(color: Lamp.color(phase).opacity(0.8), radius: 6).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.font(16, .semibold))
                Text(text).font(Theme.font(14)).foregroundStyle(Theme.quiet).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.white.opacity(shown == phase ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 16))
        .animation(Theme.quick, value: shown)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { touched = true; shown = phase } else if shown == phase { shown = .idle }
        }
    }

    private var brain: some View {
        VStack(alignment: .leading, spacing: 0) {
            page("Choose a model", "It decides what to say and do. The free one needs no account. You can change this later.") { EmptyView() }.padding(.bottom, 10)
            Form { ModelSettings(model: model) }.formStyle(.grouped).scrollContentBackground(.hidden).padding(.horizontal, 20)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 0) {
            page("Allow what you want to use", "macOS asks you separately for each one. All are optional: typing to Sidelight and the demo need none.") { EmptyView() }.padding(.bottom, 10)
            Form { PermissionRows(model: model) }.formStyle(.grouped).scrollContentBackground(.hidden).padding(.horizontal, 20)
        }
    }

    private var ready: some View {
        page("Three shortcuts to remember", "They work in every app.") {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 20, verticalSpacing: 14) {
                shortcut(HotKeys.Action.talk.symbols, "Talk. Press it again to send, or pause and it sends by itself.")
                shortcut(HotKeys.Action.stop.symbols, "Stop everything at once. Saying “stop” works too while it listens.")
                shortcut(HotKeys.Action.pause.symbols, "Pause, then resume where it left off.")
            }.padding(.top, 8)
            VStack(alignment: .leading, spacing: 10) {
                Text("The demo takes about a minute. It works in a practice window and leaves the rest of your Mac alone.").foregroundStyle(Theme.quiet)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Run the demo") { finish(true) }.buttonStyle(PillButton())
            }.padding(.top, 16)
        }
    }

    private func shortcut(_ keys: String, _ text: String) -> some View {
        GridRow {
            Text(keys).font(Theme.font(17, .semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
            Text(text).font(Theme.font(15)).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
