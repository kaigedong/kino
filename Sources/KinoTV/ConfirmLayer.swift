import SwiftUI

/// A question that has to be answered before something goes away.
///
/// The viewer used to delete on the first press: one stray click on a remote and
/// a photograph was in the trash with nothing on screen to say so. The layer is
/// its own view rather than a system alert for two reasons — a system alert on
/// tvOS cannot be dismissed with the back button, and its focus can settle on the
/// destructive choice. Here 取消 is focused first, so a hurried press lands on the
/// safe answer, and back always cancels.
///
/// It knows nothing about photographs: the recycle bin needs the same question
/// for "清空回收站", so the wording is the caller's.
struct ConfirmLayer: View {

    struct Question: Equatable {
        let title: String
        let message: String
        /// The label on the button that goes through with it.
        let confirmLabel: String
        /// Shown on the confirming button when the action is a removal.
        let symbol: String?

        init(title: String, message: String, confirmLabel: String, symbol: String? = nil) {
            self.title = title
            self.message = message
            self.confirmLabel = confirmLabel
            self.symbol = symbol
        }
    }

    let question: Question
    let onConfirm: () -> Void
    let onCancel: () -> Void

    private enum Choice: Hashable {
        case cancel, confirm
    }

    @FocusState private var focus: Choice?

    var body: some View {
        ZStack {
            // Eats presses that land beside the card, so nothing underneath
            // reacts to a remote pointed at the wrong place.
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .onTapGesture(perform: onCancel)

            VStack(spacing: 30) {
                VStack(spacing: 12) {
                    Text(question.title)
                        .font(TVTheme.display)
                    Text(question.message)
                        .font(TVTheme.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                HStack(spacing: 26) {
                    choice(.cancel, title: "取消", symbol: nil, action: onCancel)
                    choice(.confirm, title: question.confirmLabel,
                           symbol: question.symbol, action: onConfirm)
                }
            }
            // Room for the focus platter: the card style draws it outside the
            // button's own frame, and it would spill over the glass edge.
            .padding(.horizontal, 56)
            .padding(.vertical, 44)
            .kinoGlass(TVTheme.rWindow)
        }
        .onAppear {
            // The safe answer owns the focus when the layer arrives.
            DispatchQueue.main.async { focus = .cancel }
        }
        .onExitCommand(perform: onCancel)
    }

    private func choice(_ which: Choice, title: String, symbol: String?,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 22, weight: .semibold))
                }
                Text(title).font(TVTheme.body.weight(.semibold))
            }
            .frame(width: 224, height: 72)
        }
        .buttonStyle(.card)
        .focused($focus, equals: which)
    }
}
