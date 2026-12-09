import Foundation

/// 设置 → 轮播 → 具体对象: the one scene, person or album the slideshow shows.
///
/// The kind travels with the answer on purpose. A pick without one is a scene
/// name that could be handed to the album endpoint after a switch to 相册, and
/// the failure would read as "this album is empty" instead of "that pick is
/// stale". `AppSettings` clears a pick whose kind no longer matches the source,
/// and this file carries it so the clear can be made.
struct CarouselPick: Hashable, Identifiable {
    let kind: CarouselSourceKind
    /// What the endpoint keys on: the scene name (a scene has no id of its own,
    /// its name is the identity), the person id, the album id.
    let id: String
    /// What the row and the slide caption call it.
    let title: String
    /// What the list endpoint said the object holds. Display only: it is not
    /// stored, because the server's own number is the one worth showing and it
    /// can change between launches.
    var count: Int = 0

    /// The photographs this pick names, from the same client the library uses.
    ///
    /// One call per kind, because the server has one endpoint per object and no
    /// filter that would do the job: a scene is a keyword search, a person is a
    /// face list, an album is `album/baby/getList`. A failure is an empty pool —
    /// the slideshow has an empty state that says so, and a settings change is
    /// not worth stopping the room over.
    func photos(from client: FnOSClient) async -> [Photo] {
        switch kind {
        case .scene:
            return (try? await client.magicSearch(title))?.list ?? []
        case .person:
            guard let personId = Int(id) else { return [] }
            return (try? await client.personPhotos(personId: personId))?.list ?? []
        case .album:
            guard let albumId = Int(id) else { return [] }
            return (try? await client.albumPhotos(albumId: albumId))?.list ?? []
        case .all, .favorites, .videos, .live:
            return []
        }
    }

    // MARK: - What the second level offers

    /// Every object of `kind` the library holds, in the server's own order.
    ///
    /// Throws when the list itself cannot be read, so 设置 can offer 重试 instead
    /// of claiming the library has no albums. 相册 is the one kind that reads two
    /// endpoints: the wall in the 相册 tab is own albums plus the ones shared to
    /// me, and both are albums the slideshow can show (`album/baby/getList` takes
    /// a shared album id).
    static func options(for kind: CarouselSourceKind,
                        client: FnOSClient) async throws -> [CarouselPick] {
        switch kind {
        case .scene:
            let page = try await client.smartCategories("scene")
            return (page.list ?? []).map {
                CarouselPick(kind: .scene, id: $0.displayName, title: $0.displayName, count: $0.count)
            }
        case .person:
            let page = try await client.people()
            return (page.list ?? []).map {
                CarouselPick(kind: .person, id: "\($0.id)", title: $0.displayName, count: $0.count)
            }
        case .album:
            var albums = (try await client.albums()).list ?? []
            let own = Set(albums.map(\.albumId))
            // A share that failed to load leaves the own albums usable rather
            // than turning the whole list into 读取失败.
            let shared = (try? await client.grants())?.list ?? []
            albums += shared.filter { !own.contains($0.albumId) }
            return albums.map {
                CarouselPick(kind: .album, id: "\($0.albumId)", title: $0.name, count: $0.count)
            }
        case .all, .favorites, .videos, .live:
            return []
        }
    }

    // MARK: - Storage
    //
    // Three strings, the same shape the task asked for: an id, a title and the
    // kind. `UserDefaults` because that is where every other setting lives; a
    // pick is not a secret and does not need the keychain.

    private enum Key {
        static let kind = "settings.carouselPick.kind"
        static let id = "settings.carouselPick.id"
        static let title = "settings.carouselPick.title"
    }

    func store(in defaults: UserDefaults) {
        defaults.set(kind.rawValue, forKey: Key.kind)
        defaults.set(id, forKey: Key.id)
        defaults.set(title, forKey: Key.title)
    }

    static func erase(from defaults: UserDefaults) {
        defaults.removeObject(forKey: Key.kind)
        defaults.removeObject(forKey: Key.id)
        defaults.removeObject(forKey: Key.title)
    }

    /// What is on disk, or nil when there is nothing usable there.
    ///
    /// A half-written record (no id, or a kind this build no longer knows) reads
    /// as no pick rather than as a guess: the settings screen then asks for one.
    static func stored(in defaults: UserDefaults) -> CarouselPick? {
        guard let kind = defaults.string(forKey: Key.kind)
                .flatMap(CarouselSourceKind.init(rawValue:)),
              kind.needsPick,
              let id = defaults.string(forKey: Key.id), !id.isEmpty,
              let title = defaults.string(forKey: Key.title), !title.isEmpty
        else { return nil }
        return CarouselPick(kind: kind, id: id, title: title)
    }

    /// The pick in force for `kind`.
    ///
    /// `LibraryTabs` builds the slideshow from `settings.carouselSource` and has
    /// no pick to hand over, so the deck asks here. Reading the same defaults the
    /// settings screen writes keeps one owner of the store: the screen writes,
    /// this reads. A pick of another kind is not an answer — that is the stale
    /// value a 场景 → 人物 switch leaves behind — and a source that needs no pick
    /// never has one.
    static func inForce(for kind: CarouselSourceKind,
                        defaults: UserDefaults = .standard) -> CarouselPick? {
        guard kind.needsPick, let stored = stored(in: defaults), stored.kind == kind else {
            return nil
        }
        return stored
    }
}
