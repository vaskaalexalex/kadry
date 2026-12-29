import AVKit
import Photos
import SwiftUI

private struct AssetView: View {
    @EnvironmentObject var model: ReviewModel
    let asset: PHAsset
    var thumbnail = false
    var playable = false
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var failure: String?
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.black
            if let player {
                VideoPlayer(player: player)
            } else if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: thumbnail ? .fill : .fit)
                if asset.mediaType == .video {
                    Image(systemName: "play.circle.fill").font(thumbnail ? .title3 : .largeTitle)
                        .foregroundStyle(.white).shadow(radius: 3)
                }
            } else if let failure {
                if thumbnail {
                    Image(systemName: "icloud.slash").foregroundStyle(.white)
                } else {
                    VStack(spacing: 16) {
                        Text(failure).foregroundStyle(.white).multilineTextAlignment(.center)
                        Button("Повторить") { retry += 1 }.tint(.white).buttonStyle(.bordered)
                    }.padding()
                }
            } else { ProgressView().tint(.white) }
        }
        .clipped()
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
            Color.black.ignoresSafeArea()
            AssetView(asset: asset, playable: true)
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
    let finish: () -> Void
    @State private var comparing = false
    @State private var zoomed = false
    @GestureState private var offset: CGFloat = 0

    private var done: Int {
        model.assets.indices.filter { kad_state(UInt32($0)) != 0 }.count
    }

    var body: some View {
        let i = model.current
        if model.assets.indices.contains(i) {
            let item = model.assets[i]
            VStack(spacing: 10) {
                HStack {
                    Text("Кадр \(done + 1) из \(model.assets.count)").font(.subheadline.bold()).foregroundStyle(.secondary)
                    Spacer()
                    Button("Завершить", action: finish).frame(minHeight: 40)
                }
                ProgressView(value: Double(done), total: Double(model.assets.count))
                card(item, i)
                HStack {
                    Text(dateText(item)).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                    Spacer()
                    if !model.series.isEmpty {
                        Button { comparing = true } label: {
                            Label("Серия · \(model.series.count)", systemImage: "rectangle.stack")
                                .font(.subheadline.bold())
                        }
                    }
                }.frame(minHeight: 40)
                HStack(spacing: 28) {
                    action("В корзину", "trash", .red) { model.mark(i, keep: false) }
                        .disabled(model.isProtected(i))
                    action("Назад", "arrow.uturn.backward", .gray, small: true) { model.undo() }
                        .disabled(!model.canUndo)
                    action("Оставить", "checkmark", .mintCheck) { model.mark(i, keep: true) }
                }
            }
            .padding(.horizontal, 18).padding(.bottom, 14)
            .sheet(isPresented: $comparing) { CompareView() }
            .fullScreenCover(isPresented: $zoomed) { Preview(asset: item) }
        }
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
        AssetView(asset: asset).id(asset.localIdentifier)
            .overlay(alignment: .topLeading) {
                if model.isBest(i) {
                    Label("Лучший в серии", systemImage: "star.fill").font(.caption.bold())
                        .foregroundStyle(.white).padding(10).background(.black.opacity(0.6), in: Capsule())
                        .padding(12)
                }
            }
            .overlay(alignment: .bottom) {
                if model.isProtected(i) {
                    Label("Защищён от удаления", systemImage: "lock").font(.footnote)
                        .padding(10).foregroundStyle(.white).background(.black.opacity(0.6), in: Capsule()).padding()
                }
            }
            .overlay {
                if abs(offset) > 24 {
                    Image(systemName: offset > 0 ? "checkmark" : "trash")
                        .font(.largeTitle.bold()).foregroundStyle(offset > 0 ? Color.mintCheck : Color.red)
                        .padding(18).background(.white, in: Circle())
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 25))
            .contentShape(Rectangle())
            .onTapGesture { zoomed = true }
            .offset(x: offset)
            .rotationEffect(.degrees(Double(offset) / 18))
            .gesture(DragGesture(minimumDistance: 12)
                .updating($offset) { value, state, _ in state = value.translation.width }
                .onEnded { value in
                    let x = value.translation.width
                    guard abs(x) > 68, abs(x) > abs(value.translation.height),
                          model.assets.indices.contains(i), model.assets[i].localIdentifier == asset.localIdentifier else { return }
                    model.mark(i, keep: x > 0)
                })
            .accessibilityLabel("Открыть кадр")
            .accessibilityAddTraits(.isButton)
    }
}

private struct CompareView: View {
    @Environment(\.dismiss) var dismiss
    @EnvironmentObject var model: ReviewModel
    @State private var choice: Int?

    var body: some View {
        NavigationStack {
            if let best = model.series.first(where: { model.isBest($0) }) {
                let chosen = choice.flatMap { model.series.contains($0) ? $0 : nil } ?? best
                VStack(spacing: 16) {
                    AssetView(asset: model.assets[chosen]).id(chosen).clipShape(RoundedRectangle(cornerRadius: 20))
                    ScrollViewReader { reader in
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 10) {
                                ForEach(model.series, id: \.self) { i in
                                    Button { choice = i } label: {
                                        AssetView(asset: model.assets[i], thumbnail: true).frame(width: 72, height: 85)
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                            .overlay(RoundedRectangle(cornerRadius: 10)
                                                .strokeBorder(chosen == i ? Color.brand : Color.clear, lineWidth: 4))
                                            .overlay(alignment: .topLeading) {
                                                if best == i {
                                                    Image(systemName: "star.fill").foregroundStyle(.yellow).shadow(radius: 2).padding(5)
                                                }
                                            }
                                    }.id(i).accessibilityLabel("Кадр \(i + 1)")
                                }
                            }
                        }.frame(height: 90).onAppear { reader.scrollTo(chosen, anchor: .center) }
                    }
                    Text("Звезда отмечает лучший кадр по резкости и свету. Остальные незащищённые кадры серии попадут в корзину.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button("Оставить выбранный") {
                        model.choose(chosen)
                        dismiss()
                    }.buttonStyle(PrimaryAction())
                }.padding().navigationTitle("Серия · \(model.series.count)")
                    .navigationBarTitleDisplayMode(.inline).toolbar { Button("Закрыть") { dismiss() } }
            } else {
                Button("К разбору") { dismiss() }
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
