import SwiftUI

// MARK: - 回收站

/// 回收站也是一个照片网格，只是比别的网格多一个动作：清空。
///
/// 「选中一格」以前问的是「恢复这张照片？」，确认就当场还原。于是全 App 只有这一屏
/// 的选中不是「打开」：照片被扔回一个你根本看不见的相册，屏幕上什么都没变，看起来
/// 就是按了没反应。现在选中进查看器（`ViewerRequest.trash`），回收站真正有的两个
/// 动作放在查看器的条上：还原、删除。
struct TrashTab: View {
    let client: FnOSClient
    let onOpen: (ViewerRequest) -> Void
    /// 提问开着的时候把标签栏一起关掉，理由同 `LibraryTabs.barBlocked`：只关自己
    /// 背后的内容不够，被关掉的那一行会把焦点甩给最近的标签栏分区。
    @Binding var barBlocked: Bool

    /// 查看器里的还原 / 彻底删除都走 `store.refresh()`（只抬 `generation`，不像
    /// `reload()` 那样把整个库打成 `.loading`，标签栏和焦点都不会掉），所以这一屏
    /// 只能靠这个计数知道「库变了」。不跟的话，还原掉的照片会一直留在网格里，点进
    /// 去是空的——它已经不在回收站了。
    @Environment(TimelineStore.self) private var store
    /// 关掉查看器时 `RootView` 按 `ViewerRequest.origin` 向它要「打开的那一格」，
    /// 请求里的名字必须和这里给网格起的名字一致，否则高亮没人认领。
    @Environment(FocusRelay.self) private var relay

    @State private var photos: [Photo] = []
    @State private var question: ConfirmLayer.Question?
    @State private var pendingAction: (() -> Void)?
    @State private var notice: String?
    /// 从按下「清空」一直到服务端把回收站真正排空。服务端是后台删，这一步要几秒：
    /// 屏幕必须说出来，否则一次真的按下了也像没按。
    @State private var clearing = false
    /// 只有 chip 自己还需要这颗焦点：网格格子的焦点归 `PhotoGrid`，这一屏不再有
    /// 第二套格子焦点。
    @FocusState private var clearFocused: Bool
    /// The trash chip is this screen's own top control; the grid below it and the
    /// chip's own up press both need its name.
    private static let chipKey = "nav:trash"
    private let anchors = FocusAnchors.shared
    /// 空回收站里那个「刷新」键的焦点。
    ///
    /// 空的时候必须有一个可聚焦的东西，理由和别的空列表一样：还原或清空最后
    /// 一张照片之后，网格连同它上面的高亮一起消失，焦点引擎会就近抓第一个能
    /// 聚焦的东西——那就是标签栏的第一个分区，于是"点还原"变成"跳回照片"（模拟器
    /// 实测）。空态里放一个真的能按的「刷新」，焦点就留在这块内容里。
    @FocusState private var emptyFocused: Bool
    /// 提问之前 chip 是不是有焦点。问题在的时候整个内容 `.disabled`，焦点引擎那一刻
    /// 就把高亮丢了，取消之后必须手动还回去——和查看器把焦点还给「删除」键同理。
    @State private var returnFocus = false
    /// 标签栏关闭的世代号，以及提问那次关闭的号。只让「最后一次关闭」的归还生效，
    /// 避免上一轮的迟到归还把这一轮的关闭提前放开。
    @State private var barBlockID = 0
    @State private var questionBarBlock = 0

    /// 网格在 `FocusRelay` 里的名字。`RootView` 关查看器时用
    /// `ViewerRequest.origin` 来要这一格，两处必须是同一个字符串。
    private static let group = "trash"

    private static let clearQuestion = ConfirmLayer.Question(
        title: "清空回收站？",
        message: "里面的照片会被彻底删除，无法恢复。",
        confirmLabel: "清空",
        symbol: "trash.slash"
    )

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    SectionHeader(title: "回收站",
                                  subtitle: photos.isEmpty ? nil : "\(photos.count) 项")
                        .padding(.top, 28)

                    // 「清空」放在哪儿已经错了两次。当标题右侧的 chip 时够不到：
                    // 右边缘的 chip 上面没有一行可以往下走，遥控器永远落不到它。
                    // 当网格最后一格时焦点路径是通的，但要划完全部照片才看得到——
                    // 几十项的回收站上等于没有。
                    //
                    // chip 行是紧贴标签栏下面的一整行焦点（「照片」tab 的快捷行就是
                    // 这一种）：从标签栏往下按就落在它上面，选中提问，而且永远不滚出
                    // 视野。它做得淡、问题默认焦点在「取消」，所以误按一下也不付代价。
                    // 模拟器遥控实测过：down →「清空回收站」聚焦，select →「取消」聚焦，
                    // Menu → 焦点回到 chip。
                    if !photos.isEmpty {
                        // 整行宽，不是贴着左边的一枚小 chip。原因不是好看，是够不到：
                        // 自绘标签栏的每一格都比内容窄、而且从左往右排开，"清空"
                        // 原本只有 180pt 宽贴在左边，焦点从那几格往下按，落点全在
                        // 它右边——引擎找不到候选，方向键等于没按（模拟器实测：回收站
                        // 只有一张照片时，down 连按三次，高亮一步都没动）。整行宽之后
                        // 无论焦点在标签栏哪一格，往下都落在它身上。
                        // Hosted so the grid below can name it: up out of the
                        // grid's first row lands on this chip.
                        FocusAnchor(key: Self.chipKey, size: nil, anchors: anchors) {
                            Button {
                                ask(Self.clearQuestion) { Task { await clearAll() } }
                            } label: {
                                HStack(spacing: 12) {
                                    Label("清空回收站", systemImage: "trash.slash")
                                    Spacer(minLength: 0)
                                }
                                .font(TVTheme.meta)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 22)
                                .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
                            }
                            .buttonStyle(.card)
                            .focused($clearFocused)
                        }
                        // Up out of the chip belongs to the tab it sits under,
                        // not to whichever tab the engine finds over this column.
                        .focusTopBand(anchors.currentTab, enabled: clearFocused)
                    }

                    if photos.isEmpty {
                        VStack(alignment: .leading, spacing: 20) {
                            Text("回收站是空的").font(TVTheme.body).foregroundStyle(.tertiary)
                            // 见 `emptyFocused`：空态也要有一个焦点落点，否则最后
                            // 一张被还原/清掉之后，焦点掉到标签栏、分区跟着换。
                            Button {
                                Task { await reload() }
                            } label: {
                                Label("刷新", systemImage: "arrow.clockwise")
                                    .font(TVTheme.meta)
                                    .padding(.horizontal, 6)
                                    .frame(minWidth: 132, minHeight: 52)
                            }
                            .buttonStyle(.card)
                            .focused($emptyFocused)
                            .focusTopBand(anchors.currentTab, enabled: emptyFocused)
                            .accessibilityLabel(Text("重新读取回收站"))
                        }
                        .padding(.top, 60)
                    } else {
                        // 用共享的 `PhotoGrid`，不再自己搭一份：这一屏因此拿到别的
                        // 网格都有的东西——同一套列数与尺寸算术（设置里的每行照片数）、
                        // 焦点照片渲染的沉浸背景、原图预热。最要紧的是它认
                        // `FocusRelay` 的 `.cell(group:index:)`：关掉查看器时 `RootView`
                        // 正是用它把高亮放回打开的那一格。
                        PhotoGrid(photos: photos, client: client, group: Self.group,
                                  navTarget: Self.chipKey) { list, index in
                            // 回收站是平铺的一条，没有相邻的一天可以走，所以不给
                            // `extend`：左右键走到头就是这张的最后一张。
                            onOpen(ViewerRequest(photos: list, index: index,
                                                 label: "回收站",
                                                 origin: Self.group,
                                                 trash: true))
                        }
                    }
                }
                .padding(.horizontal, TVTheme.gutter)
                .padding(.bottom, 60)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // 问题或进度在时，后面任何东西都不能接焦点。高亮要是留在网格格子上，
            // 遥控器的按键就被它吃掉，本来要答「清空」的那一下只会把同一个问题
            // 再问一遍——这正是「确认没反应」那个 bug。
            .disabled(question != nil || clearing)

            if let question {
                ConfirmLayer(question: question,
                             onConfirm: { confirmPending() },
                             onCancel: { cancelQuestion() })
            }

            if clearing {
                HStack(spacing: 14) {
                    ProgressView()
                    Text("正在清空…").font(TVTheme.meta)
                }
                .padding(.horizontal, 22).padding(.vertical, 13)
                .background(.black.opacity(0.6), in: .capsule)
            } else if let notice {
                Text(notice)
                    .font(TVTheme.meta)
                    .padding(.horizontal, 20).padding(.vertical, 11)
                    .background(.black.opacity(0.6), in: .capsule)
            }
        }
        // 两处都不能省：每个 tab 都是常驻挂载的（`tabPage` 只是把它变透明），首屏
        // 那一次加载只有 `.task` 会做；而写操作发生在查看器里（还原 / 彻底删除），
        // 回收站自己看不见，唯一留下的痕迹是 `store.generation` 变了。
        .task { await reload() }
        .onChange(of: store.generation) { _, _ in
            // 查看器里的还原/彻底删除之后就是这条路：库里变了，回收站要重取。
            //
            // 重取期间把标签栏关掉（`barBlocked`）。不关的话，"网格里最后一张
            // 凭空消失"会让焦点引擎就地抓第一个能聚焦的东西——它按视图层级从上
            // 往下找，第一个永远是标签栏的第一个分区，于是"按了还原"变成"跳回
            // 照片"（模拟器实测）。关掉之后空态的「刷新」才有机会接住焦点；焦点
            // 落好再把标签栏放开，一个人从空回收站往上按还是能回标签栏。
            let barBlock = blockBarTemporarily()
            Task {
                await reload()
                releaseBar(barBlock)
            }
        }
    }

    private func ask(_ q: ConfirmLayer.Question, action: @escaping () -> Void) {
        // 在问题弹起来之前记住：下一刻内容就被 disabled，焦点引擎随即丢掉高亮，
        // 所以这是最后一个还知道答案的时刻。
        returnFocus = clearFocused
        pendingAction = action
        // 这一次关闭由 `cancelQuestion` 归还；确认路径交给 action 自己再关一次并放开，
        // 否则清空那几秒标签栏会露出来。
        questionBarBlock = blockBarTemporarily()
        question = q
    }

    private func confirmPending() {
        let action = pendingAction
        dismissQuestion()
        action?()
    }

    /// 取消提问。标签栏归还在确认路径里不能做：`clearAll()` 紧接着会再关一次，
    /// 这里提前放开会让清空那几秒的标签栏露出来。
    private func cancelQuestion() {
        dismissQuestion()
        releaseBar(questionBarBlock)
    }

    /// 关标签栏的唯一入口，返回本次关闭的世代号，交给配对的 `releaseBar`。
    private func blockBarTemporarily() -> Int {
        barBlockID += 1
        barBlocked = true
        return barBlockID
    }

    /// 关标签栏的唯一出口。只归还自己那一次：上一轮的迟到归还不能把这一轮的关闭
    /// 放开。两轮异步是这条文件的老时序——这一轮内容还 `.disabled`，焦点归还本身
    /// 也排在下一轮，同一轮放开标签栏会把焦点甩回标签栏。
    private func releaseBar(_ id: Int) {
        DispatchQueue.main.async {
            DispatchQueue.main.async {
                guard id == barBlockID else { return }
                barBlocked = false
            }
        }
    }

    private func dismissQuestion() {
        let back = returnFocus
        returnFocus = false
        question = nil
        pendingAction = nil
        // 问题在时内容是 disabled 的，焦点不会自己回来；不还回去，高亮就在没有东西
        // 的地方，遥控器看起来是死的。赋值走 `DispatchQueue.main.async`：让刚被重新
        // 启用的子树在同一轮里接焦点会被焦点引擎丢掉，下一轮才落地。
        //
        // 确认了「清空」的情况下 chip 随后会消失，这次赋值找不到落脚点；那一种由
        // `restoreFocusAfterClear` 兜住。
        if back {
            DispatchQueue.main.async { clearFocused = true }
        }
    }

    private func reload() async {
        if let page = try? await client.recycleBin() { photos = page.list ?? [] }
        // 空了就把焦点放到「刷新」上。异步是这条规矩的老要求：子树在这一轮刚
        // 变过，同一轮里赋值会被焦点引擎丢掉。
        if photos.isEmpty {
            DispatchQueue.main.async { emptyFocused = true }
        }
    }

    /// 清空期间整个内容 `.disabled`，焦点在那一刻被焦点引擎丢掉；不还回去，遥控器
    /// 下一次方向键只会把页面滚一下，看起来像卡住。
    ///
    /// 没排空（服务端还在后台删）或者干脆失败时 chip 还在，焦点回 chip。真的清空了
    /// chip 和网格一起消失，这一屏就没有能聚焦的东西了 —— 于是照
    /// `PhotoListScreen.onAppear` 的做法向 `FocusRelay` 要网格第一格：请求先挂着，
    /// 等网格出现时由它认领，比在同一轮渲染里直接赋值可靠；按方向键时
    /// `RootView` 会作废没被认领的请求，所以它不会飘到别的屏上去。
    private func restoreFocusAfterClear() {
        guard !photos.isEmpty else {
            relay.focus(.cell(group: Self.group, index: 0))
            return
        }
        // 内容刚从 `.disabled` 里出来，同一轮赋值会被丢掉，下一轮才落地。
        DispatchQueue.main.async { clearFocused = true }
    }

    private func clearAll() async {
        clearing = true
        // 清空那几秒内容整块被关掉，标签栏也得跟着关：不然焦点会落到第一个分区，
        // 把「清空」变成"换了一屏"。
        let barBlock = blockBarTemporarily()
        notice = nil
        do {
            let drained = try await client.cleanTrash()
            await reload()
            // 任务可能还在服务端跑。照实说，不要一边显示「已清空」一边网格里还排着
            // 照片。
            show(drained ? "已清空" : "还在后台删除，稍后刷新看看")
        } catch {
            show("清空失败：\(Self.message(error))")
        }
        clearing = false
        restoreFocusAfterClear()
        // 成功、失败、服务端还在后台删，三种结局都从这一行归还；取消那条走
        // `cancelQuestion`。clearAll 是最后一个排队的，所以它排在焦点归还之后。
        releaseBar(barBlock)
    }

    private static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }

    private func show(_ text: String) {
        notice = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if notice == text { notice = nil }
        }
    }
}
