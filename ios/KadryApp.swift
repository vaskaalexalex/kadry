import PhotosUI
import SwiftUI

@main
struct KadryApp: App {
    @StateObject private var model = ReviewModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.light)
                .tint(.brand)
        }
    }
}

extension Color {
    static let brand = Color(red: 0.18, green: 0.38, blue: 0.98)
    static let ink = Color(red: 0.07, green: 0.11, blue: 0.21)
    static let paper = Color(red: 0.97, green: 0.98, blue: 1)
    static let mintCheck = Color(red: 0.06, green: 0.7, blue: 0.45)
}

struct PrimaryAction: ButtonStyle {
    var destructive = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline).frame(maxWidth: .infinity, minHeight: 55)
            .foregroundStyle(.white)
            .background((destructive ? Color.red : Color.brand).gradient, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .ink.opacity(0.13), radius: 10, y: 6)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
    }
}

private enum SectionTab { case home, review, bin, stats }

private struct RootView: View {
    @EnvironmentObject var model: ReviewModel
    @Environment(\.scenePhase) var phase
    @State private var tab = SectionTab.home
    @State private var hasNavigated = false
    @State private var attemptedCycle = false
    @State private var help = false
    @State private var picking = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var ending = false

    // Home is a destination, independent of whether a review is in progress.
    private func navigate(_ destination: SectionTab) {
        hasNavigated = true
        if destination == .home && model.busy && !model.deleting { model.cancel() }
        tab = destination
    }

    private func openShuffle() {
        navigate(.review)
        if model.shuffleMode {
            if model.shuffleDone { Task { await model.reshuffle() } }
            else if model.current >= model.assets.count { Task { await model.continueShuffle() } }
        } else {
            Task { await model.startShuffle() }
        }
    }

    private var header: some View {
        HStack {
            Button { navigate(.home) } label: {
                HStack(spacing: 4) {
                    Image("Icon60").resizable().frame(width: 48, height: 48).clipShape(Circle())
                    Text("Кадры").font(.title2.bold()).tracking(-0.9).foregroundStyle(Color.ink)
                }
            }
            Spacer()
            Button { help = true } label: {
                Image(systemName: "questionmark.circle").font(.title2)
                    .foregroundStyle(Color.ink).frame(width: 44, height: 44)
                    .background(.white, in: Circle()).shadow(color: .ink.opacity(0.08), radius: 5)
            }.accessibilityLabel("Как пользоваться")
        }.padding(.horizontal, 18).padding(.top, 6)
    }

    private func tabButton(_ item: SectionTab, _ name: String, _ symbol: String) -> some View {
        let active = tab == item || (item == .home && tab == .review)
        return Button { navigate(item) } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 21, weight: .medium))
                    .overlay(alignment: .topTrailing) {
                        if item == .bin && !model.bin.isEmpty {
                            Text("\(model.bin.count)").font(.caption2.bold()).foregroundStyle(.white)
                                .padding(4).background(Color.brand, in: Capsule()).offset(x: 12, y: -7)
                        }
                    }
                Text(name).font(.caption.weight(.medium))
            }.frame(maxWidth: .infinity, minHeight: 52)
                .foregroundStyle(active ? Color.brand : Color.secondary)
        }.accessibilityAddTraits(active ? .isSelected : [])
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if model.busy {
                    VStack(spacing: 22) {
                        if model.deleting || model.progress == 0 {
                            ProgressView()
                        } else {
                            ProgressView(value: model.progress)
                        }
                        Text(model.deleting ? "Удаляем из «Фото»…" :
                                (model.progress == 0 ? "Подбираем кадры…" : "Ищем похожие кадры…")).font(.headline)
                        if !model.deleting { Button("Отменить") { model.cancel() } }
                    }.padding(40)
                } else {
                    switch tab {
                    case .home: home
                    case .review: review
                    case .bin: BinView { navigate(model.hasSession ? .review : .home) }
                    case .stats: StatsView()
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack(spacing: 0) {
                tabButton(.home, "Разбор", "rectangle.stack")
                tabButton(.bin, "Корзина", "trash")
                tabButton(.stats, "Статистика", "chart.bar")
            }.padding(.vertical, 6).background(.white)
        }
        .background(RadialGradient(colors: [Color.brand.opacity(0.125), .clear],
                                   center: UnitPoint(x: 0.5, y: 0.32), startRadius: 1, endRadius: 380)
                    .background(Color.paper).ignoresSafeArea())
        .sheet(isPresented: $help) { HelpView() }
        .photosPicker(isPresented: $picking, selection: $selection, maxSelectionCount: 80,
                      selectionBehavior: .ordered, matching: .any(of: [.images, .videos]), photoLibrary: .shared())
        .onChange(of: selection) { _, results in
            guard !results.isEmpty else { return }
            selection = []
            let ids = results.compactMap(\.itemIdentifier)
            guard ids.count == results.count else {
                model.error = "Часть файлов недоступна. Добавьте их в разрешённую медиатеку."
                return
            }
            navigate(.review)
            Task { await model.start(ids: ids) }
        }
        .confirmationDialog("Закончить разбор?", isPresented: $ending, titleVisibility: .visible) {
            Button("Закончить разбор") { model.finish() }
            Button("Отмена", role: .cancel) {}
        } message: { Text("Непросмотренные кадры останутся для следующего раза.") }
        .alert("Кадры", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            if model.library.status != .authorized {
                Button("Настройки") { openSettings() }
            }
            Button("Закрыть", role: .cancel) {}
        } message: { Text(model.error ?? "") }
        .task {
            await model.resume()
            // Only auto-start on a cold launch with access already granted.
            guard !hasNavigated, model.access == .authorized, !model.busy,
                  model.error == nil, !model.hasPendingBin || model.shuffleMode else { return }
            if model.hasSession {
                if model.shuffleMode { navigate(.review) }
            } else {
                openShuffle()
            }
        }
        .onChange(of: phase) { _, state in
            if state == .active && !picking { Task { await model.resume() } }
        }
        .onChange(of: model.shuffleDone) { _, done in
            if !done { attemptedCycle = false }
        }
    }

    private var home: some View {
        WelcomeView(shuffle: openShuffle, resume: { navigate(.review) },
                    day: { openBatch(randomDay: true) },
                    recent: { openBatch(randomDay: false) },
                    pick: pickAssets, end: {
                        if model.bin.isEmpty { ending = true }
                        else { navigate(.bin) }
                    })
    }

    private func openBatch(randomDay: Bool) {
        guard model.bin.isEmpty else { navigate(.bin); return }
        navigate(.review)
        Task {
            if randomDay && model.exhausted { model.resetHistory() }
            if randomDay { await model.startRandomDay() }
            else { await model.start() }
        }
    }

    private func pickAssets() {
        guard model.bin.isEmpty else { navigate(.bin); return }
        hasNavigated = true
        Task {
            let status = await model.library.requestAccess()
            model.refreshAccess()
            if status == .authorized || status == .limited {
                picking = true
            } else {
                model.error = "Разрешите доступ к «Фото» в настройках iPhone."
            }
        }
    }

    @ViewBuilder private var review: some View {
        if model.current < model.assets.count {
            ReviewView(home: { navigate(.home) }, changeDay: { openBatch(randomDay: true) })
        } else if model.shuffleMode {
            shuffleEnd.onAppear {
                guard model.shuffleDone, !attemptedCycle, model.error == nil else { return }
                attemptedCycle = true
                Task {
                    if tab == .review { await model.loopShuffleIfPossible() }
                }
            }
        } else if !model.hasSession {
            home
        } else {
            VStack(spacing: 22) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 70)).foregroundStyle(Color.mintCheck)
                Text(model.dayMode && model.remainingToday > 0 ? "Подборка разобрана" :
                        (model.dayMode ? "День разобран" : "Разбор завершён")).font(.title.bold())
                if let date = model.reviewDay {
                    Label(dayTitle(date), systemImage: "calendar").font(.headline).foregroundStyle(Color.brand)
                }
                Text("Оставлено \(model.kept) · В корзине \(model.bin.count)").foregroundStyle(.secondary)
                if model.bin.isEmpty {
                    if model.dayMode {
                        if model.remainingToday > 0 {
                            Button("Продолжить этот день · \(model.remainingToday)") {
                                Task { await model.continueDay() }
                            }.buttonStyle(PrimaryAction())
                            Button("Другой случайный день") { openBatch(randomDay: true) }
                        } else {
                            Button { openBatch(randomDay: true) } label: {
                                Label("Следующий день", systemImage: "shuffle")
                            }.buttonStyle(PrimaryAction())
                        }
                    } else {
                        Button("Следующие кадры") { openBatch(randomDay: false) }.buttonStyle(PrimaryAction())
                    }
                } else {
                    Button("Проверить корзину") { navigate(.bin) }.buttonStyle(PrimaryAction())
                }
                Button("На главную") { navigate(.home) }
                if model.canUndo { Button("Отменить последнее") { model.undo() } }
            }.padding(24)
        }
    }

    private var shuffleEnd: some View {
        VStack(spacing: 20) {
            Image(systemName: model.shuffleDone ? "checkmark.circle.fill" : "pause.circle")
                .font(.system(size: 60)).foregroundStyle(Color.mintCheck)
            Text(model.shuffleDone ? "Все фото просмотрены" : "Разбор на паузе")
                .font(.title.bold()).multilineTextAlignment(.center)
            Text("Разобрано \(model.shuffleCount) · В корзине \(model.bin.count)").foregroundStyle(.secondary)
            if !model.bin.isEmpty {
                Button("Проверить корзину") { navigate(.bin) }.buttonStyle(PrimaryAction())
            }
            Button(model.shuffleDone ? "Перемешать заново" : "Продолжить свайпы") {
                openShuffle()
            }.buttonStyle(.bordered).controlSize(.large)
            if model.canUndo { Button("Отменить последнее") { model.undo() } }
            Button("На главную") { navigate(.home) }
        }.padding(24)
    }
}

func dayTitle(_ date: Date) -> String {
    date.formatted(Date.FormatStyle().day().month(.wide).year().locale(Locale(identifier: "ru_RU")))
}

private func openSettings() {
    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
}

private struct WelcomeView: View {
    @EnvironmentObject var model: ReviewModel
    let shuffle: () -> Void
    let resume: () -> Void
    let day: () -> Void
    let recent: () -> Void
    let pick: () -> Void
    let end: () -> Void

    private var shuffleTitle: String {
        if !model.shuffleMode { return "Случайные фото" }
        return model.shuffleDone ? "Перемешать заново" : "Продолжить свайпы"
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width * 0.83, geo.size.height * (model.hasSession ? 0.39 : 0.47), 410)
            ScrollView {
                VStack(spacing: 12) {
                    Spacer(minLength: 10)
                    Prints().frame(width: side, height: side * 0.8).padding(.bottom, 12)
                    Text("Разбор медиатеки")
                        .font(.largeTitle.bold()).tracking(-1.2).foregroundStyle(Color.ink)
                        .lineLimit(1).minimumScaleFactor(0.78)
                    Text("Влево — в корзину, вправо — оставить.\nСерии можно открыть под снимком.")
                        .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).lineSpacing(3)
                    Button(action: shuffle) {
                        Label(shuffleTitle, systemImage: "shuffle")
                    }.buttonStyle(PrimaryAction()).padding(.top, 8)
                    if model.hasSession && !model.shuffleMode {
                        Button(action: resume) {
                            Label(model.dayMode ? "Продолжить разбор дня" : "Вернуться к подборке",
                                  systemImage: "play.fill").font(.subheadline.bold()).frame(minHeight: 40)
                        }
                    }
                    HStack(spacing: 10) {
                        Button(action: day) {
                            source(model.exhausted ? "Разобрать заново" : "Случайный день", "calendar")
                        }
                        Menu {
                            Button(action: recent) { Label("Последние фото и видео", systemImage: "clock") }
                            Button(action: pick) { Label("Выбрать вручную", systemImage: "photo.on.rectangle") }
                            if model.hasSession {
                                Button(action: end) {
                                    Label(model.bin.isEmpty ? "Закончить разбор" : "Проверить корзину",
                                          systemImage: model.bin.isEmpty ? "stop.circle" : "trash")
                                }
                            }
                        } label: {
                            source("Ещё", "ellipsis.circle")
                        }
                    }
                    if model.shuffleMode && model.hasSession {
                        Text("Разобрано \(model.shuffleCount) · В корзине \(model.bin.count)")
                            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    }
                    if model.exhausted && !model.hasSession {
                        Text("Новых кадров нет. «Разобрать заново» сбросит историю просмотра, статистика удалений сохранится.")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    Spacer(minLength: 6)
                    accessInfo.padding(.bottom, 14)
                }.padding(.horizontal, 22).frame(maxWidth: .infinity).frame(minHeight: geo.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func source(_ label: String, _ symbol: String) -> some View {
        Label(label, systemImage: symbol)
            .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.78)
            .frame(maxWidth: .infinity, minHeight: 50)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.brand.opacity(0.09)))
    }

    @ViewBuilder private var accessInfo: some View {
        if model.limitedAccess || model.access == .denied || model.access == .restricted {
            Button { openSettings() } label: {
                Label(model.limitedAccess ? "Выбрать полный доступ к «Фото»" : "Разрешить доступ к «Фото»",
                      systemImage: "gearshape")
                    .font(.footnote.weight(.medium)).frame(minHeight: 44)
            }
        } else {
            Label(model.access == .authorized ? "Вся медиатека · Анализ на iPhone" : "Для разбора всей медиатеки выберите «Полный доступ» в запросе iOS.",
                  systemImage: "checkmark.shield")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }
}

private struct Prints: View {
    private func printView(_ name: String, _ width: CGFloat, _ angle: Double) -> some View {
        Image(name).resizable().scaledToFill().frame(width: width, height: width * 1.3)
            .clipShape(RoundedRectangle(cornerRadius: width * 0.08)).padding(4)
            .background(.white, in: RoundedRectangle(cornerRadius: width * 0.1))
            .shadow(color: .ink.opacity(0.2), radius: 11, y: 9).rotationEffect(.degrees(angle))
    }

    private func sticker(_ name: String, _ color: Color, _ size: CGFloat) -> some View {
        Image(systemName: name).font(.system(size: size * 0.48, weight: .bold)).foregroundStyle(color)
            .frame(width: size, height: size).background(.white, in: Circle())
            .shadow(color: .ink.opacity(0.18), radius: 8, y: 4)
    }

    var body: some View {
        GeometryReader { proxy in
            let w = proxy.size.width
            ZStack {
                printView("surf.jpg", w * 0.45, -15).offset(x: -w * 0.225, y: w * 0.025)
                printView("alps.jpg", w * 0.45, 15).offset(x: w * 0.225, y: w * 0.025)
                printView("coast.jpg", w * 0.53, -3).offset(y: -w * 0.02)
                sticker("trash", .red, w * 0.16).rotationEffect(.degrees(-12)).offset(x: -w * 0.36, y: w * 0.28)
                sticker("checkmark", .mintCheck, w * 0.16).offset(x: w * 0.36, y: -w * 0.29)
            }.frame(width: w, height: proxy.size.height)
        }.accessibilityHidden(true)
    }
}

private struct HelpView: View {
    @Environment(\.dismiss) var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Случайные фото") {
                    Text("Фото идут по одному в случайном порядке. Если вне корзины осталось хотя бы два фото, они перемешаются снова. Для видео выберите «Ещё» → «Последние фото и видео» или «Выбрать вручную».")
                    Text("Нажмите «Посмотреть серию» под снимком, чтобы сравнить кадры. Если продолжить свайпы, решение коснётся только текущего фото.")
                    Text("Нажмите «Разбор», значок «Кадры» или крестик, чтобы вернуться на главную. Выбор и корзина сохранятся.")
                }
                Section("Случайный день") {
                    Text("Выбираем дату среди ещё не разобранных дней. В паре нажмите на снимок для просмотра, затем оставьте один или оба. Кнопка «По одному» возвращает свайпы.")
                    Text("Кнопка «Другой день» меняет дату. Непросмотренные фото вернутся при следующем разборе этого дня. Сначала подтвердите или верните файлы из корзины.")
                }
                Section("Доступ к медиатеке") {
                    Text("Чтобы открыть всю медиатеку, в настройках выберите «Фото» → «Полный доступ». С ограниченным доступом видны только разрешённые фото и видео. Длинные дни разбираются частями.")
                    Button("Изменить доступ в настройках") { openSettings() }
                }
                Section("Свайпы и серии") {
                    Text("Смахните влево в корзину, вправо — чтобы оставить. Кнопка «Назад» отменяет последнее решение.")
                    Text("Откройте серию, чтобы сравнить снимки. Звезда отмечает рекомендацию по резкости и свету. Защищённые кадры и обложки серий iOS сохраняются.")
                }
                Section("Удаление и данные") {
                    Text("Проверьте корзину перед удалением. Если включены Фото iCloud, удаление распространяется на другие устройства. Обычно на восстановление из «Недавно удалённых» есть 30 дней.")
                    Text("Анализ выполняется на iPhone. iOS может скачать оригиналы из iCloud. История и счётчики хранятся в приложении и могут пропасть при его удалении.")
                }
            }
            .navigationTitle("Как пользоваться")
            .toolbar { Button("Готово") { dismiss() } }
        }
    }
}
