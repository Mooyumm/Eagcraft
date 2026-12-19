import AppKit
import SwiftUI

/// Native buttons keep right-click targeting independent of photo preview gestures.
private struct PhotoPaletteColorButton: NSViewRepresentable {
    let color: PairingColor
    let selected: Bool
    let select: () -> Void
    let copy: () -> Void
    let setBase: () -> Void

    func makeNSView(context: Context) -> PaletteColorButton { PaletteColorButton() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PaletteColorButton, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 28, height: proposal.height ?? 30)
    }

    func updateNSView(_ button: PaletteColorButton, context: Context) {
        button.swatchColor = NSColor(srgbRed: Double(color.red) / 255,
            green: Double(color.green) / 255, blue: Double(color.blue) / 255, alpha: 1)
        button.swatchSelected = selected
        button.selectColor = select; button.copyColor = copy; button.useAsBase = setBase
        button.toolTip = "\(color.hex) · 右键复制颜色或设为主色"
        button.setAccessibilityLabel("照片色卡 \(color.hex)")
        button.setAccessibilityValue(selected ? "已选中" : "未选中")
        button.needsDisplay = true
    }
}

private final class PaletteColorButton: NSButton {
    var swatchColor = NSColor.clear
    var swatchSelected = false
    var selectColor: () -> Void = {}
    var copyColor: () -> Void = {}
    var useAsBase: () -> Void = {}

    init() {
        super.init(frame: .zero)
        title = ""; isBordered = false
        setButtonType(.momentaryChange)
        target = self; action = #selector(selectSwatch)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
        swatchColor.setFill(); shape.fill()
        NSColor.white.withAlphaComponent(0.2).setStroke(); shape.lineWidth = 1; shape.stroke()
        if swatchSelected {
            NSColor.black.withAlphaComponent(0.85).setStroke(); shape.lineWidth = 4; shape.stroke()
            NSColor.white.setStroke(); shape.lineWidth = 2; shape.stroke()
        }
    }

    @objc private func selectSwatch() { selectColor() }
    @objc private func copySwatch() { copyColor() }
    @objc private func setMainColor() { useAsBase() }

    override func rightMouseDown(with event: NSEvent) {
        selectColor()
        let menu = NSMenu()
        let copy = NSMenuItem(title: "复制颜色", action: #selector(copySwatch), keyEquivalent: "")
        copy.target = self
        let main = NSMenuItem(title: "设为主色", action: #selector(setMainColor), keyEquivalent: "")
        main.target = self
        menu.addItem(copy); menu.addItem(main)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

/// Observe clicks without consuming them, including clicks on the toolbar and other controls.
private struct PhotoColorDismissMonitor: NSViewRepresentable {
    let dismiss: () -> Void
    func makeNSView(context: Context) -> MonitorView { MonitorView() }
    func updateNSView(_ view: MonitorView, context: Context) { view.dismiss = dismiss }
    static func dismantleNSView(_ view: MonitorView, coordinator: ()) { view.stop() }

    final class MonitorView: NSView {
        var dismiss: () -> Void = {}
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                let eventWindowID = event.window.map(ObjectIdentifier.init)
                let location = event.locationInWindow
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, eventWindowID == ObjectIdentifier(window),
                          let content = window.contentView else { return }
                    var target = content.hitTest(content.convert(location, from: nil))
                    while let view = target {
                        if view is PaletteColorButton { return }
                        target = view.superview
                    }
                    self.dismiss()
                }
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

extension PairingColor {
    var displayColor: Color {
        Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}

struct ColorRecommendationsView: View {
    @ObservedObject var store: LibraryStore
    @AppStorage("EagleReplica.pairing.baseHex") private var baseHex = "#C44738"
    @State private var hexDraft = ""
    @State private var inputError = false
    @State private var result = ColorRecommendationResult()
    @State private var selectedColorID: String?
    @State private var category = "全部"
    @State private var isRanking = true
    @State private var previewID: UUID?
    @State private var previewPhotos: [LibraryItem] = []
    @State private var isPreviewing = false
    @State private var backfillTask: Task<Void, Never>?
    @State private var backfillProgress: String?
    @State private var backfillMessage: String?
    @State private var copied = false
    @State private var selectedPhotoColor: PhotoColorSelection?
    @State private var copiedPhotoColor: PhotoColorSelection?

    private struct PhotoColorSelection: Equatable {
        let photoID: UUID
        let color: PairingColor
    }

    private var base: PairingColor { PairingColor(hex: baseHex) ?? PairingColor([196, 71, 56])! }
    private var records: [ColorPaletteRecord] {
        store.items.filter { !$0.isTrashed }.map { ColorPaletteRecord(id: $0.id, palette: $0.palette ?? []) }
    }
    private var missingCount: Int { records.filter { $0.palette.isEmpty }.count }
    private var recommendations: [ColorRecommendation] {
        result.recommendations.filter {
            category == "全部" || (category == "中性色" ? $0.color.isNeutral : !$0.color.isNeutral)
        }.sorted {
            let a = rating($0).total, b = rating($1).total
            if a != b { return a > b }
            return $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score
        }
    }
    private func rating(_ recommendation: ColorRecommendation) -> ColorRecommendationRating {
        result.rating(for: recommendation, base: base, feedback: store.colorPairFeedback)
    }
    private var selected: ColorRecommendation? {
        recommendations.first { $0.id == selectedColorID } ?? recommendations.first
    }
    private struct Request: Hashable {
        let base: PairingColor
        let records: [ColorPaletteRecord]
        let library: URL
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                colorPicker
                if missingCount > 0 || backfillProgress != nil || backfillMessage != nil { indexingStatus }
                if isRanking {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在寻找照片中的搭配…").foregroundStyle(Color.eagleSecondary)
                    }.frame(maxWidth: .infinity, minHeight: 180)
                } else if result.indexedPhotoCount == 0 {
                    emptyState("还没有可用的照片配色", detail: "导入照片，或补全现有照片的颜色后，即可从这里寻找搭配。")
                } else {
                    recommendationPicker
                    if let selected { photoSection(selected) }
                    else {
                        emptyState("暂时没有这种搭配", detail: result.matchedPhotoCount == 0
                            ? "库里还没有提取到接近这个主色的照片。试试上方的库内颜色，或调整主色。"
                            : "当前照片中没有找到符合条件的第二种颜色。试试其他颜色或切回全部搭配。")
                    }
                }
            }
            .padding(28)
            .frame(maxWidth: 1400, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(Color.eaglePrimary)
        .background(Color.eagleMain)
        .background(PhotoColorDismissMonitor { clearPhotoColor() })
        .task(id: Request(base: base, records: records, library: store.libraryURL)) {
            isRanking = true
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let snapshot = records, anchor = base
            let work = Task.detached(priority: .userInitiated) {
                ColorRecommendationEngine.recommend(base: anchor, records: snapshot)
            }
            let computed = await withTaskCancellationHandler {
                await work.value
            } onCancel: { work.cancel() }
            guard !Task.isCancelled else { return }
            result = computed
            isRanking = false
        }
        .onAppear { hexDraft = base.hex }
        .onChange(of: baseHex) { _, _ in
            hexDraft = base.hex; inputError = false; copied = false; selectedColorID = nil
            clearPhotoColor()
        }
        .onChange(of: selectedColorID) { _, _ in copied = false; clearPhotoColor() }
        .onChange(of: category) { _, _ in copied = false; selectedColorID = nil; clearPhotoColor() }
        .onChange(of: store.libraryURL) { _, _ in
            backfillTask?.cancel(); backfillTask = nil
            backfillProgress = nil; backfillMessage = nil
            selectedColorID = nil; previewID = nil; isPreviewing = false
            clearPhotoColor()
        }
        .onDisappear { backfillTask?.cancel(); clearPhotoColor() }
        .sheet(isPresented: $isPreviewing) {
            EaglePreviewWorkspace(store: store, itemID: $previewID, items: previewPhotos,
                closeAction: { isPreviewing = false }, selectionAction: { _ in })
                .frame(minWidth: 780, idealWidth: 1000, minHeight: 560, idealHeight: 720)
                .preferredColorScheme(.dark)
        }
    }

    private var colorPicker: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("从一个颜色，找到下一种搭配").font(.system(size: 24, weight: .semibold))
                Text("选一个主色，看看你的照片曾经怎样使用它。")
                    .font(.system(size: 13)).foregroundStyle(Color.eagleSecondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 28) { baseControls; libraryColors }
                VStack(alignment: .leading, spacing: 20) { baseControls; libraryColors }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.eagleField, in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var baseControls: some View {
        HStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 8).fill(base.displayColor)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.15)))
                .frame(width: 72, height: 72)
                .accessibilityLabel("主色 \(base.hex)")
            VStack(alignment: .leading, spacing: 8) {
                ColorPicker("选择主色", selection: Binding(get: { base.displayColor }, set: { color in
                    guard let rgb = NSColor(color).usingColorSpace(.sRGB),
                          let value = PairingColor([Int((rgb.redComponent * 255).rounded()),
                            Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded())]) else { return }
                    baseHex = value.hex
                }), supportsOpacity: false)
                .font(.system(size: 12, weight: .medium))
                HStack(spacing: 8) {
                    TextField("#RRGGBB", text: $hexDraft)
                        .font(.system(size: 12, design: .monospaced)).textFieldStyle(.plain)
                        .frame(width: 88).onSubmit(applyHex)
                        .accessibilityLabel("主色色值")
                    Button("应用", action: applyHex).buttonStyle(.bordered).controlSize(.small)
                }
                if inputError {
                    Text("请输入 6 位十六进制色值").font(.system(size: 10)).foregroundStyle(.orange)
                }
            }.frame(width: 168, alignment: .leading)
        }
    }

    private var libraryColors: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("也可以从库里的颜色开始").font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 7), count: 5), alignment: .leading, spacing: 7) {
                ForEach(result.suggestedColors) { color in
                    Button { baseHex = color.hex } label: {
                        RoundedRectangle(cornerRadius: 5).fill(color.displayColor)
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(
                                base == color ? Color.white : Color.white.opacity(0.18), lineWidth: base == color ? 2 : 1))
                            .frame(width: 28, height: 23)
                    }
                    .buttonStyle(.plain).help("选择 \(color.hex)").accessibilityLabel("选择库内颜色 \(color.hex)")
                }
            }.frame(width: 168, alignment: .leading)
        }
    }

    private var indexingStatus: some View {
        HStack(spacing: 10) {
            if let backfillProgress {
                ProgressView().controlSize(.small)
                Text(backfillProgress)
                Spacer()
                Button("停止") { backfillTask?.cancel() }
            } else {
                Image(systemName: "paintpalette")
                Text(backfillMessage ?? "有 \(missingCount) 张照片尚未提取颜色")
                Spacer()
                if missingCount > 0 { Button("补全颜色", action: backfill) }
            }
        }
        .font(.system(size: 12)).foregroundStyle(Color.eagleSecondary)
        .buttonStyle(.bordered).controlSize(.small)
    }

    private var recommendationPicker: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack { recommendationHeading; Spacer(); categoryPicker }
                VStack(alignment: .leading, spacing: 12) { recommendationHeading; categoryPicker }
            }
            if !recommendations.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 10) {
                        ForEach(recommendations.prefix(16)) { recommendation in
                            VStack(alignment: .leading, spacing: 8) {
                            Button { selectedColorID = recommendation.id } label: {
                                VStack(alignment: .leading, spacing: 9) {
                                    HStack(spacing: 0) {
                                        base.displayColor.frame(width: 42)
                                        recommendation.color.displayColor
                                    }
                                    .frame(height: 64).clipShape(RoundedRectangle(cornerRadius: 5))
                                    HStack {
                                        Text(recommendation.color.hex).font(.system(size: 12, weight: .medium, design: .monospaced))
                                        Spacer(minLength: 0)
                                        if selected?.id == recommendation.id {
                                            Image(systemName: "checkmark.circle.fill").font(.system(size: 12))
                                        }
                                    }
                                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                                        Text("推荐分").font(.system(size: 10)).foregroundStyle(Color.eagleSecondary)
                                        Text("\(rating(recommendation).total)")
                                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                                        Text("/ 100").font(.system(size: 10)).foregroundStyle(Color.eagleSecondary)
                                    }
                                    .help(rating(recommendation).explanation)
                                    Text("\(recommendation.evidence.count) 张照片")
                                        .font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("搭配 \(recommendation.color.hex)，推荐分 \(rating(recommendation).total)，\(recommendation.evidence.count) 张照片")
                            feedbackControls(recommendation)
                            }
                                .padding(10).frame(width: 148)
                                .background(selected?.id == recommendation.id ? Color.eagleSelection : Color.eagleField,
                                    in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(
                                    selected?.id == recommendation.id ? Color.white.opacity(0.6) : Color.eagleLine,
                                    lineWidth: selected?.id == recommendation.id ? 1.5 : 1))
                        }
                    }.padding(2)
                }
            }
        }
    }

    private func feedbackControls(_ recommendation: ColorRecommendation) -> some View {
        let feedback = store.colorPairFeedback.first { $0.id == ColorPairFeedback.key(base, recommendation.color) }
        return HStack(spacing: 5) {
            feedbackButton("点赞", icon: "hand.thumbsup", active: feedback?.preference.vote == 1,
                tint: .accentColor, action: .like, recommendation: recommendation)
            feedbackButton("点踩", icon: "hand.thumbsdown", active: feedback?.preference.vote == -1,
                tint: .orange, action: .dislike, recommendation: recommendation)
            feedbackButton("喜欢", icon: "heart", active: feedback?.preference.favorite == true,
                tint: .pink, action: .favorite, recommendation: recommendation)
        }
    }

    private func feedbackButton(_ title: String, icon: String, active: Bool, tint: Color,
                                action: ColorFeedbackAction, recommendation: ColorRecommendation) -> some View {
        Button {
            // Keep the photo group stable while votes reorder the recommendation cards.
            selectedColorID = selected?.id
            store.toggleColorFeedback(base: base, companion: recommendation.color, action: action)
        } label: {
            Image(systemName: active ? icon + ".fill" : icon)
                .font(.system(size: 12))
                .foregroundStyle(active ? tint : Color.eagleSecondary)
                .frame(maxWidth: .infinity).frame(height: 26)
                .background(active ? tint.opacity(0.14) : Color.eagleMain.opacity(0.5),
                            in: RoundedRectangle(cornerRadius: 4))
        }
        .buttonStyle(.plain)
        .help(active ? "取消\(title)" : title)
        .accessibilityLabel("\(active ? "取消" : "")\(title) \(recommendation.color.hex)")
    }

    private var recommendationHeading: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("可以搭配这些颜色").font(.system(size: 17, weight: .semibold))
            Text("\(result.matchedPhotoCount) 张照片含相近主色 · 按共同出现与色彩占比推荐")
                .font(.system(size: 11)).foregroundStyle(Color.eagleSecondary)
        }
    }

    private var categoryPicker: some View {
        Picker("搭配类型", selection: $category) {
            Text("全部").tag("全部")
            Text("彩色").tag("彩色")
            Text("中性色").tag("中性色")
        }.pickerStyle(.segmented).labelsHidden().frame(width: 200)
    }

    private func photoSection(_ recommendation: ColorRecommendation) -> some View {
        let items = Dictionary(uniqueKeysWithValues: store.items.filter { !$0.isTrashed }.map { ($0.id, $0) })
        return VStack(alignment: .leading, spacing: 16) {
            Divider().overlay(Color.eagleLine)
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 4).fill(base.displayColor)
                    RoundedRectangle(cornerRadius: 4).fill(recommendation.color.displayColor)
                }.frame(width: 62, height: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text("照片里的搭配").font(.system(size: 17, weight: .semibold))
                    Text("\(base.hex) + \(recommendation.color.hex) · 相近色匹配")
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(Color.eagleSecondary)
                }
                Spacer(minLength: 0)
                Button(copied ? "已复制" : "复制配色", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(base.hex) / \(recommendation.color.hex)", forType: .string)
                    copied = true
                }.buttonStyle(.bordered).controlSize(.small)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180, maximum: 300), spacing: 16)], alignment: .leading, spacing: 20) {
                ForEach(recommendation.evidence) { evidence in
                    if let item = items[evidence.id] {
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                clearPhotoColor()
                                previewPhotos = recommendation.evidence.compactMap { items[$0.id] }
                                previewID = item.id
                                isPreviewing = true
                            } label: {
                                AssetImage(store: store, item: item, thumbnail: true, contentMode: .fit)
                                    .frame(height: 210).frame(maxWidth: .infinity)
                                    .background(Color.eagleField).clipShape(RoundedRectangle(cornerRadius: 6))
                            }
                            .buttonStyle(.plain).help("预览 \(item.name)")
                            .accessibilityLabel("预览 \(item.name)")
                            Text(item.name).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            photoPalette(item)
                        }
                    }
                }
            }
        }
    }

    private func photoPalette(_ item: LibraryItem) -> some View {
        let colors = ColorRecommendationEngine.photoColors(item.palette ?? [])
        let selection = selectedPhotoColor.flatMap { $0.photoID == item.id ? $0 : nil }
        return VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 24), spacing: 4)], spacing: 4) {
                ForEach(colors) { color in
                    let swatch = PhotoColorSelection(photoID: item.id, color: color)
                    PhotoPaletteColorButton(color: color, selected: selectedPhotoColor == swatch,
                        select: { selectedPhotoColor = swatch; copiedPhotoColor = nil },
                        copy: {
                            selectedPhotoColor = swatch
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(color.hex, forType: .string)
                            copiedPhotoColor = swatch
                        },
                        setBase: { baseHex = color.hex; clearPhotoColor() })
                        .frame(height: 30)
                }
            }
            Text(selection.map { "\($0.color.hex) · \(copiedPhotoColor == $0 ? "已复制" : "右键操作")" }
                ?? "单击选色 · 右键操作")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(selection == nil ? Color.eagleSecondary : Color.eaglePrimary)
                .frame(height: 14, alignment: .leading)
        }
    }

    private func clearPhotoColor() {
        selectedPhotoColor = nil
        copiedPhotoColor = nil
    }

    private func emptyState(_ title: String, detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "paintpalette").font(.system(size: 30)).foregroundStyle(Color.eagleSecondary)
            Text(title).font(.system(size: 17, weight: .medium))
            Text(detail).font(.system(size: 12)).foregroundStyle(Color.eagleSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
        }.frame(maxWidth: .infinity, minHeight: 220)
    }

    private func applyHex() {
        guard let value = PairingColor(hex: hexDraft) else { inputError = true; return }
        baseHex = value.hex; hexDraft = value.hex; inputError = false
    }

    private func backfill() {
        guard backfillTask == nil else { return }
        backfillMessage = nil
        let library = store.libraryURL
        backfillTask = Task { @MainActor in
            let failures = await store.backfillRecommendationPalettes { completed, total in
                backfillProgress = "正在提取颜色 \(completed) / \(total)"
            }
            guard store.libraryURL == library else { return }
            backfillProgress = nil
            backfillMessage = Task.isCancelled ? "已停止，已完成的颜色已保存" :
                (failures > 0 ? "\(failures) 张照片暂时无法读取，可下载原图后重试" : "照片颜色已补全")
            backfillTask = nil
        }
    }
}
