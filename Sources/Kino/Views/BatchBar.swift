import SwiftUI

/// The bar that floats over the content while photos are selected. It carries
/// only what makes sense for a set of photos, so the single-photo actions stay
/// in the viewer.
struct BatchActionBar: View {
    /// How many photos are selected.
    let count: Int
    /// True when every selected photo is already a favourite, so the bar can
    /// offer the inverse action instead of both.
    let allFavorited: Bool
    let onFavorite: () -> Void
    let onUnfavorite: () -> Void
    let onNewAlbum: () -> Void
    let onAddToAlbum: () -> Void
    let onTrash: () -> Void
    let onClear: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            Text("\(count) 张")
                .font(Theme.meta)
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .accessibilityLabel("已选择 \(count) 张")

            divider

            if allFavorited {
                actionButton("heart.fill", label: "取消收藏", action: onUnfavorite)
            } else {
                actionButton("heart", label: "收藏", action: onFavorite)
            }
            actionButton("rectangle.stack.badge.plus", label: "新建相册", action: onNewAlbum)
            actionButton("plus.rectangle.on.rectangle", label: "加入相册", action: onAddToAlbum)

            divider

            actionButton("trash", label: "移到回收站", role: .destructive, action: onTrash)

            divider

            actionButton("xmark", label: "取消选择", action: onClear)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .kinoGlassCapsule()
        .padding(.bottom, 18)
        // The bar is inserted under the parent's animation context, so the
        // transition carries its own spring. Reduce Motion keeps the fade and
        // drops the scale.
        .transition(
            reduceMotion
                ? .opacity.animation(nil)
                : .opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)).animation(Theme.spring)
        )
    }

    private var divider: some View {
        Divider().frame(height: 16).opacity(0.4)
    }

    /// Buttons share the viewer's hit size and glyph weight, and use the plain
    /// style so the capsule stays the only glass surface.
    private func actionButton(
        _ symbol: String,
        label: String,
        role: ButtonRole? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(role: role, action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 30, height: 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Destructive is the one place red appears. It is the system's
        // destructive role, the same as clearing the bin, not a new accent.
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        .help(label)
        .accessibilityLabel(Text(label))
    }
}

#Preview("Batch action bar") {
    ZStack(alignment: .bottom) {
        LinearGradient(
            colors: [.indigo, .orange],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        BatchActionBar(
            count: 12,
            allFavorited: false,
            onFavorite: {},
            onUnfavorite: {},
            onNewAlbum: {},
            onAddToAlbum: {},
            onTrash: {},
            onClear: {}
        )
    }
    .frame(width: 720, height: 240)
}
