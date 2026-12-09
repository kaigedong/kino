import SwiftUI

/// Detail page for a person, scene, tag, or place collection. Keeps the header
/// inside the scroll container across loading, empty, and populated states so
/// the title never shifts when the photo list arrives.
struct CollectionDetailView: View {
    let title: String
    /// A quiet second line under the title: an item count, a place name, a
    /// person's photo count. Nil hides the line.
    let subtitle: String?
    /// Nil while the photos are still loading.
    let photos: [Photo]?
    let client: FnOSClient
    /// Called with the whole list and the index tapped, so the viewer can step
    /// across day boundaries.
    let onOpen: ([Photo], Int) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.sectionGap) {
                header

                if let photos {
                    if photos.isEmpty {
                        Text("这个分类下还没有照片。")
                            .font(Theme.body)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, Theme.gutter)
                    } else {
                        PhotoDayList(
                            photos: photos,
                            client: client,
                            emptyNote: "这个分类下还没有照片。",
                            onOpen: onOpen
                        )
                    }
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 160)
                        .accessibilityLabel(Text("正在加载照片"))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, Theme.sectionGap)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(Theme.display)
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(Theme.meta)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.top, Theme.sectionGap)
    }
}

#Preview {
    let client = FnOSClient(base: URL(string: "https://nas.local")!, cookie: "")
    let samplePhotos: [Photo] = [
        Photo(
            id: 1,
            photoUUID: nil,
            dateTime: "2026:03:18 16:40:12",
            photoDateTime: "2026:03:18 16:40:12",
            fileType: "JPG",
            category: "image",
            fileName: "DSC04120.JPG",
            fileSize: 4_820_000,
            filePath: nil,
            width: 4000,
            height: 2667,
            isRaw: false,
            isLive: nil,
            isCanPreview: 1,
            ownerName: nil,
            isCollect: 1,
            geo: nil,
            mediaDuration: nil,
            rotation: 0,
            additional: nil
        ),
        Photo(
            id: 2,
            photoUUID: nil,
            dateTime: "2026:03:18 17:05:44",
            photoDateTime: "2026:03:18 17:05:44",
            fileType: "ARW",
            category: "image",
            fileName: "DSC04128.ARW",
            fileSize: 24_100_000,
            filePath: nil,
            width: 2667,
            height: 4000,
            isRaw: true,
            isLive: nil,
            isCanPreview: 1,
            ownerName: nil,
            isCollect: 0,
            geo: nil,
            mediaDuration: nil,
            rotation: 0,
            additional: nil
        ),
        Photo(
            id: 3,
            photoUUID: nil,
            dateTime: "2026:03:12 10:15:00",
            photoDateTime: "2026:03:12 10:15:00",
            fileType: "MOV",
            category: "video",
            fileName: "CLIP0092.MOV",
            fileSize: 58_000_000,
            filePath: nil,
            width: 1920,
            height: 1080,
            isRaw: false,
            isLive: nil,
            isCanPreview: 1,
            ownerName: nil,
            isCollect: 0,
            geo: nil,
            mediaDuration: 14,
            rotation: 0,
            additional: nil
        ),
    ]

    CollectionDetailView(
        title: "海边",
        subtitle: "3 张照片 · 场景",
        photos: samplePhotos,
        client: client
    ) { _, _ in }
    .frame(width: 900, height: 600)
}
