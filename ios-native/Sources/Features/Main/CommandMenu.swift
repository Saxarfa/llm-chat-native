import SwiftUI

/// Всплывает над капсулой, оставляя нативному полю фокус и выделение.
struct CommandMenu: View {
    let commands: [SlashCommand]
    let choose: (SlashCommand) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(commands) { command in
                    Button {
                        Haptics.tap()
                        choose(command)
                    } label: {
                        HStack(spacing: 10) {
                            Text(command.id)
                                .font(.system(size: 15, weight: .medium, design: .monospaced))
                                .foregroundStyle(Theme.ink)
                                .layoutPriority(1)
                            Spacer(minLength: 0)
                            Text(command.label)
                                .font(.system(size: TextSize.note))
                                .foregroundStyle(Theme.muted)
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(RowPressStyle())
                    .accessibilityIdentifier("command." + command.name)
                }
            }
            .noScrollToTop()
        }
        .scrollDismissesKeyboard(.never)
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: 44 * CGFloat(min(4, commands.count)))
        .padding(.vertical, 5)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Radius.large, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Radius.large).strokeBorder(Theme.line).allowsHitTesting(false))
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
