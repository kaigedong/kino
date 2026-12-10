import AppKit
import SwiftUI

/// 新建相册. A name is the only thing the person can decide here; which photos
/// land in it is already chosen by whoever opened the sheet. The view owns no
/// data, so the caller stays in control of both the empty and the non-empty
/// case through the trimmed name it hands back.
struct NewAlbumSheet: View {
    let photoCount: Int
    let onCreate: (String) -> Void
    let onCancel: () -> Void

    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("新建相册").font(Theme.title)
                Text(context).font(Theme.body).foregroundStyle(.secondary)
            }

            TextField("相册名称", text: $name)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .padding(.horizontal, 11).padding(.vertical, 9)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("相册名称")

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("取消")
                Button("创建", action: submit)
                    .buttonStyle(.glassProminent)
                    .disabled(trimmed.isEmpty)
                    .accessibilityLabel("创建相册")
            }
        }
        .padding(20)
        .frame(width: 420, alignment: .leading)
        .onAppear { focused = true }
    }

    private var trimmed: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var context: String {
        photoCount == 0
            ? "创建一个空相册，稍后再往里添加照片。"
            : "把选中的 \(photoCount) 张照片放进这个新相册。"
    }

    private func submit() {
        guard !trimmed.isEmpty else { return }
        onCreate(trimmed)
    }
}

/// 选择相册. A list of the albums the caller already has, so picking one is a
/// pure lookup with no round trip. Moving the selection is not a decision: the
/// arrows are for looking, and 加入 — or a double click — is for choosing, so a
/// key that only marks a row cannot close the sheet by accident.
struct AlbumPickerSheet: View {
    let albums: [Album]
    let photoCount: Int
    let onPick: (Album) -> Void
    let onCancel: () -> Void

    @State private var selection: Int?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                Text("选择相册").font(Theme.title)
                Text("把选中的 \(photoCount) 张照片添加到一个相册。")
                    .font(Theme.body).foregroundStyle(.secondary)
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)

            if albums.isEmpty {
                EmptyState(
                    symbol: "rectangle.stack",
                    title: "还没有相册",
                    detail: "先创建一个相册，再往里添加照片。"
                )
                .frame(minHeight: 200)
            } else {
                List(selection: $selection) {
                    ForEach(albums) { album in
                        row(album)
                            .tag(album.id)
                            // A double click is an answer, a single click is
                            // only the selection the arrows also move.
                            .simultaneousGesture(TapGesture(count: 2).onEnded { onPick(album) })
                    }
                }
                .listStyle(.inset)
                .frame(minHeight: 160, maxHeight: 360)
            }

            Divider().opacity(0.4)

            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("取消", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("取消")
                Button("加入") {
                    guard let chosen = picked else { return }
                    onPick(chosen)
                }
                .buttonStyle(.glassProminent)
                // Return is the third way to confirm: the keyboard can move the
                // selection without that movement choosing anything.
                .keyboardShortcut(.defaultAction)
                .disabled(picked == nil)
                .accessibilityLabel("加入所选相册")
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 420)
    }

    private var picked: Album? {
        guard let selection else { return nil }
        return albums.first { $0.id == selection }
    }

    private func row(_ album: Album) -> some View {
        HStack(spacing: 10) {
            // The sheet is a pure view with no client, so a poster cannot be
            // fetched: the server's poster URL is a signed, authenticated stream
            // request, not a public image. The slot is drawn the same way the
            // app's own `Thumbnail` does while it waits, so the row reads as a
            // poster even before the integrator threads an image source through.
            RoundedRectangle(cornerRadius: Theme.rTile, style: .continuous)
                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35))
                .frame(width: 44, height: 44)
                .overlay {
                    Image(systemName: "photo")
                        .font(.system(size: 18))
                        .foregroundStyle(.tertiary)
                }

            VStack(alignment: .leading, spacing: 2) {
                Text(album.name).font(Theme.body.weight(.medium)).lineLimit(1)
                Text("\(album.count) 项").font(Theme.micro).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(album.name)，\(album.count) 项")
        .accessibilityHint("添加到相册")
    }
}

#if DEBUG
/// Sample data so the previews show real-looking rows without a server.
fileprivate enum PreviewData {
    static let albums: [Album] = decode("""
    [
        {"albumId": 1, "albumName": "旅行", "photoCount": 42, "videoCount": 3},
        {"albumId": 2, "albumName": "家人", "photoCount": 128, "videoCount": 0},
        {"albumId": 3, "albumName": "2024 春节", "photoCount": 9, "videoCount": 1}
    ]
    """)

    private static func decode(_ json: String) -> [Album] {
        (try? JSONDecoder().decode([Album].self, from: Data(json.utf8))) ?? []
    }
}

fileprivate extension View {
    /// Previews render the sheet's contents without the real `.sheet` chrome, so
    /// this supplies the dark canvas and the material that presenter adds.
    func sheetPreview() -> some View {
        self
            .padding(24)
            .background(.regularMaterial, in: .rect(cornerRadius: Theme.rWindow))
            .preferredColorScheme(.dark)
            .padding(40)
    }
}

#Preview("新建相册（有照片）") {
    NewAlbumSheet(photoCount: 12) { _ in } onCancel: {}
        .sheetPreview()
}

#Preview("新建相册（空）") {
    NewAlbumSheet(photoCount: 0) { _ in } onCancel: {}
        .sheetPreview()
}

#Preview("选择相册") {
    AlbumPickerSheet(albums: PreviewData.albums, photoCount: 12) { _ in } onCancel: {}
        .sheetPreview()
}

#Preview("没有可选的相册") {
    AlbumPickerSheet(albums: [], photoCount: 12) { _ in } onCancel: {}
        .sheetPreview()
}
#endif
