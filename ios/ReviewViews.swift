import AVKit
import Photos
import SwiftUI

private struct AssetView: View {
    @EnvironmentObject var model: ReviewModel
    let asset: PHAsset
    var thumbnail = false
    var playable = false
    var onReady: (() -> Void)?
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
            } else if let image {
                PhotoFrame(image: Image(uiImage: image), thumbnail: thumbnail)
                    .overlay {
                        if asset.mediaType == .video {
                            Image(systemName: "play.circle.fill").font(thumbnail ? .title3 : .largeTitle)
                                .foregroundStyle(.white).shadow(radius: 3)
                        }
                    }
            } else if let failure {
                if thumbnail {
                    Color.brand.opacity(0.08).overlay { Image(systemName: "icloud.slash") }
                } else {
                    VStack(spacing: 16) {
                        Text(failure).foregroundStyle(Color.ink).multilineTextAlignment(.center)
                        Button("Повторить") { retry += 1 }.buttonStyle(.bordered)
                    }.padding()
                }
            } else { ProgressView().tint(.brand) }
        }
        .task(id: "\(asset.localIdentifier):\(retry)") {
            failure = nil
            image = nil
            player = nil
            do {
                if playable && asset.mediaType == .video {
                    let item = try await model.library.playerItem(asset)
                    try Task.checkCancellation()
                    player = AVPlayer(playerItem: item)
                } else {
                    let loaded = try await model.library.image(asset, maxPixel: thumbnail ? 240 : 1800)
                    try Task.checkCancellation()
                    image = loaded
                    onReady?()
                }
            } catch {
                if !Task.isCancelled { failure = "Кадр недоступен. Проверьте доступ к «Фото» и подключение к iCloud." }
            }
        }
        .onDisappear { player?.pause() }
    }
}

private struct Preview: View {
    @Environment(\.dismiss) var dismiss
    let asset: PHAsset

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.paper.ignoresSafeArea()
            AssetView(asset: asset, playable: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { dismiss() } label: {
                Image(systemName: "xmark.circle.fill").font(.title)
                    .foregroundStyle(.white, .black.opacity(0.6)).padding()
            }.accessibilityLabel("Закрыть")
        }
    }
}

private func dateText(_ asset: PHAsset) -> String {
    asset.creationDate?.formatted(date: .abbreviated, time: .shortened)
        ?? (asset.mediaType == .video ? "Видео" : "Фото")
}

struct ReviewView: View {
    @EnvironmentObject var model: ReviewModel
    let home: () -> Void
    let changeDay: () -> Void
    @State private var compare: Bool?
    @State private var zoomed = false
    @State private var displayed: Set<String> = []
    @GestureState private var offset: CGFloat = 0

    var body: some View {
        let i = model.current
        if model.assets.indices.contains(i) {
            let item = model.assets[i]
            let series = model.series
            let pair = model.pair
            let canCompare = !series.isEmpty || pair.count == 2
            VStack(spacing: 9) {
                header
                if !model.shuffleMode {
                    ProgressView(value: Double(model.processed), total: Double(model.assets.count))
                }
                if canCompare && (compare ?? (model.dayMode && series.isEmpty)) {
                    if let best = series.first(where: { model.isBest($0) }) {
                        SeriesView(assets: model.assets, indices: series, best: best).id(item.localIdentifier)
                    } else if pair.count == 2 {
                        PairView(assets: model.assets, indices: pair).id(pair)
                    }
                    HStack {
                        Button { model.undo() } label: {
                            Label("Назад", systemImage: "arrow.uturn.backward")
                        }.disabled(!model.canUndo)
                        Spacer()
                        Button { compare = false } label: {
                            Label("По одному", systemImage: "rectangle.portrait")
                        }
                    }.frame(minHeight: 40).font(.subheadline.weight(.medium))
                } else {
                    card(item, i)
                    if !series.isEmpty {
                        seriesButton(series)
                    } else {
                        HStack {
                            Text(dateText(item)).font(.footnote).foregroundStyle(.secondary)
                                .lineLimit(1).minimumScaleFactor(0.75)
                            Spacer()
                            if pair.count == 2 {
                                Button { compare = true } label: {
                                    Label("Сравнить пару", systemImage: "rectangle.split.2x1")
                                        .font(.subheadline.bold()).lineLimit(1)
                                }
                            }
                        }.frame(minHeight: 46)
                    }
                    HStack(spacing: 28) {
                        action("В корзину", "trash", .red) { model.mark(i, keep: false) }
                            .disabled(model.isProtected(i) || !displayed.contains(item.localIdentifier))
                        action("Назад", "arrow.uturn.backward", .gray, small: true) { model.undo() }
                            .disabled(!model.canUndo)
                        action("Оставить", "checkmark", .mintCheck) { model.mark(i, keep: true) }
                    }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 10)
            .onChange(of: item.localIdentifier) { _, _ in
                if compare == true || !model.dayMode { compare = nil }
            }
            .fullScreenCover(isPresented: $zoomed) { Preview(asset: item) }
        }
    }

    private func seriesButton(_ indices: [Int]) -> some View {
        let thumbnails = indices.prefix(3).map { model.assets[$0] }
        return Button { compare = true } label: {
            HStack(spacing: 10) {
                HStack(spacing: -11) {
                    ForEach(thumbnails, id: \.localIdentifier) { asset in
                        AssetView(asset: asset, thumbnail: true)
                            .frame(width: 28, height: 34)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.white, lineWidth: 2))
                    }
                }.accessibilityHidden(true)
                Text("Посмотреть серию").font(.subheadline.bold())
                    .lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                Text("\(indices.count)").font(.subheadline.weight(.medium))
                Image(systemName: "chevron.right").font(.caption.bold())
            }
            .padding(.horizontal, 12).frame(height: 46)
            .background(Color.brand.opacity(0.09), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if model.shuffleMode {
                Label("Случайные фото", systemImage: "shuffle")
                    .font(.subheadline.bold()).foregroundStyle(Color.ink)
                Spacer(minLength: 0)
                Text("Разобрано \(model.shuffleCount)").font(.footnote)
                    .monospacedDigit().foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    if let day = model.reviewDay {
                        Text(dayTitle(day)).font(.headline).foregroundStyle(Color.ink)
                    }
                    Text("Разобрано \(model.processed) из \(model.assets.count)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(action: changeDay) {
                    Label(model.dayMode ? "Другой день" : "Случайный день", systemImage: "shuffle")
                        .font(.footnote.bold()).frame(minHeight: 44)
                }
            }
            Button(action: home) {
                Image(systemName: "xmark").font(.body.bold()).frame(width: 40, height: 44)
            }.accessibilityLabel("На главную")
        }.lineLimit(1).minimumScaleFactor(0.75)
    }

    private func action(_ text: String, _ symbol: String, _ color: Color, small: Bool = false,
                        _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.system(size: small ? 20 : 26, weight: .semibold))
                    .foregroundStyle(color)
                    .frame(width: small ? 50 : 63, height: small ? 50 : 63)
                    .background(.white, in: Circle()).shadow(color: .ink.opacity(0.1), radius: 7, y: 3)
                Text(text).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            }
        }
    }

    private func card(_ asset: PHAsset, _ i: Int) -> some View {
        // Keep the next preview alive when it moves to the top of the stack.
        var previews = [asset]
        if let next = model.assets.indices.dropFirst(i + 1).first(where: { kad_state(UInt32($0)) == 0 }) {
            previews.append(model.assets[next])
        }
        let id = asset.localIdentifier
        return ZStack {
            ForEach(previews, id: \.localIdentifier) { preview in
                let key = preview.localIdentifier
                AssetView(asset: preview, onReady: { displayed.insert(key) })
                    .overlay { if key == id { badges(i) } }
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .shadow(color: .ink.opacity(0.14), radius: 10, y: 5)
                    .opacity(key == id ? 1 : 0)
                    .allowsHitTesting(key == id).accessibilityHidden(key != id)
                    .onDisappear { displayed.remove(key) }
            }
        }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { zoomed = true }
            .offset(x: offset)
            .rotationEffect(.degrees(Double(offset) / 18))
            .gesture(DragGesture(minimumDistance: 12)
                .updating($offset) { value, state, _ in state = value.translation.width }
                .onEnded { value in
                    let x = value.translation.width
                    guard abs(x) > 68, abs(x) > abs(value.translation.height),
                          displayed.contains(id), model.current == i,
                          model.assets.indices.contains(i), model.assets[i].localIdentifier == id else { return }
                    model.mark(i, keep: x > 0)
                })
            .accessibilityLabel("Открыть кадр")
            .accessibilityAddTraits(.isButton)
            .layoutPriority(-1)
    }

    private func badge(_ title: String, _ symbol: String) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(title, systemImage: symbol).fixedSize()
            Image(systemName: symbol).accessibilityLabel(title)
        }
        .font(.caption.bold()).foregroundStyle(.white)
        .padding(9).background(.black.opacity(0.6), in: Capsule())
    }

    private func badges(_ i: Int) -> some View {
        ZStack {
            if model.isBest(i) {
                badge("Лучший в серии", "star.fill")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if model.isProtected(i) {
                badge("Защищён от удаления", "lock.fill")
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            if abs(offset) > 24 {
                Image(systemName: offset > 0 ? "checkmark" : "trash")
                    .font(.largeTitle.bold()).foregroundStyle(offset > 0 ? Color.mintCheck : Color.red)
                    .padding(18).background(.white, in: Circle())
            }
        }.padding(10).allowsHitTesting(false)
    }
}

private struct PairView: View {
    @EnvironmentObject var model: ReviewModel
    let assets: [PHAsset]
    let indices: [Int]
    @State private var loaded: Set<Int> = []
    @State private var preview: PHAsset?

    var body: some View {
        VStack(spacing: 12) {
            Text("Какой снимок оставить?").font(.headline).foregroundStyle(Color.ink)
            HStack(spacing: 10) {
                ForEach(Array(indices.enumerated()), id: \.element) { n, i in
                    let asset = assets[i]
                    VStack(spacing: 10) {
                        AssetView(asset: asset, onReady: { loaded.insert(i) })
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                            .overlay(alignment: .topLeading) {
                                Text("\(n + 1)").font(.headline).foregroundStyle(.white)
                                    .frame(width: 30, height: 30).background(.black.opacity(0.55), in: Circle()).padding(8)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle()).onTapGesture { preview = asset }
                            .accessibilityLabel("Увеличить снимок \(n + 1)").accessibilityAddTraits(.isButton)
                            .layoutPriority(-1)
                        Button {
                            if indices == model.pair && assets == model.assets { model.comparePair(keeping: i) }
                        } label: {
                            Text("Оставить \(n + 1)").frame(maxWidth: .infinity, minHeight: 34)
                                .font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.8)
                        }
                        .buttonStyle(.borderedProminent).disabled(loaded.count < 2)
                    }.frame(maxWidth: .infinity)
                }
            }
            Text("Другой снимок попадёт в корзину.").font(.footnote).foregroundStyle(.secondary)
            Button {
                if indices == model.pair && assets == model.assets { model.comparePair(keeping: nil) }
            } label: {
                Label("Оставить оба", systemImage: "checkmark.circle")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    .background(.white, in: RoundedRectangle(cornerRadius: 15))
            }
        }
        .fullScreenCover(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
            if let preview { Preview(asset: preview) }
        }
    }
}

private struct SeriesView: View {
    @EnvironmentObject var model: ReviewModel
    let assets: [PHAsset]
    let indices: [Int]
    let best: Int
    @State private var choice: Int?
    @State private var ready: Int?
    @State private var zoomed = false

    private var chosen: Int {
        choice.flatMap { indices.contains($0) ? $0 : nil } ?? best
    }

    private var reason: String {
        guard let next = indices.filter({ $0 != best }).max(by: { model.score($0) < model.score($1) })
        else { return "Рекомендация" }
        let sharper = model.focus(best) - model.focus(next) >= 4
        let betterLight = model.light(best) - model.light(next) >= 4
        if sharper && betterLight { return "Выше резкость и лучше свет" }
        if sharper { return "Выше резкость" }
        if betterLight { return "Лучше свет" }
        return "Резкость и свет близки"
    }

    var body: some View {
        let i = chosen
        let asset = assets[i]
        let protected = indices.filter { $0 != i && model.isProtected($0) }.count
        let removed = indices.count - protected - 1
        VStack(spacing: 10) {
            HStack {
                Text("Серия · \(indices.count)").font(.subheadline.bold())
                Spacer()
                Button { choice = best } label: {
                    Label(i == best ? reason : "Показать лучший", systemImage: "star.fill")
                        .font(.footnote.weight(.semibold))
                }
            }.lineLimit(1).minimumScaleFactor(0.8)
            AssetView(asset: asset, onReady: { ready = i }).id(asset.localIdentifier)
                .clipShape(RoundedRectangle(cornerRadius: 20))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle()).onTapGesture { zoomed = true }
                .accessibilityLabel("Увеличить выбранный кадр").accessibilityAddTraits(.isButton)
                .layoutPriority(-1)
            thumbnails
            Text("В корзину · \(removed)" + (protected > 0 ? "    Защищено · \(protected)" : ""))
                .font(.footnote).foregroundStyle(.secondary)
            Button(i == best ? "Оставить лучший" : "Оставить выбранный") {
                if indices == model.series && assets == model.assets { model.choose(i) }
            }.buttonStyle(PrimaryAction()).disabled(ready != i).opacity(ready == i ? 1 : 0.5)
        }
        .fullScreenCover(isPresented: $zoomed) { Preview(asset: asset) }
    }

    private var thumbnails: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(indices.enumerated()), id: \.element) { n, i in
                        Button { choice = i } label: {
                            AssetView(asset: assets[i], thumbnail: true).frame(width: 60, height: 66)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(chosen == i ? Color.brand : Color.clear, lineWidth: 3))
                                .overlay(alignment: .topLeading) {
                                    if i == best || model.isProtected(i) {
                                        Image(systemName: i == best ? "star.fill" : "lock.fill")
                                            .font(.caption.bold()).foregroundStyle(i == best ? Color.yellow : Color.white)
                                            .shadow(radius: 2).padding(5)
                                    }
                                }
                        }
                        .id(i).accessibilityLabel(i == best ? "Рекомендуемый кадр \(n + 1)" : "Кадр \(n + 1)")
                        .accessibilityAddTraits(i == chosen ? .isSelected : [])
                    }
                }
            }.frame(height: 66)
                .onAppear { reader.scrollTo(chosen, anchor: .center) }
                .onChange(of: chosen) { _, i in
                    withAnimation { reader.scrollTo(i, anchor: .center) }
                }
        }
    }
}

struct BinView: View {
    @EnvironmentObject var model: ReviewModel
    let review: () -> Void
    @State private var confirming = false
    @State private var preview: PHAsset?
    @State private var reviewedIDs: [String] = []

    var body: some View {
        if model.bin.isEmpty {
            VStack(spacing: 18) {
                Image(systemName: "trash").font(.system(size: 54)).foregroundStyle(Color.brand)
                Text("Корзина пуста").font(.title.bold())
                Text("Здесь появятся кадры, которые вы смахнули влево.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("К разбору", action: review).buttonStyle(PrimaryAction())
            }.padding(28)
        } else {
            VStack(spacing: 14) {
                Text("Корзина · \(model.bin.count)").font(.title.bold()).frame(maxWidth: .infinity, alignment: .leading)
                Text("Проверьте выбранные кадры. Нажмите на миниатюру, чтобы рассмотреть кадр.")
                    .font(.subheadline).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack {
                        ForEach(model.bin, id: \.self) { index in
                            let asset = model.assets[index]
                            HStack {
                                Button { preview = asset } label: {
                                    AssetView(asset: asset, thumbnail: true).frame(width: 64, height: 64)
                                        .clipShape(RoundedRectangle(cornerRadius: 12))
                                }.accessibilityLabel("Просмотреть")
                                Text(dateText(asset)).font(.footnote)
                                Spacer()
                                Button("Вернуть") { model.mark(index, keep: true) }
                                    .font(.subheadline.bold()).frame(minHeight: 44)
                            }.padding(10).background(.white, in: RoundedRectangle(cornerRadius: 18))
                        }
                    }
                }
                Button("Удалить из «Фото» · \(model.bin.count)") {
                    reviewedIDs = model.bin.map { model.assets[$0].localIdentifier }
                    confirming = true
                }.buttonStyle(PrimaryAction(destructive: true))
            }.padding(18)
                .fullScreenCover(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
                    if let preview { Preview(asset: preview) }
                }
                .confirmationDialog("Удалить из медиатеки \(reviewedIDs.count) шт.?", isPresented: $confirming, titleVisibility: .visible) {
                    Button("Удалить из «Фото»", role: .destructive) {
                        Task {
                            guard reviewedIDs == model.bin.map({ model.assets[$0].localIdentifier }) else {
                                model.error = "Список изменился. Проверьте корзину ещё раз."
                                return
                            }
                            await model.deleteBin()
                        }
                    }
                    Button("Отмена", role: .cancel) {}
                } message: {
                    Text("При включённых Фото iCloud файлы будут удалены и на других устройствах.")
                }
        }
    }
}

struct StatsView: View {
    @EnvironmentObject var model: ReviewModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Статистика").font(.title.bold())
                VStack(alignment: .leading, spacing: 8) {
                    Text("Удалено за всё время")
                    Text("\(model.deleted)").font(.system(size: 70, weight: .bold)).minimumScaleFactor(0.5).lineLimit(1)
                    Text("фото и видео")
                }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
                    .foregroundStyle(.white).background(Color.brand.gradient, in: RoundedRectangle(cornerRadius: 24))
                VStack(spacing: 16) {
                    LabeledContent("Фотографии", value: "\(model.deleted - model.deletedVideos)")
                    Divider()
                    LabeledContent("Видео", value: "\(model.deletedVideos)")
                    Divider()
                    LabeledContent("В корзине", value: "\(model.bin.count)")
                }.padding(20).background(.white, in: RoundedRectangle(cornerRadius: 20))
                Text("Учитываются только успешные удаления из «Фото» через это приложение. Данные хранятся на iPhone.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }.padding(20)
        }
    }
}
