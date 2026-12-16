import AppKit
import Foundation
import SwiftUI

// MARK: - Models

struct DeckInfo: Codable, Equatable {
    let id: Int
    let path: String
    let title: String
    let artist: String
    let bpm: Double
    let live_bpm: Double
    let key: String
    let camelot: String
    let energy: Int
    let deck: String
    let active: Bool
    let start_time: Int?
    let played: Bool
    let cue_count: Int
}

struct CrateItem: Codable, Identifiable, Equatable {
    var id: String { name }
    let name: String
    let raw_name: String
    let count: Int
}

struct StateResponse: Codable {
    let decks: [String: DeckInfo]
    let latest_deck: String
    let session_id: Int?
    let session_played_count: Int
    let total_tracks: Int
    let indexed_tracks: Int
    let indexer_active: Bool
    let sessions_count: Int
    let transitions_count: Int
    let history_total: Int
    let unread_new_count: Int
    let live_new_count: Int
    let last_event: String
    let crates: [CrateItem]
    let genres: [String]
    let prep_busy: [String]
    let serato_db_present: Bool
}

struct TrackItem: Codable, Identifiable, Equatable {
    var id: String { path }
    let path: String
    let file_name: String
    let title: String
    let artist: String
    let genre: String
    let bpm: Double
    let key: String
    let camelot: String
    let camelot_num: Int
    let camelot_mode: String
    let duration_sec: Double
    let time_added: Double
    let play_count: Int
    let crates: [String]
    let folder: String
    let in_serato: Bool
    let is_new_live: Bool
    let energy: Int
    let lufs: Double?
    let cue_count: Int
    let loop_count: Int
    let cue_summary: String
    let warnings: [String]

    // Recommendation-only optional fields
    let match_pct: Int?
    let bpm_delta_pct: Double?
    let bridge: String?
    let harmonic: String?
    let played_in_session: Bool?
    let reasons: [String]?
}

struct RecResponse: Codable {
    let seed: TrackItem?
    let pin: TrackItem?
    let target_energy: Double?
    let total_matches: Int?
    let items: [TrackItem]
}

struct NewResponse: Codable {
    let items: [TrackItem]
}

struct HistoryResponse: Codable {
    let session_id: Int?
    let items: [DeckInfo]
}

struct ActionResponse: Codable {
    let ok: Bool
    let message: String?
}

enum CopilotTab: String, CaseIterable {
    case mix = "Микс"
    case fresh = "Новые"
    case session = "Сессия"
}

enum EnergyDirection: String, CaseIterable {
    case down = "down"
    case hold = "hold"
    case up = "up"

    var symbol: String {
        switch self {
        case .down: return "↓"
        case .hold: return "="
        case .up: return "↑"
        }
    }

    var hint: String {
        switch self {
        case .down: return "Спустить энергию"
        case .hold: return "Держать темп"
        case .up: return "Раскачать"
        }
    }
}

// MARK: - Theme

enum Palette {
    static let bg = Color(red: 0.043, green: 0.047, blue: 0.059)         // #0B0C0F
    static let surface = Color(red: 0.078, green: 0.086, blue: 0.110)    // #14161C
    static let surfaceHover = Color(red: 0.108, green: 0.118, blue: 0.149)
    static let border = Color.white.opacity(0.085)
    static let textPrimary = Color(red: 0.953, green: 0.957, blue: 0.965)
    static let textSecondary = Color(red: 0.612, green: 0.639, blue: 0.686)
    static let textMuted = Color(red: 0.420, green: 0.447, blue: 0.502)
    static let accent = Color(red: 1.0, green: 0.341, blue: 0.200)       // #FF5733
    static let green = Color(red: 0.133, green: 0.773, blue: 0.369)
    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)

    static func camelotColor(_ num: Int) -> Color {
        switch num {
        case 1: return Color(hue: 0.51, saturation: 0.62, brightness: 0.80)
        case 2: return Color(hue: 0.44, saturation: 0.60, brightness: 0.76)
        case 3: return Color(hue: 0.37, saturation: 0.58, brightness: 0.76)
        case 4: return Color(hue: 0.28, saturation: 0.56, brightness: 0.78)
        case 5: return Color(hue: 0.14, saturation: 0.72, brightness: 0.88)
        case 6: return Color(hue: 0.08, saturation: 0.78, brightness: 0.92)
        case 7: return Color(hue: 0.02, saturation: 0.74, brightness: 0.88)
        case 8: return Color(hue: 0.95, saturation: 0.68, brightness: 0.88)
        case 9: return Color(hue: 0.86, saturation: 0.56, brightness: 0.85)
        case 10: return Color(hue: 0.75, saturation: 0.52, brightness: 0.85)
        case 11: return Color(hue: 0.63, saturation: 0.58, brightness: 0.86)
        case 12: return Color(hue: 0.56, saturation: 0.64, brightness: 0.84)
        default: return Color.white.opacity(0.28)
        }
    }

    static func matchColor(_ pct: Int) -> Color {
        if pct >= 82 { return green }
        if pct >= 66 { return accent }
        return textSecondary
    }
}

func formatDuration(_ sec: Double) -> String {
    guard sec > 0 else { return "—" }
    let total = Int(sec.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}

func formatRelativeTime(_ ts: Double) -> String {
    let diff = max(0, Date().timeIntervalSince1970 - ts)
    if diff < 60 { return "только что" }
    if diff < 3600 { return "\(Int(diff / 60))м назад" }
    if diff < 86400 { return "\(Int(diff / 3600))ч назад" }
    let days = Int(diff / 86400)
    if days < 30 { return "\(days)д назад" }
    let df = DateFormatter()
    df.dateFormat = "dd.MM"
    return df.string(from: Date(timeIntervalSince1970: ts))
}

// MARK: - Store

@MainActor
final class CopilotStore: ObservableObject {
    @Published var state: StateResponse?
    @Published var seed: TrackItem?
    @Published var pinned: TrackItem?
    @Published var recommendations: [TrackItem] = []
    @Published var totalMatches: Int = 0
    @Published var freshTracks: [TrackItem] = []
    @Published var historyItems: [DeckInfo] = []
    @Published var connected: Bool = false
    @Published var toastMessage: String?

    @Published var tab: CopilotTab = .mix
    @Published var followAutoDeck: Bool = true
    @Published var selectedDeck: String = "1"
    @Published var manualSeedPath: String?
    @Published var pinnedPath: String?

    @Published var selectedCrate: String = ""
    @Published var selectedGenre: String = ""
    @Published var energyDir: EnergyDirection = .hold
    @Published var bpmPct: Double = 8
    @Published var allowDoubleTime: Bool = true
    @Published var harmonicOnly: Bool = false
    @Published var hidePlayed: Bool = true
    @Published var searchQuery: String = ""
    @Published var isAlwaysOnTop: Bool = true {
        didSet { applyWindowLevel() }
    }
    @Published var showSeedPicker: Bool = false
    @Published var hoveredPath: String?
    @Published var pickerQuery: String = ""
    @Published var pickerResults: [TrackItem] = []

    private let baseURL = "http://127.0.0.1:8791"
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 3.0
        return URLSession(configuration: cfg)
    }()
    private var pollTimer: Timer?
    private var lastAutoSignature: String = ""
    private var toastTask: Task<Void, Never>?

    func startPolling() {
        refreshNow()
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.pollTick()
            }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func applyWindowLevel() {
        for win in NSApp.windows {
            win.level = isAlwaysOnTop ? .floating : .normal
            win.collectionBehavior = isAlwaysOnTop ? [.canJoinAllSpaces, .fullScreenAuxiliary] : []
        }
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    func refreshNow() {
        Task {
            await pollTick(forceReloadLists: true)
        }
    }

    private func activeSeedPath(from st: StateResponse) -> String? {
        if !followAutoDeck, let manual = manualSeedPath {
            return manual
        }
        let dk = followAutoDeck ? st.latest_deck : selectedDeck
        return st.decks[dk]?.path ?? st.decks[st.latest_deck]?.path
    }

    func pollTick(forceReloadLists: Bool = false) async {
        guard let url = URL(string: "\(baseURL)/api/state") else { return }
        do {
            let (data, _) = try await session.data(from: url)
            let decoded = try JSONDecoder().decode(StateResponse.self, from: data)
            let prevUnread = state?.unread_new_count ?? 0
            state = decoded
            connected = true
            if followAutoDeck {
                selectedDeck = decoded.latest_deck
            }
            if decoded.unread_new_count > prevUnread && prevUnread >= 0 && !lastAutoSignature.isEmpty {
                showToast(decoded.last_event)
            }
            let sig = "\(activeSeedPath(from: decoded) ?? "")|\(decoded.session_played_count)|\(decoded.total_tracks)|\(decoded.indexed_tracks / 15)|\(decoded.live_new_count)|\(decoded.prep_busy.count)"
            if forceReloadLists || sig != lastAutoSignature {
                lastAutoSignature = sig
                await reloadActiveTab()
            }
        } catch {
            connected = false
        }
    }

    func reloadActiveTab() async {
        switch tab {
        case .mix:
            await fetchRecommendations()
        case .fresh:
            await fetchFresh()
        case .session:
            await fetchHistory()
        }
    }

    func fetchRecommendations() async {
        var comps = URLComponents(string: "\(baseURL)/api/recommendations")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "energy", value: energyDir.rawValue),
            URLQueryItem(name: "bpm_pct", value: String(bpmPct)),
            URLQueryItem(name: "double_time", value: allowDoubleTime ? "1" : "0"),
            URLQueryItem(name: "harmonic_only", value: harmonicOnly ? "1" : "0"),
            URLQueryItem(name: "hide_played", value: hidePlayed ? "1" : "0"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        if let st = state, let sp = activeSeedPath(from: st) {
            items.append(URLQueryItem(name: "seed", value: sp))
        }
        if !selectedCrate.isEmpty {
            items.append(URLQueryItem(name: "crate", value: selectedCrate))
        }
        if !selectedGenre.isEmpty {
            items.append(URLQueryItem(name: "genre", value: selectedGenre))
        }
        if !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(URLQueryItem(name: "q", value: searchQuery))
        }
        if let pin = pinnedPath {
            items.append(URLQueryItem(name: "pin", value: pin))
        }
        comps.queryItems = items
        guard let url = comps.url else { return }
        do {
            let (data, _) = try await session.data(from: url)
            let resp = try JSONDecoder().decode(RecResponse.self, from: data)
            seed = resp.seed
            pinned = resp.pin
            recommendations = resp.items
            totalMatches = resp.total_matches ?? resp.items.count
        } catch {}
    }

    func fetchFresh() async {
        guard let url = URL(string: "\(baseURL)/api/new?limit=80") else { return }
        do {
            let (data, _) = try await session.data(from: url)
            let resp = try JSONDecoder().decode(NewResponse.self, from: data)
            freshTracks = resp.items
            if (state?.unread_new_count ?? 0) > 0 {
                await postJSON("/api/seen_new", body: [:])
            }
        } catch {}
    }

    func fetchHistory() async {
        guard let url = URL(string: "\(baseURL)/api/history?limit=60") else { return }
        do {
            let (data, _) = try await session.data(from: url)
            let resp = try JSONDecoder().decode(HistoryResponse.self, from: data)
            historyItems = resp.items
        } catch {}
    }

    func searchLibrary(_ q: String) async -> [TrackItem] {
        var comps = URLComponents(string: "\(baseURL)/api/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: q)]
        guard let url = comps.url else { return [] }
        do {
            let (data, _) = try await session.data(from: url)
            return try JSONDecoder().decode(NewResponse.self, from: data).items
        } catch {
            return []
        }
    }

    func selectDeck(_ deck: String) {
        followAutoDeck = false
        manualSeedPath = nil
        selectedDeck = deck
        Task { await fetchRecommendations() }
    }

    func enableAutoDeck() {
        followAutoDeck = true
        manualSeedPath = nil
        if let st = state {
            selectedDeck = st.latest_deck
        }
        Task { await fetchRecommendations() }
    }

    func setManualSeed(_ path: String) {
        followAutoDeck = false
        manualSeedPath = path
        tab = .mix
        Task { await fetchRecommendations() }
    }

    func togglePin(_ path: String) {
        pinnedPath = (pinnedPath == path) ? nil : path
        Task { await fetchRecommendations() }
    }

    func triggerRescan() {
        Task {
            await postJSON("/api/rescan", body: [:])
            await pollTick(forceReloadLists: true)
            showToast("Библиотека обновлена")
        }
    }

    func revealInFinder(_ path: String) {
        Task {
            await postJSON("/api/reveal", body: ["path": path])
        }
    }

    func copyTrackName(_ title: String, artist: String) {
        let str = artist.isEmpty ? title : "\(artist) - \(title)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
        showToast("Скопировано: \(str)")
    }

    func prepTrack(_ path: String) {
        Task {
            if let resp = await postJSON("/api/prep_track", body: ["path": path]), let msg = resp.message {
                showToast(msg)
            }
            await pollTick(forceReloadLists: true)
        }
    }

    @discardableResult
    private func postJSON(_ endpoint: String, body: [String: String]) async -> ActionResponse? {
        guard let url = URL(string: "\(baseURL)\(endpoint)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await session.data(for: req)
            return try? JSONDecoder().decode(ActionResponse.self, from: data)
        } catch {
            return nil
        }
    }
}

// MARK: - Views

struct ContentView: View {
    @ObservedObject var store: CopilotStore
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(Palette.border)
            deckStrip
            if let pin = store.pinned {
                pinBanner(pin)
            }
            tabBar
            Divider().overlay(Palette.border)
            if store.tab == .mix {
                filterBar
                Divider().overlay(Palette.border)
                mixList
            } else if store.tab == .fresh {
                freshList
            } else {
                sessionList
            }
            Divider().overlay(Palette.border)
            footerBar
        }
        .background(Palette.bg)
        .foregroundStyle(Palette.textPrimary)
        .overlay(alignment: .bottom) {
            if let msg = store.toastMessage {
                Text(msg)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(Color(red: 0.14, green: 0.15, blue: 0.20), in: Capsule())
                    .overlay(Capsule().stroke(Palette.accent.opacity(0.6), lineWidth: 1))
                    .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
                    .padding(.bottom, 34)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: store.toastMessage)
        .sheet(isPresented: $store.showSeedPicker) {
            SeedPickerSheet(store: store)
        }
        .onAppear {
            store.applyWindowLevel()
            store.startPolling()
        }
        .onChange(of: store.tab) { _, _ in
            Task { await store.reloadActiveTab() }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(store.connected ? Palette.green : Palette.amber)
                .frame(width: 7, height: 7)
            Text("ZEROUONE")
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .tracking(1.1)
            Text("COPILOT")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.textMuted)
                .tracking(0.8)
            if let sid = store.state?.session_id {
                Text("S#\(sid)")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.green)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Palette.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            }
            Spacer()
            if let st = store.state, st.indexed_tracks < st.total_tracks {
                Text("вайб \(st.indexed_tracks)/\(st.total_tracks)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Palette.textMuted)
            }
            Button {
                store.showSeedPicker = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(IconPillButtonStyle(active: false))
            .help("Выбрать любой трек как основу (⌘K)")
            .keyboardShortcut("k", modifiers: .command)

            Button {
                store.triggerRescan()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(IconPillButtonStyle(active: false))
            .help("Обновить библиотеку и новые файлы (⌘R)")
            .keyboardShortcut("r", modifiers: .command)

            Button {
                store.isAlwaysOnTop.toggle()
            } label: {
                Image(systemName: store.isAlwaysOnTop ? "pin.fill" : "pin")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .buttonStyle(IconPillButtonStyle(active: store.isAlwaysOnTop))
            .help(store.isAlwaysOnTop ? "Поверх окон: ВКЛ" : "Поверх окон: ВЫКЛ")
        }
        .padding(.leading, 72)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(Color(red: 0.055, green: 0.060, blue: 0.075))
    }

    private var deckStrip: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                deckCard(label: "DECK 1", deck: store.state?.decks["1"])
                deckCard(label: "DECK 2", deck: store.state?.decks["2"])
            }
            if !store.followAutoDeck, let s = store.seed {
                HStack(spacing: 6) {
                    Image(systemName: store.manualSeedPath != nil ? "hand.tap.fill" : "lock.fill")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Palette.accent)
                    Text(store.manualSeedPath != nil ? "Вручную: \(s.title)" : "Фикс на Deck \(store.selectedDeck)")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Button("Авто-дека") {
                        store.enableAutoDeck()
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func deckCard(label: String, deck: DeckInfo?) -> some View {
        let isSelected = store.manualSeedPath == nil && ((store.followAutoDeck && store.state?.latest_deck == String(label.last!)) || (!store.followAutoDeck && store.selectedDeck == String(label.last!)))
        return Button {
            store.selectDeck(String(label.last!))
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(label)
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(isSelected ? Palette.accent : Palette.textMuted)
                    if deck?.active == true {
                        Circle().fill(Palette.green).frame(width: 5, height: 5)
                    }
                    Spacer()
                    if let d = deck, d.bpm > 0 {
                        Text(String(format: "%.1f", d.bpm))
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Palette.textSecondary)
                    }
                    if let d = deck, d.camelot != "—" {
                        Text(d.camelot)
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Palette.textPrimary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 3))
                    }
                }
                Text(deck?.title ?? "Пусто")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(deck != nil ? Palette.textPrimary : Palette.textMuted)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text(deck?.artist.isEmpty == false ? deck!.artist : "Загрузи трек в Serato")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.textMuted)
                        .lineLimit(1)
                    Spacer()
                    if let d = deck, d.energy > 0 {
                        Text("E\(d.energy)")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Palette.amber)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Palette.surfaceHover : Palette.surface, in: RoundedRectangle(cornerRadius: 8))
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(isSelected ? Palette.accent.opacity(0.75) : Palette.border, lineWidth: isSelected ? 1.2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func pinBanner(_ pin: TrackItem) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 10))
                .foregroundStyle(Palette.amber)
            Text("Вайб-якорь: \(pin.title)")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.textPrimary)
                .lineLimit(1)
            Spacer()
            Button {
                store.togglePin(pin.path)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Palette.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Palette.amber.opacity(0.12))
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(CopilotTab.allCases, id: \.self) { t in
                let active = store.tab == t
                Button {
                    store.tab = t
                } label: {
                    HStack(spacing: 5) {
                        Text(t.rawValue)
                            .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                        if t == .mix && store.totalMatches > 0 {
                            Text("\(store.totalMatches)")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Palette.textMuted)
                        } else if t == .fresh, let u = store.state?.unread_new_count, u > 0 {
                            Text("+\(u)")
                                .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Palette.accent, in: Capsule())
                        } else if t == .session, let cnt = store.state?.session_played_count, cnt > 0 {
                            Text("\(cnt)")
                                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Palette.textMuted)
                        }
                    }
                    .foregroundStyle(active ? Palette.textPrimary : Palette.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(active ? Palette.surfaceHover : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private var filterBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                // Energy vector segmented buttons
                HStack(spacing: 1) {
                    ForEach(EnergyDirection.allCases, id: \.self) { dir in
                        let active = store.energyDir == dir
                        Button(dir.symbol) {
                            store.energyDir = dir
                            Task { await store.fetchRecommendations() }
                        }
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(active ? .white : Palette.textSecondary)
                        .frame(width: 26, height: 24)
                        .background(active ? Palette.accent : Palette.surface)
                        .buttonStyle(.plain)
                        .help(dir.hint)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border, lineWidth: 1))

                // Crate selector
                Menu {
                    Button("Все крейты") {
                        store.selectedCrate = ""
                        Task { await store.fetchRecommendations() }
                    }
                    Divider()
                    ForEach(store.state?.crates ?? []) { c in
                        Button("\(c.name) (\(c.count))") {
                            store.selectedCrate = c.name
                            Task { await store.fetchRecommendations() }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(store.selectedCrate.isEmpty ? "Все крейты" : store.selectedCrate)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Palette.textMuted)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(store.selectedCrate.isEmpty ? Palette.border : Palette.accent.opacity(0.6), lineWidth: 1))
                }
                .menuStyle(.borderlessButton)

                // BPM range
                Menu {
                    ForEach([4.0, 6.0, 8.0, 12.0, 0.0], id: \.self) { pct in
                        Button(pct == 0 ? "Любой BPM" : "±\(Int(pct))% BPM") {
                            store.bpmPct = pct
                            Task { await store.fetchRecommendations() }
                        }
                    }
                } label: {
                    Text(store.bpmPct == 0 ? "BPM: все" : "±\(Int(store.bpmPct))%")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Palette.border, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            HStack(spacing: 5) {
                toggleChip("×2/÷2", active: store.allowDoubleTime) {
                    store.allowDoubleTime.toggle()
                    Task { await store.fetchRecommendations() }
                }
                toggleChip("В тон", active: store.harmonicOnly) {
                    store.harmonicOnly.toggle()
                    Task { await store.fetchRecommendations() }
                }
                toggleChip("Новые в сете", active: store.hidePlayed) {
                    store.hidePlayed.toggle()
                    Task { await store.fetchRecommendations() }
                }
                Spacer(minLength: 2)
                HStack(spacing: 4) {
                    TextField("Фильтр…", text: $store.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .focused($searchFocused)
                        .onChange(of: store.searchQuery) { _, _ in
                            Task { await store.fetchRecommendations() }
                        }
                    if !store.searchQuery.isEmpty {
                        Button {
                            store.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(Palette.textMuted)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 7)
                .frame(height: 22)
                .frame(maxWidth: 120)
                .background(Palette.surface, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Palette.border, lineWidth: 1))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
    }

    private func toggleChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(active ? Palette.textPrimary : Palette.textMuted)
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(active ? Palette.accent.opacity(0.22) : Palette.surface, in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(active ? Palette.accent.opacity(0.6) : Palette.border, lineWidth: 1))
            .buttonStyle(.plain)
    }

    private var mixList: some View {
        Group {
            if store.recommendations.isEmpty {
                emptyPlaceholder(
                    icon: "waveform.path.ecg",
                    title: store.connected ? "Нет подходящих треков" : "Запуск движка…",
                    subtitle: store.connected ? "Расширь диапазон BPM или отключи фильтр «В тон» / «Все крейты»." : "Читаю библиотеку и историю Serato DJ Pro."
                )
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.recommendations) { item in
                            MixTrackRow(item: item, isPinned: store.pinnedPath == item.path, store: store)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private var freshList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(store.freshTracks) { item in
                    NewTrackRow(
                        item: item,
                        isBusy: store.state?.prep_busy.contains(item.path) == true,
                        store: store
                    )
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    private var sessionList: some View {
        Group {
            if store.historyItems.isEmpty {
                emptyPlaceholder(icon: "clock", title: "Сессия пуста", subtitle: "Загрузи трек в Serato DJ Pro — он появится здесь автоматически.")
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(Array(store.historyItems.enumerated()), id: \.offset) { _, row in
                            HStack(spacing: 8) {
                                Text("D\(row.deck)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(row.active ? Palette.green : Palette.textMuted)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(row.title)
                                        .font(.system(size: 12, weight: .medium))
                                        .lineLimit(1)
                                    Text(row.artist)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(Palette.textMuted)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Text(row.camelot)
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(Palette.textSecondary)
                                Text(String(format: "%.1f", row.bpm))
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(Palette.textPrimary)
                                    .frame(width: 40, alignment: .trailing)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 7)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).stroke(row.active ? Palette.green.opacity(0.45) : Palette.border, lineWidth: 1))
                            .onTapGesture {
                                store.setManualSeed(row.path)
                            }
                            .onDrag {
                                NSItemProvider(object: URL(fileURLWithPath: row.path) as NSURL)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private func emptyPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 24))
                .foregroundStyle(Palette.textMuted)
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(Palette.textMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            Text(store.state?.last_event ?? "Подключение к локальному движку…")
                .font(.system(size: 10))
                .foregroundStyle(Palette.textMuted)
                .lineLimit(1)
            Spacer()
            if let st = store.state {
                Text("\(st.total_tracks) тр · \(st.sessions_count) сес")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Palette.textMuted)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(red: 0.055, green: 0.060, blue: 0.075))
    }
}

struct MixTrackRow: View {
    let item: TrackItem
    let isPinned: Bool
    @ObservedObject var store: CopilotStore

    var body: some View {
        let hovered = store.hoveredPath == item.path
        let pct = item.match_pct ?? 0
        HStack(spacing: 8) {
            Text("\(pct)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(Palette.matchColor(pct))
                .frame(width: 28, alignment: .center)

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 4) {
                    if isPinned {
                        Image(systemName: "sparkles")
                            .font(.system(size: 9))
                            .foregroundStyle(Palette.amber)
                    }
                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(item.played_in_session == true ? Palette.textMuted : Palette.textPrimary)
                        .lineLimit(1)
                }
                HStack(spacing: 5) {
                    if !item.artist.isEmpty {
                        Text(item.artist)
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(1)
                    }
                    ForEach(item.reasons ?? [], id: \.self) { reason in
                        Text(reason)
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(reason.hasPrefix("Твой") ? Palette.amber : (reason == "NEW" ? .white : Palette.textSecondary))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(
                                reason.hasPrefix("Твой") ? Palette.amber.opacity(0.18)
                                : (reason == "NEW" ? Palette.accent : Color.white.opacity(0.07)),
                                in: RoundedRectangle(cornerRadius: 3)
                            )
                    }
                }
                if item.cue_count > 0 || !item.warnings.isEmpty {
                    HStack(spacing: 5) {
                        if item.cue_count > 0 {
                            Text(item.cue_summary.isEmpty ? "\(item.cue_count) cue" : "\(item.cue_count)c · \(item.cue_summary)")
                                .font(.system(size: 9).monospacedDigit())
                                .foregroundStyle(Palette.textMuted)
                                .lineLimit(1)
                        }
                        if let w = item.warnings.first {
                            Text(w)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(Palette.amber)
                        }
                    }
                }
            }
            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                HStack(spacing: 4) {
                    if item.energy > 0 {
                        Text("E\(item.energy)")
                            .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(Palette.textSecondary)
                    }
                    Text(item.camelot)
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(.black.opacity(0.9))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Palette.camelotColor(item.camelot_num), in: RoundedRectangle(cornerRadius: 4))
                }
                HStack(spacing: 3) {
                    if let d = item.bpm_delta_pct, item.bpm > 0 {
                        let sign = d > 0 ? "+" : ""
                        Text("\(sign)\(String(format: "%.1f", d))%")
                            .font(.system(size: 9).monospacedDigit())
                            .foregroundStyle(abs(d) <= 3.5 ? Palette.green : Palette.textMuted)
                    }
                    Text(item.bpm > 0 ? String(format: "%.1f", item.bpm) : "—")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.textPrimary)
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6.5)
        .background(hovered ? Palette.surfaceHover : Palette.surface, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(hovered ? Color.white.opacity(0.16) : Palette.border, lineWidth: 1))
        .onHover { isIn in store.hoveredPath = isIn ? item.path : (store.hoveredPath == item.path ? nil : store.hoveredPath) }
        .onDrag {
            NSItemProvider(object: URL(fileURLWithPath: item.path) as NSURL)
        }
        .contextMenu {
            Button("Выбрать как основу (Seed)") { store.setManualSeed(item.path) }
            Button(isPinned ? "Снять вайб-якорь (Pin)" : "Закрепить вайб-якорь (Pin)") { store.togglePin(item.path) }
            Divider()
            Button("Показать в Finder") { store.revealInFinder(item.path) }
            Button("Скопировать название") { store.copyTrackName(item.title, artist: item.artist) }
            Divider()
            Button("Разметить 8 Hot Cue + Loops (fast)") { store.prepTrack(item.path) }
        }
    }
}

struct NewTrackRow: View {
    let item: TrackItem
    let isBusy: Bool
    @ObservedObject var store: CopilotStore

    var body: some View {
        let hovered = store.hoveredPath == item.path
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    if item.is_new_live {
                        Text("NEW")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Palette.accent, in: RoundedRectangle(cornerRadius: 3))
                    }
                    if !item.in_serato {
                        Text("Не в Serato")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Palette.amber)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Palette.amber.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                    }
                    Text(item.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(item.artist.isEmpty ? item.folder : "\(item.artist) · \(item.folder)")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.textMuted)
                        .lineLimit(1)
                    Text("· \(formatRelativeTime(item.time_added))")
                        .font(.system(size: 9.5).monospacedDigit())
                        .foregroundStyle(Palette.textMuted)
                }
            }
            Spacer(minLength: 4)
            if item.cue_count > 0 {
                Text("\(item.cue_count) cue")
                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.green)
            } else if item.in_serato && (item.path.lowercased().hasSuffix(".mp3") || item.path.lowercased().hasSuffix(".m4a")) {
                Button(isBusy ? "…" : "+ 8 Cue") {
                    store.prepTrack(item.path)
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Palette.accent.opacity(isBusy ? 0.45 : 0.9), in: RoundedRectangle(cornerRadius: 5))
                .buttonStyle(.plain)
                .disabled(isBusy)
            }
            VStack(alignment: .trailing, spacing: 2) {
                Text(item.camelot)
                    .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(Palette.textSecondary)
                Text(item.bpm > 0 ? String(format: "%.0f", item.bpm) : "—")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.textMuted)
            }
            .frame(width: 28, alignment: .trailing)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background(hovered ? Palette.surfaceHover : Palette.surface, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(item.is_new_live ? Palette.accent.opacity(0.45) : Palette.border, lineWidth: 1))
        .onHover { isIn in store.hoveredPath = isIn ? item.path : (store.hoveredPath == item.path ? nil : store.hoveredPath) }
        .onDrag {
            NSItemProvider(object: URL(fileURLWithPath: item.path) as NSURL)
        }
        .contextMenu {
            Button("Выбрать как основу (Seed)") { store.setManualSeed(item.path) }
            Button("Показать в Finder") { store.revealInFinder(item.path) }
            Button("Разметить 8 Hot Cue + Loops (fast)") { store.prepTrack(item.path) }
        }
    }
}

struct SeedPickerSheet: View {
    @ObservedObject var store: CopilotStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.textMuted)
                TextField("Найти трек в библиотеке…", text: $store.pickerQuery)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .onChange(of: store.pickerQuery) { _, val in
                        Task { store.pickerResults = await store.searchLibrary(val) }
                    }
                Button("Готово") { store.showSeedPicker = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.accent)
            }
            .padding(12)
            Divider().overlay(Palette.border)
            ScrollView {
                LazyVStack(spacing: 3) {
                    ForEach(store.pickerResults) { tr in
                        Button {
                            store.setManualSeed(tr.path)
                            store.showSeedPicker = false
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(tr.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                                    Text(tr.artist).font(.system(size: 10.5)).foregroundStyle(Palette.textMuted).lineLimit(1)
                                }
                                Spacer()
                                Text(tr.camelot).font(.system(size: 10, weight: .bold).monospacedDigit()).foregroundStyle(Palette.textSecondary)
                                Text(tr.bpm > 0 ? String(format: "%.1f", tr.bpm) : "—").font(.system(size: 10.5).monospacedDigit()).frame(width: 40, alignment: .trailing)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
        }
        .frame(width: 360, height: 420)
        .background(Palette.bg)
        .foregroundStyle(Palette.textPrimary)
        .task {
            store.pickerQuery = ""
            store.pickerResults = await store.searchLibrary("")
        }
    }
}

struct IconPillButtonStyle: ButtonStyle {
    let active: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(active ? Palette.accent : Palette.textSecondary)
            .frame(width: 26, height: 24)
            .background(active ? Palette.accent.opacity(0.18) : Palette.surface, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(active ? Palette.accent.opacity(0.6) : Palette.border, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
    }
}

// MARK: - App Lifecycle & Embedded Backend Launcher

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private let store = CopilotStore()
    private var serverProcess: Process?

    func applicationDidFinishLaunching(_ notification: Notification) {
        ensureBackendRunning()

        let content = ContentView(store: store)
        let hosting = NSHostingController(rootView: content)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 396
        let height: CGFloat = min(820, max(620, screen.height - 40))
        let frame = NSRect(x: screen.maxX - width - 12, y: screen.maxY - height - 12, width: width, height: height)

        let win = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "ZEROUONE Copilot"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.backgroundColor = NSColor(red: 0.043, green: 0.047, blue: 0.059, alpha: 1.0)
        win.minSize = NSSize(width: 340, height: 520)
        win.appearance = NSAppearance(named: .darkAqua)
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentViewController = hosting
        win.makeKeyAndOrderFront(nil)
        self.window = win
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.stopPolling()
        if let proc = serverProcess, proc.isRunning {
            proc.terminate()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    private func isPortOpen(_ port: UInt16) -> Bool {
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)
        let res = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }

    private func ensureBackendRunning() {
        if isPortOpen(8791) { return }
        let base = "\(NSHomeDirectory())/Автоматизация/dj-copilot"
        let py = "\(NSHomeDirectory())/Автоматизация/serato-cues/.venv/bin/python"
        let script = "\(base)/copilot_server.py"
        let logDir = "\(base)/logs"
        try? FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
        let logPath = "\(logDir)/server.log"
        if !FileManager.default.fileExists(atPath: logPath) {
            FileManager.default.createFile(atPath: logPath, contents: nil)
        }
        let fh = FileHandle(forWritingAtPath: logPath)
        _ = try? fh?.seekToEnd()

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: py)
        proc.arguments = [script, "--port", "8791"]
        proc.currentDirectoryURL = URL(fileURLWithPath: base)
        proc.standardOutput = fh
        proc.standardError = fh
        try? proc.run()
        self.serverProcess = proc
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
